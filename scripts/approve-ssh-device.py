#!/usr/bin/env python3
"""Owner-run, one-shot public key enrollment. Never run as an app/root daemon."""
import argparse
import base64
import datetime
import hashlib
import json
import os
from pathlib import Path
import pwd
import stat
import subprocess
import tempfile
import time
import uuid
import fcntl

TARGET = Path('/etc/ssh/zvyaz/authorized_keys')

def require(condition, message="Administrative safety check failed"):
    if not condition:
        raise ValueError(message)


def validate(request, now, owner):
    require(set(request) == {'version','id','user','public_key','fingerprint','expires_at'}, 'invalid request fields')
    require(request['version'] == 1 and request['user'] == owner)
    require(str(uuid.UUID(request['id'])) == request['id'])
    require(type(request['expires_at']) is int and now < request['expires_at'] <= now + 30*86400)
    parts = request['public_key'].split()
    require(len(parts) == 2 and parts[0] == 'ssh-ed25519')
    blob = base64.b64decode(parts[1], validate=True)
    require(blob[:19] == b'\x00\x00\x00\x0bssh-ed25519\x00\x00\x00\x20' and len(blob) == 51)
    fingerprint = 'SHA256:' + base64.b64encode(hashlib.sha256(blob).digest()).decode().rstrip('=')
    require(fingerprint == request['fingerprint'], 'fingerprint mismatch')
    expiry = datetime.datetime.fromtimestamp(request['expires_at'], datetime.timezone.utc).strftime('%Y%m%d%H%M%SZ')
    return f'expiry-time="{expiry}",no-agent-forwarding,no-X11-forwarding {parts[0]} {parts[1]} zvyaz-device:{request["id"]}\n'.encode()

def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('request'); parser.add_argument('--revoke', action='store_true')
    args = parser.parse_args()
    require(os.geteuid() == 0 and 'SUDO_UID' in os.environ, 'Run manually with sudo after reviewing the device fingerprint')
    owner_uid = int(os.environ['SUDO_UID']); require(owner_uid != 0)
    owner = pwd.getpwuid(owner_uid).pw_name
    fd = os.open(args.request, os.O_RDONLY | os.O_NOFOLLOW)
    with os.fdopen(fd, 'rb') as source:
        info = os.fstat(source.fileno()); require(info.st_uid == owner_uid and stat.S_ISREG(info.st_mode) and info.st_mode & 0o077 == 0)
        data = source.read(4097); require(len(data) <= 4096)
    request = json.loads(data)
    # Revocation may happen after expiry; validate structure with a bounded time
    # immediately preceding the original expiry, not a new lifetime grant.
    current = int(time.time()) if not args.revoke else request['expires_at']-1
    line = validate(request, current, owner)
    require(TARGET.parent.is_dir() and not TARGET.parent.is_symlink() and TARGET.parent.stat().st_uid == 0)
    require(TARGET.is_file() and not TARGET.is_symlink() and TARGET.stat().st_uid == 0)
    require(TARGET.stat().st_mode & 0o022 == 0)
    # Validate only the existing stock service; no configuration/reload changes.
    effective = subprocess.check_output(['/usr/sbin/sshd','-T','-f','/etc/ssh/zvyaz/sshd_config'], timeout=10).decode().lower()
    require('listenaddress 127.0.0.1:22\n' in effective and 'addressfamily inet\n' in effective)
    require(f'allowusers {owner}\n' in effective)
    lock_fd = os.open(TARGET.parent / '.enrollment.lock', os.O_CREAT | os.O_RDWR | os.O_NOFOLLOW, 0o600)
    with os.fdopen(lock_fd, 'rb+') as lock:
        require(os.fstat(lock.fileno()).st_uid == 0)
        fcntl.flock(lock.fileno(), fcntl.LOCK_EX)
        require(os.path.samestat(os.fstat(lock.fileno()), (TARGET.parent/'.enrollment.lock').lstat()))
        require(TARGET.is_file() and not TARGET.is_symlink() and TARGET.stat().st_uid == 0)
        original = TARGET.read_bytes(); require(len(original) <= 32768)
        marker = f' zvyaz-device:{request["id"]}'.encode()
        rows = original.splitlines(keepends=True)
        matching = [r for r in rows if r.rstrip().endswith(marker)]
        if args.revoke:
            require(matching and all(request['public_key'].encode() in r for r in matching), 'device entry not found or changed')
            updated = b''.join(r for r in rows if not r.rstrip().endswith(marker))
        else:
            require(not matching, 'request already installed; no automatic extension')
            require(request['public_key'].encode() not in original, 'key already authorized; review existing permissions')
            updated = original + (b'' if original.endswith(b'\n') else b'\n') + line
        require(len(updated) <= 32768 and updated != original)
        backups = TARGET.parent / 'enrollment-backups'
        if not backups.exists(): backups.mkdir(mode=0o700)
        require(not backups.is_symlink() and backups.stat().st_uid == 0 and backups.stat().st_mode & 0o077 == 0)
        backup = backups / (str(int(time.time())) + '-' + uuid.uuid4().hex + '.keys')
        backup_fd = os.open(backup, os.O_CREAT | os.O_EXCL | os.O_WRONLY, 0o600)
        with os.fdopen(backup_fd, 'wb') as stream: stream.write(original); stream.flush(); os.fsync(stream.fileno())
        stage_fd, stage = tempfile.mkstemp(prefix='.authorized-keys-', dir=TARGET.parent)
        try:
            with os.fdopen(stage_fd, 'wb') as stream:
                os.fchmod(stream.fileno(), 0o644); os.fchown(stream.fileno(), 0, TARGET.stat().st_gid)
                stream.write(updated); stream.flush(); os.fsync(stream.fileno())
            require(TARGET.read_bytes() == original, 'authorized keys changed concurrently')
            os.replace(stage, TARGET)
            directory_fd = os.open(TARGET.parent, os.O_RDONLY)
            try: os.fsync(directory_fd)
            finally: os.close(directory_fd)
        finally:
            if os.path.exists(stage): os.unlink(stage)
    print(json.dumps({'status':'revoked' if args.revoke else 'installed','fingerprint':request['fingerprint'],'expires_at':request['expires_at'],'backup':str(backup),'service_reloaded':False,'vpn_changed':False}))

if __name__ == '__main__': main()
