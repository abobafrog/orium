#!/usr/bin/env python3
"""Owner-approved transition of the dedicated test Host to systemd user units.
No root helper, existing system SSH, firewall, Caddy or VPN changes.
Run on Ubuntu only after encrypted credential and scoped route preparation.
"""
import argparse,datetime,json,os,re,signal,stat,subprocess,tempfile,time
from pathlib import Path

def require(condition, message="Administrative safety check failed"):
    if not condition:
        raise ValueError(message)


def run(args,**kw):return subprocess.run(args,check=True,capture_output=True,timeout=20,**kw)
def read(path,limit=65536):
 fd=os.open(path,os.O_RDONLY|os.O_NOFOLLOW)
 with os.fdopen(fd,'rb') as f:
  m=os.fstat(f.fileno())
  require(stat.S_ISREG(m.st_mode) and m.st_uid==os.getuid() and m.st_nlink==1 and m.st_mode&0o022==0 and m.st_size<=limit,'unsafe dedicated input')
  data=f.read(limit+1);require(len(data)<=limit)
  return data

def new(path,data,mode=0o600):
 fd=os.open(path,os.O_CREAT|os.O_EXCL|os.O_WRONLY,mode)
 with os.fdopen(fd,'wb') as f:f.write(data);f.flush();os.fsync(f.fileno())

def stop(root,name,expected,dry=False):
 path=root/name
 if not path.exists():return
 pid=json.loads(read(path))['pid'];require(type(pid)is int and pid>1)
 try:fd=os.pidfd_open(pid)
 except ProcessLookupError:return
 try:
  process=Path('/proc')/str(pid);args=(process/'cmdline').read_bytes().split(b'\0')
  exact=expected.encode() in args
  if name=='sshd-process.json':
   title=rb'sshd: /usr/sbin/sshd -D -e -f '+re.escape(expected.encode())+rb' \[listener\] [0-9]+ of [0-9]+-[0-9]+ startups'
   exact=exact or (re.fullmatch(title,args[0]) is not None and (process/'exe').resolve()==Path('/usr/sbin/sshd'))
  require(exact,'dedicated process identity changed')
  if dry:return
  signal.pidfd_send_signal(fd,signal.SIGTERM)
  for _ in range(100):
   if not Path('/proc',str(pid)).exists():return
   time.sleep(.02)
  raise RuntimeError('dedicated process did not stop')
 finally:os.close(fd)

