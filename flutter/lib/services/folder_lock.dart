import 'dart:convert';
import 'dart:math';

import 'package:flutter/widgets.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'app_lock.dart';
import 'recent_store.dart';

/// A PIN of its own for one folder. Documents in a locked folder are hidden
/// from Recent, other folders, tags and search until the folder is opened with
/// its PIN; they hide again when the app goes to the background.
class FolderLock extends ChangeNotifier with WidgetsBindingObserver {
  FolderLock._();
  static final instance = FolderLock._();
  static const _key = 'folder_locks_v1';

  /// folder -> "salt:hash"
  final Map<String, String> _locks = {};
  final Set<String> _open = {};

  Future<void> load() async {
    final prefs = await SharedPreferences.getInstance();
    try {
      final m = jsonDecode(prefs.getString(_key) ?? '{}') as Map;
      _locks
        ..clear()
        ..addAll({for (final e in m.entries) '${e.key}': '${e.value}'});
    } catch (_) {}
    WidgetsBinding.instance.addObserver(this);
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.paused && _open.isNotEmpty) {
      _open.clear();
      notifyListeners();
    }
  }

  Future<void> _save() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_key, jsonEncode(_locks));
    notifyListeners();
  }

  bool isLocked(String folder) => _locks.containsKey(folder);
  bool isOpen(String folder) => _open.contains(folder);

  /// True when [r] must not be shown (its folder is locked and closed).
  bool hides(RecentFile r) => r.folder != null && isLocked(r.folder!) && !isOpen(r.folder!);

  List<RecentFile> visible(Iterable<RecentFile> items) => [for (final r in items) if (!hides(r)) r];

  Future<void> lock(String folder, String pin) async {
    final salt = base64Url.encode(List.generate(12, (_) => Random.secure().nextInt(256)));
    _locks[folder] = '$salt:${AppLock.hashPin(pin, salt)}';
    _open.add(folder);
    await _save();
  }

  bool check(String folder, String pin) {
    final v = _locks[folder];
    if (v == null) return true;
    final i = v.indexOf(':');
    return AppLock.hashPin(pin, v.substring(0, i)) == v.substring(i + 1);
  }

  bool open(String folder, String pin) {
    if (!check(folder, pin)) return false;
    _open.add(folder);
    notifyListeners();
    return true;
  }

  void close(String folder) {
    if (_open.remove(folder)) notifyListeners();
  }

  Future<void> removeLock(String folder) async {
    _locks.remove(folder);
    _open.remove(folder);
    await _save();
  }

  Future<void> renamed(String from, String to) async {
    final v = _locks.remove(from);
    if (v == null) return;
    _locks[to] = v;
    if (_open.remove(from)) _open.add(to);
    await _save();
  }
}
