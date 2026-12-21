mod mac;
#[cfg(test)]
mod tests;

use anyhow::{Context, Result, bail, ensure};
use chrono::{Days, NaiveDateTime, Utc};
use serde::{Deserialize, Serialize};
use std::{
    fs::{self, File},
    io::Write,
    path::{Path, PathBuf},
};

#[derive(Debug, Clone, Copy, PartialEq, Eq, PartialOrd, Ord)]
struct Version([u32; 4]);

impl Version {
    fn parse(marketing: &str, build: &str) -> Result<Self> {
        let mut parts = [0; 4];
        for (index, number) in marketing.split('.').enumerate() {
            ensure!(index < 3, "Unexpected version {marketing}");
            parts[index] = number.parse()?;
        }
        parts[3] = build.parse()?;
        Ok(Self(parts))
    }
}

#[derive(Debug, Clone, Serialize, Deserialize)]
struct Release {
    commit: String,
    marketing: String,
    version: String,
}

impl Release {
    fn number(&self) -> Result<Version> {
        ensure!(
            self.commit.len() == 40 && self.commit.bytes().all(|b| b.is_ascii_hexdigit()),
            "Invalid source commit"
        );
        Version::parse(&self.marketing, &self.version)
    }
}

#[derive(Serialize, Deserialize)]
struct Receipt {
    #[serde(flatten)]
    release: Release,
    url: String,
    #[serde(rename = "expiresUTC")]
    expires: NaiveDateTime,
}

#[derive(Serialize, Deserialize)]
struct Staged {
    commit: String,
    #[serde(rename = "expiresUTC")]
    expires: NaiveDateTime,
}

#[derive(Debug, PartialEq, Clone)]
struct Installation {
    number: Version,
    url: String,
}

impl Receipt {
    fn installation(&self) -> Result<Installation> {
        Ok(Installation {
            number: self.release.number()?,
            url: self.url.clone(),
        })
    }
}

fn load<T: serde::de::DeserializeOwned>(path: &Path) -> Result<T> {
    serde_json::from_reader(File::open(path)?)
        .with_context(|| format!("Reading {}", path.display()))
}

fn save(path: &Path, data: &impl Serialize) -> Result<()> {
    let mut file = tempfile::NamedTempFile::new_in(path.parent().context("Missing directory")?)?;
    serde_json::to_writer(&mut file, data)?;
    file.flush()?;
    file.as_file().sync_all()?;
    file.persist(path)?;
    Ok(())
}

fn remove(path: &Path) -> Result<()> {
    match fs::remove_file(path) {
        Err(e) if e.kind() == std::io::ErrorKind::NotFound => Ok(()),
        result => Ok(result?),
    }
}

trait Backend {
    fn installed(&mut self) -> Result<Installation>;
    fn candidate(&self, saved: &Release) -> Result<Release>;
    fn prepare(&mut self, release: &Release, threshold: NaiveDateTime) -> Result<NaiveDateTime>;
    fn install(&mut self) -> Result<String>;
}

fn refresh(root: &Path, backend: &mut impl Backend, now: NaiveDateTime) -> Result<()> {
    let state = root.join("installed.json");
    let pending = root.join("installed.pending");
    let force = root.join("renew-now");
    let staged = root.join("staged.json");
    let accept = || -> Result<()> {
        fs::rename(&pending, &state)?;
        remove(&force)?;
        remove(&staged)
    };
    let live = backend.installed()?;
    if pending.try_exists()? && load::<Receipt>(&pending)?.installation()? == live {
        accept()?;
    }
    let saved: Receipt = load(&state)?;
    let old = saved.release.number()?;
    let threshold = now + Days::new(3);
    let due = saved.expires <= threshold;
    let mut target = backend.candidate(&saved.release).unwrap_or_else(|error| {
        eprintln!("Using saved release: {error:#}");
        saved.release.clone()
    });
    let next = target.number()?;
    ensure!(
        live.number >= old && live.number <= next,
        "Refusing to replace an unexpected phone version"
    );
    if next == old && !due && !force.try_exists()? && live == saved.installation()? {
        println!("Current {:?}, valid until {} UTC", old, saved.expires);
        return Ok(());
    }
    let expires = match backend.prepare(&target, threshold) {
        Err(error) if due && live.number == old && next > old => {
            eprintln!("Update failed, renewing previous version: {error:#}");
            target = saved.release;
            backend.prepare(&target, threshold)?
        }
        result => result?,
    };
    ensure!(expires > threshold, "Signing profiles expire too soon");
    ensure!(
        backend.installed()? == live,
        "Installation changed during build"
    );
    let url = backend.install()?;
    let receipt = Receipt {
        release: target,
        url,
        expires,
    };
    save(&pending, &receipt)?;
    ensure!(
        backend.installed()? == receipt.installation()?,
        "Could not verify installation"
    );
    accept()?;
    println!(
        "Verified {:?}, valid until {} UTC",
        receipt.release.number()?,
        expires
    );
    Ok(())
}

fn main() -> Result<()> {
    rustix::process::umask(rustix::fs::Mode::from_raw_mode(0o077));
    let args: Vec<_> = std::env::args().skip(1).collect();
    let usage = "Usage: refresh-move DEVICE TEAM REPO [--profile NAME] [--verify-only]";
    if args == ["--help"] {
        println!("{usage}");
        return Ok(());
    }
    let [device, team, repo, options @ ..] = args.as_slice() else {
        bail!(usage)
    };
    let home = std::env::home_dir().context("Missing home")?;
    let signing = home.join("Library/Application Support/MoveSigning");
    let mut root = signing.clone();
    let mut verify = false;
    let mut flags = options.iter();
    while let Some(flag) = flags.next() {
        match flag.as_str() {
            "--verify-only" => verify = true,
            "--profile" => {
                let name = flags.next().context("Missing profile name")?;
                ensure!(
                    !name.is_empty()
                        && name
                            .bytes()
                            .all(|c| c.is_ascii_alphanumeric() || c == b'-' || c == b'_'),
                    "Invalid profile"
                );
                root = signing.join(name);
            }
            _ => bail!(usage),
        }
    }
    ensure!(
        root.join("installed.json").is_file(),
        "No existing installation receipt"
    );
    let lock = File::options()
        .create(true)
        .append(true)
        .open(signing.join("refresh.lock"))?;
    lock.lock()?;
    let mut backend = mac::Mac {
        root: root.clone(),
        repo: PathBuf::from(repo),
        cache: home.join("Library/Developer/Xcode/UserData/Provisioning Profiles"),
        device,
        team,
    };
    if verify {
        return backend.verify_only();
    }
    backend.restore()?;
    let now = Utc::now().naive_utc();
    println!("{now} UTC");
    refresh(&root, &mut backend, now)
}
