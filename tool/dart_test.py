#!/usr/bin/env python3
"""Run Dart suites with strict JSON event accounting and one VM service retry."""
import argparse
import json
from pathlib import Path
import re
import subprocess
import sys


def identity(path, name):
    return f'{path}|{name}'


def summarize(events, floor, allow, label, rc, min_suites, expected_skips, duplicate_policy):
    suites, tests, ids, completions, counts, active = {}, {}, set(), set(), {}, set()
    failures, errors = [], {}
    passed = skipped = failed = 0
    done = []
    for event in events:
        kind = event.get('type')
        if kind == 'suite' and isinstance(event.get('suite'), dict):
            suite = event['suite']
            suite_id = suite.get('id')
            if suite_id in suites:
                failures.append(f'repeated suite ID {suite_id}')
            suites[suite_id] = suite.get('path', '')
        elif kind == 'testStart' and isinstance(event.get('test'), dict):
            test = event['test']
            test_id = test.get('id')
            if test_id in ids:
                failures.append(f'repeated test ID {test_id}')
            ids.add(test_id)
            tests[test_id] = test
        elif kind == 'error':
            test_id = event.get('testID')
            if test_id not in tests:
                failures.append(f'error references unknown test identity {test_id}')
            errors.setdefault(test_id, []).append(event.get('error', ''))
        elif kind == 'testDone':
            test_id = event.get('testID')
            if test_id in completions:
                failures.append(f'repeated completion for test ID {test_id}')
            completions.add(test_id)
            test = tests.get(test_id)
            if not isinstance(test, dict):
                failures.append(f'unknown test identity {test_id}')
                continue
            if event.get('hidden'):
                continue
            suite_id = test.get('suiteID')
            if suite_id not in suites:
                failures.append(f'unknown suite identity {suite_id} for test {test_id}')
                continue
            path = suites[suite_id]
            name = test.get('name', '')
            key = identity(path, name)
            active.add(path)
            counts[key] = counts.get(key, 0) + 1
            if event.get('skipped'):
                skipped += 1
                if key not in expected_skips:
                    failures.append(f'unexpected skipped test {key}')
            elif event.get('result') == 'success':
                passed += 1
            else:
                failed += 1
                failures.append(f'failed test {key}')
        elif kind == 'done':
            done.append(event.get('success'))
    for test_id, messages in errors.items():
        failures.append(f'{len(messages)} error event(s) for test ID {test_id}')
    for key, count in counts.items():
        if count > 1 and key not in duplicate_policy:
            failures.append(f'unapproved duplicate {key} multiplicity {count}')
    for key, expected in duplicate_policy.items():
        if counts.get(key, 0) != expected:
            failures.append(f'duplicate policy expected {expected} events for {key}, got {counts.get(key, 0)}')
    if not events or events[-1].get('type') != 'done' or not done or done[-1] is not True:
        failures.append('missing successful final done event')
    if rc:
        failures.append(f'dart test exited {rc}')
    if failed:
        failures.append(f'{failed} failed tests')
    if passed <= 0 or passed < floor:
        failures.append(f'{passed} passed is below positive floor {floor}')
    if skipped > allow:
        failures.append(f'{skipped} skipped exceeds allowance {allow}')
    if len(active) < min_suites:
        failures.append(f'{len(active)} suites is below minimum {min_suites}')
    print(f'{label}: {passed} passed, {skipped} skipped, {failed} failed, {len(active)} suites')
    for failure in failures:
        print('FAIL: ' + failure)
    return 1 if failures else 0


def read_events(path):
    result = []
    for line in Path(path).read_text(errors='replace').splitlines():
        try:
            item = json.loads(line)
        except ValueError:
            continue
        if isinstance(item, dict):
            result.append(item)
    return result


def vm_service_error(message):
    if not isinstance(message, str) or re.search(r'Compilation failed|Failed to compile|\.dart:\d+:\d+: Error:', message):
        return False
    if 'Service connection disposed' in message:
        return True
    return ('Connection closed before full header' in message or 'Connection reset by peer' in message) and bool(
        re.search(r'uri\s*=\s*https?://(?:127\.0\.0\.1|localhost|\[::1\]):\d+/[^\s]*/ws\b', message))


def run(log, paths, flags, include_demo):
    args = ['dart', 'test', *flags]
    if not include_demo:
        args.append('--exclude-tags=demo')
    args += ['--reporter', 'json', *paths]
    with Path(log).open('w') as stdout, Path(str(log) + '.err').open('w') as stderr:
        result = subprocess.run(args, stdout=stdout, stderr=stderr)
    if result.returncode:
        print('\n'.join(Path(str(log) + '.err').read_text(errors='replace').splitlines()[-40:]))
    return read_events(log), result.returncode


def report_index(events):
    suites = {e['suite'].get('id'): e['suite'].get('path', '') for e in events
              if e.get('type') == 'suite' and isinstance(e.get('suite'), dict)}
    tests = {e['test'].get('id'): e['test'] for e in events
             if e.get('type') == 'testStart' and isinstance(e.get('test'), dict)}
    errors = {}
    failed = set()
    for event in events:
        if event.get('type') == 'error':
            errors.setdefault(event.get('testID'), []).append(event.get('error'))
            failed.add(event.get('testID'))
        if (event.get('type') == 'testDone' and not event.get('skipped')
                and event.get('result') != 'success'):
            failed.add(event.get('testID'))
    return suites, tests, errors, failed


