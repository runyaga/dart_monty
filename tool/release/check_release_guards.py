#!/usr/bin/env python3
"""Requires a production repository guard on every release workflow job."""
from pathlib import Path
import re

ROOT = Path(__file__).resolve().parents[2]
WORKFLOWS = ('publish.yaml', 'release-worker.yaml', 'pages.yaml')
GUARD = "github.repository == vars.PUBLIC_EXPORT_REPOSITORY"


def check(source):
    """Accepts only explicit guards conjoined with optional job conditions."""
    jobs = source.split('\njobs:\n')
    if len(jobs) != 2:
        return ['missing jobs mapping']
    sections = re.split(r'^  ([\w-]+):\s*$', jobs[1], flags=re.M)
    if len(sections) == 1:
        return ['missing jobs']
    errors = []
    for name, body in zip(sections[1::2], sections[2::2]):
        conditions = re.findall(r'^    if: (.+)$', body, re.M)
        condition = conditions[0].strip() if len(conditions) == 1 else ''
        if condition.startswith('${{') and condition.endswith('}}'):
            condition = condition[3:-2].strip()
        # Reject disjunctions and multiline conditions rather than guessing precedence.
        event_or = "(github.event_name == 'push' || github.event_name == 'workflow_dispatch')"
        sanitized = condition.replace(event_or, '')
        if ((condition != GUARD and not condition.startswith(GUARD + ' && ')) or
                '||' in sanitized or '\n' in condition or '#' in condition):
            errors.append(f'{name}: missing mandatory repository guard')
    return errors


def check_pages_freshness(source):
    """Requires deployment to compare its commit with the current main head."""
    match = re.search(r'^  deploy:\n(.*?)(?=^  [\w-]+:|\Z)', source,
                      re.M | re.S)
    if not match:
        return ['missing Pages deploy job']
    body = match.group(1)
    step = re.search(
        r'^      - name: Reject an outdated Pages build\n(.*?)(?=^      - |\Z)',
        body, re.M | re.S)
    if not step:
        return ['deploy job must reject an outdated Pages build']
    text = step.group(1)
    if 'working-directory: ${{ github.workspace }}' not in text:
        return ['Pages freshness step must run from the workspace root']
    required = (
        'repos/$GITHUB_REPOSITORY/commits/main',
        'if [ "$latest" != "$GITHUB_SHA" ]',
        'exit 1',
    )
    if any(value not in text for value in required):
        return ['Pages freshness step must compare main SHA with GITHUB_SHA and fail when stale']
    return []


if __name__ == '__main__':
    errors = []
    for name in WORKFLOWS:
        try:
            source = (ROOT / '.github/workflows' / name).read_text()
            errors.extend(f'{name}: {error}' for error in check(source))
            if name == 'pages.yaml':
                errors.extend(f'{name}: {error}' for error in check_pages_freshness(source))
        except OSError as error:
            errors.append(f'{name}: {error}')
    for error in errors:
        print('FAIL:', error)
    if not errors:
        print('PASS: every release workflow job requires the production repository')
    raise SystemExit(bool(errors))
