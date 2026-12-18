"""Check Apple catalogs without requiring Xcode on the Linux tooling runner."""
import json
from pathlib import Path
import re
import unittest

APPS = Path(__file__).resolve().parents[2] / "apps"
TARGETS = ("ios/Zvyaz", "ios/ORIUMActivity", "macos/Sources", "macos/PushKit", "macos/ScreenCapture")


class LocalizationTests(unittest.TestCase):
    def test_catalog_parity(self):
        for path in (APPS / "shared/Localizable.xcstrings", APPS / "ios/Zvyaz/InfoPlist.xcstrings"):
            catalog = json.loads(path.read_text())
            self.assertEqual(catalog["sourceLanguage"], "en")
            for key, entry in catalog["strings"].items():
                with self.subTest(key=key):
                    values = []
                    for lang in ("en", "ru"):
                        unit = entry["localizations"][lang]["stringUnit"]
                        self.assertEqual(unit["state"], "translated")
                        self.assertTrue(unit["value"].strip())
                        values.append(re.findall(r"%(?:%|@|[.0-9]*[df])", unit["value"]))
                    self.assertEqual(*values)

    def test_catalog_calls_and_legacy_literals(self):
        keys = json.loads((APPS / "shared/Localizable.xcstrings").read_text())["strings"]
        for target in TARGETS:
            for path in (APPS / target).glob("*.swift"):
                for number, line in enumerate(path.read_text().splitlines(), 1):
                    location = f"{path.name}:{number}"
                    for literal in re.findall(r'\b(?:L|tabTitle)\(("(?:[^"\\]|\\.)*")', line):
                        self.assertIn(json.loads(literal), keys, location)
                    if not re.search("[А-Яа-яЁё]", line) or line.strip().startswith("//"):
                        continue
                    # Persisted tool IDs, legacy default profile, wire diagnostics and autonym.
                    if path.name == "ToolsView.swift" and line.strip().startswith("case ") and ' = "' in line:
                        continue
                    if path.name == "ConnectionModel.swift" and line.strip().startswith('case "'):
                        continue
                    if path.name in ("DeviceHub.swift", "DeviceHubView.swift"):
                        line = line.replace('"Мой Mac"', '')
                    if path.name == "Localization.swift":
                        line = line.replace('"Русский"', '')
                    self.assertNotRegex(line, "[А-Яа-яЁё]", location)
