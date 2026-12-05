"""Create legacy documentation routes after Zensical builds the site."""

from html import escape, unescape
import json
import os
import gzip
from pathlib import Path
import posixpath
import re
import shutil
from urllib.parse import urlsplit, urlunsplit


REDIRECTS = {
    'tutorials/inputs-and-sub-scripts.html': 'api/sessions.html',
    'deep-dives/session-concurrency.html': 'api/sessions.html',
    'deep-dives/async-matrix.html': 'concepts/async-host-calls.html',
    'user/suspend-and-restore.html': 'api/suspend-and-resume.html',
    'user/api-reference.html': 'api/pools.html',
    'reference/execution-model.html': 'concepts/security.html',
    'user/host-classes.html': 'concepts/host-objects.html',
    'user/install.html': 'getting-started/install.html',
    'user/getting-started.html': 'getting-started/dart.html',
    'native-worker.html': 'reference/native-worker.html',
    'tutorials/host-functions-intro.html': 'concepts/host-functions.html',
    'user/values.html': 'concepts/values.html',
    'deep-dives/error-hierarchy.html': 'api/errors.html',
    'reference/host-modules.html': 'api/host-modules.html',
    'reference/os-access.html': 'api/filesystem-and-os.html',
    'reference/host-directory-mounts.html': 'api/filesystem-and-os.html',
    'reference/fake-session.html': 'api/testing.html',
    'reference/telemetry.html': 'api/telemetry.html',
    'user/deployment.html': 'reference/deployment.html',
    'reference/upstream-divergences.html': 'limitations/upstream-divergences.html',
    'user/api-guide.html': 'llm/api-guide.html',
    'tutorials/llm-prompt-rules.html': 'llm/prompt-rules.html',
    'landing.html': 'documentation.html',
    'deep-dives/bridge-concurrency.html': 'api/sessions.html',
    'reference/bridge-integration.html': 'concepts/host-functions.html#host-dispatch',
    'reference/host-dispatch.html': 'concepts/host-functions.html#host-dispatch',
    'deep-dives/oscall-vfs.html': 'api/filesystem-and-os.html#filesystem-ownership',
    'reference/upstream-divergences-core.html': 'limitations/upstream-divergences.html',
}
FRAGMENT_TARGETS = {
    'tutorials/inputs-and-sub-scripts.html': {
        'use-a-separate-checkout-from-a-callback': 'api/pools.html#use-a-separate-checkout-from-a-callback',
    },
    'user/values.html': {
        'read-python-class-instances': 'concepts/host-objects.html#read-python-class-instances',
        'expose-a-dart-object': 'concepts/host-objects.html#expose-a-dart-object',
    },
    'concepts/values.html': {
        'read-python-class-instances': 'concepts/host-objects.html#read-python-class-instances',
        'expose-a-dart-object': 'concepts/host-objects.html#expose-a-dart-object',
    },
    'user/getting-started.html': {
        'how-results-print': 'concepts/values.html#conversion-and-printing-table',
        'defaults-used-in-these-examples': 'getting-started/dart.html#defaults-used-in-these-examples',
        'host-function-errors': 'api/errors.html#externalexception',
    },
    'reference/host-directory-mounts.html': {
        'a-mount-reads-a-host-directory': 'concepts/filesystem.html#a-mount-reads-a-host-directory',
        'modes-and-lifetime': 'concepts/filesystem.html#modes-and-lifetime',
        'routing-snapshots-and-cwd': 'concepts/filesystem.html#routing-snapshots-and-cwd',
        'imports-from-files': 'concepts/filesystem.html#imports-from-files',
    },
    'reference/host-modules.html': {
        'import-routing': 'concepts/filesystem.html#import-routing',
        'imports-from-files': 'concepts/filesystem.html#imports-from-files',
    },
    'reference/execution-model.html': {
        'pools-allocate-and-reuse-workers': 'api/pools.html#pools-allocate-and-reuse-workers',
        'costs': 'api/pools.html#costs',
        'limits-and-deadlines-use-different-failure-paths':
            'concepts/resource-limits.html#limits-and-deadlines-use-different-failure-paths',
        'in-process-memory-limits':
            'concepts/resource-limits.html#in-process-memory-limits',
    },
    'user/api-reference.html': {
        'configure-sessions-and-feeds': 'api/sessions.html#configure-sessions-and-feeds',
        'capture-python-output': 'api/sessions.html#capture-python-output',
        'choose-automatic-or-manual-execution': 'api/sessions.html#choose-automatic-or-manual-execution',
        'configure-execution': 'api/pools.html#configure-execution',
        'type-check-feeds': 'concepts/type-checking.html#type-check-feeds',
        'bound-execution-and-set-os-defaults':
            'concepts/resource-limits.html#bound-execution-and-set-os-defaults',
        'default-limits': 'concepts/resource-limits.html#defaults',
    },
    'user/suspend-and-restore.html': {
        'host-calls-without-registration': 'concepts/host-functions.html#undefined-names',
    },
    'deep-dives/error-hierarchy.html': {
        'separate-host-failures-from-python-failures': 'api/errors.html#externalexception',
    },
}
MERGED_HEADINGS = {
    'reference/bridge-integration.html': ('host-dispatch',),
    'reference/host-dispatch.html': ('host-dispatch',),
    'deep-dives/oscall-vfs.html': ('filesystem-callbacks',),
}
PHILOSOPHY_HEADINGS = (
)
LEGACY_LUNR_ASSETS = tuple(
    f'assets/javascripts/lunr/min/lunr.{language}.min.js'
    for language in (
        'ar', 'da', 'de', 'du', 'el', 'es', 'fi', 'fr', 'he', 'hi', 'hu', 'hy',
        'it', 'ja', 'jp', 'kn', 'ko', 'multi', 'nl', 'no', 'pt', 'ro', 'ru',
        'sa', 'stemmer.support', 'sv', 'ta', 'te', 'th', 'tr', 'vi', 'zh',
    )
)
LEGACY_THEME_ASSETS = (
    'assets/javascripts/bundle.d7400e89.min.js',
    'assets/javascripts/bundle.d7400e89.min.js.map',
    *LEGACY_LUNR_ASSETS,
    'assets/javascripts/lunr/tinyseg.js',
    'assets/javascripts/lunr/wordcut.js',
    'assets/javascripts/workers/search.2c215733.min.js',
    'assets/javascripts/workers/search.2c215733.min.js.map',
    'assets/stylesheets/main.ec1eaa64.min.css',
    'assets/stylesheets/main.ec1eaa64.min.css.map',
    'assets/stylesheets/palette.ab4e12ef.min.css',
    'assets/stylesheets/palette.ab4e12ef.min.css.map',
)


