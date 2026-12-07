#!/usr/bin/env python3
"""Prepare allowlisted GitHub assets and a complete macOS offline ZIP. No upload."""
import argparse
import hashlib
import importlib.util
import json
from pathlib import Path
import re
import shutil
import tempfile
import zipfile

ROOT = Path(__file__).resolve().parents[1]


def digest(path):
    value = hashlib.sha256()
    with path.open('rb') as stream:
        for chunk in iter(lambda: stream.read(1024 * 1024), b''):
            value.update(chunk)
    return value.hexdigest()


def stage(candidate, output, all_platforms=False):
    spec = importlib.util.spec_from_file_location('release_verification', ROOT / 'scripts/verify-release.py')
    verifier = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(verifier)
    verifier.verify(candidate)
    manifest = json.loads((candidate / 'release.json').read_text())
    if manifest.get('source_dirty') or not re.fullmatch('[0-9a-f]{40}', manifest.get('source_revision', '')):
        raise ValueError('only a clean committed source snapshot can be staged')
    version = manifest['release']
    if not re.fullmatch('[0-9][A-Za-z0-9.-]{0,63}', version):
        raise ValueError('invalid fixed version')
    if output.exists() or output.is_symlink():
        raise ValueError('output already exists')
    output.parent.mkdir(parents=True, exist_ok=True)
    with tempfile.TemporaryDirectory(prefix='.orium-downloads-', dir=output.parent) as temporary:
        dest = Path(temporary) / 'assets'
        dest.mkdir(mode=0o700)
        common = {'Download-ORIUM.ps1', 'LICENSE.txt', 'THIRD-PARTY-NOTICES.txt', 'RELEASE-NOTES.txt', 'release.json', 'Cargo.lock', 'rustsec.json'}
        allowed = common | {p['asset'] for p in manifest['platforms'].values()}
        if 'macos' in manifest['platforms']:
            allowed.add('install-macos.sh')
        inventory=json.loads((candidate/'THIRD-PARTY-NOTICES/inventory.json').read_text())
        expected=allowed | {'SHA256SUMS.txt','THIRD-PARTY-NOTICES/inventory.json'}
        expected |= {'THIRD-PARTY-NOTICES/'+text['file'] for package in inventory for text in package['resolved_texts']}
        actual={p.relative_to(candidate).as_posix() for p in candidate.rglob('*') if p.is_file()}
        if actual != expected:
            raise ValueError('candidate contains files outside the public allowlist')
        for name in sorted(allowed):
            path = candidate / name
            if path.name != name or path.is_symlink() or not path.is_file():
                raise ValueError('unsafe public asset')
            shutil.copyfile(path, dest / name)
        if 'macos' in manifest['platforms']:
            names = (common - {'Download-ORIUM.ps1'}) | {'install-macos.sh', manifest['platforms']['macos']['asset']}
            asset = dest / f'ORIUM-Offline-macOS-{version}.zip'
            with zipfile.ZipFile(asset, 'x', compression=zipfile.ZIP_DEFLATED, compresslevel=9) as archive:
                for name in sorted(names):
                    archive.write(candidate / name, name)
                sums = ''.join(digest(candidate / name) + '  ' + name + '\n' for name in sorted(names))
                archive.writestr('SHA256SUMS.txt', sums)
            with zipfile.ZipFile(asset) as archive:
                if archive.testzip() is not None:
                    raise ValueError('macOS offline ZIP corrupted')
        if all_platforms:
            asset = dest / f'ORIUM-Offline-{version}.zip'
            with zipfile.ZipFile(asset, 'x', compression=zipfile.ZIP_DEFLATED, compresslevel=9) as archive:
                for name in sorted(expected):
                    path=candidate/name
                    if path.is_symlink():
                        raise ValueError('symlink refused in offline archive')
                    archive.write(path,name)
            with zipfile.ZipFile(asset) as archive:
                if archive.testzip() is not None:
                    raise ValueError('all-platform offline ZIP corrupted')
        (dest / 'DOWNLOAD-SHA256SUMS.txt').write_text(''.join(digest(path) + '  ' + path.name + '\n' for path in sorted(dest.iterdir())))
        dest.rename(output)
    return {'version': version, 'source_revision': manifest['source_revision'],
            'assets': [{'name': p.name, 'bytes': p.stat().st_size, 'sha256': digest(p)} for p in sorted(output.iterdir())]}


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('candidate', type=Path)
    parser.add_argument('--output', type=Path, required=True)
    parser.add_argument('--all-platforms', action='store_true', help='also retain an optional combined offline bundle')
    args = parser.parse_args()
    print(json.dumps(stage(args.candidate, args.output, args.all_platforms), indent=2))


if __name__ == '__main__':
    main()
