use super::*;
use chrono::DateTime;
use serde_json::Value;
use std::{
    io::{Read, Seek},
    process::{Command, Stdio},
    time::{Duration, SystemTime},
};
use wait_timeout::ChildExt;

const BUNDLE: &str = "com.movejournal.Move";

pub struct Mac<'a> {
    pub root: PathBuf,
    pub repo: PathBuf,
    pub cache: PathBuf,
    pub device: &'a str,
    pub team: &'a str,
}

fn run(cmd: &mut Command, seconds: u64) -> Result<()> {
    let mut child = cmd
        .spawn()
        .with_context(|| format!("Starting {:?}", cmd.get_program()))?;
    let Some(status) = child.wait_timeout(Duration::from_secs(seconds))? else {
        let _ = child.kill();
        let _ = child.wait();
        bail!("{:?} timed out", cmd.get_program())
    };
    ensure!(
        status.success(),
        "{:?} exited with {status}",
        cmd.get_program()
    );
    Ok(())
}

fn output(cmd: &mut Command) -> Result<Vec<u8>> {
    let mut file = tempfile::tempfile()?;
    run(cmd.stdout(file.try_clone()?), 90)?;
    file.rewind()?;
    let mut data = Vec::new();
    file.read_to_end(&mut data)?;
    Ok(data)
}

fn retry<T>(mut task: impl FnMut() -> Result<T>, mut sleep: impl FnMut(Duration)) -> Result<T> {
    for seconds in [5, 10] {
        match task() {
            Ok(value) => return Ok(value),
            Err(e) => eprintln!("Device unavailable, retrying: {e:#}"),
        }
        sleep(Duration::from_secs(seconds))
    }
    task()
}

fn setting(project: &str, key: &str) -> Result<String> {
    let mut values = project.lines().filter_map(|line| {
        line.trim()
            .strip_prefix(key)?
            .strip_prefix(" = ")?
            .strip_suffix(';')
    });
    let first = values.next().context("Missing project version")?;
    ensure!(values.all(|v| v == first), "Ambiguous {key}");
    Ok(first.to_owned())
}

#[derive(Deserialize)]
struct Profile {
    #[serde(rename = "LocalProvision", default)]
    local: bool,
    #[serde(rename = "ProvisionedDevices", default)]
    devices: Vec<String>,
    #[serde(rename = "Entitlements")]
    entitlements: plist::Dictionary,
    #[serde(rename = "ExpirationDate")]
    expiration: plist::Date,
}

impl Profile {
    fn read(path: &Path) -> Result<Self> {
        Ok(plist::from_bytes(&output(
            Command::new("security").args(["cms", "-D", "-i"]).arg(path),
        )?)?)
    }
    fn matches(&self, mac: &Mac, id: &str) -> bool {
        self.local
            && self.devices.iter().any(|d| d == mac.device)
            && self
                .entitlements
                .get("application-identifier")
                .and_then(plist::Value::as_string)
                == Some(format!("{}.{id}", mac.team).as_str())
    }
}

#[derive(Deserialize)]
struct Info {
    #[serde(rename = "CFBundleIdentifier")]
    id: String,
    #[serde(rename = "CFBundleShortVersionString")]
    marketing: String,
    #[serde(rename = "CFBundleVersion")]
    build: String,
}

fn profiles(folder: &Path) -> Result<Vec<PathBuf>> {
    let mut paths = Vec::new();
    for entry in fs::read_dir(folder)? {
        let path = entry?.path();
        if path.extension().is_some_and(|ext| ext == "mobileprovision") {
            paths.push(path)
        }
    }
    Ok(paths)
}