def retry_paths(events):
    suites, tests, errors, failed = report_index(events)
    candidates = set()
    rejected = set()
    for test_id in failed:
        test = tests.get(test_id, {})
        path = suites.get(test.get('suiteID'))
        messages = errors.get(test_id, [])
        if (path and test.get('name') == f'loading {path}'
                and test.get('groupIDs') == [] and messages
                and all(vm_service_error(message) for message in messages)):
            candidates.add(path)
        else:
            rejected.add(path)
    return sorted(candidates - rejected)


def namespace(events, prefix):
    # Each Dart process starts its suite and test IDs at zero.
    for event in events:
        for key in ('suite', 'test', 'group'):
            item = event.get(key)
            if isinstance(item, dict):
                for field in ('id', 'suiteID', 'parentID'):
                    if item.get(field) is not None:
                        item[field] = f'{prefix}:{item[field]}'
                if 'groupIDs' in item:
                    item['groupIDs'] = [f'{prefix}:{gid}' for gid in item['groupIDs']]
        for field in ('testID', 'suiteID', 'groupID'):
            if field in event:
                event[field] = f'{prefix}:{event[field]}'
    return events


def run_with_retry(log, paths, flags, include_demo=False):
    events, rc = run(log, paths, flags, include_demo)
    candidates = retry_paths(events)
    if not candidates:
        return events, rc
    suites, tests, _, failed = report_index(events)
    replaced_ids = {tid for tid, test in tests.items()
                    if suites.get(test.get('suiteID')) in candidates}
    done = [e for e in events if e.get('type') == 'done']
    recoverable = (rc == 1 and done and done[-1].get('success') is False
                   and failed and failed <= replaced_ids)
    success = bool(recoverable or (rc == 0 and done and done[-1].get('success') is True))
    merged = []
    for event in events:
        kind = event.get('type')
        if kind == 'done':
            continue
        if kind == 'suite' and isinstance(event.get('suite'), dict):
            if event['suite'].get('path') in candidates:
                continue
        if kind == 'testStart' and isinstance(event.get('test'), dict):
            if event['test'].get('id') in replaced_ids:
                continue
        if kind == 'group' and isinstance(event.get('group'), dict):
            if suites.get(event['group'].get('suiteID')) in candidates:
                continue
        if event.get('testID') in replaced_ids:
            continue
        merged.append(event)
    namespace(merged, 'initial')
    for index, path in enumerate(candidates):
        print(f'WARN retry VM-service load failure: {path} (one attempt)', flush=True)
        retry, retry_rc = run(f'{log}.retry-{index}', [path], flags, include_demo)
        retry_suites, _, _, retry_failed = report_index(retry)
        retry_done = [e for e in retry if e.get('type') == 'done']
        passed = (retry_rc == 0 and retry_done and retry_done[-1].get('success') is True
                  and not retry_failed and path in retry_suites.values())
        success = success and bool(passed)
        print(f'WARN retry {"passed" if passed else "failed"}: {path}', flush=True)
        merged.extend(namespace([e for e in retry if e.get('type') != 'done'], f'retry-{index}'))
    merged.append({'type': 'done', 'success': success})
    Path(str(log) + '.merged').write_text(''.join(json.dumps(e) + '\n' for e in merged))
    return merged, 0 if success else (rc or 1)



def main():
    parser = argparse.ArgumentParser()
    parser.add_argument('--log', required=True)
    parser.add_argument('--manifest', required=True)
    parser.add_argument('--cell', required=True)
    parser.add_argument('--group', required=True)
    parser.add_argument('--path', action='append', default=[])
    parser.add_argument('--floor', type=int, required=True)
    parser.add_argument('--allow', type=int, required=True)
    parser.add_argument('--min-suites', type=int, required=True)
    parser.add_argument('--label', required=True)
    parser.add_argument('--include-demo', action='store_true')
    parser.add_argument('flags', nargs=argparse.REMAINDER)
    args = parser.parse_args()
    manifest = json.loads(Path(args.manifest).read_text())
    cell = [entry for entry in manifest.get('cells', [])
            if entry.get('name') == args.cell and entry.get('group') == args.group]
    if len(cell) != 1 or args.floor < 1 or args.allow < 0 or args.min_suites < 1:
        parser.error('cell/group or measured floor row is invalid')
    selected = set(cell[0].get('tests', []))
    if any(path not in selected for path in args.path):
        parser.error('requested path is outside the manifest cell')
    measurement_rows = [row for row in manifest.get('measurements', {}).get('groups', [])
                        if row.get('cell') == args.cell and row.get('group') == args.group]
    if len(measurement_rows) != 1:
        parser.error('cell/group lacks one public measurement record')
    expected_skips = set(measurement_rows[0].get('expected_skip_identities', []))
    duplicate_policy = {f"{item['path']}|{item['name']}": item['multiplicity']
                        for item in manifest.get('duplicate_names', [])}
    paths = args.path or sorted(selected)
    events, rc = run_with_retry(args.log, paths, args.flags[1:] if args.flags[:1] == ['--'] else args.flags,
                                args.include_demo)
    return summarize(events, args.floor, args.allow, args.label, rc, args.min_suites,
                     expected_skips, duplicate_policy)


if __name__ == '__main__':
    sys.exit(main())
