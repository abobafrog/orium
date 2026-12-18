#!/usr/bin/env python3
"""Owner-operated route preparation on Ubuntu via trusted admin SSH.
Outputs only paths/status. No Caddy/firewall/service changes, no keys printed.
Run just before importing the manifest: temporary route lifetime is five minutes.
"""
import argparse,json,os,sqlite3,subprocess,uuid
from pathlib import Path

def require(condition, message="Administrative safety check failed"):
    if not condition:
        raise ValueError(message)


def main():
 p=argparse.ArgumentParser(description=__doc__);p.add_argument('output',type=Path);args=p.parse_args()
 home=Path.home();out=args.output
 require(out.is_absolute() and out.is_relative_to(home/'.local/share'))
 out.mkdir(mode=0o700);container='orium-relay-qr-20261206'
 def command(parts):return subprocess.run(['docker','exec','--user','10001:10001',container,*parts],capture_output=True,check=True,timeout=20).stdout
 def new(name,data):
  fd=os.open(out/name,os.O_WRONLY|os.O_CREAT|os.O_EXCL,0o600)
  with os.fdopen(fd,'wb') as f:f.write(data);f.flush();os.fsync(f.fileno())
 prefix='/var/lib/zvyaz/orium-qr-'+uuid.uuid4().hex;backup=prefix+'.sqlite'
 command(['zvyaz-relay','backup','/var/lib/zvyaz/relay.sqlite',backup]);new('relay-before.sqlite',command(['/bin/cat',backup]))
 with sqlite3.connect('file:'+str(out/'relay-before.sqlite')+'?mode=ro',uri=True) as db:require(db.execute('PRAGMA quick_check').fetchone()[0]=='ok')
 routes=[];paths=[]
 try:
  for name,ttl in [('permanent',2592000),('temporary',300)]:
   path=prefix+'-'+name+'.json';paths.append(path)
   command(['zvyaz-relay','provision','/var/lib/zvyaz/relay.sqlite',path,str(ttl)])
   data=command(['/bin/cat',path]);value=json.loads(data);routes.append(value['route']);require(value['expires_at']>0)
   new(name+'.secret.json',data)
  new('rollback.secret.json',json.dumps({'container':container,'routes':routes}).encode()+b'\n')
  print('Two separate private QR routes prepared; consistent backup verified. Temporary invitation expires in five minutes. No services changed.')
 except BaseException:
  for route in routes:command(['zvyaz-relay','revoke','/var/lib/zvyaz/relay.sqlite',route])
  raise
 finally:
  for path in paths:subprocess.run(['docker','exec','--user','10001:10001',container,'/bin/rm','-f',path],capture_output=True,timeout=10)
if __name__=='__main__':main()