def fragment_script(source, destination=None, mappings=None):
    """Route known fragments to their owning pages and preserve unknown ones."""
    def relative(target):
        path, separator, fragment = target.partition('#')
        return posixpath.relpath(path, posixpath.dirname(source) or '.') + separator + fragment

    targets = {key: relative(value) for key, value in FRAGMENT_TARGETS.get(source, {}).items()}
    return f'''<script>
const fragment = location.hash.slice(1);
const destinations = {json.dumps(targets)};
const fragments = {json.dumps(mappings or {})};
if (Object.hasOwn(destinations, fragment)) {{
  location.replace(new URL(destinations[fragment], location.href).href);
}} else if ({json.dumps(destination)} !== null) {{
  const target = new URL({json.dumps(destination)}, location.href);
  if (fragment) target.hash = Object.hasOwn(fragments, fragment) ? fragments[fragment] : fragment;
  location.replace(target.href);
}}
</script>'''


def redirect_html(source, target):
    """Render a relative redirect with fragment mapping and HTML fallbacks."""
    path, _, fragment = target.partition('#')
    relative = posixpath.relpath(path, posixpath.dirname(source) or '.')
    destination = relative + ('#' + fragment if fragment else '')
    mappings = {heading: fragment for heading in MERGED_HEADINGS.get(source, ())}
    return f'''<!doctype html>
<html lang="en"><head><meta charset="utf-8">
<title>Documentation redirect</title>
<meta name="docs-redirect" content="{escape(destination, quote=True)}">
<link rel="canonical" href="{escape(destination, quote=True)}">
<meta http-equiv="refresh" content="0; url={escape(destination, quote=True)}">
{fragment_script(source, destination, mappings)}</head><body>
<p>Continue to <a href="{escape(destination, quote=True)}">the documentation</a>.</p>
</body></html>
'''


def site_identity():
    repository = os.environ.get('PUBLIC_SITE_REPOSITORY', 'runyaga/dart_monty')
    if not re.fullmatch(r'[A-Za-z0-9][A-Za-z0-9-]*/[A-Za-z0-9_.-]+', repository):
        raise ValueError('PUBLIC_SITE_REPOSITORY must be OWNER/NAME')
    owner, name = repository.split('/')
    return repository, f'https://{owner}.github.io/{name}/', f'/{name}/'


def retarget_site(root):
    """Set destination links in rendered documentation and copied demo files."""
    repository, site_url, _ = site_identity()
    if repository == 'runyaga/dart_monty':
        return
    for page in Path(root).rglob('*'):
        if not page.is_file() or page.suffix not in {'.html', '.inc', '.json', '.xml', '.txt', '.md'}:
            continue
        content = page.read_text(encoding='utf-8')
        adapted = content.replace('https://runyaga.github.io/dart_monty/', site_url)
        adapted = re.sub(r"(?<=/)runyaga/dart_monty(?=/|[)#\s'\"]|$)", repository, adapted)
        if adapted != content:
            page.write_text(adapted, encoding='utf-8')


