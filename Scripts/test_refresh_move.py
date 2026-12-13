import json
from datetime import datetime, timedelta
from pathlib import Path
import plistlib
import subprocess as sp
import tempfile
import unittest
from unittest.mock import patch

from Scripts import refresh_move as job
from Scripts.refresh_move import phone as call_phone


class RenewalTests(unittest.TestCase):
    def setUp(self):
        folder = tempfile.TemporaryDirectory()
        self.addCleanup(folder.cleanup)
        root = Path(folder.name)
        for key in ("STATE", "PENDING", "STAGED", "FORCE", "RELEASES", "APP", "BACKUP"):
            change = patch.object(job, key, root / key)
            change.start()
            self.addCleanup(change.stop)
        for key in ("release", "prepare", "phone", "installed", "snapshot"):
            change = patch.object(job, key)
            change.start()
            self.addCleanup(change.stop)
        job.APP.mkdir()
        for commit in ("old", "new"):
            (job.RELEASES / commit).mkdir(parents=True)
        self.current = job.version("1.1.0", "4")
        self.next = job.version("1.1.0", "5")
        self.end = datetime.utcnow() + timedelta(days=7)
        self.state = dict(commit="old", marketing="1.1.0", version="4", url="original",
                          expiresUTC=self.end.isoformat())
        job.save(job.STATE, self.state)
        job.installed.return_value = (self.current, "original")
        job.release.return_value = ("new", self.next)
        job.prepare.return_value = self.end
        job.phone.return_value = {"installedApplications": [{"installationURL": "updated"}]}

    def expect_install(self, target):
        job.installed.side_effect = [(self.current, "original"), (self.current, "original"),
                                     (target, "updated")]
        (job.APP / "Info.plist").write_bytes(plistlib.dumps({
            "CFBundleVersion": str(target[-1]), "CFBundleShortVersionString": "1.1.0"
        }))

    def test_new_build_becomes_renewal_source(self):
        self.expect_install(self.next)
        job.refresh("phone", "team", "repo")
        receipt = json.loads(job.STATE.read_text())
        self.assertEqual((receipt["commit"], receipt["version"]), ("new", "5"))
        job.phone.assert_called_once()

    def test_broken_update_falls_back_when_due(self):
        self.state["expiresUTC"] = datetime.utcnow().isoformat()
        job.save(job.STATE, self.state)
        self.expect_install(self.current)
        job.prepare.side_effect = [RuntimeError("Build failed"), self.end]
        job.refresh("phone", "team", "repo")
        self.assertEqual(json.loads(job.STATE.read_text())["commit"], "old")
        job.phone.assert_called_once()

    def test_newer_phone_build_is_preserved(self):
        job.installed.return_value = (job.version("1.2", "6"), "other")
        with self.assertRaises(RuntimeError):
            job.refresh("phone", "team", "repo")
        job.phone.assert_not_called()

    def test_same_build_ignores_source_changes(self):
        job.release.return_value = ("new", self.current)
        job.refresh("phone", "team", "repo")
        job.prepare.assert_not_called()
        job.phone.assert_not_called()

    def test_disconnection_after_install_adopts_receipt(self):
        self.expect_install(self.next)
        job.installed.side_effect = [(self.current, "original"), (self.current, "original"),
                                     TimeoutError(), (self.next, "updated")]
        with self.assertRaises(TimeoutError):
            job.refresh("phone", "team", "repo")
        self.assertTrue(job.PENDING.exists())
        job.refresh("phone", "team", "repo")
        self.assertFalse(job.PENDING.exists())
        self.assertEqual(json.loads(job.STATE.read_text())["version"], "5")
        job.phone.assert_called_once()

    def test_installation_changed_during_build(self):
        job.installed.side_effect = [(self.current, "original"), (self.current, "other")]
        with self.assertRaises(RuntimeError):
            job.refresh("phone", "team", "repo")
        job.phone.assert_not_called()

    @patch.object(job.time, "sleep")
    @patch.object(job, "run", side_effect=[
        sp.CalledProcessError(1, "devicectl"), b'{"result":{"ok":true}}'
    ])
    def test_wireless_command_retries(self, command, pause):
        self.assertEqual(call_phone("phone", "info", "apps"), {"ok": True})
        self.assertEqual(command.call_count, 2)
        pause.assert_called_once_with(5)
