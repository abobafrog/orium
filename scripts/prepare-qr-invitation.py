#!/usr/bin/env python3
"""Prepare private QR broker manifest from already provisioned routes. No network/OS edits."""
import argparse
import json
import os
import re
import stat
import time
from pathlib import Path
from urllib.parse import urlsplit


def private_json(path):
    fd = os.open(path, os.O_RDONLY | os.O_NOFOLLOW)
    with os.fdopen(fd, 'rb') as stream:
        info = os.fstat(stream.fileno())
        if not stat.S_ISREG(info.st_mode) or info.st_uid != os.getuid() or info.st_mode & 0o077 or info.st_nlink != 1 or info.st_size > 65536:
            raise ValueError('input must be a private owner-only regular file')
        value = json.load(stream)
    for key, size in [('route', 32), ('mac_token', 64), ('phone_token', 64)]:
        if not re.fullmatch('[a-fA-F0-9]{%s}' % size, value.get(key, '')):
            raise ValueError('invalid route credentials')
    if value['mac_token'] == value['phone_token']:
        raise ValueError('role credentials must differ')
    return value


def prepare(temporary, permanent, relay, user, pin, ports, now):
    url = urlsplit(relay)
    if url.scheme != 'wss' or not url.hostname or url.username or url.password or url.query or url.fragment or url.path not in ('', '/'):
        raise ValueError('WSS origin required')
    if not re.fullmatch('[A-Za-z0-9_.-]{1,64}', user) or not re.fullmatch('SHA256:[A-Za-z0-9+/]{43}', pin):
        raise ValueError('independently verified host pin and account required')
    expiry = temporary.get('expires_at')
    trust = permanent.get('expires_at')
    if not isinstance(expiry, int) or not now < expiry <= now + 300:
        raise ValueError('temporary route must have verified server expiry within five minutes')
    if not isinstance(trust, int) or not now < trust <= now + 30*86400:
        raise ValueError('permanent route needs verified server expiry within thirty days')
    if temporary['route'] == permanent['route'] or len(ports) > 8 or any(p != 8000 for p in ports):
        raise ValueError('distinct routes required; current Mac approval policy permits only port 8000')
    def role(route, side):
        return dict(relay_url=relay, route=route['route'], token=route[side+'_token'])
    return dict(version=1, enrollment_mac=role(temporary, 'mac'), enrollment_phone=role(temporary, 'phone'), expires_at=expiry,
                permanent_mac=role(permanent, 'mac'), trust_expires_at=trust,
                connection=dict(version=1, relay=role(permanent, 'phone'), username=user, host_fingerprint=pin, allowed_ports=ports, tmux_session='zvyaz'))


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--temporary', type=Path, required=True)
    parser.add_argument('--permanent', type=Path, required=True)
    parser.add_argument('--relay', required=True)
    parser.add_argument('--user', required=True)
    parser.add_argument('--fingerprint', required=True)
    parser.add_argument('--port', action='append', type=int, default=[])
    parser.add_argument('--output', type=Path, required=True)
    args = parser.parse_args()
    try:
        manifest = prepare(private_json(args.temporary), private_json(args.permanent), args.relay, args.user, args.fingerprint, sorted(set(args.port)), int(time.time()))
        fd = os.open(args.output, os.O_WRONLY | os.O_CREAT | os.O_EXCL, 0o600)
        with os.fdopen(fd, 'w') as stream:
            json.dump(manifest, stream)
            stream.write('\n')
    except (ValueError, OSError, TypeError, KeyError) as error:
        parser.exit(1, 'Preparation refused; check private inputs, distinct routes, verified expiry, pin and exclusive output.\n')
    print('Private invitation preparation created. No server, SSH keys, services or VPN settings changed.')

if __name__ == '__main__':
    main()
