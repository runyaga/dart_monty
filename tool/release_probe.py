#!/usr/bin/env python3
"""Validate public release state without private certification inputs."""
import argparse
import hashlib
import os
import json
from pathlib import Path
import re
import subprocess
import shutil
import sys
import tarfile
import tempfile
import uuid
import urllib.error
import urllib.request
import urllib.parse
from html.parser import HTMLParser

REPOSITORY = 'runyaga/dart_monty'
ROOT = Path(__file__).resolve().parents[1]
HEX40 = re.compile(r'[0-9a-f]{40}')
STABLE = re.compile(r'v([0-9]+)\.([0-9]+)\.([0-9]+)')
RELEASE_TAG = re.compile(r'v[0-9]+\.[0-9]+\.[0-9]+(?:-rc\.[1-9][0-9]*)?')


# iOS targets publish only the in-process library.
IOS_TARGETS = ('ios-arm64', 'ios-arm64-simulator', 'ios-x64-simulator')

def validate_provenance(value):
    if (not isinstance(value, dict) or value.get('schema') != 1 or
            not isinstance(value.get('source_commit'), str) or
            not HEX40.fullmatch(value['source_commit'])):
        raise ValueError('invalid public provenance')
    return value


def validate_tag(tag, version):
    if not RELEASE_TAG.fullmatch(tag) or tag[1:] != version:
        raise ValueError('tag and package version differ')
    return True


def require_toolchain_lanes(jobs):
    names = {job.get('name', '') for job in jobs if job.get('conclusion') == 'success'}
    for lane in ('linux-x64', 'linux-arm64', 'macos-arm64', 'windows-x64', 'browsers'):
        pattern = r'^toolchain \(' + re.escape(lane) + r'(?:,|\))'
        if not any(re.search(pattern, name) for name in names):
            raise ValueError('public runner workflow is missing a required lane')


def validate_runs(runs, sha, required):
    if not HEX40.fullmatch(sha):
        raise ValueError('a full commit SHA is required')
    matches = [run for run in runs if run.get('head_sha') == sha]
    if not matches:
        raise ValueError('no public run matches the requested commit')
    completed = {}
    for run in matches:
        for job in run.get('jobs', []):
            name = job.get('name')
            if job.get('conclusion') == 'success' and name:
                completed[name] = job
    missing = set(required) - set(completed)
    if missing:
        raise ValueError('missing successful public jobs: ' + ', '.join(sorted(missing)))
    return True


def validate_consumer_receipts(receipts, *, run_id, head_sha, probe_id, version, platforms):
    indexed = {}
    for receipt in receipts:
        if not isinstance(receipt, dict):
            raise ValueError('invalid consumer receipt')
        platform = receipt.get('platform')
        if platform in indexed:
            raise ValueError('duplicate consumer receipt')
        if (receipt.get('schema') != 1 or receipt.get('run_id') != run_id or
                receipt.get('head_sha') != head_sha or receipt.get('probe_id') != probe_id or
                receipt.get('version') != version or receipt.get('python_result') != '1024' or
                receipt.get('resolution') != 'hosted' or receipt.get('local_paths') or
                receipt.get('worker_override') or receipt.get('mirror_override')):
            raise ValueError('consumer receipt does not match the public probe')
        indexed[platform] = receipt
    if set(indexed) != set(platforms):
        raise ValueError('consumer receipts do not cover the requested platforms')
    for platform in ('chrome', 'firefox'):
        receipt = indexed.get(platform)
        if receipt and set(receipt.get('compilers', [])) != {'dart2js', 'dart2wasm'}:
            raise ValueError('browser consumer receipt lacks both compilers')
    return True


def validate_legacy_entries(entries, downloads):
    if not isinstance(entries, list) or not entries:
        raise ValueError('legacy receipt must contain URL entries')
    expected = {}
    for entry in entries:
        if (not isinstance(entry, dict) or set(entry) != {'url', 'bytes', 'sha256'} or
                not isinstance(entry['url'], str) or not entry['url'].startswith('https://') or
                entry['url'] in expected or not isinstance(entry['bytes'], int) or
                not re.fullmatch(r'[0-9a-f]{64}', str(entry['sha256']))):
            raise ValueError('invalid or duplicate legacy receipt entry')
        expected[entry['url']] = entry
    if set(downloads) != set(expected):
        raise ValueError('legacy downloads do not match receipt URLs')
    for url, blob in downloads.items():
        item = expected[url]
        if len(blob) != item['bytes'] or hashlib.sha256(blob).hexdigest() != item['sha256']:
            raise ValueError('legacy asset bytes differ from receipt')
    return True