impl Mac<'_> {
    fn app(&self) -> PathBuf {
        self.root
            .join("ReleaseBuild/Build/Products/Release-iphoneos/Move.app")
    }

    fn phone(&self, args: &[&str]) -> Result<Value> {
        let call = || {
            output(
                Command::new("xcrun")
                    .args(["devicectl", "device"])
                    .args(args)
                    .args([
                        "--device",
                        self.device,
                        "--timeout",
                        "60",
                        "--json-output",
                        "-",
                    ]),
            )
        };
        let data = if args.first() == Some(&"info") {
            retry(call, std::thread::sleep)?
        } else {
            call()?
        };
        let mut reply: Value = serde_json::from_slice(&data)?;
        ensure!(reply["result"].is_object(), "Missing devicectl result");
        Ok(reply["result"].take())
    }

    fn release(&self) -> Result<Release> {
        let git = |args: &[&str]| -> Result<String> {
            Ok(String::from_utf8(output(
                Command::new("git").current_dir(&self.repo).args(args),
            )?)?)
        };
        let commit = git(&["rev-parse", "refs/heads/main"])?.trim().to_owned();
        let project = git(&["show", &format!("{commit}:Move.xcodeproj/project.pbxproj")])?;
        let release = Release {
            commit,
            marketing: setting(&project, "MARKETING_VERSION")?,
            version: setting(&project, "CURRENT_PROJECT_VERSION")?,
        };
        release.number()?;
        Ok(release)
    }

    fn snapshot_version(&self, commit: &str) -> Result<Version> {
        ensure!(
            commit.len() == 40 && commit.bytes().all(|b| b.is_ascii_hexdigit()),
            "Invalid staged commit"
        );
        let path = self
            .root
            .join("Releases")
            .join(commit)
            .join("Move.xcodeproj/project.pbxproj");
        let project = fs::read_to_string(path)?;
        Version::parse(
            &setting(&project, "MARKETING_VERSION")?,
            &setting(&project, "CURRENT_PROJECT_VERSION")?,
        )
    }

    fn snapshot(&self, release: &Release) -> Result<()> {
        let releases = self.root.join("Releases");
        fs::create_dir_all(&releases)?;
        let path = releases.join(&release.commit);
        if !path.exists() {
            let temp = tempfile::tempdir_in(&releases)?;
            let archive = temp.path().join("source.tar");
            run(
                Command::new("git")
                    .current_dir(&self.repo)
                    .args(["archive", "--format=tar", "-o"])
                    .arg(&archive)
                    .args([
                        &release.commit,
                        "Move",
                        "Shared",
                        "Rest",
                        "Move.xcodeproj",
                        "Tests",
                        "UITests",
                        "project.yml",
                    ]),
                90,
            )?;
            run(
                Command::new("tar")
                    .arg("-xf")
                    .arg(&archive)
                    .arg("-C")
                    .arg(temp.path()),
                90,
            )?;
            fs::remove_file(archive)?;
            fs::rename(temp.path(), path)?;
        }
        Ok(())
    }

    pub fn restore(&self) -> Result<()> {
        let backup = self.root.join("Backup");
        fs::create_dir_all(&backup)?;
        for path in profiles(&backup)? {
            let target = self.cache.join(path.file_name().unwrap());
            if !target.try_exists()? {
                fs::rename(path, target)?
            } else if fs::read(&path)? == fs::read(target)? {
                fs::remove_file(path)?
            }
        }
        Ok(())
    }

    fn build(&self, source: &Path) -> Result<()> {
        let build = || -> Result<()> {
            for path in profiles(&self.cache)? {
                let profile = Profile::read(&path)?;
                if profile.matches(self, BUNDLE) || profile.matches(self, &format!("{BUNDLE}.Rest"))
                {
                    let backup = self.root.join("Backup").join(path.file_name().unwrap());
                    ensure!(!backup.try_exists()?, "Conflicting signing profile backup");
                    fs::rename(path, backup)?;
                }
            }
            let log = File::create(self.root.join("build.log"))?;
            run(
                Command::new("xcodebuild")
                    .current_dir(source)
                    .args([
                        "-project",
                        "Move.xcodeproj",
                        "-scheme",
                        "Move",
                        "-configuration",
                        "Release",
                        "-destination",
                        &format!("id={}", self.device),
                        "-derivedDataPath",
                    ])
                    .arg(self.root.join("ReleaseBuild"))
                    .args([
                        "-allowProvisioningUpdates",
                        &format!("DEVELOPMENT_TEAM={}", self.team),
                        "CODE_SIGN_STYLE=Automatic",
                        "build",
                    ])
                    .stdout(log.try_clone()?)
                    .stderr(Stdio::from(log)),
                900,
            )
        };
        let result = build();
        self.restore()?;
        result
    }

    fn verify(&self, target: Version) -> Result<NaiveDateTime> {
        let app = self.app();
        run(
            Command::new("codesign")
                .args(["--verify", "--strict", "--deep"])
                .arg(&app),
            90,
        )?;
        let mut expires = NaiveDateTime::MAX;
        for (path, id) in [
            (app.clone(), BUNDLE.to_owned()),
            (app.join("PlugIns/MoveRest.appex"), format!("{BUNDLE}.Rest")),
        ] {
            let info: Info = plist::from_file(path.join("Info.plist"))?;
            let profile = Profile::read(&path.join("embedded.mobileprovision"))?;
            ensure!(
                info.id == id
                    && profile.matches(self, &id)
                    && Version::parse(&info.marketing, &info.build)? == target,
                "Unexpected signing profile or version for {id}"
            );
            expires = expires
                .min(DateTime::<Utc>::from(SystemTime::from(profile.expiration)).naive_utc());
        }
        Ok(expires)
    }

    pub fn verify_only(&self) -> Result<()> {
        let receipt: Receipt = load(&self.root.join("installed.json"))?;
        let saved = receipt.release.number()?;
        let staged = self.root.join("staged.json");
        let target = if staged.exists() {
            let queue: Staged = load(&staged)?;
            self.snapshot_version(&queue.commit)?
        } else {
            saved
        };
        let expires = self.verify(target)?;
        println!("Saved {saved:?}, verified signed build {target:?}, valid until {expires} UTC");
        Ok(())
    }
}

