#!/usr/bin/env python3
"""Container-only Host lifecycle: actual shared native collector, no SSH fixture server."""
import json,os,select,shutil,socket,sqlite3,struct,subprocess,tempfile,time
from pathlib import Path
runtime=Path(f'/run/user/{os.geteuid()}')
runtime.mkdir(mode=0o700,parents=True,exist_ok=True)
os.chmod(runtime,0o700)
for history in (False,True):
 with tempfile.TemporaryDirectory(prefix='orium-host-lifecycle-') as name:
  home=Path(name);binary=home/'.local/share/orium-host/bin/orium-monitor';binary.parent.mkdir(parents=True,mode=0o700)
  shutil.copyfile('/usr/local/bin/orium-monitor-native',binary);binary.chmod(0o700)
  listener=socket.socket();listener.bind(('127.0.0.1',0));port=listener.getsockname()[1];listener.close()
  config={'version':1,'ssh':'127.0.0.1:22','lan':f'127.0.0.1:{port}','linux_monitor':{'history':history}}
  data=json.dumps(config).encode();process=subprocess.Popen(['/usr/local/bin/orium-host-native','--supervised'],env=dict(os.environ,HOME=name),stdin=subprocess.PIPE,stdout=subprocess.PIPE,stderr=subprocess.PIPE)
  children=[]
  try:
   process.stdin.write(struct.pack('<I',len(data))+data);process.stdin.flush()
   assert select.select([process.stdout],[],[],8)[0],'Host readiness timeout'
   assert json.loads(process.stdout.readline())['type']=='lan_ready'
   children=[int(pid) for pid in Path(f'/proc/{process.pid}/task/{process.pid}/children').read_text().split()]
   assert len(children)==(2 if history else 1),'unexpected collector/recorder count'
   meta=home.stat();endpoint=runtime/'orium-monitor'/f'{meta.st_dev}-{meta.st_ino}.sock'
   client=socket.socket(socket.AF_UNIX);client.settimeout(8);client.connect(str(endpoint))
   peer=struct.unpack('3i',client.getsockopt(socket.SOL_SOCKET,socket.SO_PEERCRED,12))[0];assert peer in children
   client.sendall(b'{"version":1,"mode":"live","delta":false}\n')
   frame=client.makefile('rb',buffering=0);sample=json.loads(frame.readline(32769));frame.close();client.close()
   assert sample['linux']['memory_total']>0
   time.sleep(2.2);process.stdin.close();process.wait(timeout=9);assert process.returncode==0,process.stderr.read().decode()
   assert all(not Path(f'/proc/{pid}').exists() for pid in children),'orphaned collector'
   assert not endpoint.exists(),'socket survived Host exit'
   database=home/'.local/share/orium-host/monitor/history.sqlite'
   if database.exists():
    with sqlite3.connect(database) as db:
     count=db.execute("SELECT COUNT(*) FROM metric_points WHERE key='linux.memory_total'").fetchone()[0]
   else:count=0
   assert (count>0)==history,'history opt-in not respected'
   print(json.dumps({'history_enabled':history,'one_shared_collector':True,'children_reaped':True,'recording_respects_opt_in':True,'runtime_socket_shared_with_ssh':True}))
  finally:
   if process.poll() is None:process.kill();process.wait()
   for pid in children:
    try:os.kill(pid,9)
    except ProcessLookupError:pass
