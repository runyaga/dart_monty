#!/usr/bin/env python3
"""Bundles verified release hashes and checks pub's generated archive."""
import argparse
import json
from pathlib import Path
import re
import subprocess
import tarfile
import tempfile

ROOT = Path(__file__).resolve().parents[1]
PACKAGE = ROOT
BUNDLE = Path('lib/src/transport/worker/worker_manifest_data.dart')
DECLARATION = re.compile(r"const workerManifestJson\s*=\s*r?'(?:\\.|[^'\\])*';")


def verify(manifest, assets, tag):
    """Uses the hook's release verifier for every target and both artifacts."""
    subprocess.run(
        ['dart', 'run', 'tool/worker_release.dart', 'verify',
         '--manifest', str(manifest), '--assets', str(assets), '--tag', tag],
        cwd=PACKAGE, check=True)


def prepare(package, manifest, assets, tag, dry_run=False):
    """Writes only verified hashes and requires pub to archive the written file."""
    pattern = r'v[0-9]+\.[0-9]+\.[0-9]+' + (r'(-rc\.[1-9][0-9]*)?' if dry_run else '')
    if not re.fullmatch(pattern, tag):
        raise ValueError('a stable release tag is required')
    version = re.search(r'^version: (\S+)\s*$',
                        (package / 'pubspec.yaml').read_text(), re.M)
    if not version or version[1] != tag[1:]:
        raise ValueError('package version does not match the release tag')
    verify(manifest, assets, tag)
    # JSON escapes apostrophes so the raw Dart string has no closing delimiter.
    payload = json.dumps(json.loads(manifest.read_text()), separators=(',', ':'),
                         ensure_ascii=True).replace("'", r'\u0027')
    bundle = package / BUNDLE
    source = bundle.read_text()
    if len(DECLARATION.findall(source)) != 1:
        raise ValueError('expected exactly one bundled manifest declaration')
    generated = DECLARATION.sub(
        lambda _: f"const workerManifestJson = r'{payload}';", source)
    bundle.write_text(generated)
    with tempfile.TemporaryDirectory(prefix='worker-publish-') as directory:
        temporary = Path(directory)
        # Read back the embedded JSON and verify the archives against those hashes.
        written = DECLARATION.search(bundle.read_text())[0]
        embedded = written.split("r'", 1)[1][:-2]
        bundled_manifest = temporary / 'worker-manifest.json'
        bundled_manifest.write_text(embedded)
        verify(bundled_manifest, assets, tag)
        archive = temporary / 'package.tar.gz'
        subprocess.run(
            ['dart', 'pub', 'publish', '--skip-validation',
             f'--to-archive={archive}'], cwd=package, check=True,
            stdout=subprocess.DEVNULL)
        with tarfile.open(archive) as published:
            member = next((entry for entry in published.getmembers()
                           if entry.name.removeprefix('./') == BUNDLE.as_posix()
                           and entry.isfile()), None)
            if member is None:
                raise ValueError('publish archive omits the bundled manifest')
            if published.extractfile(member).read() != bundle.read_bytes():
                raise ValueError('publish archive differs from the bundled manifest')
    print(f'PASS: {tag} verified hashes embedded in the pub archive')


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--manifest', required=True, type=Path)
    parser.add_argument('--assets', required=True, type=Path)
    parser.add_argument('--tag', required=True)
    parser.add_argument('--dry-run', action='store_true', help='Allow RC package preparation without publication')
    args = parser.parse_args()
    prepare(PACKAGE, args.manifest.resolve(), args.assets.resolve(), args.tag, args.dry_run)
