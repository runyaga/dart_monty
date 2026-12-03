// Every published demo page under `/demos/` must LOAD AND BOOT in a real
// browser, and every web entrypoint must EXECUTE there.
//
// Tagged `demo` and skipped by default: it compiles the demo entrypoints and
// drives Chrome and Firefox. Run it through its owner, which builds the site
// first:
//
//   bash tool/check_demo_pages.sh
//
// Running `dart test test/legacy/dart_monty/integration/demo_page_boot_test.dart`
// directly works too, against an already-assembled `build/demo-site/demos/`.

// TAGGED `demo` AND DELIBERATELY NOT `integration`. The CI `test-integration`
// job runs `dart test --run-skipped --tags=integration` over the whole suite,
// and this file needs an ASSEMBLED SITE that only tool/check_demo_pages.sh
// builds. Carrying the `integration` tag would break that job on every run.
@Tags(['demo'])
@TestOn('vm')
@Timeout(Duration(minutes: 20))
library;

import 'dart:convert';
import 'dart:io';

import 'package:collection/collection.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';

import 'demo_harness.dart';

/// Where `tool/check_demo_pages.sh` assembles the site, with interactive demos
/// served exclusively under `$_siteDir/demos/`.
const _siteDir = 'build/demo-site';
const _demosSubdir = 'demos';

