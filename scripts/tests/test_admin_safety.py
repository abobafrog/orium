import ast
import base64
import hashlib
from pathlib import Path
import runpy
import unittest

SCRIPTS = Path(__file__).resolve().parents[1]


class SafetyTests(unittest.TestCase):
    def test_no_removable_guards(self):
        for path in SCRIPTS.glob("*.py"):
            if not path.name.startswith("test-"):
                with self.subTest(script=path.name):
                    self.assertFalse(any(isinstance(n, ast.Assert)
                                         for n in ast.walk(ast.parse(path.read_bytes()))))

    def test_grant_rejects_bad_fields(self):
        validate = runpy.run_path(str(SCRIPTS / "approve-ssh-device.py"))["validate"]
        blob = bytes.fromhex("0000000b") + b"ssh-ed25519" + bytes.fromhex("00000020") + bytes(32)
        request = dict(version=1, id="01234567-1234-1234-1234-123456789012", user="fixture",
                       public_key="ssh-ed25519 " + base64.b64encode(blob).decode(),
                       fingerprint="SHA256:" + base64.b64encode(hashlib.sha256(blob).digest()).decode().rstrip("="),
                       expires_at=200)
        self.assertIn(b"expiry-time", validate(request, 100, "fixture"))
        for change in (dict(user="other"), dict(fingerprint="invalid"), dict(expires_at=100),
                       dict(expires_at=9999999), dict(extra=True), dict(id="bad")):
            with self.assertRaises(ValueError):
                validate({**request, **change}, 100, "fixture")

    @unittest.skipUnless(__import__("os").name == "posix", "POSIX permissions")
    def test_uninstall_after_revoke(self):
        import json
        import os
        import tempfile
        module = runpy.run_path(str(SCRIPTS / "remove-mac-loopback-ssh.py"))
        with tempfile.TemporaryDirectory() as work:
            root = Path(work)/"fixture"
            root.mkdir(mode=0o700)
            plist = Path(work)/"service"
            plist.write_bytes(b"test")
            names = ["authorized_keys","sshd_config","ssh_host_ed25519_key","ssh_host_ed25519_key.pub"]
            for path in [plist, *(root/n for n in names)]:
                path.write_bytes(b"test")
                path.chmod(0o600)
            digest = hashlib.sha256(b"test").hexdigest()
            manifest = root/"install.json"
            manifest.write_text(json.dumps(dict(files=dict.fromkeys(names,digest), plist_sha256=digest)))
            manifest.chmod(0o600)
            validate = lambda: module["validate_installation"](root, plist, os.getuid())
            self.assertEqual(validate(), set(names))
            (root/".enrollment.lock").touch(mode=0o600)
            backups = root/"enrollment-backups"
            backups.mkdir(mode=0o700)
            backup = backups/("100-"+"a"*32+".keys")
            backup.symlink_to(plist)
            with self.assertRaises(ValueError):
                validate()
            backup.unlink()
            backup.touch(mode=0o600)
            (root/"authorized_keys").write_bytes(b"grant")
            with self.assertRaises(ValueError):
                validate()
            (root/"authorized_keys").write_bytes(b"test")
            (root/"unknown").touch()
            with self.assertRaises(ValueError):
                validate()
            (root/"unknown").unlink()
            self.assertEqual(validate(), set(names))
            module["archive_backups"](root)
            self.assertEqual(len(list(Path(work).glob(".zvyaz-enrollment-*/enrollment-backups/*.keys"))), 1)
