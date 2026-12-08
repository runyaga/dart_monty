#!/usr/bin/env python3
"""Derive Pages identity from the package and the resolved core package."""
import argparse
import json
import os
from pathlib import Path
import re
import sys

sys.path.insert(0, str(Path(__file__).resolve().parent))
from core_root import core_root

# Release provenance is recorded here because hosted core omits tool/.
RELEASE = {'version': '0.160.0-rc.1', 'upstream': '1.6.0',
           'upstreamCommit': '3f89dcbf82071896efb5e3ded507db4191e8d829'}
UPSTREAM_PIN = Path('tool/upstream-version.json')


def workspace_root(start):
    directory = Path(start).resolve()
    if directory.is_file():
        directory = directory.parent
    package_root = directory
    while True:
        pubspec = directory / 'pubspec.yaml'
        if pubspec.is_file() and re.search(r'^workspace:', pubspec.read_text(), re.M):
            return directory
        if directory.parent == directory:
            return package_root
        directory = directory.parent


def site_metadata(version, core_version, release, pin):
    # Rule: a version with a pre-release segment (text after major.minor.patch- and before any +build) is unpublished, with coreRef "dev" and upstream fields from the pin. Any other version is a published release with the recorded hosted provenance.
    assert core_version == version, f'Resolved core {core_version} does not match package {version}'
    if '-' in version.split('+')[0]:
        return dict(runtime=version, coreVersion=core_version, coreRef='dev',
                    upstream=pin['version'], upstreamCommit=pin['commit'])
    assert core_version == release['version'], f'Update release provenance for core {core_version}'
    assert release['upstream'] == pin['version'], 'Update release upstream version provenance'
    assert release['upstreamCommit'] == pin['commit'], 'Update release upstream commit provenance'
    return dict(runtime=version, coreVersion=core_version, coreRef='hosted',
                upstream=release['upstream'], upstreamCommit=release['upstreamCommit'])


def resolve_upstream_pin(workspace, explicit=None, package_root=None):
    base = Path(package_root) if package_root is not None else Path.cwd()
    if explicit is not None:
        pin_path = Path(explicit)
    elif os.environ.get('DART_MONTY_UPSTREAM_PIN'):
        pin_path = Path(os.environ['DART_MONTY_UPSTREAM_PIN'])
    else:
        for candidate in (base / UPSTREAM_PIN, workspace / UPSTREAM_PIN):
            if candidate.is_file():
                return candidate
        workspace_pins = sorted(
            workspace.glob('packages/*/tool/upstream/upstream-pin.json')
        )
        if len(workspace_pins) == 1:
            return workspace_pins[0]
        pin_path = base / UPSTREAM_PIN
    return pin_path if pin_path.is_absolute() else base / pin_path


def metadata(upstream_pin_path=None):
    version = re.search(r'^version:\s*(\S+)', Path('pubspec.yaml').read_text(), re.M)[1]
    workspace = workspace_root(Path.cwd())
    directory = core_root(workspace / '.dart_tool' / 'package_config.json')
    assert directory is not None, 'dart_monty is not resolved in the workspace'
    core_version = re.search(r'^version:\s*(\S+)', (directory / 'pubspec.yaml').read_text(), re.M)[1]
    pin_path = resolve_upstream_pin(workspace, upstream_pin_path)
    pin = json.loads(pin_path.read_text())
    import yaml
    lock = yaml.safe_load((workspace / 'pubspec.lock').read_text())
    resolved = lock['packages'].get('dart_monty')
    if resolved is not None:
        assert resolved['source'] in ('hosted', 'path'), resolved
        assert resolved['version'] == core_version, resolved
    return site_metadata(version, core_version, RELEASE, pin)



def check_documentation(docs, banner):
    """Check the version source link and the metadata-backed demo banner."""
    assert re.search(r'\[?`?pubspec\.yaml`?\]?\([^)]*/pubspec\.yaml\)', docs), 'docs/README.md: missing pubspec.yaml link'
    assert 'build-meta.json' in banner, 'site.js: missing metadata source'
    for field in ('runtime', 'coreVersion', 'coreRef', 'upstream'):
        assert '${meta.' + field + '}' in banner, f'site.js: missing {field} in version banner'


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument('--check', action='store_true')
    parser.add_argument('--upstream-pin', type=Path)
    args = parser.parse_args()
    showcase = Path('example/web/bin/ladder_showcase.dart').read_text()
    tiers = re.search(r'\b_tiers\s*=\s*\[(.*?)\n\];', showcase, re.S)
    if tiers is None:
        raise SystemExit('ladder_showcase.dart: no _tiers list')
    tier_files = re.findall(r"file: '([^']+\.json)'", tiers[1])
    tier_manifest = Path('example/web/web/ladder-manifest.json')
    if args.check:
        assert json.loads(tier_manifest.read_text()) == tier_files
    else:
        tier_manifest.write_text(json.dumps(tier_files, indent=2) + '\n')
    target = Path('example/web/web/build-meta.json')
    expected = metadata(args.upstream_pin)
    if args.check:
        assert json.loads(target.read_text()) == expected, 'Stale build-meta.json'
    else:
        target.write_text(json.dumps(expected, indent=2) + '\n')
    check_documentation(Path('docs/README.md').read_text(),
                        Path('example/web/web/site.js').read_text())
    examples = json.loads(Path('example/web/web/examples.json').read_text())
    ids = [e['id'] for e in examples]
    assert len(ids) == len(set(ids)) and ids
    for e in examples:
        assert all(k in e for k in ('code', 'setup', 'expected', 'pages'))
        assert not re.search(r'\bdel\b|globals\(', e['code'])
        for page in e['pages']:
            assert (Path('example/web/web') / (page + '.html')).exists()
    for page in Path('example/web/web').glob('*.html'):
        if page.stem not in ('visualizer', 'async_matrix', 'ladder'):
            markup = re.sub(r'<script\b[^>]*>.*?</script>|<!--.*?-->', '', page.read_text(), flags=re.S | re.I)
            options = re.findall(r'<option value="([^"]+)">', markup)
            assert options == [e['id'] for e in examples if page.stem in e['pages'] and e['setup'] != 'bridge-walkthrough'], f'{page}: catalog/selector drift'

        text = page.read_text()
        assert 'site.js' in text and 'site.css' in text, f'{page}: missing shared presentation'
        assert not re.search(r'__[A-Z][A-Z_]+__|Monty\.exec|MontyRepl|createPlatformMonty|lib/src/repl/', text), page
    print(f"PASS — metadata {expected}; {sum(not e.get('legacy', False) for e in examples)} exact-output examples; {sum(e.get('legacy', False) for e in examples)} restored walkthrough examples")


if __name__ == '__main__':
    main()
