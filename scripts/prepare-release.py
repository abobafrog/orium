#!/usr/bin/env python3
"""Build a private, allowlisted release candidate. Never upload or launch it.

Creates a drag-install macOS DMG and/or Windows ZIP plus checksums, license
texts and a source inventory. A manifest records verification limits explicitly.
"""
import argparse
import hashlib
import importlib.util
import json
from pathlib import Path
import plistlib
import re
import shutil
import subprocess
import tempfile
import tarfile
import io

ROOT = Path(__file__).resolve().parents[1]
APP_FILES = {
    'Contents/Info.plist', 'Contents/_CodeSignature/CodeResources',
    *('Contents/MacOS/' + name for name in ['ZvyazMac', 'zvyaz-mac-agent', 'orium-host',
                                          'zvyaz-pairing-agent', 'orium-monitor', 'orium-screen', 'orium-git']),
    *('Contents/Resources/' + name for name in ['ORIUM.icns', 'ORIUMMenuTemplate.png',
        'ORIUMMenuActiveTemplate.png', 'ORIUMMenuStoppedTemplate.png', 'approve-ssh-device.py']),
}


def digest(path):
    value = hashlib.sha256()
    with path.open('rb') as stream:
        for chunk in iter(lambda: stream.read(1024 * 1024), b''):
            value.update(chunk)
    return value.hexdigest()


def copy_app(source, destination):
    if source.is_symlink() or not source.is_dir():
        raise ValueError('app must be a regular directory')
    files = set()
    total = 0
    for path in source.rglob('*'):
        if path.is_symlink() or not (path.is_dir() or path.is_file()):
            raise ValueError('symlink or special file in app')
        if path.is_file():
            name = path.relative_to(source).as_posix()
            if name not in APP_FILES:
                raise ValueError('unexpected app file; extend the reviewed allowlist first')
            files.add(name)
            total += path.stat().st_size
    if files != APP_FILES or total > 512 * 1024 * 1024:
        raise ValueError('incomplete or oversized app bundle')
    subprocess.run(['codesign', '--verify', '--deep', '--strict', str(source)], check=True,
                   stdout=subprocess.DEVNULL, stderr=subprocess.PIPE, timeout=30)
    metadata = plistlib.loads((source / 'Contents/Info.plist').read_bytes())
    for name in sorted(files):
        target = destination / name
        target.parent.mkdir(parents=True, exist_ok=True)
        shutil.copyfile(source / name, target)  # No xattrs, profiles, resource forks or logs.
        target.chmod(0o755 if name.startswith('Contents/MacOS/') else 0o644)
    subprocess.run(['codesign', '--verify', '--deep', '--strict', str(destination)], check=True,
                   stdout=subprocess.DEVNULL, stderr=subprocess.PIPE, timeout=30)
    return {'version': metadata['CFBundleShortVersionString'], 'build': metadata['CFBundleVersion'],
            'signature_verified': True, 'notarization_verified': False,
            'clean_install_verified': False, 'files': sorted(files)}


