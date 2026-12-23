import 'dart:math';

/// Options for the password generator sheet. Lowercase letters are always used,
/// so a password is never empty even when every other class is switched off.
class PasswordOptions {
  final int length;
  final bool uppercase;
  final bool numbers;
  final bool symbols;

  const PasswordOptions({
    this.length = 20,
    this.uppercase = true,
    this.numbers = true,
    this.symbols = true,
  });

  static const int minLength = 8;
  static const int maxLength = 64;

  PasswordOptions copyWith({int? length, bool? uppercase, bool? numbers, bool? symbols}) => PasswordOptions(
        length: length ?? this.length,
        uppercase: uppercase ?? this.uppercase,
        numbers: numbers ?? this.numbers,
        symbols: symbols ?? this.symbols,
      );
}

/// Builds random passwords from the chosen character classes. Pure Dart, unit-tested.
/// Every enabled class appears at least once, then the characters are shuffled.
class PasswordGenerator {
  PasswordGenerator._();

  static const String lowercase = 'abcdefghijklmnopqrstuvwxyz';
  static const String uppercaseChars = 'ABCDEFGHIJKLMNOPQRSTUVWXYZ';
  static const String digits = '0123456789';
  // Only characters that every login form accepts. No quotes, backslashes, or spaces.
  static const String symbolChars = '!@#\$%^&*()-_=+[]{};:,.?';

  static int clampLength(int n) => n.clamp(PasswordOptions.minLength, PasswordOptions.maxLength);

  static String generate(PasswordOptions opts, {Random? random}) {
    final rng = random ?? Random.secure();
    final length = clampLength(opts.length);
    final classes = <String>[
      lowercase,
      if (opts.uppercase) uppercaseChars,
      if (opts.numbers) digits,
      if (opts.symbols) symbolChars,
    ];
    final all = classes.join();
    final chars = <String>[
      // One from each enabled class, so the result always satisfies the chosen rules.
      for (final c in classes) c[rng.nextInt(c.length)],
      for (var i = classes.length; i < length; i++) all[rng.nextInt(all.length)],
    ];
    // Fisher-Yates shuffle so the guaranteed characters are not always at the front.
    for (var i = chars.length - 1; i > 0; i--) {
      final j = rng.nextInt(i + 1);
      final tmp = chars[i];
      chars[i] = chars[j];
      chars[j] = tmp;
    }
    return chars.join();
  }
}
