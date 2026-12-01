#!/usr/bin/env python3
"""Require the configured browser versions before public browser checks."""
import os
import re
import shutil
import subprocess

for browser, variable, commands in (
    ('chrome', 'CHROME_EXECUTABLE', ('google-chrome-stable', 'google-chrome', 'chromium', 'chromium-browser',
                                    '/Applications/Google Chrome.app/Contents/MacOS/Google Chrome',
                                    '/Applications/Chromium.app/Contents/MacOS/Chromium')),
    ('firefox', 'FIREFOX_EXECUTABLE', ('firefox', 'firefox-esr', '/Applications/Firefox.app/Contents/MacOS/firefox')),
):
    expected = os.environ.get('PUBLIC_' + browser.upper() + '_VERSION', '')
    if not re.fullmatch(r'[0-9]+(?:\.[0-9]+){1,3}', expected):
        raise SystemExit('FAIL: exact PUBLIC_' + browser.upper() + '_VERSION is required')
    executable = os.environ.get(variable) or next(
        (path for command in commands if (path := shutil.which(command))), None)
    if not executable:
        raise SystemExit('FAIL: missing browser ' + browser)
    result = subprocess.run([executable, '--version'], capture_output=True, text=True)
    versions = re.findall(r'\b([0-9]+(?:\.[0-9]+){1,3})(?:esr)?\b', result.stdout)
    if result.returncode or versions != [expected]:
        raise SystemExit('FAIL: browser version mismatch for ' + browser)

    os.environ[variable] = executable
    if os.environ.get('GITHUB_ENV'):
        with open(os.environ['GITHUB_ENV'], 'a') as output:
            output.write(variable + '=' + executable + '\n')
