from datetime import datetime, timedelta
import fcntl
import json
import os
from pathlib import Path
import plistlib
import re
import subprocess as sp
import sys
import tempfile
import time

SIGNING = Path.home() / "Library/Application Support/MoveSigning"
ROOT = SIGNING
CACHE = Path.home() / "Library/Developer/Xcode/UserData/Provisioning Profiles"
BACKUP = ROOT / "Backup"
STATE = ROOT / "installed.json"
PENDING = ROOT / "installed.pending"
RELEASES = ROOT / "Releases"
BUNDLE = "com.movejournal.Move"
APP = ROOT / "ReleaseBuild/Build/Products/Release-iphoneos/Move.app"
FORCE = ROOT / "renew-now"
STAGED = ROOT / "staged.json"


def run(*args, timeout=90):
    return sp.check_output(args, timeout=timeout)


def save(path, data):
    temp = path.with_suffix(".writing")
    temp.write_text(json.dumps(data))
    temp.replace(path)


def version(marketing, build):
    numbers = tuple(map(int, marketing.split(".")))
    return numbers + (0,) * (3 - len(numbers)) + (int(build),)


def release(repo):
    commit = run("git", "-C", repo, "rev-parse", "refs/heads/main").decode().strip()
    project = run("git", "-C", repo, "show", commit + ":Move.xcodeproj/project.pbxproj").decode()

    def setting(key):
        values = set(re.findall(r"\b" + key + r" = ([0-9.]+);", project))
        if len(values) != 1:
            raise ValueError("Ambiguous build setting: " + key)
        return values.pop()

    return commit, version(setting("MARKETING_VERSION"), setting("CURRENT_PROJECT_VERSION"))


def snapshot(repo, commit):
    path = RELEASES / commit
    if not path.exists():
        archive = run("git", "-C", repo, "archive", commit, "Move", "Shared", "Rest",
                      "Move.xcodeproj", "Tests", "UITests", "project.yml")
        with tempfile.TemporaryDirectory(dir=RELEASES) as folder:
            sp.run(["tar", "-xf", "-", "-C", folder], input=archive, check=True)
            Path(folder).rename(path)
    return path


def profile(path):
    return plistlib.loads(run("security", "cms", "-D", "-i", path))


def matches(data, device, team):
    identifier = data.get("Entitlements", {}).get("application-identifier")
    return (data.get("LocalProvision") and device in data.get("ProvisionedDevices", [])
            and identifier in {team + "." + BUNDLE, team + "." + BUNDLE + ".Rest"})


def restore():
    for file in BACKUP.glob("*.mobileprovision"):
        target = CACHE / file.name
        if not target.exists():
            file.rename(target)
        elif target.read_bytes() == file.read_bytes():
            file.unlink()


def build(source, device, team):
    try:
        for path in CACHE.glob("*.mobileprovision"):
            if matches(profile(path), device, team):
                path.rename(BACKUP / path.name)
        with (ROOT / "build.log").open("w") as log:
            sp.run(["xcodebuild", "-project", "Move.xcodeproj", "-scheme", "Move",
                    "-configuration", "Release", "-destination", "id=" + device,
                    "-derivedDataPath", ROOT / "ReleaseBuild", "-allowProvisioningUpdates",
                    "DEVELOPMENT_TEAM=" + team, "CODE_SIGN_STYLE=Automatic", "build"],
                   cwd=source, stdout=log, stderr=sp.STDOUT, check=True, timeout=900)
    finally:
        restore()


def verify(device, team, target):
    run("codesign", "--verify", "--strict", "--deep", APP)
    expiry = []
    for bundle, identifier in [(APP, BUNDLE), (APP / "PlugIns/MoveRest.appex", BUNDLE + ".Rest")]:
        info = plistlib.loads((bundle / "Info.plist").read_bytes())
        data = profile(bundle / "embedded.mobileprovision")
        if (not matches(data, device, team) or info["CFBundleIdentifier"] != identifier
                or data["Entitlements"]["application-identifier"] != team + "." + identifier
                or version(info["CFBundleShortVersionString"], info["CFBundleVersion"]) != target):
            raise RuntimeError("Unexpected signing identity or version for " + identifier)
        expiry.append(data["ExpirationDate"])
    return min(expiry)


