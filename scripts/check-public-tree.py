#!/usr/bin/env python3
"""Check repository documentation links, SVG safety, chart data and signing hygiene.

This is a focused publication check, not a complete secret or personal-data scanner.
"""
import json
from pathlib import Path
import re
import subprocess
import sys
import urllib.parse
import xml.etree.ElementTree as ET

ROOT = Path(__file__).resolve().parents[1]

def check():
    names = subprocess.check_output(['git', 'ls-files', '-z', '--cached', '--others', '--exclude-standard'], cwd=ROOT).decode().split('\0')
    files = sorted({ROOT/n for n in names if n and (ROOT/n).is_file()})
    errors=[]
    for path in files:
        if path.suffix=='.md':
            source=path.read_text()
            source=re.sub(r'```.*?```', '', source, flags=re.S)
            for raw in re.findall(r'!?\[[^\]\n]*\]\(([^)\n]+)\)', source):
                url=raw.split(' "',1)[0].strip('<>')
                if urllib.parse.urlsplit(url).scheme or url.startswith('#'): continue
                target=urllib.parse.unquote(url.split('#',1)[0])
                if not (path.parent/target).exists(): errors.append(f'{path.relative_to(ROOT)}: missing link {target}')
        if path.suffix=='.svg':
            try:
                root=ET.fromstring(path.read_text())
                for el in root.iter():
                    if el.tag.rsplit('}',1)[-1] in {'script','foreignObject'}:errors.append(f'{path.name}: active SVG element')
                    for key,value in el.attrib.items():
                        if key.lower().startswith('on') or (key.rsplit('}',1)[-1]=='href' and not value.startswith('#')):
                            errors.append(f'{path.name}: active/external SVG attribute')
            except ET.ParseError: errors.append(f'{path.name}: invalid SVG')
    project=(ROOT/'apps/ios/Zvyaz.xcodeproj/project.pbxproj').read_text()
    if re.search(r'"DEVELOPMENT_TEAM"\s*=\s*"[^"\s]+"',project): errors.append('Xcode project contains a signing team')
    d=json.loads((ROOT/'docs/benchmarks/2026-12-07.json').read_text())
    for m in d['measurements']:
        if not re.fullmatch('[0-9a-f]{64}',m['binary_sha256']) or len(m['results'])!=4:errors.append('invalid benchmark identity/phases')
        if any(not x['passed'] or x['peak_rss_kib']<=0 for x in m['results']):errors.append('invalid benchmark result')
    for p in d['packages']:
        if p['bytes']<=0:errors.append('invalid package size')
    if not d['packages']:errors.append('missing package measurements')
    if errors:
        print('\n'.join(errors));return 1
    print(f'Public tree checks passed: {len(files)} files; Markdown/SVG/signing/data checked.')
    return 0

if __name__=='__main__':sys.exit(check())
