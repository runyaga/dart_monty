#!/usr/bin/env python3
"""Inventory every assembled page and reject broken local links/assets."""
from pathlib import Path
from html.parser import HTMLParser
from urllib.parse import unquote, urlparse
import json
import os
import re
import sys
import posixpath

from docs_site_hook import REDIRECTS, site_identity


class Links(HTMLParser):
    def __init__(self):
        super().__init__()
        self.links = []
        self.anchors = []
        self.article_links = []
        self.in_article = False
        self.ids = set()
        self.heading = False
        self.redirect = None
        self.canonical = None
        self.refresh = None
    def handle_starttag(self, tag, attrs):
        a = dict(attrs)
        if tag == 'article':
            self.in_article = True
        if tag == 'a' and 'href' in a:
            self.anchors.append(a['href'])
            if self.in_article:
                self.article_links.append(a['href'])
        if tag == 'meta' and a.get('name') == 'docs-redirect':
            self.redirect = a.get('content')
        if tag == 'meta' and a.get('http-equiv', '').lower() == 'refresh':
            self.refresh = a.get('content')
        if tag == 'link' and a.get('rel') == 'canonical':
            self.canonical = a.get('href')
        if 'id' in a: self.ids.add(a['id'])
        if tag in ('h1', 'h2'): self.heading = True
        if tag in ('a', 'script', 'link', 'img', 'iframe'):
            self.links.extend(a[k] for k in ('href', 'src') if k in a)

    def handle_endtag(self, tag):
        if tag == 'article':
            self.in_article = False


def check_core_ref(meta):
    # Rule: a version with a pre-release segment (text after major.minor.patch- and before any +build) is unpublished and carries coreRef "dev". Any other version is a published release with coreRef "hosted".
    expected = 'dev' if '-' in meta['runtime'].split('+')[0] else 'hosted'
    assert meta['coreRef'] == expected, f"coreRef {meta['coreRef']} does not match {meta['runtime']}"


def classify_page(relative, page_name, doc, interactive):
    return ('redirect' if doc.redirect else 'executable' if relative in interactive
            else 'utility' if page_name in ('404.html', 'search.html') else 'reference')


def page_errors(relative, kind, doc):
    return [f'{relative}: no heading'] if kind == 'reference' and not doc.heading else []


def main():
    root = Path(sys.argv[1]).resolve()
    docs_only = '--docs-only' in sys.argv[2:]
    interactive = set() if docs_only else {p.name for p in Path('example/web/web').glob('*.html')}
    manifest = []
    problems = []
    pages = sorted(root.rglob('*.html'))
    assert pages, 'Empty assembled site'
    if docs_only:
        for required in ['search/search_index.json', 'llms.txt', 'llms-full.txt']:
            assert (root / required).is_file(), f'Missing artifact input: {required}'
    else:
        meta = json.loads((root / 'build-meta.json').read_text())
        pubspec = Path('pubspec.yaml').read_text()
        assert meta['runtime'] == re.search(r'^version:\s*(\S+)', pubspec, re.M)[1]
        check_core_ref(meta)
        assert meta['coreVersion'] == json.loads(Path('example/web/web/build-meta.json').read_text())['coreVersion']
        assert json.loads((root / 'examples.json').read_text()) == json.loads(Path('example/web/web/examples.json').read_text())
        for required in ['nav.inc', 'site.css', 'site.js', 'runtime-page.js', 'dart_monty_worker.js', 'dart_monty_worker.wasm', 'search/search_index.json', 'llms.txt', 'llms-full.txt']:
            assert (root / required).is_file(), f'Missing artifact input: {required}'

    parsed = {}
    for p in pages:
        text = p.read_text()
        if not docs_only and 'site.js' not in text:
            base = os.path.relpath(root, p.parent).replace(os.sep, '/')
            text = text.replace('</head>', f'<link rel="stylesheet" href="{base}/site.css"><script defer src="{base}/site.js"></script></head>')
            text = re.sub(r'(<body[^>]*>)', r'\1<div id="site-nav"></div>', text, count=1)
            p.write_text(text)
        doc = Links(); doc.feed(text); parsed[p] = doc
    for p, doc in parsed.items():
        relative = p.relative_to(root).as_posix()
        kind = classify_page(relative, p.name, doc, interactive)
        problems.extend(page_errors(relative, kind, doc))
        if kind == 'redirect':
            target = REDIRECTS.get(relative)
            expected = os.path.relpath(root / target.split('#')[0], p.parent).replace(os.sep, '/') if target else None
            if target and '#' in target:
                expected += '#' + target.split('#', 1)[1]
            if doc.redirect != expected or doc.canonical != expected or doc.refresh != f'0; url={expected}':
                problems.append(f'{relative}: invalid redirect target or fallback')
            if doc.redirect not in doc.anchors:
                problems.append(f'{relative}: missing redirect link')
        manifest.append(dict(path=relative, kind=kind))
        for link in doc.links:
            u = urlparse(link)
            if u.scheme or u.netloc: continue
            if u.path:
                root_link_path = u.path
                if root_link_path.startswith('/'):
                    root_link_path = root_link_path.removeprefix(site_identity()[2])
                    resolved_root_link = posixpath.normpath(root_link_path.lstrip('/') or '.')
                else:
                    resolved_root_link = posixpath.normpath(posixpath.join(
                        posixpath.dirname(relative), root_link_path))
                if kind in ('reference', 'utility') and resolved_root_link in ('.', 'index.html'):
                    problems.append(f'{relative}: documentation home links to root index: {link}')
            local_path = u.path.removeprefix(site_identity()[2].rstrip('/')) if u.path.startswith(site_identity()[2]) else u.path
            dest = (root / unquote(local_path.lstrip('/')) if local_path.startswith('/') else p.parent / unquote(local_path)).resolve() if local_path else p
            if dest.is_dir(): dest /= 'index.html'
            if not dest.is_relative_to(root) or not dest.exists():
                problems.append(f'{relative}: missing {link}')
            elif u.fragment and dest in parsed and unquote(u.fragment) not in parsed[dest].ids:
                problems.append(f'{relative}: missing fragment {link}')
    for source in REDIRECTS:
        if root / source not in parsed or not parsed[root / source].redirect:
            problems.append(f'{source}: missing redirect')
    if root / 'index.html' not in parsed:
        problems.append('index.html: missing Zensical home page')
    index = root / 'documentation.html'
    if index not in parsed or not parsed[index].heading or parsed[index].redirect:
        problems.append('documentation.html: missing rendered index')
    else:
        source = Path('docs/README.md').read_text()
        expected = re.findall(r'^- \[.*?\]\(([^)]+)\)', source, re.M)
        for page in expected:
            if page.removesuffix('.md') + '.html' not in parsed[index].article_links:
                problems.append(f'documentation.html: missing index entry {page}')
    if (root / 'history').exists():
        problems.append('history/: archive appears in site')
    (root / 'page-manifest.json').write_text(json.dumps(manifest, indent=2) + '\n')
    assert not problems, '\n'.join(problems)
    print(f'PASS — {len(manifest)} assembled HTML pages classified; local links and fragments resolve')


if __name__ == '__main__':
    main()
