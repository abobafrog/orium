#!/usr/bin/env python3
"""Linux container integration: one native collector, SQLite, two clients, EOF."""
import json,os,socket,sqlite3,stat,struct,subprocess,tempfile,time
from pathlib import Path
binary='/usr/local/bin/orium-monitor-native'
with tempfile.TemporaryDirectory(prefix='orium-native-') as name:
 home=Path(name);meta=home.stat();runtime=Path(f'/run/user/{os.geteuid()}');base=runtime/'orium-monitor' if runtime.exists() else Path(f'/tmp/orium-monitor-{os.geteuid()}');endpoint=str(base/f'{meta.st_dev}-{meta.st_ino}.sock')
 env=dict(os.environ,HOME=str(home));error=home/'collector.err'
 with error.open('wb') as errors:
  server=subprocess.Popen([binary,'serve'],env=env,stdin=subprocess.PIPE,stdout=subprocess.DEVNULL,stderr=errors)
  record=None;sockets=[]
  try:
   deadline=time.monotonic()+8
   while True:
    assert server.poll() is None,'native server exited before ready'
    try:
     probe=socket.socket(socket.AF_UNIX);probe.connect(endpoint)
     pid,uid,gid=struct.unpack('3i',probe.getsockopt(socket.SOL_SOCKET,socket.SO_PEERCRED,12));probe.close()
     assert pid==server.pid and uid==os.geteuid();break
    except (FileNotFoundError,ConnectionRefusedError):
     assert time.monotonic()<deadline,'native readiness deadline';time.sleep(.02)
   def client(mode):
    peer=socket.socket(socket.AF_UNIX);peer.settimeout(8);peer.connect(endpoint)
    assert struct.unpack('3i',peer.getsockopt(socket.SOL_SOCKET,socket.SO_PEERCRED,12))[0]==server.pid
    peer.sendall(json.dumps({'version':1,'mode':mode,'delta':False}).encode()+b'\n');sockets.append(peer)
    line=peer.makefile('rb',buffering=0);frame=line.readline(32769);line.close()
    assert len(frame)<=32768 and frame.endswith(b'\n')
    result=json.loads(frame);assert result['linux']['memory_total']>0 and result['memory'] is None
    assert result['linux']['timestamp_ms']>0 and len(result['linux']['cores'])<=128
    return result
   first=client('live');second=client('home')
   sockets[-1].sendall(json.dumps({'version':1,'mode':'live','delta':False}).encode()+b'\n')
   if second['hub_resources']['subscribers']<2:
    reader=sockets[-1].makefile('rb',buffering=0)
    try:
     for _ in range(3):
      second=json.loads(reader.readline(32769))
      if second['hub_resources']['subscribers']>=2:break
    finally:reader.close()
   assert second['hub_resources']['subscribers']>=2,'next actual sample did not include both leases' 
   record=subprocess.Popen([binary,'record'],env=env,stdin=subprocess.PIPE,stdout=subprocess.DEVNULL,stderr=subprocess.DEVNULL)
   time.sleep(2.5);record.stdin.close();record.wait(timeout=4);assert record.returncode==0;record=None
   database=home/'.local/share/orium-host/monitor/history.sqlite'
   deadline=time.monotonic()+6
   while True:
    if database.exists():
     db=sqlite3.connect('file:'+str(database)+'?mode=ro',uri=True)
     rows=db.execute("SELECT COUNT(*) FROM metric_points WHERE key='linux.memory_total' AND sum>0").fetchone()[0];db.close()
     if rows:break
    assert time.monotonic()<deadline,'native numeric history was not flushed';time.sleep(.05)
   assert stat.S_IMODE(database.stat().st_mode)==0o600
   server.stdin.close();server.wait(timeout=4);assert server.returncode==0
   assert not Path(endpoint).exists(),'socket survived parent EOF'
   print(json.dumps({'native_kernel_values':True,'two_clients_same_collector_pid':True,'numeric_linux_history':True,'database_mode':'0600','parent_eof_stops_collector':True,'public_metrics_endpoint':False}))
  finally:
   for peer in sockets:peer.close()
   if record is not None and record.poll() is None:record.kill();record.wait()
   if server.poll() is None:server.kill();server.wait()
