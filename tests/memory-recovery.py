#!/usr/bin/env python3
"""macOS: real RSS review and audit-bound SIGTERM of our disposable child only."""
import argparse
import json
import pathlib
import select
import subprocess
import sys


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--binary', required=True, type=pathlib.Path)
    args = parser.parse_args()
    if sys.platform != 'darwin':
        raise SystemExit('Requires macOS; no alternate process-control path')
    pressure = subprocess.check_output(['sysctl', '-n', 'kern.memorystatus_vm_pressure_level'], timeout=3).strip()
    if pressure != b'1':
        raise SystemExit('Memory pressure is elevated; bounded allocation probe not started')
    child = subprocess.Popen([sys.executable, '-u', '-c',
        'import time; block=bytearray(128*1024*1024); print("ready",flush=True); time.sleep(30)'],
        stdin=subprocess.DEVNULL, stdout=subprocess.PIPE, stderr=subprocess.DEVNULL)
    try:
        ready, _, _ = select.select([child.stdout], [], [], 5)
        assert ready and child.stdout.readline(16) == b'ready\n', 'own child not ready'
        result = subprocess.run([str(args.binary), 'processes-memory'], capture_output=True, timeout=10, check=True)
        assert len(result.stdout) <= 32768
        inventory = json.loads(result.stdout)
        assert inventory['sort_order'] == 'rss' and len(inventory['processes']) <= 50
        process = next(p for p in inventory['processes'] if p['pid'] == child.pid)
        assert process['pid'] not in inventory['protected_pids'], 'disposable child unexpectedly protected'
        assert process['rss_bytes'] >= 100 * 1024 * 1024, 'actual resident allocation absent'
        reply = subprocess.run([str(args.binary), 'terminate', str(child.pid), str(process['start_time_us'])],
                               capture_output=True, timeout=10, check=True)
        assert json.loads(reply.stdout)['success'] is True
        assert child.wait(timeout=3) == -15, 'child did not exit from confirmed SIGTERM'
        print(json.dumps({'status': 'passed', 'scope': 'only our disposable 128 MiB child',
                          'observed_child_rss_bytes': process['rss_bytes'],
                          'fresh_rss_review': True, 'audit_bound_sigterm': True,
                          'child_reaped': True, 'user_applications_signalled': False}))
    finally:
        if child.poll() is None:
            child.kill()
        child.wait(timeout=3)
        child.stdout.close()


if __name__ == '__main__':
    main()
