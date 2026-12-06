part of 'host_bindings.dart';

typedef _StubToken = ({String text, int offset});
typedef _StubSymbol = ({String path, int line, int column});

int _lineEnd(String source) => source.lastIndexOf(RegExp(r'[\r\n]'));

Iterable<_StubSymbol> _stubSymbols(String source, String module) =>
    _StubScanner(source, module).scan();

// The scanner classifies bindings, not expression values or control flow.
final class _StubScanner {
  _StubScanner(this.source, this.module);

  final String source;
  final String module;
  final _symbols = <_StubSymbol>[];

  Never _refuse(int offset, String reason) {
    final line =
        RegExp(r'\r\n|[\r\n]').allMatches(source.substring(0, offset)).length +
        1;
    throw FormatException(
      'Cannot classify manual stub at line $line: $reason',
      source,
      offset,
    );
  }

  void _bind(_StubToken token, List<String> scope) {
    final before = source.substring(0, token.offset);
    _symbols.add((
      path: [if (module.isNotEmpty) module, ...scope, token.text].join('.'),
      line: RegExp(r'\r\n|[\r\n]').allMatches(before).length + 1,
      column: token.offset - _lineEnd(before),
    ));
  }

  Iterable<_StubSymbol> scan() {
    final scopes = <({int indent, List<String> path, bool function})>[];
    for (final line in _lines()) {
      final first = _firstToken(line);
      final indent = _indent(source, first.offset);
      while (true) {
        final current = scopes.lastOrNull;
        if (current == null || current.indent < indent) break;
        scopes.removeLast();
      }
      if (scopes.any((scope) => scope.function)) continue;
      final path = scopes.lastOrNull?.path ?? <String>[];
      final block = _statement(line, path);
      if (block != null) {
        scopes.add((
          indent: indent,
          path: block.path,
          function: block.function,
        ));
      }
    }
    return _symbols;
  }

  Iterable<_StubToken> _tokens() sync* {
    final lexeme = RegExp(
      r'\#[^\r\n]*|[a-zA-Z_]\w*|(?:0[xX][\da-fA-F_]+|0[oO][0-7_]+|0[bB][01_]+|(?:\d[\d_]*(?:\.[\d_]*)?|\.\d[\d_]*)(?:[eE][+-]?[\d_]+)?[jJ]?)|\*\*=|//=|<<=|>>=|:=|==|!=|<=|>=|\+=|-=|\*=|/=|%=|@=|&=|\|=|\^=|\*\*|//|<<|>>|\.\.\.|\\(?:\r\n|[\r\n])|\r\n|[\r\n]|[^\S\r\n]+|.',
    );
    var offset = 0;
    while (offset < source.length) {
      final start = offset;
      final char = source[offset];
      if (char == '"' || char == "'") {
        offset = _stringEnd(offset);
        yield (text: '<string>', offset: start);
        continue;
      }
      final match = lexeme.matchAsPrefix(source, offset);
      if (match == null) _refuse(offset, 'unknown token');
      final text = match.group(0);
      if (text == null) _refuse(offset, 'unknown token');
      offset = match.end;
      if (_stringPrefix(text, offset)) {
        final literal =
            _prefixedLiteral(text, start) ??
            _refuse(start, 'interpolated string requires expression parsing');
        offset = _stringEnd(offset);
        yield literal;
      } else {
        yield (text: text, offset: start);
      }
    }
  }

  bool _stringPrefix(String text, int offset) =>
      const {
        'r',
        'u',
        'b',
        'br',
        'rb',
        'f',
        'fr',
        'rf',
        't',
        'tr',
        'rt',
      }.contains(text.toLowerCase()) &&
      offset < source.length &&
      const {'"', "'"}.contains(source[offset]);