def phone(device, *args):
    command = ["xcrun", "devicectl", "device", *args, "--device", device,
               "--timeout", "60", "--json-output", "-"]
    for attempt in range(3):
        try:
            return json.loads(run(*command, timeout=90))["result"]
        except (sp.CalledProcessError, sp.TimeoutExpired) as error:
            if attempt == 2:
                raise
            print("Device check failed; retrying:", error, flush=True)
            time.sleep(5 * (attempt + 1))


def installed(device):
    apps = phone(device, "info", "apps", "--bundle-id", BUNDLE)["apps"]
    if len(apps) != 1 or not apps[0]["builtByDeveloper"] or apps[0]["bundleIdentifier"] != BUNDLE:
        raise RuntimeError("Move missing or no longer developer-installed")
    app = apps[0]
    return version(app["version"], app["bundleVersion"]), app["url"]


def previous(state):
    return version(state["marketing"], state["version"])


def prepare(device, team, commit, target):
    threshold = datetime.utcnow() + timedelta(days=3)
    staged = json.loads(STAGED.read_text()) if STAGED.exists() else {}
    if (staged.get("commit") != commit or not APP.exists()
            or datetime.fromisoformat(staged["expiresUTC"]) <= threshold):
        print("Preparing", target, commit, flush=True)
        STAGED.unlink(missing_ok=True)
        build(RELEASES / commit, device, team)
        end = verify(device, team, target)
        save(STAGED, dict(commit=commit, expiresUTC=end.isoformat()))
    else:
        end = verify(device, team, target)
    if end <= threshold:
        raise RuntimeError("Xcode did not issue sufficiently fresh profiles")
    return end


def refresh(device, team, repo):
    restore()
    live, url = installed(device)
    if PENDING.exists():
        pending = json.loads(PENDING.read_text())
        if pending["url"] == url and previous(pending) == live:
            PENDING.replace(STATE)
            FORCE.unlink(missing_ok=True)
            STAGED.unlink(missing_ok=True)
    state = json.loads(STATE.read_text())
    saved = previous(state)
    due = datetime.fromisoformat(state["expiresUTC"]) <= datetime.utcnow() + timedelta(days=3)
    try:
        commit, target = release(repo)
        if target > saved or (target == saved and not (RELEASES / state["commit"]).exists()):
            snapshot(repo, commit)
        else:
            commit, target = state["commit"], saved
    except (OSError, ValueError, sp.SubprocessError) as error:
        print("Using saved release:", error)
        commit, target = state["commit"], saved
    if live > target or live < saved:
        raise RuntimeError("Phone version differs from available releases. Refusing to overwrite.")
    if live == saved and target == saved and not due and not FORCE.exists() and url == state["url"]:
        print("Current", live, "valid until", state["expiresUTC"], "UTC")
        return
    if not (RELEASES / commit).exists():
        raise RuntimeError("No saved source for this version")
    try:
        end = prepare(device, team, commit, target)
    except (OSError, ValueError, RuntimeError, sp.SubprocessError) as error:
        if not due or live != saved or target == saved:
            raise
        print("New release failed, renewing installed release:", error)
        commit, target = state["commit"], saved
        end = prepare(device, team, commit, target)
    print("Installing verified build, valid until", end, "UTC", flush=True)
    if installed(device) != (live, url):
        raise RuntimeError("Installation changed during build")
    result = phone(device, "install", "app", str(APP))
    new_url = result["installedApplications"][0]["installationURL"]
    info = plistlib.loads((APP / "Info.plist").read_bytes())
    save(PENDING, dict(expiresUTC=end.isoformat(), url=new_url, commit=commit,
                       version=info["CFBundleVersion"], marketing=info["CFBundleShortVersionString"]))
    if installed(device) != (target, new_url):
        raise RuntimeError("Could not verify installation")
    PENDING.replace(STATE)
    FORCE.unlink(missing_ok=True)
    STAGED.unlink(missing_ok=True)
    print("Verified", target, "valid until", end, "UTC")


if __name__ == "__main__":
    os.umask(0o077)
    ROOT.mkdir(parents=True, exist_ok=True)
    os.chdir(ROOT)
    with (SIGNING / "refresh.lock").open("a") as lock:
        fcntl.flock(lock, fcntl.LOCK_EX)
        RELEASES.mkdir(exist_ok=True)
        BACKUP.mkdir(exist_ok=True)
        print(datetime.now().isoformat(), flush=True)
        refresh(*sys.argv[1:])
