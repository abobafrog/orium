#!/usr/bin/env python3
"""Restricted SSH command for one ORIUM Host installation. Never a daemon/root helper.
No shell evaluation, client-selected paths/container/TTL, public HTTP endpoint or
OS administration. The SSH authorized-key entry fixes the installation scope.
"""
import fcntl,json,os,re,select,stat,subprocess,sys,time,uuid
from pathlib import Path

MAX_DEVICES=3
MAX_FRAME=4096

def require(condition, message="Administrative safety check failed"):
    if not condition:
        raise ValueError(message)


def identifier(value):return isinstance(value,str) and re.fullmatch('[a-f0-9]{32}',value) is not None

def request(value):
 if not isinstance(value,dict) or type(value.get('version'))is not int or value.get('version')!=1:raise ValueError('schema')
 action=value.get('action')
 if action=='issue' and set(value)=={'version','action'}:return action,None
 if action in ('commit','cancel') and set(value)=={'version','action','reservation'} and identifier(value['reservation']):return action,value['reservation']
 raise ValueError('schema')

class Backend:
 def __init__(self):self.container='orium-relay-qr-20261206'
 def command(self,args):
  result=subprocess.run(['/usr/bin/docker','exec','--user','10001:10001',self.container,*args],capture_output=True,timeout=12,check=True)
  if len(result.stdout)>16384 or len(result.stderr)>16384:raise ValueError('backend size')
  return result.stdout
 def issue(self,ttl):
  path='/var/lib/zvyaz/issuer-'+uuid.uuid4().hex+'.json'
  try:
   self.command(['zvyaz-relay','provision','/var/lib/zvyaz/relay.sqlite',path,str(ttl)])
   value=json.loads(self.command(['/bin/cat',path]));validate_route(value,ttl,int(time.time()));return value
  finally:
   self.command(['/bin/rm','-f',path])
 def revoke(self,route):
  if not identifier(route):raise ValueError('route')
  self.command(['zvyaz-relay','revoke','/var/lib/zvyaz/relay.sqlite',route])

def validate_route(value,ttl,now):
 if not isinstance(value,dict) or not identifier(value.get('route')):raise ValueError('route')
 for name in ['mac_token','phone_token']:
  if not isinstance(value.get(name),str) or not re.fullmatch('[a-f0-9]{64}',value[name]):raise ValueError('role')
 if value['mac_token']==value['phone_token'] or type(value.get('expires_at'))is not int or not now<value['expires_at']<=now+ttl:raise ValueError('expiry')

def save(path,value):
 data=json.dumps(value,separators=(',',':')).encode();require(len(data)<=16384)
 temporary=path.parent/('.state-'+uuid.uuid4().hex)
 fd=os.open(temporary,os.O_WRONLY|os.O_CREAT|os.O_EXCL,0o600)
 try:
  with os.fdopen(fd,'wb') as f:f.write(data);f.flush();os.fsync(f.fileno())
  os.replace(temporary,path)
  fd=os.open(path.parent,os.O_RDONLY)
  try:os.fsync(fd)
  finally:os.close(fd)
 finally:
  if temporary.exists():temporary.unlink()

def load(path):
 if not path.exists():return {'version':1,'last_issue':0,'records':[]}
 fd=os.open(path,os.O_RDONLY|os.O_NOFOLLOW)
 with os.fdopen(fd,'rb') as f:
  m=os.fstat(f.fileno())
  if not stat.S_ISREG(m.st_mode) or m.st_uid!=os.getuid() or m.st_nlink!=1 or m.st_mode&0o077 or m.st_size>16384:raise ValueError('private state')
  value=json.load(f)
 if set(value)!= {'version','last_issue','records'} or value['version']!=1 or not isinstance(value['records'],list) or len(value['records'])>MAX_DEVICES:raise ValueError('state')
 for record in value['records']:
  if set(record)!={'id','temporary','permanent','pending_until','expires_at','committed'} or not all(identifier(record[k]) for k in ['id','temporary','permanent']) or type(record['committed'])is not bool or not all(type(record[k])is int for k in ['pending_until','expires_at']):raise ValueError('record')
 if type(value['last_issue'])is not int:raise ValueError('rate')
 return value

