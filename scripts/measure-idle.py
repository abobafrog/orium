#!/usr/bin/env python3
"""One short local RSS/CPU sample; no claims about iPhone, WAN or TLS performance."""
import json
import os
import socket
import subprocess
import tempfile
import time
from pathlib import Path

root = Path(__file__).resolve().parents[1]
binary = root / "target/release"
processes = []
with tempfile.TemporaryDirectory(prefix="zvyaz-profile-") as temp_dir:
    temp = Path(temp_dir)
    db = temp / "relay.sqlite"
    credentials = temp / "provision.secret.json"
    subprocess.run([binary / "zvyaz-relay", "provision", db, credentials], check=True, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
    provisioned = json.loads(credentials.read_text())
    with socket.socket() as sock:
        sock.bind(("127.0.0.1", 0))
        port = sock.getsockname()[1]
    profile = temp / "mac.secret.json"
    fd = os.open(profile, os.O_CREAT | os.O_EXCL | os.O_WRONLY, 0o600)
    with os.fdopen(fd, "w") as stream:
        json.dump(dict(relay_url=f"ws://127.0.0.1:{port}", route=provisioned["route"], token=provisioned["mac_token"]), stream)
    try:
        relay = subprocess.Popen([binary / "zvyaz-relay", "serve", db, f"127.0.0.1:{port}"], stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
        processes.append(relay)
        time.sleep(0.3)
        helper = subprocess.Popen([binary / "zvyaz-mac-agent", profile], stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
        processes.append(helper)
        time.sleep(5)
        samples = {}
        for name, process in [("relay", relay), ("mac_helper", helper)]:
            if process.poll() is not None:
                raise RuntimeError(f"{name} exited before sample")
            values = subprocess.check_output(["/bin/ps", "-o", "rss=,%cpu=", "-p", str(process.pid)], text=True).split()
            samples[name] = dict(rss_kib=int(values[0]), cpu_percent=float(values[1]))
        print(json.dumps(dict(scenario="5 s idle; one Mac WSS adapter waiting for phone; loopback WS without TLS", samples=samples), indent=2))
    finally:
        for process in reversed(processes):
            process.terminate()
        for process in processes:
            try: process.wait(timeout=3)
            except subprocess.TimeoutExpired: process.kill(); process.wait()