def protects_release_tags(item):
    if not isinstance(item, dict) or item.get('target') != 'tag' or item.get('enforcement') != 'active':
        return False
    names = item.get('conditions', {}).get('ref_name', {})
    includes = names.get('include', [])
    # These patterns cover stable and rc release tags, with no exclusions.
    if names.get('exclude') != [] or not any(pattern in includes for pattern in ('refs/tags/v*', 'refs/tags/*', '~ALL')):
        return False
    return any(rule.get('type') == 'creation' for rule in item.get('rules', []))


def validate_settings(settings, receipt):
    if (not isinstance(receipt, dict) or receipt.get('schema') != 1 or
            receipt.get('package') != 'dart_monty' or receipt.get('repository') != REPOSITORY or
            receipt.get('owner_verified') is not True or
            receipt.get('identity') != 'stable-tag-oidc'):
        raise ValueError('owner settings receipt is not verified')
    reviews = settings.get('reviews') if isinstance(settings, dict) else None
    rules = settings.get('tag_restrictions') if isinstance(settings, dict) else None
    environment = settings.get('pages_environment') if isinstance(settings, dict) else None
    if (not isinstance(reviews, dict) or type(reviews.get('required_approving_review_count')) is not int
            or reviews.get('required_approving_review_count', -1) < 0):
        raise ValueError('required pull request reviews are unavailable')
    if settings.get('no_force_push') is not True or settings.get('squash') is not True:
        raise ValueError('force-push prohibition or squash merging is disabled')
    if not isinstance(rules, list) or not any(protects_release_tags(item) for item in rules):
        raise ValueError('release tag restrictions are unavailable')
    if not isinstance(environment, dict) or environment.get('name') != 'github-pages':
        raise ValueError('the Pages deployment environment is unavailable')
    return True


def request_bytes(url, opener=urllib.request.urlopen):
    host = urllib.parse.urlsplit(url).netloc
    accept = 'application/vnd.github+json' if host == 'api.github.com' else (
        'application/vnd.pub.v2+json' if host == 'pub.dev' else '*/*')
    headers = {'Accept': accept, 'User-Agent': 'dart-monty-release-probe'}
    token = os.environ.get('GH_TOKEN') or os.environ.get('GITHUB_TOKEN')
    if token and host == 'api.github.com':
        headers['Authorization'] = 'Bearer ' + token
    request = urllib.request.Request(url, headers=headers)
    with opener(request, timeout=30) as response:
        return response.read()


def request_json(url, opener=urllib.request.urlopen):
    return json.loads(request_bytes(url, opener))


def github(path, opener=urllib.request.urlopen):
    return request_json('https://api.github.com/repos/' + REPOSITORY + path, opener)


def github_items(path, opener, key=None):
    result = []
    separator = '&' if '?' in path else '?'
    page = 1
    while True:
        response = github(path + separator + f'per_page=100&page={page}', opener)
        rows = (response.get(key) if isinstance(response, dict) else None) if key else response
        if not isinstance(rows, list):
            raise ValueError('GitHub collection response is unavailable')
        result.extend(rows)
        if len(rows) < 100:
            return result
        page += 1


def release_asset_map(tag, opener):
    release = github('/releases/tags/' + tag, opener)
    if release.get('draft') is not False or release.get('tag_name') != tag:
        raise ValueError('tag release is missing, draft or mismatched')
    assets = release.get('assets')
    if not isinstance(assets, list):
        raise ValueError('release assets are unavailable')
    found = {}
    for asset in assets:
        name = asset.get('name')
        if not name or name in found:
            raise ValueError('release contains missing or duplicate asset names')
        found[name] = asset
    return release, found


def checked_browser_assets(assets, opener):
    required = {'dart_monty_worker.js', 'dart_monty_worker.wasm',
                'browser-worker-sha256.txt'}
    if not required.issubset(assets):
        raise ValueError('release omits browser worker assets')
    blobs = {name: request_bytes(assets[name]['browser_download_url'], opener)
             for name in ('dart_monty_worker.js', 'dart_monty_worker.wasm')}
    checksums = request_bytes(assets['browser-worker-sha256.txt']['browser_download_url'], opener).decode()
    expected = {}
    for line in checksums.splitlines():
        match = re.fullmatch(r'([0-9a-f]{64})  (dart_monty_worker\.(?:js|wasm))', line)
        if not match or match[2] in expected:
            raise ValueError('malformed browser checksum list')
        expected[match[2]] = match[1]
    if set(expected) != set(blobs) or any(hashlib.sha256(blob).hexdigest() != expected[name]
                                           for name, blob in blobs.items()):
        raise ValueError('served browser assets differ from their checksum list')
    return blobs