  int _stringEnd(int start) {
    final quote = source[start];
    final delimiter = source.startsWith(quote * 3, start) ? quote * 3 : quote;
    var offset = start + delimiter.length;
    while (offset < source.length) {
      if (source.startsWith(delimiter, offset)) {
        return offset + delimiter.length;
      }
      if (source[offset] == r'\') {
        offset += source.startsWith('\r\n', offset + 1) ? 3 : 2;
      } else {
        if (const {'\r', '\n'}.contains(source[offset]) &&
            delimiter.length == 1) {
          _refuse(start, 'unterminated string');
        }
        offset++;
      }
    }
    _refuse(start, 'unterminated string');
  }

  Iterable<List<_StubToken>> _lines() sync* {
    final tokens = <_StubToken>[];
    final brackets = <String>[];
    for (final token in _tokens()) {
      final text = token.text;
      if (text.startsWith('#')) {
        continue;
      }
      if (const {'\n', '\r\n', '\r'}.contains(text)) {
        if (brackets.isEmpty && tokens.isNotEmpty) {
          yield List.of(tokens);
          tokens.clear();
        }
        continue;
      }
      if (text.trim().isEmpty) continue;
      if (const {'<string>', '<bytes>'}.contains(text)) {
        tokens.add(token);
        continue;
      }
      _validateToken(token);
      _brackets(token, brackets);
      tokens.add(token);
    }
    if (brackets.isNotEmpty) _refuse(source.length, 'unclosed delimiter');
    if (tokens.isNotEmpty) yield tokens;
  }

  void _brackets(_StubToken token, List<String> brackets) {
    final text = token.text;
    if ('([{'.contains(text)) brackets.add(text);
    if (')]}'.contains(text)) {
      if (brackets.isEmpty ||
          '([{'.indexOf(brackets.removeLast()) != ')]}'.indexOf(text)) {
        _refuse(token.offset, 'unbalanced delimiter');
      }
    }
  }

