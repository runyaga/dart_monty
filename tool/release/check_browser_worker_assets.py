#!/usr/bin/env python3
"""Checks browser workers in a pub archive and optional release assets."""
import argparse
import hashlib
from pathlib import Path, PurePosixPath
import re
import subprocess
import tarfile
import tempfile

ROOT = Path(__file__).resolve().parents[2]
WORKERS = ('dart_monty_worker.js', 'dart_monty_worker.wasm')
MEMBERS = tuple('lib/assets/' + name for name in WORKERS)


def archive_members(archive):
    found = {}
    with tarfile.open(archive, 'r:gz') as published:
        for item in published.getmembers():
            name = item.name.removeprefix('./')
            path = PurePosixPath(name)
            if path.is_absolute() or any(part in ('', '.', '..') for part in path.parts):
                raise ValueError('unsafe archive member')
            if name not in MEMBERS:
                continue
            if name in found or not item.isfile():
                raise ValueError('duplicate or nonregular browser worker')
            stream = published.extractfile(item)
            if stream is None:
                raise ValueError('unreadable browser worker')
            found[name] = stream.read()
    if set(found) != set(MEMBERS):
        raise ValueError('publish archive omits a browser worker')
    return found


def release_bytes(assets):
    lines = (assets / 'browser-worker-sha256.txt').read_text().splitlines()
    expected = {name: None for name in WORKERS}
    for line in lines:
        match = re.fullmatch(r'([0-9a-f]{64})  (dart_monty_worker\.(?:js|wasm))', line)
        if not match or match[2] not in expected or expected[match[2]] is not None:
            raise ValueError('malformed browser checksum list')
        expected[match[2]] = match[1]
    if any(value is None for value in expected.values()):
        raise ValueError('browser checksum list must name both workers exactly once')
    result = {}
    for name, digest in expected.items():
        blob = (assets / name).read_bytes()
        if hashlib.sha256(blob).hexdigest() != digest:
            raise ValueError('browser checksum mismatch')
        result[name] = blob
    return result


def create_archive(package):
    temporary = tempfile.TemporaryDirectory(prefix='browser_worker_assets_')
    archive = Path(temporary.name) / 'package.tar.gz'
    result = subprocess.run(
        ['dart', 'pub', 'publish', '--skip-validation',
         f'--to-archive={archive}'], cwd=package, capture_output=True,
        text=True, timeout=60)
    if result.returncode:
        temporary.cleanup()
        raise RuntimeError('pub could not create the publish archive')
    return temporary, archive


def check(package, assets=None, archive=None):
    """Returns failure unless archive, checkout and served files agree."""
    temporary = None
    try:
        if archive is None:
            temporary, archive = create_archive(package)
        archived = archive_members(archive)
        committed = {name: (package / 'lib/assets' / name).read_bytes()
                     for name in WORKERS}
        archived_workers = {PurePosixPath(name).name: blob
                            for name, blob in archived.items()}
        if assets is not None:
            served = release_bytes(assets)
            if served != committed or archived_workers != committed:
                raise ValueError('served, committed and archived browser bytes differ')
        elif archived_workers != committed:
            raise ValueError('archived browser bytes differ from the checkout')
        for name in WORKERS:
            print(f'PASS: {name} ({len(committed[name])} bytes)')
        print(f'PASS: publish archive {archive.stat().st_size} bytes')
        return 0
    except (OSError, RuntimeError, subprocess.TimeoutExpired, tarfile.TarError,
            ValueError) as error:
        print(f'FAIL: browser worker archive check: {error}')
        return 1
    finally:
        if temporary is not None:
            temporary.cleanup()


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--assets', type=Path)
    parser.add_argument('--archive', type=Path)
    args = parser.parse_args()
    raise SystemExit(check(ROOT, args.assets, args.archive))
