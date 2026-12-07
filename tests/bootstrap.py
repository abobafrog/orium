#!/usr/bin/env python3
"""Private bootstrap output, independent iPhone identity, and unsafe inputs."""
import json
import os
from pathlib import Path
import subprocess
import tempfile

root = Path(__file__).resolve().parents[1]
with tempfile.TemporaryDirectory() as directory:
    base = Path(directory)
    credentials = base / "credentials.json"
    fd = os.open(credentials, os.O_CREAT | os.O_EXCL | os.O_WRONLY, 0o600)
    with os.fdopen(fd, "w") as stream:
        json.dump(dict(route="a" * 32, mac_token="b" * 64, phone_token="c" * 64), stream)
    common = ["python3", str(root / "scripts/configure.py"), "--credentials", str(credentials),
              "--user", "test", "--fingerprint", "SHA256:" + "d" * 43, "--port", "8000"]
    output = base / "profiles"
    subprocess.run(common + ["--relay", "wss://relay.invalid", "--output", str(output)], check=True)
    phone = json.loads((output / "iphone-connection.secret.json").read_text())
    mac = json.loads((output / "mac.secret.json").read_text())
    assert phone["version"] == 1 and "private_key" not in phone
    assert phone["relay"]["token"] != mac["token"]
    assert output.stat().st_mode & 0o777 == 0o700
    assert all(path.stat().st_mode & 0o777 == 0o600 for path in output.iterdir())
    for index, bad in enumerate(["ws://relay.invalid", "wss://u:p@relay.invalid", "wss://relay.invalid/?token=x"]):
        result = subprocess.run(common + ["--relay", bad, "--output", str(base / str(index))], capture_output=True)
        assert result.returncode != 0 and not (base / str(index)).exists()
    result = subprocess.run(common + ["--relay", "wss://relay.invalid", "--output", str(output)], capture_output=True)
    assert result.returncode != 0
print("Bootstrap passed: keyless iPhone profile, role separation, 0600/create_new, unsafe URLs rejected")
