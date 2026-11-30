import 'dart:convert';

import 'package:shared_preferences/shared_preferences.dart';

/// Last page read per document, so the reader opens where you left off.
class ReadingPosition {
  ReadingPosition._();
  static const _key = 'reading_position_v1';
  static const _max = 300;
  static Map<String, int>? _cache;

  static Future<Map<String, int>> _all() async {
    if (_cache != null) return _cache!;
    final raw = (await SharedPreferences.getInstance()).getString(_key);
    final m = <String, int>{};
    if (raw != null) {
      try {
        (jsonDecode(raw) as Map).forEach((k, v) {
          if (k is String && v is int) m[k] = v;
        });
      } catch (_) {}
    }
    return _cache = m;
  }

  static Future<int?> get(String path) async => (await _all())[path];

  static Future<void> set(String path, int page) async {
    final m = await _all();
    m.remove(path);
    if (page > 1) m[path] = page; // insertion order = most recent last
    while (m.length > _max) {
      m.remove(m.keys.first);
    }
    await (await SharedPreferences.getInstance()).setString(_key, jsonEncode(m));
  }
}
