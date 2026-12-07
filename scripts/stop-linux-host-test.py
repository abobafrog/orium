#!/usr/bin/env python3
"""Owner rollback for the separate Linux Host test. Run on Ubuntu via trusted SSH.
Does not delete files, restore an entire DB, stop existing services or change VPN.
"""
import json
import os
import re
import signal
import subprocess
from pathlib import Path

root=Path.home()/'.local/share/orium-host'
for name,expected in [('host-process.json',str(root/'orium-host-expiring')),('preview-process.json',str(root/'preview-server.py')),('sshd-process.json',str(root/'sshd_config'))]:
    path=root/name
    if not path.exists():
        continue
    pid=json.loads(path.read_text())['pid']
    if not isinstance(pid,int) or pid<=1:
        raise ValueError('invalid process identity')
    try:
        fd=os.pidfd_open(pid)
    except ProcessLookupError:
        continue
    try:
        args=(Path('/proc')/str(pid)/'cmdline').read_bytes().split(b'\0')
        if expected.encode() not in args:
            raise ValueError('process changed; refusing to stop unrelated PID')
        signal.pidfd_send_signal(fd,signal.SIGTERM)
    finally:
        os.close(fd)
record=root/'rollback-route.json'
if record.exists():
    route=json.loads(record.read_text())['route']
    if not re.fullmatch('[a-fA-F0-9]{32}',route):
        raise ValueError('invalid route')
    subprocess.run(['docker','run','--rm','--network','none','--read-only','--cap-drop','ALL','--security-opt','no-new-privileges','--user','10001:10001','--mount','type=volume,source=zvyaz-relay_relay-data,target=/data','zvyaz-relay:0.1.0-amd64','revoke','/data/relay.sqlite',route],check=True,capture_output=True)
print('Only dedicated test processes stopped and dedicated route revoked; files retained for review.')