void main() {
  // DISCOVERED FROM git ls-files, NEVER ENUMERATED. Adding a page or an
  // entrypoint extends this suite automatically, and — because every page must
  // raise a boot signal and every entrypoint must be loaded by a page — it
  // FAILS until it is actually covered.
  final pages = trackedFiles('example/web/web/*.html');
  final entrypoints = trackedFiles('example/web/bin/*.dart');
  final scope = (Platform.environment['DEMO_SMOKE_SCOPE'] ?? 'demos')
      .trim()
      .toLowerCase();
  final includeDocs = scope == 'all';
  final manifest = File('$_siteDir/page-manifest.json');
  final references = includeDocs && manifest.existsSync()
      ? (jsonDecode(manifest.readAsStringSync()) as List)
            .cast<Map<String, dynamic>>()
            .where((e) => e['kind'] != 'executable')
            .map((e) => e['path'] as String)
            .toList()
      : <String>[];

  // page path -> the example `<option value>` keys it declares.
  final exampleKeysByPage = <String, List<String>>{
    for (final page in pages) page: exampleKeysIn(page),
  };
  // page path -> the *.dart.js bundles it loads.
  final scriptsByPage = <String, List<String>>{
    for (final page in pages) page: scriptsLoadedBy(page),
  };
  // entrypoint path -> the pages that load its compiled bundle.
  final pagesByEntrypoint = <String, List<String>>{
    for (final entry in entrypoints)
      entry: [
        for (final page in pages)
          if (scriptsByPage[page]!.contains(
            '${p.basenameWithoutExtension(entry)}.dart.js',
          ))
            page,
      ],
  };

  final prefix = demoSitePrefix();
  final demosPrefix = '$prefix$_demosSubdir/';
  final compiler = demoCompiler();
  final browserName = demoBrowserName();

  late DemoServer server;
  late DemoBrowser browser;
  final loads = <String, PageLoad>{};
  // Requests answered while each page was loading, sliced out of the one
  // server log by position. Per-page slicing keeps a 404 attributable.
  final requestsByPage = <String, List<ServedRequest>>{};

  setUpAll(() async {
    final site = Directory(_siteDir);
    final demosDir = Directory(p.join(_siteDir, _demosSubdir));
    if (!demosDir.existsSync()) {
      fail(
        '${demosDir.path} does not exist. This suite drives the ASSEMBLED '
        'demos subtree, not the source tree.\n'
        '  Build it first:  bash tool/check_demo_pages.sh --demo-build-only',
      );
    }
    final requiredExts = compiler == 'dart2wasm'
        ? const ['.dart.wasm', '.dart.mjs']
        : const ['.dart.js'];
    for (final entry in entrypoints) {
      final base = p.basenameWithoutExtension(entry);
      for (final ext in requiredExts) {
        final bundle = p.join(_siteDir, _demosSubdir, '$base$ext');
        if (!File(bundle).existsSync()) {
          fail(
            '$bundle is missing — $entry was never compiled into demos/.\n'
            '  Rebuild:  bash tool/check_demo_pages.sh --demo-build-only',
          );
        }
      }
    }

    final executable = DemoBrowser.locate(browserName);
    if (executable == null) {
      final envVar = browserName == 'firefox'
          ? 'FIREFOX_EXECUTABLE'
          : 'CHROME_EXECUTABLE';
      fail(
        'No $browserName binary found. Set $envVar, '
        'or run this through tool/check_demo_pages.sh, which skips visibly '
        'instead of passing.',
      );
    }

    server = await DemoServer.bind(
      site.absolute.path,
      prefix: prefix,
      compiler: compiler,
    );
    addTearDown(server.close);
    browser = await DemoBrowser.launch(browserName, executable);
    addTearDown(() => browser.close());

    for (final page in pages) {
      // Each interactive page starts with a pristine temporary profile.
      if (loads.isNotEmpty) {
        await browser.close();
        browser = await DemoBrowser.launch(browserName, executable);
      }
      final name = p.basename(page);
      final before = server.requests.length;
      loads[page] = await browser.load(
        name,
        '${server.origin}$demosPrefix$name',
      );
      requestsByPage[page] = server.requests.sublist(before);
    }
  });

  group('published page boots in headless browser', () {
    for (final page in pages) {
      test(page, () {
        final load = loads[page];
        expect(load, isNotNull, reason: '$page was never loaded');

        final problems = <String>[];

        for (final request in requestsByPage[page]!) {
          if (!request.failed) continue;
          if (request.path.endsWith('/favicon.ico')) continue;
          problems.add('failed request: $request');
        }

        if (load!.error != null) {
          problems.add('the demo declared a boot failure: ${load.error}');
        }
        if (load.ready == null) {
          problems.add(
            'no boot signal after ${load.elapsed.inSeconds}s — the page never '
            'set window.__montyDemoReady. A page can return 200 and still '
            'throw on load, 404 its own script, or fail to boot WASM.',
          );
        }

        problems
          ..addAll(load.exceptions.map((e) => 'uncaught JS: $e'))
          ..addAll(load.consoleErrors);

        final declared = exampleKeysByPage[page]!;
        if (declared.isEmpty) {
          if (load.exampleKeys.isNotEmpty) {
            problems.add(
              'the live page offers examples ${load.exampleKeys} that its '
              'source does not declare — the static parse in exampleKeysIn() '
              'has stopped matching, so the suite is running fewer tests than '
              'there are examples',
            );
          }
        } else {
          if (!load.hasExampleRunner) {
            problems.add(
              'declares ${declared.length} example(s) but exposes no '
              'window.__montyRunExample, so none of them can be run.',
            );
          }
          if (load.exampleKeys.isEmpty) {
            problems.add(
              'the runtime option selector matched NOTHING while the source '
              'declares ${declared.length} example(s) — a gate that discovers '
              'zero subjects verifies nothing',
            );
          } else if (!const ListEquality<String>().equals(
            load.exampleKeys,
            declared,
          )) {
            problems.add(
              'the examples offered at runtime ${load.exampleKeys} differ from '
              'the ones declared in source $declared',
            );
          }
        }

        expect(
          problems,
          isEmpty,
          reason:
              '$page did not boot cleanly:\n'
              '${problems.map((e) => '    - $e').join('\n')}\n'
              '${load.describe()}',
        );
      });
    }
  });

  if (includeDocs) {
    group('assembled documentation and utility pages', () {
      test('manifest covers documentation', () {
        expect(references, isNotEmpty);
      });
      for (final page in references) {
        test(page, () async {
          final load = await browser.load(
            page,
            '${server.origin}$prefix$page',
            reference: true,
          );
          expect(load.ready, 'reference', reason: load.describe());
          expect(load.exceptions, isEmpty, reason: load.describe());
          expect(load.consoleErrors, isEmpty, reason: load.describe());
        });
      }
      test('404.html loads assets cleanly on nested missing URL', () async {
        final before = server.requests.length;
        final load = await browser.load(
          'nested-404.html',
          '${server.origin}${prefix}missing/nested/page.html',
          reference: true,
        );
        final assetRequests = server.requests
            .sublist(before)
            .where((r) => !r.path.endsWith('/missing/nested/page.html'))
            .where((r) => !r.path.endsWith('/favicon.ico'))
            .toList();
        final detail = load.describe();
        expect(load.ready, 'reference', reason: detail);
        expect(load.exceptions, isEmpty, reason: detail);
        expect(
          assetRequests.where((r) => r.failed),
          isEmpty,
          reason: 'nested 404 failed asset fetches: $assetRequests',
        );
      });
    });
  }

  group('demo example runs and the page renders it as a success', () {
    for (final page in pages) {
      for (final key in exampleKeysByPage[page]!) {
        test('$page [$key]', () {
          final load = loads[page]!;
          final run = load.examples.firstWhereOrNull((e) => e.key == key);
          expect(
            run,
            isNotNull,
            reason:
                'the "$key" example on $page was never run.\n'
                '${load.describe()}',
          );
          expect(
            run!.ok,
            isTrue,
            reason:
                '$page rendered the "$key" example as a FAILURE.\n'
                '    status: ${run.status}\n'
                '    detail: ${run.detail}\n'
                "  This is the page's own verdict — its status label and its "
                'error node — not a console heuristic.',
          );
        });
      }
    }
  });

  group('web entrypoint executes in the browser', () {
    for (final entry in entrypoints) {
      test(entry, () {
        final name = p.basenameWithoutExtension(entry);
        final hosts = pagesByEntrypoint[entry]!;

        expect(
          hosts,
          isNotEmpty,
          reason:
              'No published page loads $name.dart.js, so $entry is compiled '
              'and never executed.\n  Either add a page that loads it, or '
              'delete the entrypoint.',
        );

        for (final host in hosts) {
          final load = loads[host]!;
          expect(
            load.ready,
            equals(name),
            reason:
                '$host loads $name.dart.js but its boot signal is '
                '${load.ready ?? '<none>'}, not "$name" — the compiled '
                'entrypoint did not run to its ready point.\n'
                '${load.describe()}',
          );
          final expectedBundles = compiler == 'dart2wasm'
              ? [
                  '/$_demosSubdir/$name.dart.mjs',
                  '/$_demosSubdir/$name.dart.wasm',
                ]
              : ['/$_demosSubdir/$name.dart.js'];
          for (final suffix in expectedBundles) {
            final served = requestsByPage[host]!
                .where((r) => r.path.endsWith(suffix))
                .toList();
            expect(
              served,
              isNotEmpty,
              reason: '$host never fetched $suffix at all.',
            );
            expect(
              served.where((r) => r.failed),
              isEmpty,
              reason:
                  '$host fetched $suffix and the server could not serve '
                  'it: ${served.join(', ')}',
            );
          }
        }
      });
    }
  });

  test('every demo class is covered, and the counts are stated', () {
    expect(
      pages.length,
      equals(
        Directory('example/web/web')
            .listSync()
            .whereType<File>()
            .where((f) => f.path.endsWith('.html'))
            .length,
      ),
      reason:
          'git ls-files found ${pages.length} published page(s) but '
          'example/web/web/ holds a different number of .html files. An '
          'untracked page is one that deploys and is never checked.',
    );
    expect(
      entrypoints.length,
      equals(
        Directory('example/web/bin')
            .listSync()
            .whereType<File>()
            .where((f) => f.path.endsWith('.dart'))
            .length,
      ),
      reason: 'an untracked entrypoint is one nothing compiles or runs',
    );
    final exampleCount = exampleKeysByPage.values.fold<int>(
      0,
      (sum, keys) => sum + keys.length,
    );
    expect(
      exampleCount,
      greaterThan(0),
      reason:
          'no page declares a single <option value> example. Either the '
          'dropdowns are gone or exampleKeysIn() has stopped matching; both '
          'turn this suite into a page-load check.',
    );
    // Coverage counts belong in CI logs alongside the green check.
    // ignore: avoid_print
    print(
      'demo coverage: ${pages.length} published page(s), '
      '${entrypoints.length} web entrypoint(s), '
      '$exampleCount selectable example(s) — all executed',
    );
  });

  test('control hook returning false fails the harness', () async {
    final dir = Directory.systemTemp.createTempSync('demo_harness_neg_');
    addTearDown(() => dir.deleteSync(recursive: true));
    File(p.join(dir.path, 'false_controls.html')).writeAsStringSync('''
<!doctype html>
<html><body><script>
window.__montyCheckControls = () => false;
window.__montyDemoReady = 'neg_fixture';
</script></body></html>
''');
    final negServer = await DemoServer.bind(dir.path, prefix: '/');
    addTearDown(negServer.close);
    final load = await browser.load(
      'false_controls.html',
      '${negServer.origin}/false_controls.html',
    );
    expect(load.error, contains('Control check returned false'));
  });
}