def build_site_routes(root):
    """Copy Zensical's rendered home to its prior route and write redirects."""
    retarget_site(root)
    _, site_url, _ = site_identity()
    root = Path(root)
    index = root / 'index.html'
    if not index.is_file():
        raise FileNotFoundError(f'Zensical did not produce {index}')
    documentation = index.read_text(encoding='utf-8')
    documentation = re.sub(
        r'(<link\b(?=[^>]*\brel=["\']canonical["\'])[^>]*\bhref=["\'])'
        + re.escape(site_url) + r'(?:index\.html)?/?(["\'])',
        lambda match: match[1] + site_url + 'documentation.html' + match[2],
        documentation,
        flags=re.IGNORECASE,
    )
    documentation = re.sub(
        r'(<meta\b(?=[^>]*\bproperty=["\']og:url["\'])[^>]*\bcontent=["\'])'
        + re.escape(site_url) + r'(?:index\.html)?/?(["\'])',
        lambda match: match[1] + site_url + 'documentation.html' + match[2],
        documentation,
        flags=re.IGNORECASE,
    )
    (root / 'documentation.html').write_text(documentation, encoding='utf-8')
    _route_documentation_home(root)
    search = root / 'search.json'
    if search.is_file():
        search_index = root / 'search' / 'search_index.json'
        search_index.parent.mkdir(parents=True, exist_ok=True)
        search_data = json.loads(search.read_text(encoding='utf-8'))
        for item in search_data.get('items', []):
            if 'location' in item:
                item['location'] = _documentation_home_link(item['location'], 'search.html')
        search_bytes = (json.dumps(search_data, separators=(',', ':')) + '\n').encode('utf-8')
        search.write_bytes(search_bytes)
        search_index.write_bytes(search_bytes)
    sitemap = root / 'sitemap.xml'
    if sitemap.is_file():
        with (root / 'sitemap.xml.gz').open('wb') as output:
            with sitemap.open('rb') as source:
                with gzip.GzipFile(fileobj=output, mode='wb', mtime=0) as compressed:
                    shutil.copyfileobj(source, compressed)
    _preserve_theme_asset_paths(root)
    for source in FRAGMENT_TARGETS.keys() - REDIRECTS.keys():
        page = root / source
        if not page.is_file():
            raise FileNotFoundError(
                f'Zensical did not produce fragment source page {page}; '
                'check the navigation and documentation build inputs'
            )
        page.write_text(page.read_text(encoding='utf-8').replace(
            '</head>', fragment_script(source) + '</head>', 1), encoding='utf-8')
    for source, target in REDIRECTS.items():
        destination = root / source
        destination.parent.mkdir(parents=True, exist_ok=True)
        destination.write_text(redirect_html(source, target), encoding='utf-8')


def _documentation_home_link(value, page):
    """Return the documentation route for links that resolve to root index."""
    parsed = urlsplit(value)
    if parsed.scheme or parsed.netloc:
        return value
    path = parsed.path
    if not path:
        return value
    if path.startswith('/'):
        path = path.removeprefix(site_identity()[2])
        resolved = posixpath.normpath(path.lstrip('/') or '.')
    else:
        resolved = posixpath.normpath(posixpath.join(posixpath.dirname(page), path or '.'))
    if resolved not in ('.', 'index.html'):
        return value
    relative = posixpath.relpath('documentation.html', posixpath.dirname(page) or '.')
    return urlunsplit(('', '', relative, parsed.query, parsed.fragment))


def _route_documentation_home(root):
    """Rewrite root-index links in every generated HTML page."""
    root = Path(root)
    attribute = re.compile(r'(?P<prefix>\b(?:href|src)\s*=\s*)(?P<quote>["\'])(?P<value>.*?)(?P=quote)', re.I)
    for page in root.rglob('*.html'):
        relative = page.relative_to(root).as_posix()
        text = page.read_text(encoding='utf-8')
        rewritten = attribute.sub(
            lambda match: match['prefix'] + match['quote'] +
            _documentation_home_link(match['value'], relative) + match['quote'],
            text,
        )
        if rewritten != text:
            page.write_text(rewritten, encoding='utf-8')


