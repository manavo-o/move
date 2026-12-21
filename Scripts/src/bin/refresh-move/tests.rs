use super::*;
use std::collections::VecDeque;

fn release(build: u32) -> Release {
    Release {
        commit: format!("{build:040x}"),
        marketing: "1.1.0".into(),
        version: build.to_string(),
    }
}

fn phone(build: u32, url: &str) -> Installation {
    Installation {
        number: release(build).number().unwrap(),
        url: url.into(),
    }
}

struct Fake {
    home: tempfile::TempDir,
    now: NaiveDateTime,
    checks: VecDeque<Option<Installation>>,
    candidate: Option<Release>,
    attempts: Vec<Version>,
    installs: usize,
    fail_build: bool,
    short_expiry: bool,
}

impl Fake {
    fn new(due: bool) -> Self {
        let home = tempfile::tempdir().unwrap();
        let now = Utc::now().naive_utc();
        let receipt = Receipt {
            release: release(4),
            url: "original".into(),
            expires: now + Days::new(if due { 3 } else { 7 }),
        };
        save(&home.path().join("installed.json"), &receipt).unwrap();
        Self {
            home,
            now,
            checks: VecDeque::new(),
            candidate: Some(release(5)),
            attempts: vec![],
            installs: 0,
            fail_build: false,
            short_expiry: false,
        }
    }
    fn run(&mut self, checks: &[Option<Installation>]) -> Result<()> {
        self.checks = checks.iter().cloned().collect();
        let root = self.home.path().to_owned();
        refresh(&root, self, self.now)
    }
    fn deploy(&mut self, build: u32) -> Result<()> {
        self.run(&[
            Some(phone(4, "original")),
            Some(phone(4, "original")),
            Some(phone(build, "updated")),
        ])
    }
    fn receipt(&self) -> Receipt {
        load(&self.home.path().join("installed.json")).unwrap()
    }
}

impl Backend for Fake {
    fn installed(&mut self) -> Result<Installation> {
        self.checks
            .pop_front()
            .expect("Unexpected phone query")
            .context("Disconnected")
    }
    fn candidate(&self, _: &Release) -> Result<Release> {
        self.candidate.clone().context("Missing repository")
    }
    fn prepare(&mut self, release: &Release, threshold: NaiveDateTime) -> Result<NaiveDateTime> {
        self.attempts.push(release.number()?);
        ensure!(!std::mem::take(&mut self.fail_build), "Build failure");
        Ok(threshold + Days::new(if self.short_expiry { 0 } else { 4 }))
    }
    fn install(&mut self) -> Result<String> {
        self.installs += 1;
        Ok("updated".into())
    }
}

#[test]
fn updates_and_renews_from_verified_release() {
    let mut job = Fake::new(false);
    job.deploy(5).unwrap();
    assert_eq!(job.receipt().release.commit, release(5).commit);
    assert_eq!(job.receipt().installation().unwrap(), phone(5, "updated"));
    assert_eq!(job.installs, 1);
    job.run(&[Some(phone(5, "updated"))]).unwrap();
    assert_eq!(job.installs, 1);
}

#[test]
fn falls_back_only_when_renewal_due() {
    for due in [false, true] {
        let mut job = Fake::new(due);
        job.fail_build = true;
        assert_eq!(job.deploy(4).is_ok(), due);
        assert_eq!(job.installs, usize::from(due));
        assert_eq!(job.attempts.len(), 1 + usize::from(due));
        assert_eq!(job.receipt().release.commit, release(4).commit);
    }
}

#[test]
fn rejects_unexpected_or_changed_installations() {
    for build in [3, 6] {
        let mut job = Fake::new(false);
        assert!(job.run(&[Some(phone(build, "other"))]).is_err());
        assert!(job.attempts.is_empty());
    }
    let mut job = Fake::new(false);
    assert!(
        job.run(&[Some(phone(4, "original")), Some(phone(4, "other"))])
            .is_err()
    );
    assert_eq!(job.installs, 0);
}

#[test]
fn keeps_current_build_unless_forced() {
    let mut job = Fake::new(false);
    job.candidate = Some(release(4));
    job.run(&[Some(phone(4, "original"))]).unwrap();
    assert!(job.attempts.is_empty());
    let force = job.home.path().join("renew-now");
    File::create(&force).unwrap();
    job.candidate = None;
    job.deploy(4).unwrap();
    assert!(!force.exists());
}

#[test]
fn reconnect_adopts_only_matching_pending_receipt() {
    let mut job = Fake::new(false);
    let pending = job.home.path().join("installed.pending");
    assert!(
        job.run(&[Some(phone(4, "original")), Some(phone(4, "original")), None])
            .is_err()
    );
    assert!(pending.exists());
    assert_eq!(job.receipt().release.version, "4");
    assert!(job.run(&[Some(phone(6, "other"))]).is_err());
    assert!(pending.exists());
    job.run(&[Some(phone(5, "updated"))]).unwrap();
    assert!(!pending.exists());
    assert_eq!(job.receipt().release.version, "5");
    assert_eq!(job.installs, 1);
}

#[test]
fn rejects_short_expiry_and_mismatched_verification() {
    let mut job = Fake::new(false);
    job.short_expiry = true;
    assert!(job.deploy(5).is_err());
    assert_eq!(job.installs, 0);
    job.short_expiry = false;
    assert!(job.deploy(4).is_err());
    assert_eq!(job.receipt().release.version, "4");
}

#[test]
fn parses_legacy_receipts_and_numeric_versions() {
    let data = serde_json::json!({"expiresUTC":"2026-12-28T15:15:26","url":"file:///app","marketing":"1.6.0","version":"21","commit":"a".repeat(40)});
    let receipt: Receipt = serde_json::from_value(data.clone()).unwrap();
    assert_eq!(serde_json::to_value(&receipt).unwrap(), data);
    assert_eq!(
        receipt.release.number().unwrap(),
        Version::parse("1.6", "21").unwrap()
    );
    assert!(Version::parse("1.10.0", "1").unwrap() > receipt.release.number().unwrap());
    assert!(Version::parse("1.6.0.1", "1").is_err());
}
