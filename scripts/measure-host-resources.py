#!/usr/bin/env python3
"""Passive, bounded macOS Host process measurements. Does not launch/change the app.

Reads only ps/pgrep counters for the selected app's process tree. Reports contain
roles and numerical counters, never paths, arguments, profiles or process output.
Interval CPU is CPU-time delta divided by elapsed time; 100% is one logical core.
"""
import argparse
import hashlib
import json
import math
import os
from pathlib import Path
import subprocess
import tempfile
import time

ROLES = {'ZvyazMac': 'ui', 'zvyaz-mac-agent': 'transport', 'orium-host': 'host',
         'orium-monitor': 'collector', 'zvyaz-pairing-agent': 'pairing',
         'orium-git': 'git', 'orium-screen': 'screen'}
MAX_PROCESSES = 64


def cpu_seconds(value):
    days = 0
    if '-' in value:
        day, value = value.split('-', 1)
        days = int(day)
    parts = value.split(':')
    if len(parts) == 2:
        hours, minutes, seconds = 0, int(parts[0]), float(parts[1])
    elif len(parts) == 3:
        hours, minutes, seconds = int(parts[0]), int(parts[1]), float(parts[2])
    else:
        raise ValueError('invalid CPU time')
    if not math.isfinite(seconds) or min(days, hours, minutes, seconds) < 0 or seconds >= 60 or (len(parts) == 3 and minutes >= 60):
        raise ValueError('invalid CPU time')
    return days * 86400 + hours * 3600 + minutes * 60 + seconds


def command(args, accepted=(0,)):
    result = subprocess.run(args, capture_output=True, text=True, timeout=5,
                            env={**os.environ, 'LC_ALL': 'C'})
    if result.returncode not in accepted or len(result.stdout) > 1024 * 1024:
        raise RuntimeError('bounded process query failed')
    return result.stdout


def child_pids(pid):
    values = command(['/usr/bin/pgrep', '-P', str(pid)], accepted=(0, 1)).split()
    if len(values) > MAX_PROCESSES:
        raise RuntimeError('process tree exceeds sampling bound')
    return {int(v) for v in values}


def process_tree(root):
    found, pending = {root}, [root]
    while pending:
        for pid in child_pids(pending.pop()) - found:
            found.add(pid); pending.append(pid)
            if len(found) > MAX_PROCESSES:
                raise RuntimeError('process tree exceeds sampling bound')
    return found


def snapshot(pids):
    rows = command(['/bin/ps', '-p', ','.join(str(p) for p in sorted(pids)),
                    '-o', 'pid=,ppid=,rss=,time=,lstart=,comm='], accepted=(0, 1))
    result = {}
    for row in rows.splitlines():
        fields = row.split(maxsplit=9)
        if len(fields) != 10:
            raise ValueError('invalid process row')
        pid, parent, rss = map(int, fields[:3])
        result[pid] = {'parent': parent, 'rss_kib': rss, 'cpu_s': cpu_seconds(fields[3]),
                       'birth': ' '.join(fields[4:9]), 'executable': fields[9]}
    return result


def save(path, value):
    path.parent.mkdir(parents=True, exist_ok=True)
    fd, temp = tempfile.mkstemp(prefix='.orium-host-probe-', dir=path.parent)
    try:
        with os.fdopen(fd, 'w') as stream:
            json.dump(value, stream, indent=2)
        os.replace(temp, path)
    finally:
        if os.path.exists(temp): os.unlink(temp)