def checked_demo_asset(tag, assets, opener):
    sha_name = f'demo-site-{tag}.tar.gz.sha256'
    if sha_name not in assets:
        raise ValueError('release omits demo site archive or checksum')
    checksum_lines = [line.strip() for line in request_bytes(
        assets[sha_name]['browser_download_url'], opener).decode('utf-8').splitlines() if line.strip()]
    if len(checksum_lines) != 1:
        raise ValueError('malformed demo archive checksum list')
    pattern = r'([0-9a-f]{64})  (demo-site-' + re.escape(tag) + r'(?:-[0-9a-f]{12})?\.tar\.gz)'
    match = re.fullmatch(pattern, checksum_lines[0])
    if not match:
        raise ValueError('malformed demo archive checksum list')
    tar_name = match[2]
    if tar_name not in assets:
        raise ValueError('release omits demo site archive or checksum')
    tarball = request_bytes(assets[tar_name]['browser_download_url'], opener)
    if hashlib.sha256(tarball).hexdigest() != match[1]:
        raise ValueError('served demo archive differs from its checksum')
    return tar_name, tarball, archive_files(tarball)


def verify_native_release(tag, assets, directory, opener, runner=subprocess.run):
    targets = ('linux-x64', 'linux-arm64', 'macos-arm64', 'windows-x64')
    required = {'worker-manifest.json'} | {
        f'{prefix}-{target}.gz' for target in targets
        for prefix in ('dart_monty_worker', 'dart_monty_worker_library')} | {
        f'dart_monty_worker_library-{target}.gz' for target in IOS_TARGETS}
    if not required.issubset(assets):
        raise ValueError('release omits one or more native archives')
    for name in required:
        (directory / name).write_bytes(request_bytes(assets[name]['browser_download_url'], opener))
    manifest = directory / 'worker-manifest.json'
    runner(['dart', 'run', 'tool/worker_release.dart', 'verify',
                    '--manifest', str(manifest), '--assets', str(directory), '--tag', tag],
                   cwd=ROOT, check=True, capture_output=True, text=True)
    return json.loads(manifest.read_text())


def archive_files(blob):
    with tempfile.TemporaryDirectory(prefix='release-probe-') as directory:
        path = Path(directory) / 'package.tar.gz'; path.write_bytes(blob)
        result = {}
        seen = set()
        with tarfile.open(path, 'r:gz') as archive:
            for member in archive.getmembers():
                raw = member.name
                if '\\' in raw:
                    raise ValueError('package archive contains an unsafe path')
                if member.isdir() and raw in ('.', './'):
                    continue
                stripped = raw.removeprefix('./').rstrip('/') if member.isdir() else raw.removeprefix('./')
                parts = stripped.split('/')
                if not stripped or raw.startswith('/') or any(part in ('', '.', '..') for part in parts):
                    raise ValueError('package archive contains an unsafe or non-canonical path')
                name = '/'.join(parts)
                if name in seen:
                    raise ValueError('package archive contains duplicate members')
                seen.add(name)
                if member.isfile():
                    stream = archive.extractfile(member)
                    if stream is None: raise ValueError('package archive member cannot be read')
                    result[name] = stream.read()
                elif not member.isdir():
                    raise ValueError('package archive contains a nonregular member')
        return result


class SourceLinks(HTMLParser):
    def __init__(self):
        super().__init__()
        self.links = []

    def handle_starttag(self, tag, attrs):
        if tag == 'a':
            self.links.extend(value for key, value in attrs if key == 'href' and value)


def validate_documentation_sources(markup, opener, tag):
    parser = SourceLinks()
    parser.feed(markup)
    if any('/blob/main/' in url or ('raw.githubusercontent.com/' + REPOSITORY + '/main/') in url
           for url in parser.links):
        raise ValueError('documentation retains main-branch source links')
    prefix = 'https://github.com/' + REPOSITORY + '/blob/' + tag + '/'
    sources = {url for url in parser.links if url.startswith(prefix)}
    if not sources:
        raise ValueError('documentation has no release-tag source links')
    for url in sources:
        parsed = urllib.parse.urlsplit(url)
        path = urllib.parse.unquote(parsed.path.split('/blob/' + tag + '/', 1)[1])
        if not path or path.startswith('/') or '..' in path.split('/') or parsed.query:
            raise ValueError('invalid documentation source path')
        raw = request_bytes('https://raw.githubusercontent.com/' + REPOSITORY + '/' + tag + '/' +
                            urllib.parse.quote(path, safe='/'), opener)
        if not raw:
            raise ValueError('documentation source file is empty')
        if parsed.fragment:
            match = re.fullmatch(r'L([1-9][0-9]*)(?:-L([1-9][0-9]*))?', parsed.fragment)
            if not match or max(int(value) for value in match.groups() if value) > len(raw.decode().splitlines()):
                raise ValueError('documentation source line is missing')