  void _validateToken(_StubToken token) {
    final text = token.text;
    if (const {'global', 'nonlocal', ':='}.contains(text)) {
      _refuse(token.offset, text);
    }
    if (text.startsWith(r'\')) _refuse(token.offset, 'backslash continuation');
    if (RegExp(r'^(?:\d|\.\d)').hasMatch(text)) return;
    if (text.codeUnits.any((unit) => unit > 127)) {
      _refuse(token.offset, 'identifier requires Unicode normalization');
    }
    if (!RegExp(r'^[\w.]+$').hasMatch(text) && !_stubOperators.contains(text)) {
      _refuse(token.offset, 'unknown token');
    }
  }
}

T _firstToken<T>(List<T> items) => switch (items) {
  [final first, ...] => first,
  _ => throw StateError('Expected a token'),
};

T _lastToken<T>(List<T> items) => switch (items) {
  [..., final last] => last,
  _ => throw StateError('Expected a token'),
};

_StubToken _tokenAt(List<_StubToken> tokens, int index) =>
    tokens.elementAtOrNull(index) ?? (throw StateError('Expected a token'));

bool _name(String text) => RegExp(r'^[a-zA-Z_]\w*$').hasMatch(text);

bool _bindingName(String text) => _name(text) && !_stubKeywords.contains(text);

List<_StubToken> _unwrap(List<_StubToken> tokens) {
  if (tokens.isEmpty || !const {'(', '['}.contains(_firstToken(tokens).text)) {
    return tokens;
  }
  var depth = 0;
  for (var i = 0; i < tokens.length; i++) {
    if ('([{'.contains(_tokenAt(tokens, i).text)) depth++;
    if (')]}'.contains(_tokenAt(tokens, i).text)) depth--;
    if (depth == 0) {
      return i == tokens.length - 1 ? tokens.sublist(1, i) : tokens;
    }
  }
  return tokens;
}

int _find(List<_StubToken> tokens, String separator) {
  final parts = _split(tokens, separator);
  return parts.length == 1 ? -1 : _firstToken(parts).length;
}

List<List<_StubToken>> _split(List<_StubToken> tokens, String separator) {
  final parts = <List<_StubToken>>[];
  var depth = 0;
  var lambdas = 0;
  var start = 0;
  for (var i = 0; i < tokens.length; i++) {
    final text = _tokenAt(tokens, i).text;
    if (depth == 0 && text == 'lambda') lambdas++;
    if (_lambdaColon(depth, text, lambdas)) {
      lambdas--;
      continue;
    }
    if (depth == 0 && lambdas == 0 && text == separator) {
      parts.add(tokens.sublist(start, i));
      start = i + 1;
    }
    depth += _bracketDelta(text);
  }
  parts.add(tokens.sublist(start));
  return parts;
}

extension _StubStatements on _StubScanner {
  ({List<String> path, bool function})? _statement(
    List<_StubToken> tokens,
    List<String> scope,
  ) {
    if (tokens.isEmpty) return null;
    final body = _statementBody(tokens);
    final kind = _firstToken(body).text;
    if (kind == 'def' || kind == 'class') {
      return _declaration(body, scope, kind);
    }
    if (_isCompound(kind)) {
      _compound(body, scope, kind);
      return null;
    }
    if (_firstToken(tokens).text == '@') {
      return null;
    }
    _simpleList(tokens, scope);
    return null;
  }

  ({List<String> path, bool function})? _declaration(
    List<_StubToken> body,
    List<String> scope,
    String kind,
  ) {
    if (body.length < 3 || !_bindingName(_tokenAt(body, 1).text)) {
      _refuse(_firstToken(body).offset, 'incomplete declaration');
    }
    _bind(_tokenAt(body, 1), scope);
    final colon = _find(body, ':');
    if (colon < 0) _refuse(_firstToken(body).offset, 'missing suite');
    final child = [...scope, _tokenAt(body, 1).text];
    if (colon + 1 < body.length) {
      if (kind == 'class') _simpleList(body.sublist(colon + 1), child);
      return null;
    }
    return (path: child, function: kind == 'def');
  }

  void _compound(List<_StubToken> body, List<String> scope, String kind) {
    final colon = _find(body, ':');
    if (colon < 0) _refuse(_firstToken(body).offset, 'missing suite');
    final header = body.sublist(1, colon);
    _compoundHeader(header, scope, kind, _firstToken(body).offset);
    _simpleList(body.sublist(colon + 1), scope);
  }

  void _compoundHeader(
    List<_StubToken> header,
    List<String> scope,
    String kind,
    int offset,
  ) {
    switch (kind) {
      case 'for':
        final separator = _find(header, 'in');
        if (separator < 0) {
          _refuse(offset, 'missing for iterable');
        }
        _targets(header.sublist(0, separator), scope);
      case 'with':
        for (final item in _split(_unwrap(header), ',')) {
          final separator = _find(item, 'as');
          if (separator >= 0) _targets(item.sublist(separator + 1), scope);
        }
      case 'except':
        final separator = _find(header, 'as');
        if (separator >= 0) _targets(header.sublist(separator + 1), scope);
      default:
        break;
    }
  }

  void _simpleList(List<_StubToken> tokens, List<String> scope) {
    for (final statement in _split(tokens, ';')) {
      if (statement.isNotEmpty) _simple(statement, scope);
    }
  }

  void _simple(List<_StubToken> tokens, List<String> scope) {
    final first = _firstToken(tokens).text;
    if (first == 'import' || first == 'from') {
      _import(tokens, scope, first);
      return;
    }
    if (tokens.length == 1 &&
        const {'pass', 'break', 'continue'}.contains(first)) {
      return;
    }
    if (first == 'type') {
      _typeAlias(tokens, scope);
      return;
    }
    if (const {'match', 'case', '_'}.contains(first)) {
      _refuse(_firstToken(tokens).offset, first);
    }
    if (_assignment(tokens, scope)) return;
    _checkExpression(tokens);
  }

  void _import(List<_StubToken> tokens, List<String> scope, String first) {
    final start = first == 'import' ? 1 : _find(tokens, 'import') + 1;
    if (start == 0) _refuse(_firstToken(tokens).offset, 'incomplete import');
    for (final item in _split(
      _importItems(tokens.sublist(start), first),
      ',',
    )) {
      _importBinding(item, scope);
    }
  }

  bool _assignment(List<_StubToken> tokens, List<String> scope) {
    final annotation = _find(tokens, ':');
    final assignments = _split(tokens, '=');
    if (annotation >= 0 &&
        (assignments.length == 1 ||
            annotation < _firstToken(assignments).length)) {
      _targets(tokens.sublist(0, annotation), scope);
      return true;
    }
    if (assignments.length > 1) {
      for (final target in assignments.take(assignments.length - 1)) {
        _targets(target, scope);
      }
      return true;
    }
    for (final operator in const {
      '+=',
      '-=',
      '*=',
      '@=',
      '/=',
      '//=',
      '%=',
      '**=',
      '>>=',
      '<<=',
      '&=',
      '^=',
      '|=',
    }) {
      final index = _find(tokens, operator);
      if (index >= 0) {
        _targets(tokens.sublist(0, index), scope);
        return true;
      }
    }
    return false;
  }

  void _checkExpression(List<_StubToken> tokens) {
    if (_stubLiteral(tokens)) return;
    _refuse(
      _firstToken(tokens).offset,
      'unsupported ${_firstToken(tokens).text} statement',
    );
  }

  void _targets(List<_StubToken> tokens, List<String> scope) {
    if (tokens.isEmpty) _refuse(source.length, 'empty binding target');
    final items = _split(tokens, ',');
    if (items.length > 1) {
      for (final item in items) {
        if (item.isNotEmpty) _targets(item, scope);
      }
      return;
    }
    _target(tokens, scope);
  }

  void _target(List<_StubToken> tokens, List<String> scope) {
    final inner = _unwrap(tokens);
    if (inner.length != tokens.length) {
      if (inner.isNotEmpty) _targets(inner, scope);
    } else if (_firstToken(tokens).text == '*') {
      _targets(tokens.sublist(1), scope);
    } else if (tokens.length == 1 && _bindingName(_firstToken(tokens).text)) {
      _bind(_firstToken(tokens), scope);
    } else if (_lastToken(tokens).text == ']' ||
        (tokens.length > 2 &&
            _tokenAt(tokens, tokens.length - 2).text == '.')) {
      // Attribute and subscription stores do not bind their component names.
      return;
    } else {
      _refuse(_firstToken(tokens).offset, 'unknown binding target');
    }
  }
}

extension _StubHeaders on _StubScanner {
  List<_StubToken> _statementBody(List<_StubToken> tokens) {
    if (_firstToken(tokens).text != 'async') return tokens;
    final body = tokens.sublist(1);
    if (body.isEmpty ||
        !const {'def', 'for', 'with'}.contains(_firstToken(body).text)) {
      _refuse(_firstToken(tokens).offset, 'unsupported async statement');
    }
    return body;
  }

  void _typeAlias(List<_StubToken> tokens, List<String> scope) {
    final separator = _find(tokens, '=');
    if (!_typeAliasValue(tokens, separator)) {
      _refuse(_firstToken(tokens).offset, 'incomplete type alias');
    }
    final name = _tokenAt(tokens, 1);
    if (!_bindingName(name.text) ||
        !_typeAliasHeader(tokens.sublist(2, separator))) {
      _refuse(name.offset, 'unsupported type alias target');
    }
    _bind(name, scope);
  }

  List<_StubToken> _importItems(List<_StubToken> tokens, String kind) {
    if (kind == 'from') return _fromImportItems(tokens);
    if (tokens.any((token) => const {'(', ')'}.contains(token.text))) {
      _refuse(_firstToken(tokens).offset, 'parenthesized import');
    }
    return tokens;
  }

  List<_StubToken> _fromImportItems(List<_StubToken> tokens) {
    if (tokens.isNotEmpty && _firstToken(tokens).text == '[') {
      _refuse(_firstToken(tokens).offset, 'square bracket from import');
    }
    return _unwrap(tokens);
  }

  void _importBinding(List<_StubToken> item, List<String> scope) {
    if (item.isEmpty) return;
    if (item.any((token) => token.text == '*')) {
      _refuse(_firstToken(item).offset, 'star import has unknown bindings');
    }
    final alias = _find(item, 'as');
    final name = alias < 0 ? _firstToken(item) : _lastToken(item);
    if (!_bindingName(name.text)) {
      _refuse(name.offset, 'unknown import binding');
    }
    _bind(name, scope);
  }
}

bool _typeAliasHeader(List<_StubToken> tokens) =>
    tokens.isEmpty || _typeParameters(tokens);

_StubToken? _prefixedLiteral(String prefix, int start) {
  final lower = prefix.toLowerCase();
  if (lower.contains(RegExp('[ft]'))) return null;

  return (text: lower.contains('b') ? '<bytes>' : '<string>', offset: start);
}

bool _typeAliasValue(List<_StubToken> tokens, int separator) =>
    separator >= 2 &&
    separator < tokens.length - 1 &&
    _split(tokens, '=').length == 2;

bool _typeParameters(List<_StubToken> tokens) =>
    tokens.length > 2 &&
    _firstToken(tokens).text == '[' &&
    _unwrap(tokens).length == tokens.length - 2;

bool _stubLiteral(List<_StubToken> tokens) =>
    _adjacentStrings(tokens) ||
    (tokens.length == 1 && _firstToken(tokens).text == '...');

bool _adjacentStrings(List<_StubToken> tokens) =>
    const {'<string>', '<bytes>'}.contains(_firstToken(tokens).text) &&
    tokens.every((token) => token.text == _firstToken(tokens).text);

int _indent(String source, int offset) {
  var indent = 0;
  final start = _lineEnd(source.substring(0, offset)) + 1;
  for (var i = start; i < offset; i++) {
    switch (source[i]) {
      case '\t':
        indent += 8 - indent % 8;
      case '\f':
        indent = 0;
      default:
        indent++;
    }
  }
  return indent;
}

bool _isCompound(String kind) => const {
  'if',
  'elif',
  'else',
  'try',
  'except',
  'finally',
  'while',
  'for',
  'with',
}.contains(kind);

int _bracketDelta(String text) =>
    const {
      '(': 1,
      '[': 1,
      '{': 1,
      ')': -1,
      ']': -1,
      '}': -1,
    }[text] ??
    0;

bool _lambdaColon(int depth, String text, int lambdas) =>
    depth == 0 && text == ':' && lambdas > 0;

const _stubKeywords = {
  'False',
  'None',
  'True',
  'and',
  'as',
  'assert',
  'async',
  'await',
  'break',
  'class',
  'continue',
  'def',
  'del',
  'elif',
  'else',
  'except',
  'finally',
  'for',
  'from',
  'global',
  'if',
  'import',
  'in',
  'is',
  'lambda',
  'nonlocal',
  'not',
  'or',
  'pass',
  'raise',
  'return',
  'try',
  'while',
  'with',
  'yield',
};

const _stubOperators = {
  '(',
  ')',
  '[',
  ']',
  '{',
  '}',
  ':',
  ';',
  ',',
  '.',
  '...',
  '+',
  '-',
  '*',
  '/',
  '%',
  '@',
  '&',
  '|',
  '^',
  '~',
  '<',
  '>',
  '=',
  '**',
  '//',
  '<<',
  '>>',
  '==',
  '!=',
  '<=',
  '>=',
  '+=',
  '-=',
  '*=',
  '/=',
  '%=',
  '@=',
  '&=',
  '|=',
  '^=',
  '**=',
  '//=',
  '<<=',
  '>>=',
};
