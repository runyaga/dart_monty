#!/usr/bin/env python3
"""Check the documentation index."""

from __future__ import annotations

from pathlib import Path
import re
import tomllib

from docs_check_common import display, visible_lines, visible_text_lines, without_inline_code
from docs_gate_common import run_check


LINK = re.compile(r'!?(?:\[[^]]*\])\(\s*(<[^>]*>|[^\s)]+)')
ATX_HEADING = re.compile(r'^\s{0,3}(#{1,6})\s+\S')
SETEXT_UNDERLINE = re.compile(r'^\s{0,3}(=+|-+)\s*$')
DEFINITION = re.compile(r'^\s{0,3}\[([^]]+)\]:\s*(<[^>]*>|[^\s]+)')
DEFINITION_START = re.compile(r'^\s{0,3}\[([^]]+)\]:\s*$')
DEFINITION_DESTINATION = re.compile(r'^\s*(<[^>]*>|[^\s]+)')
REFERENCE = re.compile(r'!?(?:\[([^]]+)\])\[([^]]*)\]')
SHORTCUT = re.compile(r'(?<!\])!?\[([^]]+)\](?![\[(])')
LIST_OR_QUOTE = re.compile(r'^\s{0,3}(?:[-*+]\s+|\d+[.)]\s+|>)')
THEMATIC_BREAK = re.compile(r'^\s{0,3}(?:(?:[-*_]\s*){3,})$')
INDENTED_CODE = re.compile(r'^(?: {4}|\t)')
TABLE_DIVIDER = re.compile(
    r'^\s*\|?\s*:?-+:?\s*(?:\|\s*:?-+:?\s*)+\|?\s*$'
)
GENERATED_SITE_LINKS = frozenset({'demos/index.html'})


def label(value: str) -> str:
    """Normalize a Markdown reference label."""
    return ' '.join(value.lower().split())


def markdown_headings(lines: list[tuple[int, str]]) -> list[tuple[int, int, int]]:
    """Return (start line, level, end line) triples for Markdown headings."""
    result = []
    for index, (number, line) in enumerate(lines):
        atx = ATX_HEADING.match(line)
        if atx:
            result.append((number, len(atx.group(1)), number))
        if index == 0:
            continue
        previous_number, previous = lines[index - 1]
        setext = SETEXT_UNDERLINE.match(line)
        if (
            setext
            and number == previous_number + 1
            and previous.strip()
            and not ATX_HEADING.match(previous)
            and not INDENTED_CODE.match(previous)
            and not LIST_OR_QUOTE.match(previous)
            and not THEMATIC_BREAK.match(previous)
        ):
            result.append((previous_number, 1 if setext.group(1)[0] == '=' else 2, number))
    return result


def table_lines(lines: list[tuple[int, str]]) -> set[int]:
    """Return line numbers that form simple pipe tables."""
    result = set()
    for index, (number, line) in enumerate(lines):
        if not TABLE_DIVIDER.match(line) or index == 0:
            continue
        previous_number, previous = lines[index - 1]
        if previous_number != number - 1 or '|' not in previous:
            continue
        result.update({previous_number, number})
        following = index + 1
        last_number = number
        while following < len(lines):
            candidate_number, candidate = lines[following]
            if candidate_number != last_number + 1 or not candidate.strip() or '|' not in candidate:
                break
            result.add(candidate_number)
            last_number = candidate_number
            following += 1
    return result


def index_pages(root: Path) -> list[Path]:
    """Return documentation pages that the index lists."""
    docs = root / 'docs'
    return sorted(
        path for path in docs.rglob('*.md')
        if path != docs / 'README.md'
        and not path.is_relative_to(docs / 'history')
        and not path.is_relative_to(docs / 'data')
        and not path.is_relative_to(docs / 'llm')
    )


def llm_pages(root: Path) -> list[Path]:
    """Return agent-only documentation pages."""
    return sorted((root / 'docs/llm').rglob('*.md'))


def is_llm_page(root: Path, path: Path) -> bool:
    """Report whether a path belongs to agent-only documentation."""
    return path.resolve().is_relative_to((root / 'docs/llm').resolve())