def browser_executable(browser):
    candidates = {
        'chrome': ('google-chrome-stable', 'google-chrome', 'chromium', 'chromium-browser',
                   '/Applications/Google Chrome.app/Contents/MacOS/Google Chrome',
                   '/Applications/Chromium.app/Contents/MacOS/Chromium'),
        'firefox': ('firefox', 'firefox-esr', '/Applications/Firefox.app/Contents/MacOS/firefox'),
    }
    override = os.environ.get(browser.upper() + '_EXECUTABLE')
    for value in (override,) if override else candidates[browser]:
        executable = shutil.which(value)
        if executable:
            return executable
    raise ValueError('missing browser executable: ' + browser)



def provenance():
    value = validate_provenance(json.loads((ROOT / 'release-source.json').read_text()))
    print(json.dumps(value, sort_keys=True))


def tool_version(command, runner):
    result = runner(command, capture_output=True, text=True)
    value = '\n'.join(part.strip() for part in (result.stdout, result.stderr) if part.strip())
    if result.returncode or not value:
        raise ValueError('tool version is unavailable: ' + command[0])
    return value


def consumer_cell(version, platform, output, runner=subprocess.run):
    if not STABLE.fullmatch('v' + version): raise ValueError('stable hosted version required')
    probe_id = os.environ.get('PROBE_ID', '')
    if not re.fullmatch(r'[0-9a-f]{32}', probe_id):
        raise ValueError('a hexadecimal consumer probe id is required')
    allowed = {'linux-x64', 'linux-arm64', 'macos-arm64', 'windows-x64', 'chrome', 'firefox'}
    if platform not in allowed: raise ValueError('unsupported consumer platform')
    with tempfile.TemporaryDirectory(prefix='dart-monty-consumer-') as temporary:
        package = Path(temporary) / 'consumer'
        package.mkdir()
        (package / 'test').mkdir()
        (package / 'pubspec.yaml').write_text(
            'name: dart_monty_consumer_probe\n'
            'environment:\n  sdk: ">=3.5.0 <4.0.0"\n'
            'dependencies:\n  dart_monty: ' + version + '\n'
            'dev_dependencies:\n  test: ^1.25.0\n')
        (package / 'test' / 'consumer_test.dart').write_text("""import 'package:dart_monty/dart_monty.dart';
import 'package:test/test.dart';

void main() {
  test('hosted worker returns the expected Python value', () async {
    await Monty.withPool((pool) => pool.withSession((session) async {
      expect(await session.feedRun('2 ** 10'), const MontyInt(1024));
    }));
  });
}
""")
        cache = Path(temporary) / 'pub-cache'
        env = dict(os.environ)
        for key in list(env):
            if 'WORKER' in key.upper() or 'MIRROR' in key.upper(): env.pop(key)
        env.pop('PUB_HOSTED_URL', None)
        env['PUB_CACHE'] = str(cache)
        if platform in {'chrome', 'firefox'}:
            env['CHROME_EXECUTABLE' if platform == 'chrome' else 'FIREFOX_EXECUTABLE'] = browser_executable(platform)
        # The runtime verifies its platform cache and exposes no environment override.
        commands = [['dart', 'pub', 'get']]
        for command in commands:
            result = runner(command, cwd=package, env=env,
                                    stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True)
            if result.returncode: raise ValueError('hosted consumer dependency resolution failed')
        lock = (package / 'pubspec.lock').read_text()
        if not re.search(r'dart_monty:\n    dependency: "direct main"\n    description:\n      name: dart_monty\n      sha256: (?P<hashquote>"?)[0-9a-f]{64}(?P=hashquote)\n      url: "https://pub.dev"\n    source: hosted\n    version: "' + re.escape(version) + r'"', lock):
            raise ValueError('dart_monty did not resolve from the hosted registry at the requested version')
        compilers = ('dart2js', 'dart2wasm') if platform in {'chrome', 'firefox'} else ()
        if platform in {'chrome', 'firefox'}:
            browser = 'chrome' if platform == 'chrome' else 'firefox'
            for compiler in compilers:
                result = runner(['dart', 'test', '-p', browser, '-c', compiler],
                                        cwd=package, env=env, stdout=subprocess.PIPE,
                                        stderr=subprocess.PIPE, text=True)
                if result.returncode: raise ValueError('hosted browser consumer test failed')
        else:
            result = runner(['dart', 'test', '-p', 'vm'], cwd=package, env=env,
                                    stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True)
            if result.returncode: raise ValueError('hosted native consumer test failed')
        normalized = re.sub(r'(?m)^\s*(?:path|rootUri):.*$', '      path: <local-path>', lock)
        tools = {'dart': tool_version(['dart', '--version'], runner),
                 'python': tool_version(['python3', '--version'], runner)}
        if platform not in {'chrome', 'firefox'}:
            tools['rustc'] = tool_version(['rustc', '--version'], runner)
        else:
            executable = browser_executable(platform)
            tools[platform] = tool_version([executable, '--version'], runner)
        receipt = {'schema': 1, 'repository': REPOSITORY, 'run_id': os.environ.get('GITHUB_RUN_ID', ''),
                   'head_sha': os.environ.get('GITHUB_SHA', ''),
                   'probe_id': probe_id, 'version': version,
                   'platform': platform, 'compiler': ','.join(compilers) if compilers else 'vm',
                   'compilers': list(compilers),
                   'python_result': '1024', 'resolution': 'hosted',
                   'dependency_lock': normalized,
                   'artifacts': {'pubspec.lock': hashlib.sha256(normalized.encode()).hexdigest(),
                                'consumer_test.dart': hashlib.sha256((package / 'test/consumer_test.dart').read_bytes()).hexdigest(),
                                'package_config.json': hashlib.sha256((package / '.dart_tool/package_config.json').read_bytes()).hexdigest()},
                   'tool_versions': tools}
        Path(output).write_text(json.dumps(receipt, sort_keys=True) + '\n')


