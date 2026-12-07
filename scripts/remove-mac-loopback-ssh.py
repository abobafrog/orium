#!/usr/bin/env python3
"""Explicit rollback of only the reviewed Zvyaz OpenSSH service and its new files."""
import hashlib
import json
import os
from pathlib import Path
import subprocess
import sys


def main():
    if sys.platform != 'darwin' or os.geteuid() != 0:
        raise RuntimeError('Run with sudo on the Mac after owner authorizes rollback')
    root = Path('/etc/ssh/zvyaz')
    plist = Path('/Library/LaunchDaemons/app.zvyaz.sshd.plist')
    assert root.is_dir() and not root.is_symlink() and root.stat().st_uid == 0
    record = root/'install.json'
    assert record.is_file() and not record.is_symlink() and record.stat().st_uid == 0 and record.stat().st_mode & 0o077 == 0
    state = json.loads(record.read_text())
    expected = {'authorized_keys','sshd_config','ssh_host_ed25519_key','ssh_host_ed25519_key.pub'}
    assert set(state['files']) == expected and {p.name for p in root.iterdir()} == expected | {'install.json'}
    for name in expected:
        p = root/name
        assert p.is_file() and not p.is_symlink() and p.stat().st_uid == 0
        assert hashlib.sha256(p.read_bytes()).hexdigest() == state['files'][name], 'file changed; manual review required'
    assert plist.is_file() and not plist.is_symlink() and plist.stat().st_uid == 0
    assert hashlib.sha256(plist.read_bytes()).hexdigest() == state['plist_sha256'], 'plist changed; manual review required'
    # Stop only this service. If it is already stopped, removal is still valid.
    subprocess.run(['launchctl','bootout','system/app.zvyaz.sshd'],stdout=subprocess.DEVNULL,stderr=subprocess.DEVNULL,timeout=20)
    assert subprocess.run(['launchctl','print','system/app.zvyaz.sshd'],stdout=subprocess.DEVNULL,stderr=subprocess.DEVNULL).returncode != 0
    plist.unlink()
    for name in expected:(root/name).unlink()
    record.unlink();root.rmdir()
    print('Removed only app.zvyaz.sshd and /etc/ssh/zvyaz; VPN/firewall/global SSH unchanged')


if __name__ == '__main__':
    main()