def measure(app, seconds, interval, output, growth_limit):
    app = app.resolve(strict=True)
    executable = app / 'Contents/MacOS/ZvyazMac'
    candidates = command(['/usr/bin/pgrep', '-u', str(os.getuid()), '-x', 'ZvyazMac'], accepted=(0, 1)).split()
    if not candidates or len(candidates) > MAX_PROCESSES:
        raise RuntimeError('one running selected Host required')
    rows = snapshot({int(v) for v in candidates})
    roots = [pid for pid, row in rows.items() if Path(row['executable']).resolve() == executable]
    if len(roots) != 1: raise RuntimeError('one running selected Host required')
    root = roots[0]; birth = rows[root]['birth']
    allowed = {str(app/'Contents/MacOS'/name): role for name, role in ROLES.items()}
    allowed[str(Path.home()/'Library/Application Support/ORIUM/bin/orium-monitor')] = 'collector'
    report = {'version': 1, 'status': 'running', 'scope': 'running macOS Host and recognized descendants; passive development-session observation',
              'seconds_requested': seconds, 'interval_seconds': interval,
              'ui_binary_sha256': hashlib.sha256(executable.read_bytes()).hexdigest(),
              'measurement_script_sha256': hashlib.sha256(Path(__file__).read_bytes()).hexdigest(),
              'rss_growth_limit_mib': growth_limit, 'samples': [], 'peak_total_rss_kib': 0,
              'peak_process_count': 0, 'roles_observed': [],
              'limitations': 'Sampled RSS is not physical footprint and shared pages can be counted more than once. CPU 100% is one logical core. Excludes iPhone, unrelated OS processes, energy and frame latency. Workload/user interactions are uncontrolled; concurrent tests can affect observations.'}
    save(output, report)
    start = time.monotonic(); deadline = start + seconds
    previous, previous_time, warm, last_total = {}, start, None, 0
    try:
        while time.monotonic() < deadline:
            rows = snapshot(process_tree(root))
            if root not in rows or rows[root]['birth'] != birth:
                raise RuntimeError('selected Host stopped or restarted')
            selected = {pid: {**row, 'role': allowed[row['executable']]} for pid, row in rows.items() if row['executable'] in allowed}
            now = time.monotonic(); elapsed = now-start
            by_role = {}
            for pid, row in selected.items():
                values = by_role.setdefault(row['role'], {'rss_kib': 0, 'process_count': 0, 'interval_cpu_percent': 0.0, 'cpu_interval_complete': True})
                values['rss_kib'] += row['rss_kib']; values['process_count'] += 1
                old = previous.get(pid)
                if old and old['birth'] == row['birth'] and now > previous_time:
                    if row['cpu_s'] >= old['cpu_s']:
                        values['interval_cpu_percent'] += (row['cpu_s']-old['cpu_s'])/(now-previous_time)*100
                    else:
                        values['cpu_interval_complete'] = False
                else:
                    values['cpu_interval_complete'] = False
            for role in by_role:
                value = by_role[role]
                value['interval_cpu_percent'] = round(value['interval_cpu_percent'], 3) if value['cpu_interval_complete'] else None
            total = sum(v['rss_kib'] for v in by_role.values()); last_total = total
            if warm is None and elapsed >= min(60, seconds/3): warm = total
            sample = {'elapsed_s': round(elapsed, 2), 'total_rss_kib': total, 'process_count': len(selected), 'roles': by_role}
            report['samples'].append(sample)
            if len(report['samples']) > 2048: report['samples'] = report['samples'][::2]
            report['peak_total_rss_kib'] = max(report['peak_total_rss_kib'], total)
            report['peak_process_count'] = max(report['peak_process_count'], len(selected))
            report['roles_observed'] = sorted(set(report['roles_observed']) | set(by_role))
            previous, previous_time = selected, now
            save(output, report)
            time.sleep(min(interval, max(0, deadline-time.monotonic())))
        report['end_rss_growth_kib'] = max(0, last_total-(warm if warm is not None else last_total))
        report['status'] = 'passed' if report['end_rss_growth_kib'] <= growth_limit*1024 else 'growth-review-required'
    except (Exception, KeyboardInterrupt) as error:
        report['status'] = 'interrupted' if isinstance(error, KeyboardInterrupt) else 'failed'
        report['failure_category'] = type(error).__name__
    report['duration_s'] = round(time.monotonic()-start, 2)
    save(output, report)
    return report['status'] == 'passed'


def main():
    p = argparse.ArgumentParser(description=__doc__)
    p.add_argument('--app', type=Path, required=True)
    p.add_argument('--seconds', type=int, default=3600)
    p.add_argument('--interval', type=int, default=15)
    p.add_argument('--max-rss-growth-mib', type=int, default=128)
    p.add_argument('--output', type=Path, required=True)
    a=p.parse_args()
    if not 10 <= a.seconds <= 86400 or not 1 <= a.interval <= 60 or not 1 <= a.max_rss_growth_mib <= 1024:
        p.error('invalid bounded duration, interval or growth threshold')
    if a.output.exists() or a.output.is_symlink(): p.error('choose a fresh output path')
    return 0 if measure(a.app, a.seconds, a.interval, a.output, a.max_rss_growth_mib) else 1

if __name__ == '__main__': raise SystemExit(main())
