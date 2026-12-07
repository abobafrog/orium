#!/usr/bin/env python3
"""Local Docker/Linux fixture for a relay behind an existing host Caddy.

No VPS commands, public ports, OS settings or real credentials are used.
"""
import argparse
import json
import os
from pathlib import Path
import subprocess
import tempfile
import time
import uuid

ROOT = Path(__file__).resolve().parents[1]
CLIENT = r'''
import base64,http.client,json,socket,sys
p=json.load(sys.stdin)
if p['action']=='free':
 s=socket.socket();s.bind(('127.0.0.1',19230));s.close();print('free')
elif p['action']=='listeners':
 entries=[]
 for name in ['tcp','tcp6']:
  for line in open('/proc/net/'+name).read().splitlines()[1:]:
   fields=line.split();address,port=fields[1].split(':')
   if int(port,16)==19230 and fields[3]=='0A':entries.append([name,address])
 assert entries==[['tcp','0100007F']],entries
 print('loopback-only')
else:
 c=http.client.HTTPConnection('127.0.0.1',19230,timeout=3)
 headers={}
 if p['action']=='ws':
  headers={'Upgrade':'websocket','Connection':'Upgrade','Sec-WebSocket-Version':'13',
   'Sec-WebSocket-Key':base64.b64encode(b'fixture nonce123').decode(),
   'Authorization':'Bearer '+p['token']}
 c.request('GET',p.get('path','/healthz'),headers=headers)
 r=c.getresponse();print(r.status);c.close()
'''


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--image', default='zvyaz-relay:0.1.0-amd64')
    args = parser.parse_args()
    project = 'zvyaz-test-host-' + uuid.uuid4().hex[:12]
    env = dict(os.environ, ZVYAZ_RELAY_IMAGE=args.image)
    compose = ['docker', 'compose', '-p', project, '-f', 'deploy/compose.host-caddy.yaml']

    def run(command, *, capture=False, input=None, timeout=100):
        return subprocess.run(command, cwd=ROOT, env=env, input=input, text=True,
                              stdout=subprocess.PIPE if capture else None,
                              check=True, timeout=timeout).stdout

    def cp(*command, **kwargs):
        return run(compose + list(command), **kwargs)

    def client(**payload):
        return run(['docker', 'run', '--rm', '-i', '--network', 'host', '--read-only',
                    '--user', '10001:10001', '--cap-drop=ALL',
                    '--security-opt=no-new-privileges:true', '--memory=32m', '--pids-limit=16',
                    'python:3.12-slim', 'python', '-B', '-c', CLIENT],
                   capture=True, input=json.dumps(payload), timeout=15).strip()

    def wait_health():
        deadline = time.monotonic() + 20
        while True:
            try:
                if client(action='health') == '200':
                    return
            except subprocess.CalledProcessError:
                if time.monotonic() >= deadline:
                    raise
            if time.monotonic() >= deadline:
                raise RuntimeError('relay did not become healthy')
            time.sleep(0.5)

    report_path = ROOT / 'build/host-caddy-deployment-report.json'
    report_path.write_text(json.dumps({'status': 'running', 'scope': 'local Linux fixture'}) + '\n')
    assert client(action='free') == 'free', 'test port is already occupied'
    try:
        cp('up', '-d', '--no-build', '--wait', '--wait-timeout', '90')
        wait_health()
        assert client(action='listeners') == 'loopback-only'
        identifier = cp('ps', '-q', 'relay', capture=True).strip()
        info = json.loads(run(['docker', 'inspect', identifier], capture=True))[0]
        host = info['HostConfig']
        assert host['NetworkMode'] == 'host' and not host['PortBindings']
        assert host['ReadonlyRootfs'] and host['CapDrop'] == ['ALL']
        assert info['Config']['User'] == '10001:10001'
        assert host['RestartPolicy']['Name'] == 'unless-stopped'
        assert host['Memory'] == 128 * 1024 * 1024 and host['PidsLimit'] == 32
        assert host['NanoCpus'] == 1000000000
        assert host['LogConfig'] == {'Type': 'json-file', 'Config': {'max-size': '2m', 'max-file': '3', 'compress': 'true'}}
        cp('exec', '-T', 'relay', '/usr/local/bin/zvyaz-relay', 'provision',
           '/var/lib/zvyaz/relay.sqlite', '/var/lib/zvyaz/fixture.secret.json')
        # Sensitive fixture material stays in memory; never command-line args.
        credentials = json.loads(cp('exec', '-T', 'relay', 'cat', '/var/lib/zvyaz/fixture.secret.json', capture=True))
        path = '/v1/stream/' + credentials['route'] + '/phone'
        assert client(action='ws', path=path, token=credentials['phone_token']) == '101'
        assert client(action='ws', path=path, token=credentials['mac_token']) == '401'
        cp('exec', '-T', 'relay', '/usr/local/bin/zvyaz-relay', 'revoke',
           '/var/lib/zvyaz/relay.sqlite', credentials['route'])
        assert client(action='ws', path=path, token=credentials['phone_token']) == '401'
        # Docker's kill API marks a container as manually stopped. Crash the
        # relay child of tini instead, to exercise actual restart semantics.
        try:
            cp('exec', '-T', 'relay', '/bin/sh', '-c',
               'read child rest < /proc/1/task/1/children; test "$child" -gt 1 && kill -KILL "$child"')
        except subprocess.CalledProcessError as error:
            if error.returncode != 137:
                raise
        wait_health()
        restarted = json.loads(run(['docker', 'inspect', identifier], capture=True))[0]
        assert restarted['RestartCount'] >= 1
        assert client(action='ws', path=path, token=credentials['phone_token']) == '401'
        permissions = cp('exec', '-T', 'relay', 'stat', '-c', '%a %u %g',
                         '/var/lib/zvyaz/relay.sqlite', '/var/lib/zvyaz/fixture.secret.json', capture=True)
        assert permissions.splitlines() == ['600 10001 10001'] * 2
        # Validate the additive proxy change using the actual pinned Caddy.
        # Existing site fixture contains no credentials or private keys.
        with tempfile.TemporaryDirectory(prefix='caddy-review-', dir=ROOT / 'build') as temp:
            temp = Path(temp)
            baseline = 'example.com, www.example.com {\n reverse_proxy 127.0.0.1:4173\n}\n'
            (temp / 'Caddyfile').write_text(baseline + '\nimport /etc/caddy/zvyaz/*.caddy\n')
            run(['docker', 'run', '--rm', '--read-only', '--cap-drop=ALL',
                 '--security-opt=no-new-privileges:true', '--entrypoint', 'caddy',
                 '-v', str(temp / 'Caddyfile') + ':/etc/caddy/Caddyfile:ro',
                 '-v', str(ROOT / 'deploy/relay.example.com.caddy') + ':/etc/caddy/zvyaz/relay.example.com.caddy:ro',
                 'zvyaz-caddy:2.11.9', 'validate', '--config', '/etc/caddy/Caddyfile', '--adapter', 'caddyfile'])
        image = json.loads(run(['docker', 'image', 'inspect', args.image], capture=True))[0]
        stats = json.loads(run(['docker', 'stats', '--no-stream', '--format', '{{json .}}', identifier], capture=True))
        report_path.write_text(json.dumps(dict(status='passed', scope='local Linux Docker; no VPS/TLS certificate/device acceptance',
            architecture=image['Architecture'], image_id=image['Id'], restart_count=restarted['RestartCount'],
            checks=['numeric loopback-only listener', 'no Docker published ports', 'non-root/read-only/caps/resources/log rotation',
                    'role authentication', 'automatic recovery after SIGKILL', 'revocation survives crash/restart',
                    '0600 SQLite/bootstrap', 'additive Caddy config validates'], idle_snapshot=stats), indent=2) + '\n')
        print('Host-Caddy fixture passed:', report_path)
    except BaseException:
        report_path.write_text(json.dumps({'status': 'failed', 'scope': 'local Linux fixture'}) + '\n')
        raise
    finally:
        cp('down', '--volumes', '--remove-orphans', timeout=60)


if __name__ == '__main__':
    main()