def index_links(root: Path) -> list[tuple[int, Path, str, bool]]:
    """Return local links from the documentation index."""
    index = root / 'docs' / 'README.md'
    result = []
    rendered = []
    in_comment = False
    for line in index.read_text(encoding='utf-8').splitlines():
        text, in_comment = without_html_comments(line, in_comment)
        rendered.append(text)
    lines = visible_text_lines('\n'.join(rendered))
    definitions: dict[str, str] = {}
    definition_lines = set()
    index_number = 0
    while index_number < len(lines):
        number, line = lines[index_number]
        text = without_inline_code(line)
        definition = DEFINITION.match(text)
        if definition:
            definitions[label(definition.group(1))] = definition.group(2)
            definition_lines.add(number)
            index_number += 1
            continue
        start = DEFINITION_START.match(text)
        if start and index_number + 1 < len(lines):
            destination_number, destination_line = lines[index_number + 1]
            destination = (
                DEFINITION_DESTINATION.match(without_inline_code(destination_line))
                if destination_number == number + 1 else None
            )
            next_is_definition = destination and (
                DEFINITION.match(without_inline_code(destination_line))
                or DEFINITION_START.match(without_inline_code(destination_line))
            )
            if destination and not next_is_definition:
                definitions[label(start.group(1))] = destination.group(1)
                definition_lines.update({number, destination_number})
                index_number += 2
                continue
        index_number += 1

    def add(number: int, raw_target: str) -> None:
        """Add one local target to the index result."""
        target = raw_target.strip('<>')
        path_part, _, _ = target.partition('#')
        if path_part and not path_part.startswith(('http:', 'https:', 'mailto:')):
            result.append((number, index.parent / path_part, path_part, path_part.endswith('.md')))

    for number, line in lines:
        text = without_inline_code(line)
        for raw_target in LINK.findall(text):
            add(number, raw_target)
        if number in definition_lines:
            continue
        for text_label, reference_label in REFERENCE.findall(text):
            target = definitions.get(label(reference_label or text_label))
            if target is not None:
                add(number, target)
        for text_label in SHORTCUT.findall(text):
            target = definitions.get(label(text_label))
            if target is not None:
                add(number, target)
    return result


def has_first_paragraph(path: Path) -> bool:
    """Report whether a page has text after its H1."""
    lines = visible_lines(path)
    headings = markdown_headings(lines)
    h1_ends = {end for _, level, end in headings if level == 1}
    heading_lines = {number for start, _, end in headings for number in (start, end)}
    tables = table_lines(lines)
    after_h1 = False
    in_comment = False
    for number, line in lines:
        if not after_h1:
            if number in h1_ends:
                after_h1 = True
            continue
        text, in_comment = without_html_comments(line, in_comment)
        if not text.strip():
            continue
        if (
            number in heading_lines
            or number in tables
            or INDENTED_CODE.match(text)
            or LIST_OR_QUOTE.match(text)
            or THEMATIC_BREAK.match(text)
        ):
            return False
        return True
    return False


def without_html_comments(line: str, in_comment: bool) -> tuple[str, bool]:
    """Remove HTML comments from one line while preserving surrounding text."""
    result = ''
    remaining = line
    while remaining:
        if in_comment:
            end = remaining.find('-->')
            if end < 0:
                return result, True
            remaining = remaining[end + 3:]
            in_comment = False
            continue
        start = remaining.find('<!--')
        if start < 0:
            return result + remaining, False
        result += remaining[:start]
        remaining = remaining[start + 4:]
        in_comment = True
    return result, in_comment


def documentation_config(root: Path) -> dict:
    """Read the Zensical TOML settings used by documentation gates."""
    return tomllib.loads((root / 'zensical.toml').read_text(encoding='utf-8'))['project']


def nav_entries(value) -> list[tuple[str | None, str]]:
    """Flatten Zensical nav entries in source order."""
    result = []
    for item in value:
        if not isinstance(item, dict) or len(item) != 1:
            raise ValueError('zensical.toml: invalid nav entry')
        title, destination = next(iter(item.items()))
        if isinstance(destination, list):
            result.extend((title, path) for _, path in nav_entries(destination))
        elif isinstance(destination, str):
            result.append((title, destination))
        else:
            raise ValueError(f'zensical.toml: invalid nav destination: {destination!r}')
    return result


def nav_pages(root: Path) -> list[str]:
    """Read local page destinations from the Zensical nav."""
    try:
        entries = nav_entries(documentation_config(root)['nav'])
    except (KeyError, TypeError, tomllib.TOMLDecodeError) as error:
        raise ValueError(f'zensical.toml: invalid nav: {error}') from error
    result = []
    for _, value in entries:
        if value.startswith(('https:', 'http:')):
            continue
        value = value.split('#', 1)[0]
        if not value.endswith('.md'):
            raise ValueError(f'zensical.toml: unsupported nav destination: {value}')
        result.append(value)
    return result


def navigation_groups(root: Path) -> list[tuple[str, list[str]]]:
    """Read nav groups with only the leading documentation self-entry omitted."""
    nav = documentation_config(root)['nav']
    if nav and nav[0] == {'Documentation': 'README.md'}:
        nav = nav[1:]
    groups = []
    for item in nav:
        title, value = next(iter(item.items()))
        pages = [path for _, path in nav_entries([item])]
        groups.append((title, pages))
    return groups


def llmstxt_groups(root: Path) -> list[tuple[str, list[str]]]:
    """Read ordered LLM section groups from the configured plugin."""
    sections = documentation_config(root)['plugins']['llmstxt']['sections']
    if not isinstance(sections, dict):
        raise ValueError('zensical.toml: llmstxt sections must be a mapping')
    return [(title, list(pages)) for title, pages in sections.items()]