impl Backend for Mac<'_> {
    fn candidate(&self, saved: &Release) -> Result<Release> {
        let mut latest = self.release()?;
        let next = latest.number()?;
        let current = saved.number()?;
        if next > current
            && let Ok(queue) = load::<Staged>(&self.root.join("staged.json"))
            && self.snapshot_version(&queue.commit).ok() == Some(next)
        {
            latest.commit = queue.commit;
            return Ok(latest);
        }
        if next > current
            || next == current && !self.root.join("Releases").join(&saved.commit).is_dir()
        {
            self.snapshot(&latest)?;
            Ok(latest)
        } else {
            Ok(saved.clone())
        }
    }

    fn installed(&mut self) -> Result<Installation> {
        let result = self.phone(&["info", "apps", "--bundle-id", BUNDLE])?;
        let apps = result["apps"].as_array().context("No apps returned")?;
        ensure!(
            apps.len() == 1
                && apps[0]["builtByDeveloper"] == true
                && apps[0]["bundleIdentifier"] == BUNDLE,
            "Move missing or no longer developer-installed"
        );
        let field = |key: &str| apps[0][key].as_str().context("Invalid device metadata");
        Ok(Installation {
            number: Version::parse(field("version")?, field("bundleVersion")?)?,
            url: field("url")?.to_owned(),
        })
    }

    fn prepare(&mut self, release: &Release, threshold: NaiveDateTime) -> Result<NaiveDateTime> {
        let target = release.number()?;
        let source = self.root.join("Releases").join(&release.commit);
        ensure!(source.is_dir(), "No saved source for this build");
        let staged = self.root.join("staged.json");
        if let Ok(queue) = load::<Staged>(&staged)
            && queue.commit == release.commit
            && queue.expires > threshold
            && let Ok(expires) = self.verify(target)
            && expires > threshold
        {
            return Ok(expires);
        }
        remove(&staged)?;
        self.build(&source)?;
        let expires = self.verify(target)?;
        ensure!(expires > threshold, "Signing profiles expire too soon");
        save(
            &staged,
            &Staged {
                commit: release.commit.clone(),
                expires,
            },
        )?;
        Ok(expires)
    }

    fn install(&mut self) -> Result<String> {
        let result = self.phone(&[
            "install",
            "app",
            self.app().to_str().context("Invalid app path")?,
        ])?;
        Ok(result["installedApplications"][0]["installationURL"]
            .as_str()
            .context("Missing installation URL")?
            .to_owned())
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn wireless_read_retries_are_bounded() {
        let mut attempts = 0;
        let mut sleeps = vec![];
        let result = retry(
            || {
                attempts += 1;
                ensure!(attempts == 2, "offline");
                Ok(7)
            },
            |d| sleeps.push(d.as_secs()),
        )
        .unwrap();
        assert_eq!(result, 7);
        assert_eq!(sleeps, [5]);
        sleeps.clear();
        assert!(retry::<()>(|| bail!("offline"), |d| sleeps.push(d.as_secs())).is_err());
        assert_eq!(sleeps, [5, 10]);
    }

    #[test]
    fn profiles_must_cover_the_right_team_device_and_bundle() {
        let temp = tempfile::tempdir().unwrap();
        let mac = Mac {
            root: temp.path().into(),
            cache: temp.path().into(),
            device: "phone",
            team: "team",
            repo: temp.path().into(),
        };
        let mut data = Profile {
            local: true,
            devices: vec!["phone".into()],
            entitlements: plist::Dictionary::new(),
            expiration: SystemTime::now().into(),
        };
        data.entitlements.insert(
            "application-identifier".into(),
            format!("team.{BUNDLE}").into(),
        );
        assert!(data.matches(&mac, BUNDLE));
        assert!(!data.matches(&mac, &format!("{BUNDLE}.Rest")));
        data.devices.clear();
        assert!(!data.matches(&mac, BUNDLE));
        data.devices.push("phone".into());
        data.entitlements.insert(
            "application-identifier".into(),
            format!("other.{BUNDLE}").into(),
        );
        assert!(!data.matches(&mac, BUNDLE));
    }

    #[test]
    fn staged_version_comes_from_saved_project() {
        let temp = tempfile::tempdir().unwrap();
        let mac = Mac {
            root: temp.path().into(),
            cache: temp.path().into(),
            device: "phone",
            team: "team",
            repo: temp.path().into(),
        };
        let commit = "a".repeat(40);
        let project = temp
            .path()
            .join("Releases")
            .join(&commit)
            .join("Move.xcodeproj");
        fs::create_dir_all(&project).unwrap();
        fs::write(
            project.join("project.pbxproj"),
            "MARKETING_VERSION = 1.6.0;\nCURRENT_PROJECT_VERSION = 21;",
        )
        .unwrap();
        assert_eq!(
            mac.snapshot_version(&commit).unwrap(),
            Version([1, 6, 0, 21])
        );
        assert!(mac.snapshot_version("../other").is_err());
    }

    #[test]
    fn conflicting_versions_are_rejected() {
        assert!(setting("VERSION = 2;\nVERSION = 3;", "VERSION").is_err());
        assert_eq!(
            setting("VERSION = 2;\nVERSION = 2;", "VERSION").unwrap(),
            "2"
        );
    }

    #[test]
    fn failed_build_restores_profiles_without_overwriting_conflicts() {
        let temp = tempfile::tempdir().unwrap();
        let mac = Mac {
            root: temp.path().into(),
            cache: temp.path().join("cache"),
            device: "test",
            team: "test",
            repo: temp.path().into(),
        };
        fs::create_dir(&mac.cache).unwrap();
        mac.restore().unwrap();
        let saved = mac.root.join("Backup/demo.mobileprovision");
        let file = mac.cache.join("demo.mobileprovision");
        fs::write(&saved, b"original").unwrap();
        fs::write(&file, b"conflict").unwrap();
        mac.restore().unwrap();
        assert_eq!(fs::read(&file).unwrap(), b"conflict");
        assert!(saved.exists());
        fs::remove_file(&file).unwrap();
        assert!(mac.build(&temp.path().join("missing-source")).is_err());
        assert_eq!(fs::read(&file).unwrap(), b"original");
        assert!(!saved.exists());
    }
}