def main():
 p=argparse.ArgumentParser(description=__doc__);p.add_argument('stage',type=Path);p.add_argument('--apply',action='store_true');args=p.parse_args()
 require(os.geteuid()!=0,'run as dedicated user, never root')
 home=Path.home();root=home/'.local/share/orium-host';stage=args.stage.resolve(strict=True)
 require(stage.is_relative_to(home/'.local/share'),'private user staging required')
 require(stat.S_IMODE(root.stat().st_mode)==0o700 and not root.is_symlink())
 manifest=json.loads(read(stage/'install.json'));require(set(manifest)=={'version','expires_at','public_key','fingerprint'} and manifest['version']==1)
 expiry=manifest['expires_at'];require(type(expiry)is int and time.time()<expiry<=time.time()+30*86400)
 key=manifest['public_key'];require(re.fullmatch(r'ssh-ed25519 [A-Za-z0-9+/]{68}',key))
 oldkeys=read(root/'authorized_keys',32768);rows=oldkeys.decode().splitlines(keepends=True)
 matches=[i for i,line in enumerate(rows) if key in line];require(len(matches)==1,'only the existing dedicated device key can be renewed')
 require(re.search(r'expiry-time="[0-9]{14}Z"',rows[matches[0]]))
 pin=run(['ssh-keygen','-lf',str(root/'ssh_host_ed25519_key.pub')],text=True).stdout.split()[1]
 require(pin==manifest['fingerprint'],'existing host pin must be preserved')
 run(['/usr/sbin/sshd','-t','-f',str(root/'sshd_config')])
 settings=run(['/usr/sbin/sshd','-T','-f',str(root/'sshd_config')],text=True).stdout.lower().splitlines()
 require([v for v in settings if v.startswith('listenaddress ')]==['listenaddress 127.0.0.1:19232'])
 require('passwordauthentication no' in settings and 'permitopen 127.0.0.1:8000' in settings)
 units=home/'.config/systemd/user';names=['orium-host-sshd.service','orium-host.service']
 require(all(not (units/n).exists() and not (units/n).is_symlink() for n in names),'existing units preserved')
 binaries={n:read(stage/n,128*1024*1024) for n in ['orium-host','orium-monitor']}
 credential=read(stage/'host.cred');require(stat.S_IMODE((stage/'host.cred').stat().st_mode)==0o600)
 unitdata={n:read(stage/n) for n in names}
 version=root/'versions/stage15';binaryroot=root/'bin'
 require(not version.exists() and not (binaryroot/'orium-monitor').exists() and not (root/'host.cred').exists())
 stop(root,'host-process.json',str(root/'orium-host-expiring'),dry=True)
 stop(root,'sshd-process.json',str(root/'sshd_config'),dry=True)
 if not args.apply:
  print('Review passed. No files, services, key expiry, routes, linger, firewall or VPN changed.');return
 # Linger is not enabled here; owner performs the separately approved loginctl command.
 backup=Path(tempfile.mkdtemp(prefix='persistent-backup-',dir=root));backup.chmod(0o700)
 new(backup/'authorized_keys',oldkeys)
 installed=[];changedkey=False;stopped=[]
 try:
  version.mkdir(parents=True,mode=0o700);binaryroot.mkdir(exist_ok=True,mode=0o700)
  for name,target in [('orium-host',version/'orium-host'),('orium-monitor',binaryroot/'orium-monitor')]:
   new(target,binaries[name],0o700);installed.append(target)
  new(root/'host.cred',credential);installed.append(root/'host.cred')
  history=root/'monitor';history.mkdir(mode=0o700,exist_ok=True)
  require(not history.is_symlink() and history.stat().st_uid==os.getuid() and stat.S_IMODE(history.stat().st_mode)==0o700)
  units.mkdir(parents=True,exist_ok=True,mode=0o700)
  require(not units.is_symlink() and units.stat().st_uid==os.getuid() and units.stat().st_mode&0o022==0)
  for name in names:new(units/name,unitdata[name]);installed.append(units/name)
  run(['systemd-analyze','--user','verify',*[str(units/n) for n in names]])
  stamp=datetime.datetime.fromtimestamp(expiry,datetime.timezone.utc).strftime('%Y%m%d%H%M%SZ')
  rows[matches[0]]=re.sub(r'expiry-time="[0-9]{14}Z"','expiry-time="'+stamp+'"',rows[matches[0]])
  require(read(root/'authorized_keys',32768)==oldkeys,'key file changed concurrently')
  tmp=backup/'renewed-keys';new(tmp,''.join(rows).encode());os.replace(tmp,root/'authorized_keys');changedkey=True
  stopped.append('host')
  stop(root,'host-process.json',str(root/'orium-host-expiring'))
  stopped.append('sshd')
  stop(root,'sshd-process.json',str(root/'sshd_config'))
  run(['systemctl','--user','daemon-reload'])
  run(['systemctl','--user','start',*names])
  time.sleep(2)
  for name in names:run(['systemctl','--user','is-active','--quiet',name])
  listeners=run(['ss','-ltnH','sport = :19232'],text=True).stdout.splitlines()
  require(len(listeners)==1 and '127.0.0.1:19232' in listeners[0],'dedicated listener verification failed')
  # Autostart is a later commit after external pinned SSH acceptance.
  # This transition only starts the units; it never enables linger.
  new(backup/'applied.json',json.dumps({'version':1,'units':names,'expires_at':expiry,'host_pin_unchanged':True,'linger_changed':False}).encode())
  print('Dedicated user units active; autostart and linger unchanged. External pinned SSH/history/HTTP acceptance required before enable/linger commit.')
 except BaseException:
  subprocess.run(['systemctl','--user','stop',*names],capture_output=True,timeout=20)
  subprocess.run(['systemctl','--user','disable',*names],capture_output=True,timeout=20)
  if changedkey:
   restore=backup/'restore-keys';new(restore,oldkeys);os.replace(restore,root/'authorized_keys')
  for file in reversed(installed):
   if file.exists():os.replace(file,backup/(file.name+'.not-applied'))
  subprocess.run(['systemctl','--user','daemon-reload'],capture_output=True,timeout=20)
  if stopped:
   # Restore only previously approved foreground processes. Existing tmux is never killed.
   for name,command in [('sshd',['/usr/sbin/sshd','-D','-e','-f',str(root/'sshd_config')]),('host',[str(root/'orium-host-expiring'),'run','-'])]:
    if name not in stopped:continue
    if name=='sshd' and run(['ss','-ltnH','sport = :19232'],text=True).stdout.strip():continue
    if name=='host':
     oldpid=json.loads(read(root/'host-process.json'))['pid']
     if Path('/proc',str(oldpid)).exists():continue
    log=backup/(('sshd' if command[0]=='/usr/sbin/sshd' else 'host')+'.rollback.log')
    fd=os.open(log,os.O_CREAT|os.O_EXCL|os.O_WRONLY,0o600)
    with os.fdopen(fd,'wb') as output:
     if command[0]=='/usr/sbin/sshd':subprocess.Popen(command,stdin=subprocess.DEVNULL,stdout=output,stderr=output,start_new_session=True)
     else:
      with (root/'host.secret.json').open('rb') as config:subprocess.Popen(command,stdin=config,stdout=output,stderr=output,start_new_session=True)
  raise
if __name__=='__main__':main()
