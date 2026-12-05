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

from docs_site_hook import FRAGMENT_TARGETS, REDIRECTS, site_identity

BASE_FORBIDDEN_ROOT_DEMO_FILES = (
    'nav.inc',
    'site.css',
    'site.js',
    'runtime-page.js',
    'build-meta.json',
    'examples.json',
    'coi-serviceworker.js',
    'ladder-manifest.json',
    'dart_monty_worker.js',
    'dart_monty_worker.wasm',
    'fixtures',
)


def forbidden_root_demo_paths(demos_root):
    """Derive demo files and compiled bundles that must never appear at site root."""
    forbidden = set(BASE_FORBIDDEN_ROOT_DEMO_FILES)
    web_dir = Path('example/web/web')
    if web_dir.is_dir():
        for entry in web_dir.rglob('*'):
            if entry.is_file():
                rel = entry.relative_to(web_dir).as_posix()
                if rel != 'index.html':
                    forbidden.add(rel)
    bin_dir = Path('example/web/bin')
    if bin_dir.is_dir():
        for entry in bin_dir.glob('*.dart'):
            for ext in ('.dart.js', '.dart.wasm', '.dart.mjs'):
                forbidden.add(entry.stem + ext)
    if (demos_root / 'build-meta.json').is_file():
        for entry in demos_root.iterdir():
            if entry.name in ('index.html', 'assets'):
                continue
            forbidden.add(entry.name)
    return sorted(forbidden)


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
        if 'id' in a:
            self.ids.add(a['id'])
        if tag in ('h1', 'h2'):
            self.heading = True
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


def _workspace_contributor_target(relative, local_path):
    """Resolve a parent-workspace link from contributor docs in a monorepo."""
    if not relative.startswith('contributor/') or local_path.startswith('/'):
        return None
    source_dir = (Path('docs') / relative).resolve().parent
    candidate = (source_dir / unquote(local_path)).resolve()
    if candidate.exists():
        return candidate
    if candidate.suffix == '.html':
        markdown = candidate.with_suffix('.md')
        if markdown.exists():
            return markdown
    return None


def _check_demo_subtree(demos_root, *, match_version):
    meta_path = demos_root / 'build-meta.json'
    assert meta_path.is_file(), 'Missing artifact input: demos/build-meta.json'
    meta = json.loads(meta_path.read_text())
    check_core_ref(meta)
    examples_path = demos_root / 'examples.json'
    assert examples_path.is_file(), 'Missing artifact input: demos/examples.json'
    demos_examples = json.loads(examples_path.read_text())
    assert isinstance(demos_examples, list), 'Invalid demos/examples.json'
    if match_version:
        pubspec = Path('pubspec.yaml').read_text()
        assert meta['runtime'] == re.search(r'^version:\s*(\S+)', pubspec, re.M)[1]
        assert meta['coreVersion'] == json.loads(Path('example/web/web/build-meta.json').read_text())['coreVersion']
        assert demos_examples == json.loads(Path('example/web/web/examples.json').read_text())
    for required in (
        'nav.inc',
        'site.css',
        'site.js',
        'runtime-page.js',
        'dart_monty_worker.js',
        'dart_monty_worker.wasm',
    ):
        assert (demos_root / required).is_file(), f'Missing artifact input: demos/{required}'


