/// The structure of a TZif (RFC 8536) file: whether its bytes hold a whole
/// zoneinfo file.
///
/// Internal to the package. Nothing here is exported.
library;

import 'dart:typed_data';

/// Whether [data] is TZif (RFC 8536) whose header counts fit the file: the
/// version 1 block, and for version 2 and later the second block and a
/// footer between newlines. A truncated or mislabelled file is refused, as
/// jiff's parse refuses it; the transitions themselves are not checked.
bool isWholeTzif(Uint8List data) {
  final bytes = ByteData.sublistView(data);
  final v1 = _blockEnd(bytes, 0, 4);
  if (v1 == null) return false;
  if (bytes.getUint8(4) == 0) return true;
  final v2 = _blockEnd(bytes, v1, 8);
  if (v2 == null || v2 >= data.length || bytes.getUint8(v2) != 0x0A) {
    return false;
  }

  return data.indexOf(0x0A, v2 + 1) > v2;
}

/// The end of the TZif block whose header starts at [start], with times of
/// [timeSize] bytes; null when the header or its data does not fit.
int? _blockEnd(ByteData data, int start, int timeSize) {
  const headerLength = 44;
  const magic = 0x545A6966; // 'TZif'
  if (data.lengthInBytes < start + headerLength) return null;
  if (data.getUint32(start) != magic) return null;
  int count(int i) => data.getUint32(start + 20 + i * 4);

  final [isUt, isStd, leap, times, types, chars] = [
    for (var i = 0; i < 6; i++) count(i),
  ];
  if (types == 0 || chars == 0) return null;
  final end =
      start +
      headerLength +
      times * (timeSize + 1) +
      types * 6 +
      chars +
      leap * (timeSize + 4) +
      isStd +
      isUt;

  return end <= data.lengthInBytes ? end : null;
}
