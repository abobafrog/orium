#!/usr/bin/env python3
"""Owner rollback: revoke only one scoped QR issuer key and its owned routes."""
import argparse,fcntl,importlib.util,json,os,re,stat,tempfile,uuid
from pathlib import Path

def require(condition, message="Administrative safety check failed"):
    if not condition:
        raise ValueError(message)


def main():
 p=argparse.ArgumentParser(description=__doc__);p.add_argument('scope');p.add_argument('--apply',action='store_true');args=p.parse_args()
 require(os.geteuid()!=0 and re.fullmatch('[a-f0-9]{32}',args.scope))
 root=Path.home()/'.local/share/orium-qr-issuer';folder=root/args.scope;target=Path.home()/'.ssh/authorized_keys'
 for path in [root,folder]:
  m=path.lstat();require(stat.S_ISDIR(m.st_mode) and m.st_uid==os.getuid() and stat.S_IMODE(m.st_mode)==0o700)
 marker=(' orium-qr-issuer:'+args.scope).encode()
 source=root/'issuer.py';m=source.lstat();require(stat.S_ISREG(m.st_mode) and m.st_uid==os.getuid() and m.st_mode&0o077==0)
 spec=importlib.util.spec_from_file_location('orium_owned_issuer',source);module=importlib.util.module_from_spec(spec);spec.loader.exec_module(module)
 state=module.load(folder/'state.json')
 fd=os.open(target,os.O_RDONLY|os.O_NOFOLLOW)
 with os.fdopen(fd,'rb') as f:
  m=os.fstat(f.fileno());require(stat.S_ISREG(m.st_mode) and m.st_uid==os.getuid() and m.st_nlink==1 and m.st_mode&0o022==0 and m.st_size<=65536)
  original=f.read(65537);require(len(original)<=65536)
 rows=original.splitlines(keepends=True);matches=[line for line in rows if line.rstrip().endswith(marker)]
 require(len(matches)<=1)
 if matches:require(b'restrict,' in matches[0] and str(source).encode() in matches[0])
 if not args.apply:
  print(json.dumps({'review':'passed','issuer_key_lines':len(matches),'owned_reservations':len(state['records']),'other_keys_preserved':True}));return
 lockfd=os.open(folder/'issuer.lock',os.O_CREAT|os.O_RDWR|os.O_NOFOLLOW,0o600)
 with os.fdopen(lockfd,'rb+') as lock:
  m=os.fstat(lock.fileno());require(stat.S_ISREG(m.st_mode) and m.st_uid==os.getuid() and m.st_nlink==1 and m.st_mode&0o077==0)
  fcntl.flock(lock.fileno(),fcntl.LOCK_EX|fcntl.LOCK_NB)
  state=module.load(folder/'state.json')
  if matches:
   require(target.read_bytes()==original,'key file changed concurrently')
   backup=folder/('before-revoke-'+uuid.uuid4().hex+'.keys');module.save(folder/'revoke-state.json',{'version':1,'records':state['records']})
   fd=os.open(backup,os.O_CREAT|os.O_EXCL|os.O_WRONLY,0o600)
   with os.fdopen(fd,'wb') as f:f.write(original);f.flush();os.fsync(f.fileno())
   fd,name=tempfile.mkstemp(prefix='.orium-issuer-revoke-',dir=target.parent)
   try:
    with os.fdopen(fd,'wb') as f:os.fchmod(f.fileno(),0o600);f.write(b''.join(line for line in rows if not line.rstrip().endswith(marker)));f.flush();os.fsync(f.fileno())
    os.replace(name,target)
   finally:
    if os.path.exists(name):os.unlink(name)
  backend=module.Backend()
  for record in state['records']:backend.revoke(record['temporary']);backend.revoke(record['permanent'])
  state['records']=[];module.save(folder/'state.json',state)
 print('Only this issuer SSH key and its owned routes revoked. Other keys/services/configuration preserved.')
if __name__=='__main__':main()