def main():
    root = Path(sys.argv[1]).resolve()
    flags = set(sys.argv[2:])
    docs_only = '--docs-only' in flags
    demos_only = '--demos-only' in flags
    match_version = '--match-version' in flags or demos_only
    assert not (docs_only and demos_only), 'Cannot combine --docs-only and --demos-only'

    demos_root = root / 'demos'
    for forbidden in forbidden_root_demo_paths(demos_root):
        assert not (root / forbidden).exists(), f'Demo asset must live under demos/, not root: {forbidden}'

    has_live_demos = (demos_root / 'build-meta.json').is_file()
    if demos_only:
        assert has_live_demos, 'Missing assembled demos under demos/'
        _check_demo_subtree(demos_root, match_version=True)
        expected_html = {f'demos/{p.name}' for p in Path('example/web/web').glob('*.html')}
        for rel in sorted(expected_html):
            assert (root / rel).is_file(), f'Missing demo page: {rel}'
        interactive = expected_html
    else:
        for required in ('search/search_index.json', 'llms.txt', 'llms-full.txt'):
            assert (root / required).is_file(), f'Missing artifact input: {required}'
        if docs_only:
            interactive = set()
        elif has_live_demos:
            _check_demo_subtree(demos_root, match_version=match_version)
            interactive = {
                f'demos/{p.name}' for p in sorted(demos_root.glob('*.html'))
            }
            if match_version:
                for p in Path('example/web/web').glob('*.html'):
                    assert (demos_root / p.name).is_file(), f'Missing demo page: demos/{p.name}'
        else:
            assert (demos_root / 'index.html').is_file(), (
                'Missing demos/index.html placeholder when release has no demo asset'
            )
            interactive = set()

    pages = sorted((demos_root if demos_only else root).rglob('*.html'))
    assert pages, 'Empty assembled site'

    parsed = {}
    for p in pages:
        doc = Links()
        doc.feed(p.read_text())
        parsed[p] = doc

    manifest = []
    problems = []
    # A demos-only site holds no documentation pages to route.
    for source, mappings in ({} if demos_only else FRAGMENT_TARGETS).items():
        for fragment, target in mappings.items():
            path, _, anchor = target.partition('#')
            destination = parsed.get(root / path)
            if destination is None or destination.redirect or anchor not in destination.ids:
                problems.append(f'{source}#{fragment}: invalid fragment destination {target}')
        script = (root / source).read_text()
        if 'const destinations = ' not in script:
            problems.append(f'{source}: missing fragment routing')
    site_prefix = site_identity()[2]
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
            if u.scheme or u.netloc:
                continue
            if u.path:
                root_link_path = u.path
                if root_link_path.startswith('/'):
                    root_link_path = root_link_path.removeprefix(site_prefix)
                    resolved_root_link = posixpath.normpath(root_link_path.lstrip('/') or '.')
                else:
                    resolved_root_link = posixpath.normpath(posixpath.join(
                        posixpath.dirname(relative), root_link_path))
                if not demos_only and kind in ('reference', 'utility') and resolved_root_link in ('.', 'index.html'):
                    problems.append(f'{relative}: documentation home links to root index: {link}')
            local_path = u.path.removeprefix(site_prefix.rstrip('/')) if u.path.startswith(site_prefix) else u.path
            dest = (root / unquote(local_path.lstrip('/')) if local_path.startswith('/') else p.parent / unquote(local_path)).resolve() if local_path else p
            if dest.is_dir():
                dest /= 'index.html'
            if demos_only and dest in (root / 'documentation.html', root / 'index.html'):
                continue
            if not dest.is_relative_to(root) or not dest.exists():
                if not dest.is_relative_to(root) and _workspace_contributor_target(relative, local_path):
                    continue
                problems.append(f'{relative}: missing {link}')
            elif u.fragment and dest in parsed and unquote(u.fragment) not in parsed[dest].ids:
                problems.append(f'{relative}: missing fragment {link}')

    if not demos_only:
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
                route = page.removesuffix('README.md') + 'index.md' if page.endswith('/README.md') else page
                if route.removesuffix('.md') + '.html' not in parsed[index].article_links:
                    problems.append(f'documentation.html: missing index entry {page}')
    if (root / 'history').exists():
        problems.append('history/: archive appears in site')
    (root / 'page-manifest.json').write_text(json.dumps(manifest, indent=2) + '\n')
    assert not problems, '\n'.join(problems)
    print(f'PASS — {len(manifest)} assembled HTML pages classified; local links and fragments resolve')


if __name__ == '__main__':
    main()
