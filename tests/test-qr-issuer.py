import importlib.util,json,os,tempfile,unittest
from pathlib import Path
spec=importlib.util.spec_from_file_location('issuer',Path(__file__).resolve().parents[1]/'scripts/qr-issuer.py');issuer=importlib.util.module_from_spec(spec);spec.loader.exec_module(issuer)
class FakeBackend:
 def __init__(self):self.created=[];self.revoked=[];self.now=1000
 def issue(self,ttl):
  route=f'{len(self.created)+1:032x}';self.created.append(route)
  return {'route':route,'mac_token':'a'*64,'phone_token':'b'*64,'expires_at':self.now+ttl}
 def revoke(self,route):self.revoked.append(route)
class Tests(unittest.TestCase):
 def test_scope_commit_cancel_and_limits(self):
  with tempfile.TemporaryDirectory() as name:
   root=Path(name);backend=FakeBackend();api=issuer.Issuer(root,backend)
   first=api.apply({'version':1,'action':'issue'},1000)
   with self.assertRaises(ValueError):api.apply({'version':1,'action':'issue'},1001)
   with self.assertRaises(ValueError):api.apply({'version':1,'action':'commit','reservation':'f'*32},1001)
   api.apply({'version':1,'action':'commit','reservation':first['reservation']},1001)
   for now in [1031,1062]:backend.now=now;api.apply({'version':1,'action':'issue'},now)
   with self.assertRaises(ValueError):api.apply({'version':1,'action':'issue'},1093)
   api.apply({'version':1,'action':'cancel','reservation':first['reservation']},1093)
   self.assertEqual(set(backend.revoked),set([first['temporary']['route'],first['permanent']['route']]))
   self.assertEqual((root/'state.json').stat().st_mode&0o777,0o600)
 def test_expired_pending_is_revoked_never_committed(self):
  with tempfile.TemporaryDirectory() as name:
   backend=FakeBackend();api=issuer.Issuer(Path(name),backend);first=api.apply({'version':1,'action':'issue'},1000)
   with self.assertRaises(ValueError):api.apply({'version':1,'action':'commit','reservation':first['reservation']},1301)
   self.assertEqual(set(backend.revoked),{first['temporary']['route'],first['permanent']['route']})
   self.assertEqual(issuer.load(Path(name)/'state.json')['records'],[])
 def test_invalid_requests_cannot_choose_paths_ttl_commands_or_other_scope(self):
  for value in [{'version':1,'action':'issue','ttl':99999999},{'version':1,'action':'shell'},{'version':1,'action':'cancel','reservation':'../other'},{'version':1,'action':'issue','container':'site'},[],None]:
   with self.assertRaises(ValueError):issuer.request(value)
 def test_private_state_is_required(self):
  with tempfile.TemporaryDirectory() as name:
   path=Path(name)/'state.json';path.write_text('{}');path.chmod(0o644)
   with self.assertRaises(ValueError):issuer.load(path)
 def test_backend_route_requires_distinct_role_credentials_and_actual_ttl(self):
  good={'route':'c'*32,'mac_token':'a'*64,'phone_token':'b'*64,'expires_at':1300};issuer.validate_route(good,300,1000)
  for patch in [{'phone_token':'a'*64},{'expires_at':1301},{'expires_at':1000},{'route':'../route'}]:
   with self.assertRaises(ValueError):issuer.validate_route(dict(good,**patch),300,1000)
if __name__=='__main__':unittest.main()