def dispatch_consumers(version, platforms, opener, runner=subprocess.run):
    version = version
    if not STABLE.fullmatch('v' + version): raise ValueError('stable hosted version required')
    probe_id = uuid.uuid4().hex
    head = github('/commits/main', opener).get('sha', '')
    if not HEX40.fullmatch(head): raise ValueError('public main SHA is unavailable')
    result = runner(['gh', 'workflow', 'run', 'runner-check.yaml', '--repo', REPOSITORY, '--ref', 'main',
                             '-f', 'consumer_version=' + version, '-f', 'probe_id=' + probe_id],
                            capture_output=True, text=True)
    if result.returncode: raise ValueError('public consumer workflow dispatch failed')
    run = None
    for _ in range(240):
        runs = github_items('/actions/workflows/runner-check.yaml/runs?branch=main&event=workflow_dispatch', opener, 'workflow_runs')
        matches = [item for item in runs if item.get('head_sha') == head and
                   item.get('display_title') == 'Runner check ' + probe_id]
        if len(matches) > 1: raise ValueError('consumer probe run identity is ambiguous')
        if matches:
            run = matches[0]
            if run.get('status') == 'completed': break
        import time; time.sleep(20)
    if not run or run.get('status') != 'completed' or run.get('conclusion') != 'success':
        raise ValueError('matching public consumer workflow did not complete successfully')
    jobs = github_items(f'/actions/runs/{run["id"]}/jobs', opener, 'jobs')
    if any(job.get('conclusion') != 'success' for job in jobs):
        raise ValueError('consumer workflow contains a failed or skipped job')
    require_toolchain_lanes(jobs)
    with tempfile.TemporaryDirectory(prefix='consumer-receipts-') as directory:
        result = runner(['gh', 'run', 'download', str(run['id']), '--repo', REPOSITORY, '--dir', directory],
                                capture_output=True, text=True)
        if result.returncode: raise ValueError('consumer receipt download failed')
        receipts = [json.loads(path.read_text()) for path in Path(directory).rglob('*.json')]
    validate_consumer_receipts(receipts, run_id=str(run['id']), head_sha=head,
                               probe_id=probe_id, version=version, platforms=platforms)
    return True


