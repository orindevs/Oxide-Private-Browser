/// SHA-256 checks for finished downloads. Pure Dart.
class Checksum {
  Checksum._();

  static final RegExp _hex64 = RegExp(r'^[0-9a-f]{64}$');

  /// Accepts the value as people copy it: upper or lower case, with spaces or colons between pairs.
  /// Null when it is not 64 hex characters.
  static String? normalize(String input) {
    final s = input.replaceAll(RegExp(r'[\s:]'), '').toLowerCase();
    return _hex64.hasMatch(s) ? s : null;
  }

  static bool matches(String actualHex, String expectedInput) {
    final expected = normalize(expectedInput);
    return expected != null && expected == actualHex.toLowerCase();
  }
}
