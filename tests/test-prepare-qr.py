import importlib.util
import os
import tempfile
import unittest
from pathlib import Path

spec=importlib.util.spec_from_file_location('prepare_qr',Path(__file__).resolve().parents[1]/'scripts/prepare-qr-invitation.py')
module=importlib.util.module_from_spec(spec);spec.loader.exec_module(module)
class PreparationTests(unittest.TestCase):
    def test_expiry_roles_distinct_routes_and_private_inputs(self):
        temporary=dict(route='a'*32,mac_token='b'*64,phone_token='c'*64,expires_at=1100)
        permanent=dict(route='d'*32,mac_token='e'*64,phone_token='f'*64,expires_at=2000)
        args=[temporary,permanent,'wss://relay.example.com','owner','SHA256:'+'A'*43,[8000],1000]
        result=module.prepare(*args)
        self.assertNotIn('private_key',result['connection'])
        for replacement in [dict(temporary,expires_at=None),dict(temporary,expires_at=1000),dict(temporary,expires_at=1301),dict(temporary,route=permanent['route'])]:
            with self.assertRaises(ValueError):module.prepare(replacement,*args[1:])
        with tempfile.TemporaryDirectory() as folder:
            path=Path(folder)/'route.json'
            import json
            path.write_text(json.dumps(temporary));path.chmod(0o600)
            self.assertEqual(module.private_json(path),temporary)
            path.chmod(0o644)
            with self.assertRaises(ValueError):module.private_json(path)
            path.chmod(0o600);link=Path(folder)/'link';link.symlink_to(path)
            with self.assertRaises(OSError):module.private_json(link)
if __name__=='__main__':unittest.main()