def run_public(command, args, opener=urllib.request.urlopen, runner=subprocess.run):
    if command == 'provenance':
        return provenance()
    if command == 'settings':
        receipt = json.loads(Path(args.receipt).read_text())
        repo = github('', opener)
        summaries = github_items('/rulesets', opener)
        rules = []
        for summary in summaries:
            identifier = summary.get('id')
            if type(identifier) is not int or identifier <= 0:
                raise ValueError('ruleset summary lacks an id')
            rules.append(github(f'/rulesets/{identifier}', opener))
        protection = github('/branches/main/protection', opener)
        pages = github('/pages', opener)
        if pages.get('build_type') != 'workflow':
            raise ValueError('Pages must use GitHub Actions deployment')
        environment = github('/environments/github-pages', opener)
        force = protection.get('allow_force_pushes')
        validate_settings({'reviews': protection.get('required_pull_request_reviews'),
                           'no_force_push': isinstance(force, dict) and force.get('enabled') is False,
                           'squash': repo.get('allow_squash_merge'),
                           'tag_restrictions': rules, 'pages_environment': environment}, receipt)
        return
    if command == 'merged':
        sha = args.commit
        if not HEX40.fullmatch(sha): raise ValueError('a full commit SHA is required')
        commit = github('/commits/' + sha, opener)
        main = github('/commits/main', opener)
        if commit.get('sha') != sha or main.get('sha') != sha:
            raise ValueError('requested commit is stale or mismatched with main')
        release_provenance = request_json('https://raw.githubusercontent.com/' + REPOSITORY +
                                  '/main/release-source.json', opener)
        validate_provenance(release_provenance)
        runs = github_items('/actions/runs?head_sha=' + sha, opener, 'workflow_runs')
        # Runs are keyed by workflow file: runner-check runs carry their id in the run name.
        runner_check = '.github/workflows/runner-check.yaml'
        required = {'.github/workflows/ci.yaml', '.github/workflows/pages.yaml', runner_check}
        matching = [run for run in runs if run.get('head_sha') == sha and
                    run.get('conclusion') == 'success' and run.get('status') == 'completed']
        by_path = {str(run.get('path', '')).split('@', 1)[0]: run for run in matching}
        if not required.issubset(by_path):
            raise ValueError('successful main CI, Pages and runner checks are incomplete')
        # Release runs on a tagged merge commit are not part of the merge's checks.
        for run in [run for run in matching
                    if str(run.get('path', '')).split('@', 1)[0] in required]:
            jobs = github_items(f'/actions/runs/{run["id"]}/jobs', opener, 'jobs')
            is_runner_check = str(run.get('path', '')).split('@', 1)[0] == runner_check
            prepublication_runner = (
                is_runner_check and
                run.get('event') == 'workflow_dispatch' and
                run.get('display_title') == f'Runner check {run["id"]}')
            # A disabled consumer job skips before matrix expansion.
            if any(job.get('conclusion') != 'success' and not (
                    prepublication_runner and job.get('name') == 'consumer' and
                    job.get('conclusion') == 'skipped') for job in jobs):
                raise ValueError('a required public workflow job failed or skipped')
            if is_runner_check:
                require_toolchain_lanes(jobs)
        return
    if command == 'assets':
        if not RELEASE_TAG.fullmatch(args.tag): raise ValueError('release tag required')
        _, assets = release_asset_map(args.tag, opener)
        demo_tar_name, _, _ = checked_demo_asset(args.tag, assets, opener)
        expected_assets = {'worker-manifest.json', 'dart_monty_worker.js',
                           'dart_monty_worker.wasm', 'browser-worker-sha256.txt',
                           demo_tar_name, f'demo-site-{args.tag}.tar.gz.sha256'} | {
            f'{prefix}-{target}.gz' for target in ('linux-x64', 'linux-arm64', 'macos-arm64', 'windows-x64')
            for prefix in ('dart_monty_worker', 'dart_monty_worker_library')} | {
            f'dart_monty_worker_library-{target}.gz' for target in IOS_TARGETS}
        superseded_demo = re.compile(
            r'^demo-site-' + re.escape(args.tag) + r'(?:-[0-9a-f]{12})?\.tar\.gz$'
        )
        missing = expected_assets - set(assets)
        extras = {name for name in set(assets) - expected_assets if not superseded_demo.fullmatch(name)}
        if missing or extras:
            raise ValueError('release asset set is missing files or contains extras')
        checked_browser_assets(assets, opener)
        with tempfile.TemporaryDirectory(prefix='release-probe-native-') as directory:
            manifest = verify_native_release(args.tag, assets, Path(directory), opener, runner)
        if manifest.get('schema') != 1 or manifest.get('version') != args.tag:
            raise ValueError('native manifest does not match the public tag')
        return
    if command == 'published':
        if not STABLE.fullmatch('v' + args.version): raise ValueError('stable package version required')
        package = request_json('https://pub.dev/api/packages/dart_monty', opener)
        versions = package.get('versions')
        if not isinstance(versions, list):
            raise ValueError('registry version list is unavailable')
        matching_versions = [item for item in versions if item.get('version') == args.version]
        if len(matching_versions) != 1:
            raise ValueError('requested registry version is missing or ambiguous')
        metadata = matching_versions[0]
        blob = request_bytes(metadata['archive_url'], opener)
        if hashlib.sha256(blob).hexdigest() != metadata.get('archive_sha256'):
            raise ValueError('pub archive digest differs from registry metadata')
        members = archive_files(blob)
        forbidden = ('release-source.json', 'tool/', 'test/', 'native/', 'docs/', 'build/',
                     'site/', 'coverage/', '.github/', 'lib/src/bin/', 'AGENTS.md',
                     'CONTRIBUTING.md', '.pre-commit-config.yaml', 'codecov.yml', 'zensical.toml',
                     'requirements-docs.txt', 'requirements-docs.lock')
        if any(name == item or (item.endswith('/') and name.startswith(item)) for name in members for item in forbidden):
            raise ValueError('pub archive contains a private release input')
        for name in ('lib/src/transport/worker/worker_manifest_data.dart',
                     'lib/src/transport/worker/worker_locator.dart',
                     'lib/assets/dart_monty_worker.js', 'lib/assets/dart_monty_worker.wasm'):
            if name not in members: raise ValueError('pub archive omits ' + name)
        release, release_assets = release_asset_map('v' + args.version, opener)
        with tempfile.TemporaryDirectory(prefix='release-probe-native-') as directory:
            manifest = verify_native_release('v' + args.version, release_assets,
                                             Path(directory), opener, runner)
        embedded = members['lib/src/transport/worker/worker_manifest_data.dart'].decode()
        match = re.search(r"const workerManifestJson\s*=\s*r?'((?:\\.|[^'\\])*)';", embedded)
        if not match or json.loads(match[1]) != manifest:
            raise ValueError('pub archive embeds a different native release manifest')
        for required in ('lib/dart_monty.dart', 'hook/build.dart'):
            if required not in members: raise ValueError('pub archive omits ' + required)
        browser = checked_browser_assets(release_assets, opener)
        for name, blob in browser.items():
            if members.get('lib/assets/' + name) != blob:
                raise ValueError('pub browser worker differs from the tagged release')
        return
    if command == 'pages':
        if not HEX40.fullmatch(args.commit) or not RELEASE_TAG.fullmatch('v' + args.version):
            raise ValueError('release version and full commit SHA required')
        deployments = github_items('/deployments?environment=github-pages', opener)
        matching = [item for item in deployments if item.get('sha') == args.commit]
        if not matching: raise ValueError('Pages deployment for the requested SHA is missing')
        statuses = [github_items(f'/deployments/{item["id"]}/statuses', opener) for item in matching]
        if not any(rows and rows[0].get('state') == 'success' for rows in statuses):
            raise ValueError('Pages deployment for the requested SHA is not successful')
        root = pages_root()
        home = request_bytes(root, opener).decode('utf-8')
        docs = request_bytes(root + 'documentation.html', opener).decode('utf-8')
        if ('<html' not in home.lower() or '<html' not in docs.lower() or
                'api' not in docs.lower()):
            raise ValueError('Pages documentation route is invalid')
        if not request_bytes(root + 'llms.txt', opener).strip():
            raise ValueError('Pages llms.txt is empty')
        if 'meta http-equiv="refresh"' not in request_bytes(root + 'landing.html', opener).decode().lower():
            raise ValueError('Pages redirect fixture is missing')
        validate_documentation_sources(docs, opener, 'v' + args.version)
        tag = 'v' + args.version
        _, release_assets = release_asset_map(tag, opener)
        _, _, demo_members = checked_demo_asset(tag, release_assets, opener)
        for required_demo in ('index.html', 'build-meta.json', 'dart_monty_worker.js', 'dart_monty_worker.wasm'):
            if required_demo not in demo_members:
                raise ValueError('release demo archive omits ' + required_demo)
        demo_htmls = sorted(name for name in demo_members if '/' not in name and name.endswith('.html'))
        if not demo_htmls:
            raise ValueError('release demo archive contains no demo pages')
        for name in sorted(demo_members):
            served = request_bytes(root + 'demos/' + urllib.parse.quote(name, safe='/'), opener)
            expected_blob = demo_members[name]
            if REPOSITORY != 'runyaga/dart_monty' and Path(name).suffix in {'.html', '.inc', '.json', '.xml', '.txt', '.md'}:
                text = expected_blob.decode('utf-8')
                text = text.replace('https://runyaga.github.io/dart_monty/', root)
                text = re.sub(r"(?<=/)runyaga/dart_monty(?=/|[)#\s'\"]|$)", REPOSITORY, text)
                expected_blob = text.encode('utf-8')
            if served != expected_blob:
                raise ValueError(f'Pages demos/{name} differs from release demo archive')
        meta = json.loads(demo_members['build-meta.json'].decode('utf-8'))
        if meta.get('runtime') != args.version:
            raise ValueError('Pages demos/build-meta.json version mismatch')
        return
    if command == 'consumers':
        platforms = args.platforms.split(',')
        allowed = {'linux-x64','linux-arm64','macos-arm64','windows-x64','chrome','firefox'}
        if len(platforms) != len(set(platforms)) or set(platforms) != allowed:
            raise ValueError('the complete public consumer matrix is required')
        dispatch_consumers(args.version, platforms, opener, runner)
        return
    if command == 'discontinued':
        package = request_json('https://pub.dev/api/packages/' + args.package, opener)
        replacement = request_json('https://pub.dev/api/packages/' + args.replacement, opener)
        if (package.get('isDiscontinued') is not True or package.get('replacedBy') != args.replacement or
                not replacement.get('latest')):
            raise ValueError('registry discontinuation or replacement is unconfirmed')
        return
    if command == 'legacy-assets':
        receipt = json.loads(Path(args.receipt).read_text())
        if not isinstance(receipt, dict) or receipt.get('schema') != 1 or not isinstance(receipt.get('assets'), list):
            raise ValueError('legacy receipt must use schema 1 with an assets list')
        downloads = {entry['url']: request_bytes(entry['url'], opener) for entry in receipt['assets']}
        validate_legacy_entries(receipt['assets'], downloads)
        return
    raise ValueError('unsupported public probe command')


