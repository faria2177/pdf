import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'mrz.dart';

const _months = {
  'jan': 1, 'feb': 2, 'mar': 3, 'apr': 4, 'may': 5, 'jun': 6, //
  'jul': 7, 'aug': 8, 'sep': 9, 'oct': 10, 'nov': 11, 'dec': 12,
};

String _asciiDigits(String s) {
  const bn = '০১২৩৪৫৬৭৮৯';
  final b = StringBuffer();
  for (final r in s.runes) {
    final c = String.fromCharCode(r);
    final i = bn.indexOf(c);
    b.write(i >= 0 ? '$i' : c);
  }
  return b.toString();
}

DateTime? _date(int y, int m, int d) {
  if (y < 100) y += 2000;
  if (m < 1 || m > 12 || d < 1 || d > 31 || y < 1990 || y > 2100) return null;
  final t = DateTime(y, m, d);
  return t.month == m ? t : null;
}

/// First date in [s]: 31/12/2030, 31-12-2030, 31.12.2030, 2030-12-31,
/// 31 Dec 2030, Dec 31, 2030.
DateTime? _firstDate(String s) {
  final pats = <(RegExp, DateTime? Function(Match))>[
    (RegExp(r'\b(\d{4})[-/.](\d{1,2})[-/.](\d{1,2})\b'), (m) => _date(int.parse(m[1]!), int.parse(m[2]!), int.parse(m[3]!))),
    (RegExp(r'\b(\d{1,2})[-/.](\d{1,2})[-/.](\d{2,4})\b'), (m) => _date(int.parse(m[3]!), int.parse(m[2]!), int.parse(m[1]!))),
    (
      RegExp(r'\b(\d{1,2})[ -]?([A-Za-z]{3})[A-Za-z]*[ ,-]*(\d{2,4})\b'),
      (m) {
        final mo = _months[m[2]!.toLowerCase()];
        return mo == null ? null : _date(int.parse(m[3]!), mo, int.parse(m[1]!));
      }
    ),
    (
      RegExp(r'\b([A-Za-z]{3})[A-Za-z]*\.? (\d{1,2}),? (\d{4})\b'),
      (m) {
        final mo = _months[m[1]!.toLowerCase()];
        return mo == null ? null : _date(int.parse(m[3]!), mo, int.parse(m[2]!));
      }
    ),
  ];
  (int, DateTime)? best;
  for (final (re, f) in pats) {
    for (final m in re.allMatches(s)) {
      final d = f(m);
      if (d != null && (best == null || m.start < best.$1)) best = (m.start, d);
    }
  }
  return best?.$2;
}

/// Expiry date written on a document (passport MRZ, "Date of Expiry",
/// "Valid until", "মেয়াদ…"), or null.
DateTime? findExpiry(String text) {
  final mrz = parseMrz(text);
  if (mrz?.expiryDate != null) return mrz!.expiryDate;
  final t = _asciiDigits(text);
  final key = RegExp(
    r'(date of expiry|expiry date|expiry|expires?( on)?|exp\.? date|valid (until|till|upto|up to|through|thru)|validity|'
    r'মেয়াদোত্তীর্ণের তারিখ|মেয়াদ উত্তীর্ণের তারিখ|মেয়াদোত্তীর্ণ|মেয়াদ)',
    caseSensitive: false,
  );
  for (final k in key.allMatches(t)) {
    final window = t.substring(k.end, (k.end + 60).clamp(0, t.length));
    final d = _firstDate(window);
    if (d != null) return d;
  }
  return null;
}

/// "Remind me before this document expires".
class ExpiryReminder {
  ExpiryReminder(this.path, this.name, this.date, {this.auto = false});
  final String path;
  String name;
  DateTime date;
  final bool auto; // found in the document's text

  int daysLeft([DateTime? now]) {
    final n = now ?? DateTime.now();
    return DateTime(date.year, date.month, date.day).difference(DateTime(n.year, n.month, n.day)).inDays;
  }

  Map<String, Object> toJson() =>
      {'path': path, 'name': name, 'date': date.toIso8601String().substring(0, 10), 'auto': auto};

  static ExpiryReminder? fromJson(Object? j) {
    if (j is! Map) return null;
    final d = DateTime.tryParse('${j['date']}');
    if (d == null) return null;
    return ExpiryReminder('${j['path']}', '${j['name']}', d, auto: j['auto'] == true);
  }
}

/// Expiry reminders. Stored in shared preferences ("expiry_reminders"), where
/// the Android background job also reads them to post notifications
/// 30 days, 7 days and 1 day before, and on the day.
class ExpiryService extends ChangeNotifier {
  ExpiryService._();
  static final instance = ExpiryService._();
  static const _key = 'expiry_reminders';

  List<ExpiryReminder> items = [];

  Future<void> load() async {
    final prefs = await SharedPreferences.getInstance();
    try {
      final raw = jsonDecode(prefs.getString(_key) ?? '[]');
      items = [for (final j in raw as List) ?ExpiryReminder.fromJson(j)];
    } catch (_) {
      items = [];
    }
    items.sort((a, b) => a.date.compareTo(b.date));
  }

  Future<void> _save() async {
    items.sort((a, b) => a.date.compareTo(b.date));
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_key, jsonEncode([for (final r in items) r.toJson()]));
    notifyListeners();
  }

  ExpiryReminder? forPath(String path) {
    for (final r in items) {
      if (r.path == path) return r;
    }
    return null;
  }

  Future<void> set(String path, String name, DateTime date) async {
    items.removeWhere((r) => r.path == path);
    items.add(ExpiryReminder(path, name, date));
    await _save();
  }

  Future<void> remove(String path) async {
    items.removeWhere((r) => r.path == path);
    await _save();
  }

  /// After a document's text is read: adds a reminder when an expiry date
  /// (still in the future) is found and the user hasn't set one.
  Future<void> autoDetect(String path, String name, List<String> pages) async {
    if (forPath(path) != null) return;
    final d = findExpiry(pages.take(3).join('\n'));
    if (d == null || d.isBefore(DateTime.now())) return;
    items.add(ExpiryReminder(path, name, d, auto: true));
    await _save();
  }

  /// A file was renamed or moved in the library.
  Future<void> rename(String path, String name) async {
    final r = forPath(path);
    if (r == null) return;
    r.name = name;
    await _save();
  }
}
