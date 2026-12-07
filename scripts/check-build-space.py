#!/usr/bin/env python3
"""Refuse a large local build before it exhausts the user volume. No cleanup."""
import argparse
import os
from pathlib import Path
import shutil


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--path', type=Path, action='append')
    parser.add_argument('--minimum-free-gib', type=float, default=float(os.environ.get('ORIUM_MIN_FREE_GIB', '8')))
    args = parser.parse_args()
    if not 1 <= args.minimum_free_gib <= 1024:
        parser.error('minimum free space must be 1..1024 GiB')
    checked = set()
    for path in args.path or [Path.cwd()]:
        path = path.resolve()
        while not path.exists():
            path = path.parent
        device = path.stat().st_dev
        if device in checked:
            continue
        checked.add(device)
        free = shutil.disk_usage(path).free / (1024 ** 3)
        if free < args.minimum_free_gib:
            parser.exit(1, f'Build stopped: {free:.1f} GiB free; at least {args.minimum_free_gib:g} GiB required. Use the GitHub build or remove rebuildable local caches first.\n')
        print(f'Build storage: {free:.1f} GiB free (minimum {args.minimum_free_gib:g} GiB)')


if __name__ == '__main__':
    main()