def install_release_assets(tag, repository, platform, output, opener, runner):
    global REPOSITORY
    previous = REPOSITORY
    REPOSITORY = repository
    try:
        if not RELEASE_TAG.fullmatch(tag):
            raise ValueError('release tag required')
        if platform not in ('linux-x64', 'linux-arm64', 'macos-arm64', 'windows-x64'):
            raise ValueError('native installation platform required')
        _, assets = release_asset_map(tag, opener)
        with tempfile.TemporaryDirectory(prefix='release-install-') as directory:
            root = Path(directory)
            verify_native_release(tag, assets, root, opener, runner)
            mirror = 'https://github.com/' + repository + '/releases/download/{version}/{archive}'
            runner(['dart', 'run', 'tool/release_install_probe.dart',
                    str(root / 'worker-manifest.json'), platform, str(root / 'cache'), mirror],
                   cwd=ROOT, check=True, capture_output=True, text=True)
        Path(output).write_text(json.dumps({'schema': 1, 'repository': repository,
                               'tag': tag, 'platform': platform, 'installed': True}) + '\n')
    finally:
        REPOSITORY = previous


def pages_root():
    owner, name = REPOSITORY.split('/')
    return f'https://{owner}.github.io/{name}/'


def repository_name(value):
    if not re.fullmatch(r'[A-Za-z0-9][A-Za-z0-9-]*/[A-Za-z0-9_.-]+', value):
        raise argparse.ArgumentTypeError('repository must be OWNER/NAME')
    return value


