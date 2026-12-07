#!/usr/bin/env python3
"""Reject local home paths and personal signing identities in a public macOS app.

Does not launch the app. This focused check cannot detect every personal datum.
"""
import argparse
import os
from pathlib import Path
import subprocess

def verify(app):
    if app.is_symlink() or not app.is_dir():raise ValueError('regular app directory required')
    home=os.fsencode(Path.home())
    count=0
    for path in app.rglob('*'):
        if path.is_symlink():raise ValueError('unexpected symlink')
        if not path.is_file():continue
        if path.stat().st_size>128*1024*1024:raise ValueError('oversized app member')
        data=path.read_bytes()
        if home in data:raise ValueError(f'local home path in app member: {path.name}')
        count+=1
    signed=[app]+[p for p in (app/'Contents/MacOS').iterdir() if p.is_file()]
    for path in signed:
        subprocess.run(['codesign','--verify','--strict',str(path)],check=True,capture_output=True)
        result=subprocess.run(['codesign','-dv','--verbose=4',str(path)],check=True,capture_output=True,text=True)
        if 'Signature=adhoc' not in result.stderr or 'Authority=' in result.stderr:
            raise ValueError('public alpha requires ad-hoc signing without personal certificate')
    print(f'Public app privacy/signature checks passed: {count} files; app was not launched.')

if __name__=='__main__':
    parser=argparse.ArgumentParser(description=__doc__)
    parser.add_argument('app',type=Path)
    verify(parser.parse_args().app)