class Issuer:
 def __init__(self,directory,backend):self.directory=directory;self.backend=backend
 def apply(self,value,now):
  action,reservation=request(value);path=self.directory/'state.json';state=load(path)
  # Expired reservations never become committed. Revoke only owned route IDs.
  keep=[]
  for record in state['records']:
   expiry=record['expires_at'] if record['committed'] else record['pending_until']
   if expiry<=now:
    self.backend.revoke(record['temporary']);self.backend.revoke(record['permanent'])
   else:keep.append(record)
  state['records']=keep;save(path,state)
  if action=='issue':
   if len(keep)>=MAX_DEVICES or now-state['last_issue']<30:raise ValueError('limit')
   state['last_issue']=now;save(path,state)
   permanent=self.backend.issue(30*86400);temporary=None
   try:
    temporary=self.backend.issue(300)
    if permanent['route']==temporary['route']:raise ValueError('distinct routes')
    reservation=uuid.uuid4().hex
    keep.append({'id':reservation,'temporary':temporary['route'],'permanent':permanent['route'],'pending_until':temporary['expires_at'],'expires_at':permanent['expires_at'],'committed':False})
    state['last_issue']=now;save(path,state)
    return {'version':1,'reservation':reservation,'temporary':temporary,'permanent':permanent}
   except BaseException:
    if temporary:self.backend.revoke(temporary['route'])
    self.backend.revoke(permanent['route']);raise
  record=next((v for v in keep if v['id']==reservation),None)
  if record is None:raise ValueError('unknown reservation')
  if action=='commit':
   if not record['committed'] and record['pending_until']<=now:raise ValueError('expired')
   record['committed']=True;save(path,state)
  else:
   self.backend.revoke(record['temporary']);self.backend.revoke(record['permanent'])
   state['records']=[v for v in keep if v['id']!=reservation];save(path,state)
  return {'version':1,'reservation':reservation,'state':'committed' if action=='commit' else 'cancelled'}

def main():
 os.umask(0o077)
 if os.geteuid()==0 or len(sys.argv)!=2 or not identifier(sys.argv[1]) or os.environ.get('SSH_ORIGINAL_COMMAND')!='orium-qr-issuer/1':raise ValueError('restricted SSH invocation required')
 directory=Path.home()/'.local/share/orium-qr-issuer'/sys.argv[1]
 m=directory.lstat()
 if not stat.S_ISDIR(m.st_mode) or m.st_uid!=os.getuid() or stat.S_IMODE(m.st_mode)!=0o700:raise ValueError('scope')
 config=load_config(directory/'policy.json')
 if int(time.time())>=config['expires_at']:raise ValueError('issuer expired')
 fd=os.open(directory/'issuer.lock',os.O_CREAT|os.O_RDWR|os.O_NOFOLLOW,0o600)
 with os.fdopen(fd,'rb+') as lock:
  m=os.fstat(lock.fileno())
  if m.st_uid!=os.getuid() or not stat.S_ISREG(m.st_mode) or m.st_mode&0o077 or m.st_nlink!=1:raise ValueError('lock')
  fcntl.flock(lock.fileno(),fcntl.LOCK_EX|fcntl.LOCK_NB)
  data=bytearray();deadline=time.monotonic()+3
  while not data.endswith(b'\n'):
   remaining=deadline-time.monotonic()
   if remaining<=0 or not select.select([sys.stdin.buffer],[],[],remaining)[0]:raise ValueError('input timeout')
   value=os.read(0,MAX_FRAME+1-len(data))
   if not value:raise ValueError('input closed')
   data.extend(value)
   if len(data)>MAX_FRAME:raise ValueError('input size')
  response=Issuer(directory,Backend()).apply(json.loads(data),int(time.time()))
  data=json.dumps(response,separators=(',',':')).encode()
  if len(data)>8192:raise ValueError('response size')
  sys.stdout.buffer.write(data+b'\n');sys.stdout.buffer.flush()

def load_config(path):
 fd=os.open(path,os.O_RDONLY|os.O_NOFOLLOW)
 with os.fdopen(fd,'rb') as f:
  m=os.fstat(f.fileno())
  if not stat.S_ISREG(m.st_mode) or m.st_uid!=os.getuid() or m.st_mode&0o077 or m.st_nlink!=1 or m.st_size>1024:raise ValueError('policy')
  value=json.load(f)
 if set(value)!={'version','expires_at'} or value['version']!=1 or type(value['expires_at'])is not int:raise ValueError('policy')
 return value
if __name__=='__main__':
 try:main()
 except BaseException:
  sys.stderr.write('ORIUM issuer request rejected. No credential details logged.\n');sys.exit(1)