def main(argv=None, *, opener=urllib.request.urlopen, runner=subprocess.run):
    global REPOSITORY
    parser = argparse.ArgumentParser(description=__doc__)
    sub = parser.add_subparsers(dest='command', required=True)
    sub.add_parser('provenance')
    item = sub.add_parser('install-assets')
    item.add_argument('--tag', required=True)
    item.add_argument('--asset-repository', required=True, type=repository_name)
    item.add_argument('--platform', required=True)
    item.add_argument('--out', required=True)
    item = sub.add_parser('settings'); item.add_argument('--receipt', required=True)
    item = sub.add_parser('merged'); item.add_argument('--commit', required=True)
    item = sub.add_parser('assets'); item.add_argument('--tag', required=True)
    item = sub.add_parser('published'); item.add_argument('--version', required=True)
    item = sub.add_parser('pages'); item.add_argument('--version', required=True); item.add_argument('--commit', required=True)
    item = sub.add_parser('consumers'); item.add_argument('--version', required=True); item.add_argument('--platforms', required=True)
    item = sub.add_parser('discontinued'); item.add_argument('--package', required=True); item.add_argument('--replacement', required=True)
    item = sub.add_parser('legacy-assets'); item.add_argument('--receipt', required=True)
    item = sub.add_parser('consumer-cell'); item.add_argument('--version', required=True); item.add_argument('--platform', required=True); item.add_argument('--out', required=True)
    parser.add_argument('--repository', type=repository_name, default='runyaga/dart_monty')
    for command_parser in sub.choices.values():
        command_parser.add_argument('--repository', type=repository_name, default=argparse.SUPPRESS)
    args = parser.parse_args(argv)
    REPOSITORY = args.repository
    try:
        if args.command == 'install-assets':
            install_release_assets(args.tag, args.asset_repository, args.platform, args.out, opener, runner)
        elif args.command == 'consumer-cell': consumer_cell(args.version, args.platform, args.out, runner)
        else: run_public(args.command, args, opener, runner)
        return 0
    except (OSError, ValueError, KeyError, urllib.error.URLError, TimeoutError, subprocess.SubprocessError) as error:
        print('FAIL: ' + str(error), file=sys.stderr)
        return 1


if __name__ == '__main__':
    raise SystemExit(main())
