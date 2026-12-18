#!/usr/bin/env python3
"""Prepare reviewable standard OpenSSH/launchd files; never installs or changes macOS."""
import base64
import getpass
import hashlib
import json
import os
from pathlib import Path
import plistlib
import re
import subprocess
from mac_loopback_ssh_policy import validate_effective

ROOT = Path(__file__).resolve().parents[1]


def require(condition, message="Administrative safety check failed"):
    if not condition:
        raise ValueError(message)


def main():
    user = getpass.getuser()
    require(re.fullmatch(r'[A-Za-z0-9_.-]{1,64}', user))
    source = ROOT / '.local/iphone.pub'
    require(source.is_file() and not source.is_symlink() and source.stat().st_mode & 0o077 == 0)
    parts = source.read_text().strip().split()
    require(len(parts) in (2, 3) and parts[0] == 'ssh-ed25519')
    decoded = base64.b64decode(parts[1], validate=True)
    require(len(decoded) == 51 and decoded[:19] == b'\x00\x00\x00\x0bssh-ed25519\x00\x00\x00\x20')
    fingerprint = 'SHA256:' + base64.b64encode(hashlib.sha256(decoded).digest()).decode().rstrip('=')
    out = ROOT / '.local/mac-ssh-review'
    out.mkdir(mode=0o700)
    config = f'''Port 22
AddressFamily inet
ListenAddress 127.0.0.1
HostKey /etc/ssh/zvyaz/ssh_host_ed25519_key
PidFile /var/run/zvyaz-sshd.pid
AuthorizedKeysFile /etc/ssh/zvyaz/authorized_keys
StrictModes yes
AllowUsers {user}
PermitRootLogin no
AuthenticationMethods publickey
PubkeyAuthentication yes
PasswordAuthentication no
KbdInteractiveAuthentication no
UsePAM yes
UseDNS no
AllowTcpForwarding local
PermitOpen 127.0.0.1:8000
GatewayPorts no
AllowStreamLocalForwarding no
AllowAgentForwarding no
X11Forwarding no
PermitTunnel no
PermitUserRC no
PermitUserEnvironment no
PermitTTY yes
Subsystem sftp internal-sftp
MaxAuthTries 3
MaxSessions 4
MaxStartups 4:30:8
LoginGraceTime 20
ClientAliveInterval 15
ClientAliveCountMax 3
SetEnv PATH=/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin
LogLevel ERROR
'''
    plist = dict(Label='app.zvyaz.sshd', ProgramArguments=['/usr/sbin/sshd', '-D', '-f', '/etc/ssh/zvyaz/sshd_config'],
                 RunAtLoad=True, KeepAlive=dict(SuccessfulExit=False), ThrottleInterval=10,
                 StandardOutPath='/dev/null', StandardErrorPath='/dev/null', ProcessType='Background')
    authorized = 'no-agent-forwarding,no-X11-forwarding,permitopen="127.0.0.1:8000" ssh-ed25519 ' + parts[1] + ' zvyaz-iphone\n'
    manifest = dict(user=user, iphone_public_key_fingerprint=fingerprint,
                    target_directory='/etc/ssh/zvyaz', launchd_plist='/Library/LaunchDaemons/app.zvyaz.sshd.plist',
                    listen='127.0.0.1:22', public_ports_opened=False, vpn_changed=False,
                    global_authorized_keys_changed=False, root_rust_helper=False)
    files = {'sshd_config':config.encode(), 'authorized_keys':authorized.encode(),
             'app.zvyaz.sshd.plist':plistlib.dumps(plist)}
    manifest['sha256'] = {name:hashlib.sha256(content).hexdigest() for name,content in files.items()}
    files['review.json'] = (json.dumps(manifest,indent=2)+'\n').encode()
    for name, content in files.items():
        fd = os.open(out / name, os.O_CREAT | os.O_EXCL | os.O_WRONLY, 0o600)
        with os.fdopen(fd,'wb') as f:f.write(content);f.flush();os.fsync(f.fileno())
    # Read-only validation with a disposable test host key; never installed.
    import tempfile
    with tempfile.TemporaryDirectory(prefix='zvyaz-sshd-review-') as temp:
        host = Path(temp)/'host'
        subprocess.run(['/usr/bin/ssh-keygen','-q','-t','ed25519','-N','','-f',str(host)],check=True)
        candidate = Path(temp)/'sshd_config'
        candidate.write_text(config.replace('/etc/ssh/zvyaz/ssh_host_ed25519_key', str(host)))
        subprocess.run(['/usr/sbin/sshd','-t','-f',str(candidate)],check=True)
        effective = subprocess.check_output(['/usr/sbin/sshd','-T','-f',str(candidate)],text=True)
        validate_effective(effective, user)
    print(json.dumps(dict(manifest,syntax_checked=True,system_installed=False),indent=2))


if __name__ == '__main__':
    main()
