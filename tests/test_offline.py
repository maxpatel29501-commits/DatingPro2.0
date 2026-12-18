import importlib.util
import os
import tempfile
import unittest
from pathlib import Path
from unittest.mock import patch
import zipfile

ROOT = Path(__file__).resolve().parents[1]

def load(name, relative):
    spec = importlib.util.spec_from_file_location(name, ROOT / relative)
    mod = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(mod)
    return mod

support = load('session_support', 'scripts/session_support.py')
server = load('datingpro_server', 'mcp-server/server.py')

class OfflineTests(unittest.TestCase):
    def test_weighted_evaluation(self):
        data = {'categories': {k: {'score': 75, 'quality': 2} for k in 'ABCDE'}}
        self.assertEqual(support.evaluate(data)['action'], 'Priority Like')
        data['categories']['B'] = data['categories']['C'] = data['categories']['D'] = None
        self.assertEqual(support.evaluate(data)['score'], 'Insufficient information')

    def test_hard_gate(self):
        self.assertEqual(support.evaluate({'hard_gate': True})['action'], 'Skip')

    def test_comment_validation(self):
        self.assertTrue(support.valid_comment('What a fun idea!'))
        self.assertFalse(support.valid_comment('bad  spacing'))
        self.assertFalse(server._valid_comment('bad; command'))

    def test_age_settings(self):
        with patch.dict(os.environ, {'DATINGPRO_MIN_AGE':'30','DATINGPRO_MAX_AGE':'40'}):
            self.assertTrue(server._eligible_age(35))
            self.assertFalse(server._eligible_age(18))
            self.assertFalse(server._eligible_age(None))
        with patch.dict(os.environ, {}, clear=True):
            self.assertFalse(server._eligible_age(35))

    def test_no_device_without_config(self):
        with patch.object(server, 'ADB', ''), patch.object(server, 'DEVICE', ''), patch.object(server.subprocess, 'run') as run:
            with self.assertRaises(RuntimeError):
                server._adb('get-state')
            run.assert_not_called()

    def test_auto_opt_in(self):
        with patch.dict(os.environ, {}, clear=True), patch.object(server, '_powershell') as run:
            self.assertIn('BLOCKED', server.start_project(automatic=True))
            run.assert_not_called()

    def test_scan_binding(self):
        good = '''[0,0][1,1] | Skip Example
[0,0][1,1] | Age
[0,0][1,1] | 35
[0,0][1,1] | Prompt: Favorite hobby? Answer: Reading.
Combined scan finished.
RETURN_TOP_LABELS_JSON: ["Skip Example", "Prompt: Favorite hobby? Answer: Reading."]'''
        self.assertEqual(server._scan_record(good)[:2], ('Example', 35))
        with self.assertRaises(RuntimeError):
            server._scan_record(good.replace('["Skip Example"', '["Skip Different"'))

    def test_document_output(self):
        with tempfile.TemporaryDirectory() as tmp:
            path = Path(tmp) / 'synthetic.docx'
            support.docx(path, [])
            with zipfile.ZipFile(path) as z:
                self.assertIn('word/document.xml', z.namelist())

if __name__ == '__main__':
    unittest.main()
