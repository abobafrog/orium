#!/usr/bin/env python3
"""Explicit rollback of only the reviewed Zvyaz OpenSSH service and its new files."""
import fcntl
import re
import tempfile
import hashlib
import json
import os
from pathlib import Path
import subprocess
import sys


def require(condition, message="Administrative safety check failed"):
    if not condition:
        raise ValueError(message)


def validate_installation(root, plist, owner):
    def trusted(path, directory=False, private=False):
        info = path.lstat()
        require(not path.is_symlink() and info.st_uid == owner)
        require(info.st_mode & (0o077 if private else 0o022) == 0)
        require(path.is_dir() if directory else path.is_file() and info.st_nlink == 1)

    trusted(root, directory=True)
    trusted(root/'install.json', private=True)
    state = json.loads((root/'install.json').read_text())
    expected = {'authorized_keys','sshd_config','ssh_host_ed25519_key','ssh_host_ed25519_key.pub'}
    extras = {p.name for p in root.iterdir()} - expected - {'install.json'}
    require(set(state['files']) == expected and extras <= {'.enrollment.lock','enrollment-backups'})
    if '.enrollment.lock' in extras:
        trusted(root/'.enrollment.lock', private=True)
    if 'enrollment-backups' in extras:
        backups = root/'enrollment-backups'
        trusted(backups, directory=True, private=True)
        for backup in backups.iterdir():
            trusted(backup, private=True)
            require(re.fullmatch(r'[0-9]+-[0-9a-f]{32}\.keys', backup.name) and backup.stat().st_size <= 32768)
    for name in expected:
        path = root/name
        trusted(path)
        require(hashlib.sha256(path.read_bytes()).hexdigest() == state['files'][name],
                'file changed; revoke outstanding grants and review changes manually')
    trusted(plist)
    require(hashlib.sha256(plist.read_bytes()).hexdigest() == state['plist_sha256'], 'plist changed; manual review required')
    return expected


def archive_backups(root):
    backups = root/'enrollment-backups'
    if backups.exists():
        archive = Path(tempfile.mkdtemp(prefix='.zvyaz-enrollment-', dir=root.parent))
        backups.rename(archive/'enrollment-backups')
        print('Enrollment backups retained in', archive)


def main():
    if sys.platform != 'darwin' or os.geteuid() != 0:
        raise RuntimeError('Run with sudo on the Mac after owner authorizes rollback')
    root = Path('/etc/ssh/zvyaz')
    plist = Path('/Library/LaunchDaemons/app.zvyaz.sshd.plist')
    validate_installation(root, plist, 0)
    lock = root/'.enrollment.lock'
    with os.fdopen(os.open(lock, os.O_CREAT | os.O_RDWR | os.O_NOFOLLOW, 0o600), 'rb+') as handle:
        fcntl.flock(handle, fcntl.LOCK_EX)
        require(os.path.samestat(os.fstat(handle.fileno()), lock.lstat()))
        expected = validate_installation(root, plist, 0)
        subprocess.run(['launchctl','bootout','system/app.zvyaz.sshd'],stdout=subprocess.DEVNULL,stderr=subprocess.DEVNULL,timeout=20)
        check = subprocess.run(['launchctl','print','system/app.zvyaz.sshd'],capture_output=True,timeout=20)
        require(check.returncode != 0 and b'Could not find service' in check.stderr, 'service stop not confirmed')
        archive_backups(root)
        plist.unlink()
        for name in expected:
            (root/name).unlink()
        (root/'install.json').unlink()
        lock.unlink()
        root.rmdir()
    print('Removed only app.zvyaz.sshd and /etc/ssh/zvyaz; VPN/firewall/global SSH unchanged')


if __name__ == '__main__':
    main()
