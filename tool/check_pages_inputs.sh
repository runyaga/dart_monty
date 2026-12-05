#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")/.."
python3 - <<'PY'
from pathlib import Path
from html.parser import HTMLParser
from urllib.parse import urlparse
import re

web = Path('example/web/web')
pages = list(web.glob('*.html'))
entries = list(Path('example/web/bin').glob('*.dart'))
assert len(pages) >= 4 and len(entries) >= 3, 'Empty or incomplete demo discovery'
builder = Path('tool/check_demo_pages.sh').read_text()
assert 'for entry in example/web/bin/*.dart' in builder
assert 'dart compile js \\\n' in builder
assert 'zensical==0.1.4' in Path('requirements-docs.txt').read_text()
assert 'zensical==0.1.4' in Path('requirements-docs.lock').read_text()
assert Path('zensical.toml').is_file()
assert 'zensical.toml' in Path('tool/check_demo_pages.sh').read_text()
class Inputs(HTMLParser):
    def handle_starttag(self, tag, attrs):
        a = dict(attrs)
        if tag == 'script' and a.get('src', '').endswith('.dart.js'):
            assert Path('example/web/bin', a['src'].replace('.dart.js', '.dart')).is_file(), a['src']
        if tag == 'a' and 'href' in a:
            u = urlparse(a['href'])
            if u.scheme or not u.path.endswith('.html'): return
            if u.path == '../documentation.html':
                assert Path('docs/README.md').is_file(), a['href']
                return
            if u.path.startswith('../'):
                doc_rel = u.path.removeprefix('../')
                doc_md = Path('docs', doc_rel.removesuffix('.html') + '.md')
                # Zensical publishes a directory README.md as index.html.
                assert doc_md.name != 'README.md', a['href']
                if doc_md.name == 'index.md':
                    doc_md = doc_md.with_name('README.md')
                assert not doc_rel.startswith('../') and doc_md.is_file(), a['href']
                return
            assert '/' not in u.path and (web / u.path).is_file(), a['href']
for page in [*pages, web / 'nav.inc']:
    Inputs().feed(page.read_text())
assert len(list(Path('test/legacy/dart_monty/fixtures/python_ladder').glob('tier_*.json'))) > 0
assert Path('docs/assets').is_dir()
print(f'PASS — {len(pages)} demo pages, {len(entries)} entry points, shared navigation and build inputs')
PY
