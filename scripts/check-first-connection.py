#!/usr/bin/env python3
"""Read-only Mac readiness checks. Does not enable SSH, edit keys or settings."""
import argparse
import json
from pathlib import Path
import re
import shutil
import socket
import subprocess
import urllib.request
from urllib.parse import urlsplit, urlunsplit

parser = argparse.ArgumentParser(description=__doc__)
parser.add_argument("--relay", help="WSS origin, without credentials or route")
parser.add_argument("--host-key", type=Path, default=Path("/etc/ssh/ssh_host_ed25519_key.pub"),
                    help="Independently selected local public SSH host key")
args = parser.parse_args()
checks = []


def record(name, passed, detail):
    checks.append(dict(check=name, passed=passed, detail=detail))


try:
    with socket.create_connection(("127.0.0.1", 22), timeout=2) as connection:
        banner = connection.recv(256)
    record("SSH loopback", banner.startswith(b"SSH-2.0-"),
           "SSH banner received" if banner.startswith(b"SSH-2.0-") else "No SSH-2.0 banner")
except OSError:
    record("SSH loopback", False, "127.0.0.1:22 unavailable; system settings were not changed")

host_key = args.host_key
if host_key.is_file():
    result = subprocess.run(["/usr/bin/ssh-keygen", "-lf", str(host_key), "-E", "sha256"],
                            capture_output=True, text=True, timeout=3)
    pin = re.search(r"SHA256:[A-Za-z0-9+/]{43}", result.stdout)
    record("Mac host pin", result.returncode == 0 and pin is not None,
           pin.group() if pin else "Unable to read public host fingerprint")
else:
    record("Mac host pin", False, "System Ed25519 public host key does not exist")

candidates = [shutil.which("tmux"), "/opt/homebrew/bin/tmux", "/usr/local/bin/tmux"]
tmux = next((path for path in candidates if path and Path(path).is_file()), None)
if tmux:
    result = subprocess.run([tmux, "-V"], capture_output=True, text=True, timeout=3)
    record("Local tmux", result.returncode == 0,
           result.stdout.strip()[:128] + "; separately verify PATH in noninteractive SSH shell")
else:
    record("Local tmux", False, "tmux missing; install explicitly or choose an ordinary shell without recovery")

if args.relay:
    try:
        url = urlsplit(args.relay)
        if (url.scheme != "wss" or not url.hostname or url.username is not None
                or url.password is not None or url.query or url.fragment or url.path not in ("", "/")):
            raise ValueError("WSS origin required, without credentials/path/query")
        _ = url.port
    except ValueError:
        parser.error("WSS origin required, without credentials/path/query")
    health = urlunsplit(("https", url.netloc, "/healthz", "", ""))
    try:
        # Default certificate and hostname verification; honour network policy.
        with urllib.request.urlopen(health, timeout=5) as response:
            record("Relay HTTPS", response.status == 200, "Backend health HTTP status " + str(response.status))
    except OSError:
        record("Relay HTTPS", False, "HTTPS health unavailable or TLS certificate verification failed")

print(json.dumps(dict(checks=checks,
    not_verified=["Firewall isolation IPv4/IPv6/LAN/VPN", "SSH key authorization and account permissions",
                  "Physical iPhone SSH/tmux/localhost over mobile internet", "VPN reconnection"],
    next_step="See docs/FIRST_CONNECTION.md; do not enable Remote Login before checking network isolation"),
    indent=2, ensure_ascii=False))
raise SystemExit(0 if all(check["passed"] for check in checks) else 2)