def index_groups(root: Path) -> list[tuple[str, list[str]]]:
    """Group indexed pages under their H2 headings in source order."""
    index = root / 'docs/README.md'
    rendered = []
    in_comment = False
    for line in index.read_text().splitlines():
        text, in_comment = without_html_comments(line, in_comment)
        rendered.append(text)
    lines = visible_text_lines('\n'.join(rendered))
    headings = []
    for start, level, end in markdown_headings(lines):
        if level == 2:
            text = rendered[start - 1].strip()
            if start == end:
                text = re.sub(r'^##\s+|\s+#+\s*$', '', text)
            headings.append((start, text))
    groups = []
    heading_index = 0
    for number, _, target, is_page in index_links(root):
        if not is_page:
            continue
        while heading_index < len(headings) and headings[heading_index][0] < number:
            groups.append((headings[heading_index][1], []))
            heading_index += 1
        if not groups:
            groups.append(('', []))
        groups[-1][1].append(target)
    groups.extend((title, []) for _, title in headings[heading_index:])
    return groups


def nav_findings(root: Path) -> list[str]:
    """Compare the local Zensical nav pages with the documentation index."""
    nav = nav_pages(root)
    listed = {path.resolve() for _, path, _, is_page in index_links(root) if is_page}
    docs = root / 'docs'
    findings = []
    resolved_nav = {(docs / value).resolve() for value in nav}
    for value in sorted(set(nav)):
        path = (docs / value).resolve()
        if is_llm_page(root, path):
            findings.append(f'zensical.toml: agent-only page appears in nav: {value}')
        if not path.is_file():
            findings.append(f'zensical.toml: nav page does not exist: {value}')
        leading_self = value == 'README.md' and nav[0] == value and nav.count(value) == 1
        if path not in listed and not leading_self:
            findings.append(f'zensical.toml: nav page is not indexed: {value}')
        if nav.count(value) > 1:
            findings.append(f'zensical.toml: nav page is repeated: {value}')
    for path in sorted(listed - resolved_nav):
        findings.append(f'zensical.toml: indexed page is absent from nav: {path.relative_to(root.resolve())}')
    expected = index_groups(root)
    for name, read_groups in [('nav', navigation_groups), ('llmstxt', llmstxt_groups)]:
        try:
            groups = read_groups(root)
            if name == 'llmstxt':
                agent_groups = [(title, pages) for title, pages in groups
                                if title == 'LLM only']
                groups = [(title, pages) for title, pages in groups
                          if title != 'LLM only']
                required = {page.relative_to(docs).as_posix() for page in llm_pages(root)}
                agent_pages = [page for _, pages in agent_groups for page in pages]
                if required and len(agent_groups) != 1:
                    findings.append('zensical.toml: expected one LLM only section')
                for page in sorted(required - set(agent_pages)):
                    findings.append(f'zensical.toml: agent-only page is absent from llmstxt: {page}')
                for page in agent_pages:
                    if page not in required:
                        findings.append(f'zensical.toml: invalid agent-only page in llmstxt: {page}')
                    if agent_pages.count(page) > 1:
                        findings.append(f'zensical.toml: agent-only page is repeated in llmstxt: {page}')
            if groups != expected:
                findings.append(f'zensical.toml: {name} section names or page order differ from docs/README.md')
        except ValueError as error:
            findings.append(str(error))
    return findings


def check(root: Path) -> list[str]:
    """Return documentation index findings."""
    index = root / 'docs' / 'README.md'
    if not index.exists():
        return ['docs/README.md:1: documentation index does not exist']

    findings = nav_findings(root)
    listed: dict[Path, list[int]] = {}
    docs = root / 'docs'
    for number, target, text, is_page in index_links(root):
        if text in GENERATED_SITE_LINKS:
            continue
        if not target.exists():
            findings.append(f'{display(root, index)}:{number}: linked file does not exist: {text}')
            continue
        if not is_page:
            continue
        resolved = target.resolve()
        if is_llm_page(root, target):
            findings.append(f'{display(root, index)}:{number}: agent-only page appears in README: {text}')
            continue
        if resolved.is_relative_to((docs / 'history').resolve()) or resolved.is_relative_to(
            (docs / 'data').resolve()
        ):
            findings.append(f'{display(root, index)}:{number}: index links an excluded page: {text}')
            continue
        listed.setdefault(resolved, []).append(number)

    for page in index_pages(root):
        resolved = page.resolve()
        locations = listed.get(resolved, [])
        if not locations:
            findings.append(f'{display(root, page)}:1: page is not linked from docs/README.md')
            continue
        if len(locations) > 1:
            for number in locations[1:]:
                findings.append(f'{display(root, index)}:{number}: page is linked more than once: {page.relative_to(docs).as_posix()}')
        h1_count = sum(level == 1 for _, level, _ in markdown_headings(visible_lines(page)))
        if h1_count != 1:
            findings.append(f'{display(root, page)}:1: listed page must have exactly one H1')
        if not has_first_paragraph(page):
            findings.append(f'{display(root, page)}:1: listed page has no first paragraph after its H1')
    return findings


def main() -> int:
    return run_check(check)


if __name__ == '__main__':
    raise SystemExit(main())
