#!/usr/bin/env python3
"""Check the public package's contributor entrypoints."""
import json
from pathlib import Path
import re
import subprocess
import unittest

ALLOWED_DEPENDENCIES = frozenset({
    'code_assets', 'collection', 'crypto', 'ffi', 'fixnum', 'hooks', 'meta',
    'path', 'protobuf',
})
ALLOWED_DEV_DEPENDENCIES = frozenset({
    'analyzer', 'coverage', 'test', 'very_good_analysis', 'vm_service',
})


class PublicInputs(unittest.TestCase):
    def test_standalone_manifest(self):
        text = Path('pubspec.yaml').read_text()
        self.assertNotIn('resolution: workspace', text)
        self.assertNotRegex(text, r'(?m)^dependency_overrides\s*:')
        result = subprocess.run(
            ['dart', 'pub', 'deps', '--json'], check=True,
            capture_output=True, text=True)
        packages = json.loads(result.stdout).get('packages')
        self.assertIsInstance(packages, list)
        for package in packages:
            kind = package.get('kind')
            if kind == 'direct':
                self.assertIn(package.get('name'), ALLOWED_DEPENDENCIES)
                self.assertEqual(package.get('source'), 'hosted', package.get('name'))
            elif kind == 'dev':
                self.assertIn(package.get('name'), ALLOWED_DEV_DEPENDENCIES)
                self.assertEqual(package.get('source'), 'hosted', package.get('name'))

    def test_repository_provenance_stays_out_of_pub(self):
        self.assertIn('/release-source.json', Path('.pubignore').read_text().splitlines())

if __name__ == '__main__':
    unittest.main()
