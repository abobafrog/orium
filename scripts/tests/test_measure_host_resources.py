import importlib.util
from pathlib import Path
import unittest
from unittest.mock import patch

SPEC = importlib.util.spec_from_file_location('host_resources', Path(__file__).parents[1] / 'measure-host-resources.py')
MODULE = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(MODULE)


class HostResourceMeasurementTests(unittest.TestCase):
    def test_cpu_time_units_and_long_running_process(self):
        self.assertAlmostEqual(MODULE.cpu_seconds('0:02.04'), 2.04)
        self.assertAlmostEqual(MODULE.cpu_seconds('12:34.50'), 754.5)
        self.assertAlmostEqual(MODULE.cpu_seconds('2:03:04.25'), 7384.25)
        self.assertAlmostEqual(MODULE.cpu_seconds('1-02:03:04.50'), 93784.5)

    def test_invalid_times_cannot_be_published_as_nan_or_bad_units(self):
        for value in ['NaN', '0:nan', '0:inf', '0:60', '-1:00', '1:60:00']:
            with self.subTest(value=value), self.assertRaises((ValueError, OverflowError)):
                MODULE.cpu_seconds(value)

    def test_ps_path_with_spaces_and_birth_time_are_not_misparsed(self):
        row = '123 1 8192 0:02.04 Mon Dec  7 12:34:56 2026 /example/ORIUM Host.app/Contents/MacOS/ZvyazMac\n'
        with patch.object(MODULE, 'command', return_value=row):
            value = MODULE.snapshot({123})[123]
        self.assertEqual(value['rss_kib'], 8192)
        self.assertEqual(value['birth'], 'Mon Dec 7 12:34:56 2026')
        self.assertEqual(value['executable'], '/example/ORIUM Host.app/Contents/MacOS/ZvyazMac')

    def test_descendant_bound_does_not_follow_unbounded_forks(self):
        def children(pid):
            return {pid+1}
        with patch.object(MODULE, 'child_pids', side_effect=children):
            with self.assertRaises(RuntimeError):
                MODULE.process_tree(100)


if __name__ == '__main__':
    unittest.main()
