import importlib.util
from pathlib import Path
import plistlib
import tempfile
import unittest
from unittest.mock import patch

ROOT = Path(__file__).resolve().parents[2]
spec = importlib.util.spec_from_file_location('prepare_release', ROOT / 'scripts/prepare-release.py')
release = importlib.util.module_from_spec(spec)
spec.loader.exec_module(release)


class ReleaseBoundaryTests(unittest.TestCase):
    def app(self, root):
        app = root / 'Host.app'
        for name in release.APP_FILES:
            path = app / name
            path.parent.mkdir(parents=True, exist_ok=True)
            path.write_bytes(b'fixture')
        (app / 'Contents/Info.plist').write_bytes(plistlib.dumps({'CFBundleShortVersionString': '0.1.0', 'CFBundleVersion': '1'}))
        return app

    def test_refuses_unexpected_secret_and_symlink(self):
        with tempfile.TemporaryDirectory() as temporary:
            root = Path(temporary)
            app = self.app(root)
            secret = app / 'Contents/profile.secret.json'
            secret.write_text('fixture only')
            with self.assertRaises(ValueError):
                release.copy_app(app, root / 'copy')
            secret.unlink()
            (app / 'Contents/Resources/escape').symlink_to(root)
            with self.assertRaises(ValueError):
                release.copy_app(app, root / 'copy')

    def test_exact_allowlist_and_signature_checked_before_and_after_copy(self):
        with tempfile.TemporaryDirectory() as temporary:
            root = Path(temporary)
            app = self.app(root)
            with patch.object(release.subprocess, 'run') as check:
                manifest = release.copy_app(app, root / 'copy')
            self.assertEqual(check.call_count, 2)
            self.assertEqual(set(manifest['files']), release.APP_FILES)
            self.assertFalse(manifest['notarization_verified'])
            self.assertFalse(manifest['clean_install_verified'])
            self.assertEqual(set(p.relative_to(root / 'copy').as_posix() for p in (root / 'copy').rglob('*') if p.is_file()), release.APP_FILES)



if __name__ == '__main__':
    unittest.main()
