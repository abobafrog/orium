#!/usr/bin/env python3
"""Owner-approved, one-shot setup of stock macOS OpenSSH bound only to loopback.

This is an administration script, not a root helper/daemon. The running SSH
service is /usr/sbin/sshd. Existing SSH, authorized_keys, firewall and VPN files
are never changed. Any failure removes only files created by this invocation.
"""
import base64
import hashlib
import json
import os
from pathlib import Path
import plistlib
import pwd
import shutil
import socket
import subprocess
import sys
import tempfile
import time
from mac_loopback_ssh_policy import validate_effective

ROOT = Path(__file__).resolve().parents[1]
REVIEW = ROOT / '.local/mac-ssh-review'
TARGET = Path('/etc/ssh/zvyaz')
PLIST = Path('/Library/LaunchDaemons/app.zvyaz.sshd.plist')
LABEL = 'system/app.zvyaz.sshd'


def require(condition, message="Administrative safety check failed"):
    if not condition:
        raise ValueError(message)


def run(args):
    p = subprocess.run(args, capture_output=True, timeout=20)
    if p.returncode:
        raise RuntimeError('command failed: ' + args[0] + ' (output suppressed)')
    return p.stdout


def new_file(path, data, mode):
    fd = os.open(path, os.O_CREAT | os.O_EXCL | os.O_WRONLY, mode)
    with os.fdopen(fd, 'wb') as f:
        f.write(data); f.flush(); os.fsync(f.fileno()); os.fchmod(f.fileno(), mode)


