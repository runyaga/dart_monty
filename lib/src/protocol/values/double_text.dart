/// The one rule for rendering a finite `double` as text that still reads as a
/// float.
library;

/// Renders a finite [v] so that the text still says "float".
///
/// Web compilers can render an integral double as integer text because their
/// runtime uses one numeric type for both values. This helper keeps float text
/// distinct from integer text.
///
/// Non-finite values are deliberately NOT handled here. `NaN` and the
/// infinities have no single spelling that is correct everywhere — Python
/// source wants `float('nan')`, the wire envelope wants `"NaN"`, and the demo
/// wants `nan` — so each caller must decide before reaching this function.
/// Passing one in is a caller bug rather than something to guess about.
String exactDoubleText(double v) {
  assert(v.isFinite, 'exactDoubleText is for finite doubles; got $v');

  // `-0.0` renders as `-0` on dart2js and would lose the sign the `.0` rule
  // below cannot restore, so it is spelled out.
  if (v == 0 && v.isNegative) return '-0.0';

  final text = '$v';
  // An exponent form (`1e+21`) already reads as a float in every consumer, so
  // only the bare-integer rendering needs the point appended.
  if (!text.contains('.') && !text.contains('e')) return '$text.0';

  return text;
}