def notices(destination, platforms):
    packages = {}
    for platform in platforms:
        metadata = json.loads(subprocess.check_output(['cargo', 'metadata', '--locked', '--format-version', '1', '--filter-platform', platform], cwd=ROOT, timeout=180))
        packages.update((p['id'], p) for p in metadata['packages'])
    overrides = json.loads((ROOT / 'scripts/release-license-overrides.json').read_text())
    inventory = []
    total = 0
    pool = {}
    def store_text(data, relative):
        sha=hashlib.sha256(data).hexdigest()
        if sha not in pool:
            target=destination/relative
            target.parent.mkdir(parents=True,exist_ok=True)
            target.write_bytes(data)
            pool[sha]=relative.as_posix()
        return {'file':pool[sha],'sha256':sha}
    for package in sorted(packages.values(), key=lambda p: (p['name'], p['version'])):
        if package['source'] is None:
            continue
        base = Path(package['manifest_path']).parent
        candidates = set()
        for pattern in ['LICENSE*', 'LICENCE*', 'COPYING*', 'NOTICE*', 'license*', 'licenses/**/*']:
            candidates.update(base.glob(pattern))
        if package.get('license_file'):
            candidates.add(base / package['license_file'])
        texts = []
        resolved_texts = []
        for path in sorted(candidates):
            if not path.is_file():
                continue
            if path.is_symlink() or not path.resolve().is_relative_to(base.resolve()):
                raise ValueError('license file escaped package')
            size = path.stat().st_size
            total += size
            if size > 5 * 1024 * 1024 or total > 40 * 1024 * 1024:
                raise ValueError('oversized license inventory')
            relative = path.relative_to(base)
            identity=Path(package['name'] + '-' + package['version']) / relative
            resolved_texts.append({'original':relative.as_posix(),**store_text(path.read_bytes(),identity)})
            texts.append(relative.as_posix())
        license_sources = []
        if not texts:
            override = overrides.get(package['name'] + '@' + package['version'])
            vcs = json.loads((base / '.cargo_vcs_info.json').read_text())
            if not override or override['revision'] != vcs['git']['sha1']:
                raise ValueError('dependency has no pinned license text: ' + package['name'])
            for source in override['files']:
                path = ROOT / source['file']
                if digest(path) != source['sha256']:
                    raise ValueError('pinned license digest mismatch')
                identity=Path(package['name'] + '-' + package['version']) / path.name
                resolved_texts.append({'original':path.name,**store_text(path.read_bytes(),identity)})
                texts.append(path.name)
                license_sources.append({'source': source['source'], 'sha256': source['sha256']})
        inventory.append({'name': package['name'], 'version': package['version'],
                          'license': package['license'], 'repository': package['repository'], 'texts': texts, 'resolved_texts': resolved_texts, 'pinned_sources': license_sources})
    swift = ROOT / 'build/ios-packages/checkouts/SwiftTerm/LICENSE'
    if swift.is_file():
        resolved=store_text(swift.read_bytes(),Path('SwiftTerm-1.19.0/LICENSE'))
        inventory.append({'name': 'SwiftTerm', 'version': '1.19.0', 'license': 'MIT', 'texts': ['LICENSE'], 'resolved_texts':[{'original':'LICENSE',**resolved}]})
    destination.mkdir(parents=True, exist_ok=True)
    (destination / 'inventory.json').write_text(json.dumps(inventory, indent=2) + '\n')
    return len(inventory)


