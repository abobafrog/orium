#!/usr/bin/env python3
"""Owner-run one-time restricted SSH grant for one ORIUM Host.
Default is read-only review. --apply requires the owner's separate permission.
No root daemon, sshd_config/Caddy/firewall/VPN/container/service changes.
"""
import argparse,base64,datetime,fcntl,hashlib,json,os,pwd,re,stat,tempfile,time,uuid
from pathlib import Path

def require(condition, message="Administrative safety check failed"):
    if not condition:
        raise ValueError(message)


def private(path,limit=65536):
 fd=os.open(path,os.O_RDONLY|os.O_NOFOLLOW)
 with os.fdopen(fd,'rb') as f:
  m=os.fstat(f.fileno())
  require(stat.S_ISREG(m.st_mode) and m.st_uid==os.getuid() and m.st_nlink==1 and m.st_mode&0o077==0 and m.st_size<=limit,'private regular input required')
  data=f.read(limit+1);require(len(data)<=limit)
  return data

def new(path,data):
 fd=os.open(path,os.O_CREAT|os.O_EXCL|os.O_WRONLY,0o600)
 with os.fdopen(fd,'wb') as f:f.write(data);f.flush();os.fsync(f.fileno())

def validate(value,now):
 require(set(value)=={'version','id','public_key','expires_at'} and type(value['version'])is int and value['version']==1)
 require(isinstance(value['id'],str) and re.fullmatch('[a-f0-9]{32}',value['id']))
 require(type(value['expires_at'])is int and now<value['expires_at']<=now+30*86400)
 key=value['public_key'].split();require(len(key)==2 and key[0]=='ssh-ed25519')
 blob=base64.b64decode(key[1],validate=True);require(len(blob)==51 and blob.startswith(b'\x00\x00\x00\x0bssh-ed25519\x00\x00\x00\x20'))
 return 'SHA256:'+base64.b64encode(hashlib.sha256(blob).digest()).decode().rstrip('=')

def main():
 p=argparse.ArgumentParser(description=__doc__);p.add_argument('request',type=Path);p.add_argument('--apply',action='store_true');args=p.parse_args()
 require(os.geteuid()!=0,'run as the existing SSH account, not root')
 home=Path.home();require(re.fullmatch('[A-Za-z0-9_./-]+',str(home)),'home path unsupported')
 value=json.loads(private(args.request,4096));fingerprint=validate(value,int(time.time()))
 source=args.request.parent/'qr-issuer.py';code=private(source)
 require(b'class Issuer:' in code and b'orium-qr-issuer/1' in code and b'MAX_DEVICES=3' in code)
 root=home/'.local/share/orium-qr-issuer';scope=root/value['id'];script=root/'issuer.py'
 require(not scope.exists() and not scope.is_symlink(),'installation already granted; no automatic renewal')
 if root.exists():
  m=root.lstat();require(stat.S_ISDIR(m.st_mode) and m.st_uid==os.getuid() and stat.S_IMODE(m.st_mode)==0o700)
  require(len([p for p in root.iterdir() if p.is_dir()])<3,'installation limit')
  if script.exists():require(private(script)==code,'issuer version change requires separate review')
 ssh=home/'.ssh';target=ssh/'authorized_keys'
 if ssh.exists():
  m=ssh.lstat();require(stat.S_ISDIR(m.st_mode) and m.st_uid==os.getuid() and m.st_mode&0o022==0)
 original=b''
 if target.exists():
  fd=os.open(target,os.O_RDONLY|os.O_NOFOLLOW)
  with os.fdopen(fd,'rb') as f:
   m=os.fstat(f.fileno());require(stat.S_ISREG(m.st_mode) and m.st_uid==os.getuid() and m.st_mode&0o022==0 and m.st_nlink==1 and m.st_size<=65536)
   original=f.read(65537);require(len(original)<=65536)
 require(value['public_key'].encode() not in original,'key already has an SSH grant; review it instead of adding access')
 expiry=datetime.datetime.fromtimestamp(value['expires_at'],datetime.timezone.utc).strftime('%Y%m%d%H%M%SZ')
 command='/usr/bin/python3 -I -B '+str(script)+' '+value['id']
 line=('restrict,no-agent-forwarding,no-port-forwarding,no-X11-forwarding,no-pty,no-user-rc,expiry-time="'+expiry+'",command="'+command+'" '+value['public_key']+' orium-qr-issuer:'+value['id']+'\n').encode()
 require(len(original)+len(line)+1<=65536)
 if not args.apply:
  print(json.dumps({'review':'passed','issuer_key_fingerprint':fingerprint,'expires_at':value['expires_at'],'commands':['issue','commit','cancel'],'max_devices':3,'sshd_config_changed':False,'public_port_opened':False}));return
 root.mkdir(mode=0o700,parents=True,exist_ok=True);scope.mkdir(mode=0o700)
 if not script.exists():new(script,code)
 new(scope/'policy.json',json.dumps({'version':1,'expires_at':value['expires_at']}).encode())
 new(scope/'authorized_keys.before',original)
 ssh.mkdir(mode=0o700,exist_ok=True)
 lockfd=os.open(root/'install.lock',os.O_CREAT|os.O_RDWR|os.O_NOFOLLOW,0o600)
 with os.fdopen(lockfd,'rb+') as lock:
  require(os.fstat(lock.fileno()).st_uid==os.getuid());fcntl.flock(lock.fileno(),fcntl.LOCK_EX)
  require((target.read_bytes() if target.exists() else b'')==original,'authorized_keys changed concurrently')
  fd,name=tempfile.mkstemp(prefix='.orium-issuer-',dir=ssh)
  try:
   with os.fdopen(fd,'wb') as f:
    os.fchmod(f.fileno(),0o600);f.write(original+(b'' if not original or original.endswith(b'\n') else b'\n')+line);f.flush();os.fsync(f.fileno())
   os.replace(name,target)
   fd=os.open(ssh,os.O_RDONLY)
   try:os.fsync(fd)
   finally:os.close(fd)
  finally:
   if os.path.exists(name):os.unlink(name)
 print(json.dumps({'status':'installed','issuer_key_fingerprint':fingerprint,'scope':value['id'],'backup':str(scope/'authorized_keys.before'),'sshd_reloaded':False,'vpn_changed':False}))
if __name__=='__main__':main()
