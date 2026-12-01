/// The budget of the recursive fast path behind `MontyValue`'s `==`,
/// `hashCode`, `toJson` and `dartValue`.
///
/// Internal: not exported. Test budgets implement the walk limits.
library;

import 'dart:async';

import 'package:meta/meta.dart';

/// Limits for the recursive walk, and a count of how often it gave up.
///
/// The walk recurses while it stays within [maxDepth] levels and [maxVisits]
/// visits. Past either limit it restarts as a memoised walk on an explicit
/// stack, which is linear in distinct nodes and cannot overflow the stack.
///
/// The defaults apply unless the current zone installs a budget.
@internal
abstract interface class ValueGraphBudget {
  /// The default depth limit. dart2js overflowed the old recursion at 2,000.
  static const int defaultMaxDepth = 400;

  /// The default visit limit, 2^22.
  static const int defaultMaxVisits = 1 << 22;

  /// The depth limit.
  int get maxDepth;

  /// The visit limit.
  int get maxVisits;

  static const Symbol _zoneKey = #dart_monty.valueGraphBudget;

  /// The budget installed by an enclosing test zone, or null for the defaults.
  static ValueGraphBudget? get current =>
      Zone.current[_zoneKey] as ValueGraphBudget?;

  /// Counts one fallback.
  void recordFallback();
}