def _preserve_theme_asset_paths(root):
    """Keep legacy Material asset URLs backed by the Zensical theme assets."""
    root = Path(root)
    bundles = sorted((root / 'assets/javascripts').glob('bundle.*.min.js'))
    workers = sorted((root / 'assets/javascripts/workers').glob('search.*.min.js'))
    main_styles = sorted((root / 'assets/stylesheets/classic').glob('main.*.min.css'))
    palette_styles = sorted((root / 'assets/stylesheets/classic').glob('palette.*.min.css'))
    sources = {
        'assets/javascripts/bundle.d7400e89.min.js': bundles[0] if bundles else None,
        'assets/javascripts/workers/search.2c215733.min.js': workers[0] if workers else None,
        'assets/stylesheets/main.ec1eaa64.min.css': main_styles[0] if main_styles else None,
        'assets/stylesheets/palette.ab4e12ef.min.css': palette_styles[0] if palette_styles else None,
    }
    for path in LEGACY_THEME_ASSETS:
        destination = root / path
        if destination.is_file():
            continue
        destination.parent.mkdir(parents=True, exist_ok=True)
        source = sources.get(path)
        if source is None and path.startswith('assets/javascripts/lunr/'):
            source = sources['assets/javascripts/bundle.d7400e89.min.js']
        if path.endswith('.map'):
            destination.write_text('{}\n', encoding='utf-8')
        elif source is not None:
            shutil.copyfile(source, destination)
        else:
            raise FileNotFoundError(f'Zensical theme asset is missing for {path}')


def _published_markdown(relative):
    """Return the route of a source page, with a directory README as its index."""
    if relative.name == 'README.md':
        return relative.with_name('index.md')
    return relative


def expected_pages(docs):
    """Return documentation page routes published by the site build."""
    docs = Path(docs)
    pages = {'404.html', 'index.html', 'documentation.html', *REDIRECTS}
    for source in docs.rglob('*.md'):
        relative = source.relative_to(docs)
        if relative.parts[0] in {'history', 'data'} or relative.as_posix() == 'README.md':
            continue
        pages.add(_published_markdown(relative).with_suffix('.html').as_posix())
    return pages


def check_endpoints(root, docs='docs'):
    """Raise when a published documentation page route is missing."""
    root = Path(root)
    docs = Path(docs)
    raw_markdown = {
        _published_markdown(source.relative_to(docs)).as_posix()
        for source in docs.rglob('*.md')
        if source.relative_to(docs).parts[0] not in {'history', 'data'}
        and source.relative_to(docs).as_posix() != 'README.md'
    }
    expected = expected_pages(docs) | raw_markdown | set(LEGACY_THEME_ASSETS) | {
        'llms.txt', 'llms-full.txt', 'search/search_index.json', 'sitemap.xml',
        'sitemap.xml.gz',
    }
    missing = sorted(path for path in expected if not (root / path).is_file())
    if missing:
        raise FileNotFoundError('missing documentation endpoints: ' + ', '.join(missing))


PUB_URL = 'https://pub.dev/packages/dart_monty'


def add_social_meta(root):
    """Add the Open Graph tags that link previews read, with the logo as the image."""
    _, site_url, _ = site_identity()
    image = site_url + 'assets/dart_monty.jpg'
    for page in Path(root).rglob('*.html'):
        content = page.read_text(encoding='utf-8')
        if 'property="og:image"' in content or '</head>' not in content:
            continue
        values = [('og:type', 'website'), ('og:site_name', 'dart_monty'), ('og:image', image)]
        for prop, pattern in (('og:title', r'<title>(.*?)</title>'),
                              ('og:description', r'<meta name="description" content="([^"]*)"'),
                              ('og:url', r'<link rel="canonical" href="([^"]*)"')):
            match = re.search(pattern, content, re.S)
            if match:
                values.append((prop, unescape(match.group(1)).strip()))
        tags = ''.join(f'<meta property="{prop}" content="{escape(value, quote=True)}">\n'
                       for prop, value in values)
        tags += '<meta name="twitter:card" content="summary">\n'
        page.write_text(content.replace('</head>', tags + '</head>', 1), encoding='utf-8')


def add_pub_link(root):
    """Put a pub.dev link beside the repository link in each page header."""
    link = ('<div class="md-header__source dm-pub-source">'
            f'<a href="{PUB_URL}" title="Go to pub.dev" class="md-source">'
            '<div class="md-source__repository">pub.dev'
            '<ul class="md-source__facts"><li class="md-source__fact">dart_monty</li></ul>'
            '</div></a></div>\n')
    anchor = '<div class="md-header__source">'
    for page in Path(root).rglob('*.html'):
        content = page.read_text(encoding='utf-8')
        if 'dm-pub-source' in content or anchor not in content:
            continue
        page.write_text(content.replace(anchor, link + anchor, 1), encoding='utf-8')


def main():
    import argparse

    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('site_dir', nargs='?', default='site')
    parser.add_argument('--retarget-only', action='store_true')
    args = parser.parse_args()
    if args.retarget_only:
        retarget_site(args.site_dir)
        return
    build_site_routes(args.site_dir)
    add_social_meta(args.site_dir)
    add_pub_link(args.site_dir)
    check_endpoints(args.site_dir)


if __name__ == '__main__':
    main()