def prepare(args):
    if args.output.exists() or args.output.is_symlink():
        raise ValueError('output already exists')
    if not re.fullmatch(r'[0-9][A-Za-z0-9.-]{0,63}', args.version):
        raise ValueError('invalid fixed release version')
    args.output.parent.mkdir(parents=True, exist_ok=True)
    with tempfile.TemporaryDirectory(prefix='.orium-release-', dir=args.output.parent) as temporary:
        out = Path(temporary) / 'candidate'
        out.mkdir(mode=0o700)
        shutil.copyfile(ROOT / 'LICENSE', out / 'LICENSE.txt')
        shutil.copyfile(args.notes, out / 'RELEASE-NOTES.txt')
        shutil.copyfile(ROOT / 'scripts/windows/Download-ORIUM.ps1', out / 'Download-ORIUM.ps1')
        audit = json.loads(subprocess.check_output([str(args.audit_binary.resolve()), 'audit', '--json'], cwd=ROOT, timeout=180))
        if audit['vulnerabilities']['count'] != 0:
            raise ValueError('RustSec vulnerabilities block packaging')
        (out / 'rustsec.json').write_text(json.dumps(audit, indent=2) + '\n')
        shutil.copyfile(ROOT / 'Cargo.lock', out / 'Cargo.lock')
        platforms = ([] if not args.mac_app else ['aarch64-apple-darwin']) + ([] if not args.windows_binary else ['x86_64-pc-windows-gnu']) + ([] if not args.linux_directory else ['x86_64-unknown-linux-gnu'])
        count = notices(out / 'THIRD-PARTY-NOTICES', platforms)
        notice_parts=[]
        inventory=json.loads((out/'THIRD-PARTY-NOTICES/inventory.json').read_text())
        associations={}
        for package in inventory:
            for text in package['resolved_texts']:
                associations.setdefault(text['file'],[]).append(package['name']+'@'+package['version']+' / '+text['original'])
        for name,packages in sorted(associations.items()):
            path=out/'THIRD-PARTY-NOTICES'/name
            notice_parts.append('\n===== '+', '.join(packages)+' =====\n'+path.read_text(errors='replace'))
        combined_notices=''.join(notice_parts).encode()
        if not combined_notices or len(combined_notices)>8*1024*1024:
            raise ValueError('oversized or empty combined license text')
        (out/'THIRD-PARTY-NOTICES.txt').write_bytes(combined_notices)
        try:
            revision=subprocess.check_output(['git','rev-parse','--verify','HEAD'],cwd=ROOT,stderr=subprocess.DEVNULL,text=True).strip()
            dirty=bool(subprocess.check_output(['git','status','--porcelain'],cwd=ROOT))
        except subprocess.CalledProcessError:
            revision=None
            dirty=True
        if dirty and not args.allow_uncommitted:
            raise ValueError('commit the reviewed source snapshot before preparing a release')
        manifest = {'schema': 1, 'release': args.version, 'publicly_published': False, 'source_revision': revision, 'source_dirty': dirty,
                    'license_inventory_count': count, 'cargo_lock_sha256': digest(ROOT / 'Cargo.lock'), 'rustsec_vulnerabilities': 0, 'platforms': {}}
        if args.mac_app:
            with tempfile.TemporaryDirectory(prefix='orium-dmg-') as dmg_source:
                stage = Path(dmg_source)
                manifest['platforms']['macos'] = copy_app(args.mac_app, stage / 'ORIUM Host.app')
                installer=(ROOT/'scripts/install-local.sh').read_text().replace('@RELEASE@',args.version).replace('@PLATFORM@','macos')
                (stage/'install.sh').write_text(installer)
                (stage/'install.sh').chmod(0o755)
                bundle_files=sorted(p for p in (stage/'ORIUM Host.app').rglob('*') if p.is_file())
                (stage/'BINARY-SHA256SUMS.txt').write_text(''.join(f'{digest(p)}  {p.relative_to(stage).as_posix()}\n' for p in bundle_files))
                (stage / 'Applications').symlink_to('/Applications')
                for name in ['LICENSE.txt', 'RELEASE-NOTES.txt']:
                    shutil.copyfile(out / name, stage / name)
                shutil.copytree(out / 'THIRD-PARTY-NOTICES', stage / 'THIRD-PARTY-NOTICES')
                asset = out / ('ORIUM-Host-macOS-' + args.version + '.dmg')
                subprocess.run(['hdiutil', 'create', '-quiet', '-volname', 'ORIUM Host', '-srcfolder',
                                str(stage), '-format', 'UDZO', '-imagekey', 'zlib-level=9', str(asset)], check=True, timeout=180)
                subprocess.run(['hdiutil', 'verify', '-quiet', str(asset)], check=True, timeout=60)
                manifest['platforms']['macos']['asset'] = asset.name
                wrapper=(ROOT/'scripts/install-macos-dmg.sh').read_text().replace('@ASSET@',asset.name).replace('@SHA256@',digest(asset))
                (out/'install-macos.sh').write_text(wrapper)
                (out/'install-macos.sh').chmod(0o755)
        if args.windows_binary:
            spec = importlib.util.spec_from_file_location('windows_package', ROOT / 'scripts/package-windows-host.py')
            module = importlib.util.module_from_spec(spec)
            spec.loader.exec_module(module)
            asset = out / ('ORIUM-Host-Windows-x86_64-' + args.version + '.zip')
            manifest['platforms']['windows'] = module.package(args.windows_binary, asset, args.version, combined_notices)
            manifest['platforms']['windows']['asset'] = asset.name
            manifest['platforms']['windows']['input_binary_sha256'] = digest(args.windows_binary)
        if args.linux_directory:
            entries = {}
            for name in ['orium-host', 'orium-monitor']:
                path = args.linux_directory / name
                if path.is_symlink() or not path.is_file() or not 1024 <= path.stat().st_size <= 128*1024*1024:
                    raise ValueError('invalid Linux executable')
                data = path.read_bytes()
                if data[:6] != b'\x7fELF\x02\x01' or int.from_bytes(data[18:20], 'little') != 62:
                    raise ValueError('expected x86_64 little-endian ELF64')
                entries[name] = data
            entries['install.sh'] = (ROOT/'scripts/install-local.sh').read_text().replace('@RELEASE@',args.version).replace('@PLATFORM@','linux').encode()
            entries['BINARY-SHA256SUMS.txt'] = ''.join(f'{hashlib.sha256(entries[name]).hexdigest()}  {name}\n' for name in ['orium-host','orium-monitor']).encode()
            entries['LICENSE.txt'] = (ROOT/'LICENSE').read_bytes()
            entries['THIRD-PARTY-NOTICES.txt'] = combined_notices
            entries['INSTALL.txt'] = ('ORIUM Host Linux x86_64 developer alpha\n\n'
                'Extract to a private directory, then run: bash ./install.sh\n'
                'Offline installation to a per-user version directory; no sudo or download.\n'
                './orium-host information is read-only.\n'
                'This archive does not install services, SSH, keys, firewall, login items or VPN.\n'
                'Keep Happ enabled. Configure a separate approved profile and pinned SSH explicitly.\n'
                'orium-monitor is a same-user opt-in collector; it does not start automatically.\n'
                'The binaries require compatible glibc; isolated container smoke is not target-machine acceptance.\n'
                'For rollback, stop only this Host and select the previously retained binary.\n'
                'Keep profiles and keys separately; never remove them with binary files.\n').encode()
            asset = out / ('ORIUM-Host-Linux-x86_64-' + args.version + '.tar.gz')
            with tarfile.open(asset, 'w:gz') as archive:
                for name, data in entries.items():
                    info = tarfile.TarInfo(name)
                    info.size = len(data)
                    info.mode = 0o755 if name in ['orium-host','orium-monitor','install.sh'] else 0o644
                    archive.addfile(info, io.BytesIO(data))
            manifest['platforms']['linux'] = {'asset': asset.name, 'architecture': 'x86_64',
                'target_machine_verified': False, 'files': {name: hashlib.sha256(data).hexdigest() for name,data in entries.items()}}
        if not manifest['platforms']:
            raise ValueError('select at least one platform')
        (out / 'release.json').write_text(json.dumps(manifest, indent=2) + '\n')
        # Hash every distributable file, including the complete license inventory.
        files = sorted(path for path in out.rglob('*') if path.is_file())
        (out / 'SHA256SUMS.txt').write_text(''.join(f'{digest(path)}  {path.relative_to(out).as_posix()}\n' for path in files))
        out.rename(args.output)
    return manifest


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--allow-uncommitted',action='store_true',help='local inspection only; records a dirty source snapshot')
    parser.add_argument('--audit-binary', type=Path, default=ROOT / 'build/security-tools/bin/cargo-audit')
    parser.add_argument('--mac-app', type=Path)
    parser.add_argument('--windows-binary', type=Path)
    parser.add_argument('--linux-directory', type=Path)
    parser.add_argument('--version', required=True)
    parser.add_argument('--notes', type=Path, required=True)
    parser.add_argument('--output', type=Path, required=True)
    args = parser.parse_args()
    print(json.dumps(prepare(args), indent=2))


if __name__ == '__main__':
    main()
