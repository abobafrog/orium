#!/usr/bin/env python3
"""Manual alpha enrollment. Inputs/outputs are sensitive; no system edits."""
import argparse
import json
import os
import ipaddress
import re
from pathlib import Path
from urllib.parse import urlsplit


def read_json(path):
    with path.open("rb") as stream:
        data = stream.read(65537)
    if len(data) > 65536:
        parser.error("input file is too large")
    return json.loads(data)

parser = argparse.ArgumentParser(description=__doc__)
parser.add_argument("--credentials", type=Path, required=True)
parser.add_argument("--identity", type=Path, help="optional CLI identity; omit to keep the private key on iPhone")
parser.add_argument("--relay", required=True)
parser.add_argument("--user", required=True)
parser.add_argument("--fingerprint", required=True, help="SHA256 fingerprint verified directly on the Mac")
parser.add_argument("--port", type=int, action="append", default=[])
parser.add_argument("--tmux", default="zvyaz")
parser.add_argument("--output", type=Path, required=True)
args = parser.parse_args()
if len(args.port) > 8 or any(p < 1 or p > 65535 for p in args.port):
    parser.error("at most eight ports in 1..65535")
if not args.fingerprint.startswith("SHA256:") or len(args.fingerprint) != 50:
    parser.error("use the complete SHA256 fingerprint obtained directly on the Mac")
try:
    url = urlsplit(args.relay)
    try:
        loopback = ipaddress.ip_address(url.hostname or "").is_loopback
    except ValueError:
        loopback = False
    if not url.hostname or url.username is not None or url.password is not None or url.query or url.fragment or url.path not in ("", "/"):
        raise ValueError()
    if url.scheme != "wss" and not (url.scheme == "ws" and loopback):
        raise ValueError()
    if url.port is not None and not 1 <= url.port <= 65535:
        raise ValueError()
except ValueError:
    parser.error("use a WSS origin without credentials, path or query; WS is only for numeric loopback tests")
if not re.fullmatch(r"[A-Za-z0-9_.-]{1,64}", args.user):
    parser.error("invalid macOS user")
if args.tmux and not re.fullmatch(r"[A-Za-z0-9_][A-Za-z0-9_-]{0,47}", args.tmux):
    parser.error("invalid tmux session name")
credentials = read_json(args.credentials)
if any(not re.fullmatch(r"[a-fA-F0-9]{%d}" % length, credentials.get(field, ""))
       for field, length in [("route", 32), ("mac_token", 64), ("phone_token", 64)]):
    parser.error("invalid relay credentials")
identity = read_json(args.identity) if args.identity else None
args.output.mkdir(mode=0o700, parents=True, exist_ok=True)
mac = dict(relay_url=args.relay, route=credentials["route"], token=credentials["mac_token"])
phone = dict(relay=dict(relay_url=args.relay, route=credentials["route"], token=credentials["phone_token"]), username=args.user,
             host_fingerprint=args.fingerprint, allowed_ports=sorted(set(args.port)), tmux_session=args.tmux or None)
if identity:
    phone["private_key"] = identity["private_key"]
    phone_name = "client.secret.json"
else:
    phone["version"] = 1
    phone_name = "iphone-connection.secret.json"
for name, data in [("mac.secret.json", mac), (phone_name, phone)]:
    destination = args.output / name
    fd = os.open(destination, os.O_CREAT | os.O_EXCL | os.O_WRONLY, 0o600)
    with os.fdopen(fd, "w") as stream:
        json.dump(data, stream, indent=2)
        stream.write("\n")
print("Created private Mac and client profiles; no system SSH configuration was changed.")
