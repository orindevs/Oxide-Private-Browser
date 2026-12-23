import 'dart:convert';

import 'package:shared_preferences/shared_preferences.dart';

/// Last Force Update result: when it ran and how many rules the engine loaded.
/// Stores only counts and a time. No list content and no URLs.
class FilterListMeta {
  FilterListMeta._();

  static const _key = 'filter_list_meta_v1';

  /// What the Force Update row shows.
  static ({int? rules, DateTime? at}) fromJson(Map<String, dynamic>? m) {
    if (m == null) return (rules: null, at: null);
    final rules = (m['rules'] as num?)?.toInt();
    final ms = (m['at'] as num?)?.toInt();
    return (rules: rules, at: ms == null ? null : DateTime.fromMillisecondsSinceEpoch(ms));
  }

  static Future<({int? rules, DateTime? at})> load() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final raw = prefs.getString(_key);
      if (raw == null || raw.isEmpty) return fromJson(null);
      final decoded = jsonDecode(raw);
      return fromJson(decoded is Map ? Map<String, dynamic>.from(decoded) : null);
    } catch (_) {
      return fromJson(null);
    }
  }

  /// Saves a successful download run. [rulesLoaded] is the engine total after the reload.
  static Future<void> recordRun({required int rulesLoaded, DateTime? now}) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(
        _key,
        jsonEncode({'rules': rulesLoaded, 'at': (now ?? DateTime.now()).millisecondsSinceEpoch}),
      );
    } catch (_) {}
  }

  static const _months = ['Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun', 'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec'];

  /// ", 03:10" in the phone's time zone.
  static String stamp(DateTime d) {
    final hh = d.hour.toString().padLeft(2, '0');
    final mm = d.minute.toString().padLeft(2, '0');
    return '${d.day} ${_months[d.month - 1]} ${d.year}, $hh:$mm';
  }

  /// "12,345 rules · Last updated, 03:10"
  static String summary({required int? rules, required DateTime? at}) {
    if (rules == null || at == null) return 'Never updated. Downloads the enabled lists now.';
    return '${groupDigits(rules)} rules · Last updated ${stamp(at)}';
  }

  /// Thousands separators for whole numbers: 1234567 -> 1,234,567.
  static String groupDigits(int n) {
    final s = n.abs().toString();
    final b = StringBuffer(n < 0 ? '-' : '');
    for (int i = 0; i < s.length; i++) {
      if (i > 0 && (s.length - i) % 3 == 0) b.write(',');
      b.write(s[i]);
    }
    return b.toString();
  }
}
