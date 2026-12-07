#!/usr/bin/env python3
"""Bounded isolated collector soak, including a consumer that stops reading.

Uses a private temporary HOME, never the running Host's socket/history. Reports
are numeric, 0600, updated atomically; no child output, profiles or secrets.
"""
import argparse
import hashlib
import json
import os
from pathlib import Path
import subprocess
import shutil
import tempfile
import time

ROOT = Path(__file__).resolve().parents[1]
MODES = ('idle', 'stream', 'record', 'blocked')


def save_report(path, report):
    path.parent.mkdir(parents=True, exist_ok=True)
    fd, temporary = tempfile.mkstemp(prefix='.orium-soak-', dir=path.parent)
    try:
        with os.fdopen(fd, 'w') as stream:
            json.dump(report, stream, indent=2)
        os.replace(temporary, path)
    finally:
        if os.path.exists(temporary):
            os.unlink(temporary)


def run_phase(binary, mode, seconds, interval, max_growth, on_sample):
    samples = []
    peak = 0
    baseline = None
    last = 0
    slow_exits = 0
    with tempfile.TemporaryDirectory(prefix='orium-soak-') as home:
        env = {**os.environ, 'HOME': home}
        hub = subprocess.Popen([str(binary), 'serve'], stdin=subprocess.PIPE,
                               stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, env=env)
        client = None
        try:
            time.sleep(.5)
            if hub.poll() is not None:
                raise RuntimeError('isolated collector failed to start')
            if mode != 'idle':
                command = 'stream' if mode == 'blocked' else mode
                client = subprocess.Popen([str(binary), command], stdin=subprocess.PIPE,
                    stdout=subprocess.PIPE if mode == 'blocked' else subprocess.DEVNULL,
                    stderr=subprocess.DEVNULL, env=env)
            start = time.monotonic()
            deadline = start + seconds
            while time.monotonic() < deadline:
                if hub.poll() is not None:
                    raise RuntimeError('isolated collector exited early')
                if client and client.poll() is not None:
                    if mode != 'blocked':
                        raise RuntimeError('isolated consumer exited early')
                    # Production CLI deliberately rejects EAGAIN from an unread pipe.
                    # A bounded disconnect is valid; repeat it to stress lease cleanup.
                    slow_exits += 1
                    client.stdin.close()
                    client.stdout.close()
                    client = subprocess.Popen([str(binary), 'stream'], stdin=subprocess.PIPE,
                        stdout=subprocess.PIPE, stderr=subprocess.DEVNULL, env=env)
                values = subprocess.run(['/bin/ps', '-o', 'rss=,pcpu=', '-p', str(hub.pid)],
                    capture_output=True, text=True, timeout=5, check=True).stdout.split()
                elapsed = time.monotonic() - start
                last = int(values[0])
                peak = max(peak, last)
                if baseline is None and elapsed >= min(60, seconds / 3):
                    baseline = last
                sample = {'elapsed_s': round(elapsed, 2), 'rss_kib': last,
                          'ps_lifetime_cpu_percent': float(values[1])}
                samples.append(sample)
                if len(samples) > 2048:
                    samples = samples[::2]  # Decimate, never accumulate days of samples.
                on_sample(mode, sample)
                time.sleep(min(interval, max(0, deadline - time.monotonic())))
            cancel_start = time.monotonic()
            if client:
                client.stdin.close()
                if client.wait(timeout=5) != 0:
                    if mode != 'blocked':
                        raise RuntimeError('consumer EOF returned nonzero')
                    slow_exits += 1
            hub.stdin.close()
            if hub.wait(timeout=5) != 0:
                raise RuntimeError('collector EOF returned nonzero')
            cancel_ms = round((time.monotonic() - cancel_start) * 1000)
            db = Path(home) / 'Library/Application Support/ORIUM/Monitor/history.sqlite'
            db_bytes = db.stat().st_size if db.exists() else 0
            growth = max(0, last - (baseline or last))
            passed = growth <= max_growth * 1024 and db_bytes <= 64 * 1024 * 1024 and cancel_ms <= 5000
            return {'mode': mode, 'duration_s': round(time.monotonic() - start, 2),
                    'samples': samples, 'peak_rss_kib': peak, 'warm_rss_kib': baseline,
                    'end_rss_growth_kib': growth, 'database_bytes': db_bytes,
                    'parent_eof_exit': True, 'cancellation_ms': cancel_ms,
                    'slow_consumer_disconnects': slow_exits, 'passed': passed}
        finally:
            for process in [client, hub]:
                if process:
                    if process.poll() is None:
                        process.kill()
                    process.wait(timeout=5)
                    for pipe in [process.stdin, process.stdout]:
                        if pipe and not pipe.closed:
                            pipe.close()


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--seconds', type=int, default=3600, help='duration of EACH phase, 10..86400')
    parser.add_argument('--modes', nargs='+', choices=MODES, default=list(MODES))
    parser.add_argument('--interval', type=int, default=10)
    parser.add_argument('--max-rss-growth-mib', type=int, default=64)
    parser.add_argument('--binary', type=Path, default=ROOT / 'target/release/orium-monitor')
    parser.add_argument('--output', type=Path, required=True)
    args = parser.parse_args()
    if not 10 <= args.seconds <= 86400 or not 1 <= args.interval <= 300 or not 1 <= args.max_rss_growth_mib <= 1024:
        parser.error('invalid duration, sample interval or RSS limit')
    if len(args.modes) != len(set(args.modes)):
        parser.error('duplicate phase')
    if args.output.exists() or args.output.is_symlink():
        parser.error('output already exists; choose a fresh report path')
    source_binary = args.binary.resolve(strict=True)
    snapshot_directory = tempfile.TemporaryDirectory(prefix='orium-soak-binary-')
    binary = Path(snapshot_directory.name) / 'orium-monitor'
    shutil.copyfile(source_binary, binary)
    binary.chmod(0o700)
    report = {'version': 3, 'binary_sha256': hashlib.sha256(binary.read_bytes()).hexdigest(),
              'status': 'running', 'seconds_per_phase': args.seconds,
              'rss_growth_limit_mib': args.max_rss_growth_mib, 'results': [],
              'limitations': 'Collector only; ps lifetime CPU; no energy/device/whole-product guarantee.'}
    save_report(args.output, report)
    def progress(mode, sample):
        report['current'] = {'mode': mode, **sample}
        save_report(args.output, report)
    try:
        for mode in args.modes:
            report['results'].append(run_phase(binary, mode, args.seconds, args.interval,
                                               args.max_rss_growth_mib, progress))
            save_report(args.output, report)
            print('Completed phase:', mode, flush=True)
        report['status'] = 'passed' if all(r['passed'] for r in report['results']) else 'failed'
    except (Exception, KeyboardInterrupt) as error:
        # Never serialize exception text: paths/configuration are deliberately absent.
        report['status'] = 'interrupted' if isinstance(error, KeyboardInterrupt) else 'failed'
        report['failure_category'] = type(error).__name__
    report.pop('current', None)
    save_report(args.output, report)
    snapshot_directory.cleanup()
    print('Resource probe:', report['status'], flush=True)
    return 0 if report['status'] == 'passed' else 1


if __name__ == '__main__':
    raise SystemExit(main())
