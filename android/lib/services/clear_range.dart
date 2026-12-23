/// How far back "Clear Browsing Data" reaches.
enum ClearRange { lastHour, last24Hours, last7Days, last4Weeks, allTime }

extension ClearRangeLabel on ClearRange {
  String get label => switch (this) {
        ClearRange.lastHour => 'Last hour',
        ClearRange.last24Hours => 'Last 24 hours',
        ClearRange.last7Days => 'Last 7 days',
        ClearRange.last4Weeks => 'Last 4 weeks',
        ClearRange.allTime => 'All time',
      };

  bool get isAllTime => this == ClearRange.allTime;

  /// The earliest time that is cleared, or null for no lower limit.
  DateTime? since(DateTime now) => switch (this) {
        ClearRange.lastHour => now.subtract(const Duration(hours: 1)),
        ClearRange.last24Hours => now.subtract(const Duration(hours: 24)),
        ClearRange.last7Days => now.subtract(const Duration(days: 7)),
        ClearRange.last4Weeks => now.subtract(const Duration(days: 28)),
        ClearRange.allTime => null,
      };
}

/// Cookies, cache, site permissions and saved passwords can only be cleared for all time.
/// Android WebView cannot delete cookies or cache by age, so those choices are turned off
/// for any shorter range. History and recently closed tabs follow the range.
bool scopeLimitedToAllTime(ClearRange range) => !range.isAllTime;
