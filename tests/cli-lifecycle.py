#!/usr/bin/env python3
"""A real controlling TTY: connection failure must exit without extra keypress."""
import json
import os
import pty
import select
import signal
import subprocess
import tempfile
import termios
import time
from pathlib import Path

root = Path(__file__).resolve().parents[1]
binary = root / "target/release/zvyaz-cli"
with tempfile.TemporaryDirectory(prefix="zvyaz-cli-test-") as temp_dir:
    temp = Path(temp_dir)
    identity_file = temp / "identity.secret.json"
    subprocess.run([binary, "keygen", identity_file], check=True, stdout=subprocess.DEVNULL)
    identity = json.loads(identity_file.read_text())
    profile = dict(relay=dict(relay_url="ws://127.0.0.1:9", route="a" * 32, token="b" * 64), username="tester",
                   host_fingerprint="SHA256:" + "A" * 43, private_key=identity["private_key"], allowed_ports=[], tmux_session=None)
    fd = os.open(temp / "client.secret.json", os.O_CREAT | os.O_EXCL | os.O_WRONLY, 0o600)
    with os.fdopen(fd, "w") as stream:
        json.dump(profile, stream)
    pid, master = pty.fork()
    if pid == 0:
        os.execv(str(binary), [str(binary), "attach", str(temp / "client.secret.json")])
    output = bytearray()
    status = None
    try:
        deadline = time.monotonic() + 5
        while time.monotonic() < deadline:
            if select.select([master], [], [], 0.05)[0]:
                try: output.extend(os.read(master, 8192))
                except OSError: pass
            child, result = os.waitpid(pid, os.WNOHANG)
            if child:
                status = result
                break
        if status is None:
            os.kill(pid, signal.SIGKILL)
            os.waitpid(pid, 0)
            raise AssertionError("CLI blocked waiting for stdin after SSH actor stopped")
        assert os.waitstatus_to_exitcode(status) == 0, "CLI failed: " + output.decode(errors="replace")
        assert b"disconnected" in output, "disconnect state not reported"
        flags = termios.tcgetattr(master)[3]
        assert flags & termios.ICANON and flags & termios.ECHO, "raw TTY mode not restored"
        print("CLI lifecycle: exits after connection failure and restores controlling TTY")
    finally:
        os.close(master)