def main():
    if sys.platform != 'darwin' or os.geteuid() != 0:
        raise RuntimeError('Run with sudo on the reviewed Mac, after owner approval')
    require(REVIEW.is_dir() and not REVIEW.is_symlink() and REVIEW.stat().st_mode & 0o077 == 0)
    metadata = json.loads((REVIEW / 'review.json').read_text())
    user = metadata['user']
    account = pwd.getpwnam(user)
    require(account.pw_uid == REVIEW.stat().st_uid and account.pw_uid != 0)
    require(not TARGET.exists() and not TARGET.is_symlink(), 'refusing existing target')
    require(not PLIST.exists() and not PLIST.is_symlink(), 'refusing existing launchd plist')
    require(subprocess.run(['launchctl','print',LABEL],stdout=subprocess.DEVNULL,stderr=subprocess.DEVNULL).returncode != 0)
    require(subprocess.run(['lsof','-nP','-iTCP:22','-sTCP:LISTEN'],stdout=subprocess.DEVNULL).returncode == 1, 'port 22 already occupied')
    membership = run(['dsmemberutil','checkmembership','-U',user,'-G','com.apple.access_ssh'])
    require(b'is a member' in membership, 'existing SSH SACL does not permit account; no group changed')
    files = {}
    for name in ['sshd_config','authorized_keys','app.zvyaz.sshd.plist']:
        path = REVIEW / name
        require(path.is_file() and not path.is_symlink() and path.stat().st_uid == account.pw_uid)
        require(path.stat().st_mode & 0o077 == 0)
        data = path.read_bytes(); require(len(data) < 16384)
        require(hashlib.sha256(data).hexdigest() == metadata['sha256'][name], 'review file changed')
        files[name] = data
    launchd = plistlib.loads(files['app.zvyaz.sshd.plist'])
    require(launchd['Label'] == 'app.zvyaz.sshd')
    require(launchd['ProgramArguments'] == ['/usr/sbin/sshd','-D','-f','/etc/ssh/zvyaz/sshd_config'])
    stage = Path(tempfile.mkdtemp(prefix='.zvyaz-', dir='/etc/ssh'))
    created_target = created_plist = False
    try:
        os.chmod(stage, 0o755)
        run(['/usr/bin/ssh-keygen','-q','-t','ed25519','-N','','-f',str(stage/'ssh_host_ed25519_key')])
        os.chmod(stage/'ssh_host_ed25519_key', 0o600)
        os.chmod(stage/'ssh_host_ed25519_key.pub', 0o644)
        new_file(stage/'authorized_keys', files['authorized_keys'], 0o644)
        validation = files['sshd_config'].replace(b'/etc/ssh/zvyaz/', (str(stage)+'/').encode())
        new_file(stage/'sshd_config', validation, 0o644)
        run(['/usr/sbin/sshd','-t','-f',str(stage/'sshd_config')])
        effective = run(['/usr/sbin/sshd','-T','-f',str(stage/'sshd_config')]).decode()
        validate_effective(effective, user)
        # All files in stage were just created here; replace only our own
        # validation file before the exclusive installation into a new path.
        (stage/'sshd_config').unlink()
        new_file(stage/'sshd_config', files['sshd_config'], 0o644)
        manifest = dict(user=user, iphone_public_key_fingerprint=metadata['iphone_public_key_fingerprint'], files={})
        for path in stage.iterdir():manifest['files'][path.name] = hashlib.sha256(path.read_bytes()).hexdigest()
        manifest['plist_sha256'] = hashlib.sha256(files['app.zvyaz.sshd.plist']).hexdigest()
        new_file(stage/'install.json', (json.dumps(manifest,indent=2)+'\n').encode(), 0o600)
        require(not TARGET.exists() and not TARGET.is_symlink())
        os.rename(stage, TARGET); created_target = True
        new_file(PLIST, files['app.zvyaz.sshd.plist'], 0o644); created_plist = True
        run(['/usr/sbin/sshd','-t','-f',str(TARGET/'sshd_config')])
        run(['launchctl','bootstrap','system',str(PLIST)])
        deadline = time.monotonic() + 10
        while True:
            try:
                with socket.create_connection(('127.0.0.1',22),timeout=1) as tcp:
                    require(tcp.recv(256).startswith(b'SSH-2.0-'))
                break
            except OSError:
                if time.monotonic() >= deadline:raise
                time.sleep(.2)
        listeners = run(['lsof','-nP','-iTCP:22','-sTCP:LISTEN','-Fn']).decode().splitlines()
        require({line[1:] for line in listeners if line.startswith('n')} == {'127.0.0.1:22'})
        fingerprint = run(['/usr/bin/ssh-keygen','-lf',str(TARGET/'ssh_host_ed25519_key.pub'),'-E','sha256']).decode().split()[1]
        print(json.dumps(dict(status='installed',service='stock /usr/sbin/sshd',listen='127.0.0.1:22',
                             host_fingerprint=fingerprint,user=user,vpn_changed=False,firewall_changed=False,
                             iphone_login_tested=False),indent=2))
    except BaseException:
        if created_plist:
            subprocess.run(['launchctl','bootout',LABEL],stdout=subprocess.DEVNULL,stderr=subprocess.DEVNULL,timeout=20)
            require(subprocess.run(['launchctl','print',LABEL],stdout=subprocess.DEVNULL,stderr=subprocess.DEVNULL).returncode != 0, 'rollback could not stop new SSH service')
        if created_plist and hashlib.sha256(PLIST.read_bytes()).hexdigest() == hashlib.sha256(files['app.zvyaz.sshd.plist']).hexdigest():PLIST.unlink()
        if created_target:
            expected = set(manifest['files']) | {'install.json'}
            require({p.name for p in TARGET.iterdir()} == expected, 'new directory changed; preserving files for manual rollback')
            for name,digest in manifest['files'].items():
                path = TARGET/name
                require(not path.is_symlink() and hashlib.sha256(path.read_bytes()).hexdigest() == digest, 'new file changed; preserving files for manual rollback')
            for name in expected:(TARGET/name).unlink()
            TARGET.rmdir()
        raise
    finally:
        if stage.exists():shutil.rmtree(stage)


if __name__ == '__main__':
    main()
