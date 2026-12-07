import importlib.util
from pathlib import Path
import struct
import tempfile
import unittest
import zipfile

spec=importlib.util.spec_from_file_location('package_windows',Path(__file__).resolve().parents[1]/'scripts/package-windows-host.py')
module=importlib.util.module_from_spec(spec);spec.loader.exec_module(module)

class Packaging(unittest.TestCase):
    def test_refuses_non_windows_wrong_arch_and_existing_output(self):
        with tempfile.TemporaryDirectory() as folder:
            root=Path(folder);source=root/'source';output=root/'package.zip'
            source.write_bytes(b'not windows');self.assertRaises(ValueError,module.package,source,output,third_party_notices=b"Test-only license fixture");self.assertFalse(output.exists())
            fixture=bytearray(1024);fixture[:2]=b'MZ';struct.pack_into('<I',fixture,0x3c,128);fixture[128:132]=b'PE\0\0';struct.pack_into('<H',fixture,132,0x8664);struct.pack_into('<H',fixture,152,0x20b);source.write_bytes(fixture)
            result=module.package(source,output,third_party_notices=b"Test-only license fixture");self.assertFalse(result['windows_runtime_verified'])
            with zipfile.ZipFile(output) as package:self.assertEqual(set(package.namelist()),{'orium-host.exe','INSTALL.txt','SHA256SUMS.txt','LICENSE.txt','THIRD-PARTY-NOTICES.txt'})
            self.assertRaises(FileExistsError,module.package,source,output,third_party_notices=b"Test-only license fixture")
            struct.pack_into('<H',fixture,132,0x14c);self.assertRaises(ValueError,module.validate_binary,fixture)

if __name__=='__main__':unittest.main()
