import 'dart:io';
import 'dart:ui';

import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Keeps a small log of errors and crashes (Dart and Android) on the phone,
/// so a problem can be shared from Settings → Error log. Nothing is sent
/// anywhere automatically.
class CrashLog {
  CrashLog._();
  static final instance = CrashLog._();

  File? _file;
  String _version = '';

  /// New entries since the log was last opened.
  final unseen = ValueNotifier<int>(0);

  Future<void> init(String version) async {
    _version = version;
    try {
      final dir = await getApplicationSupportDirectory();
      _file = File(p.join(dir.path, 'crash_log.txt')); // same file the Android side writes
      final prefs = await SharedPreferences.getInstance();
      final seen = prefs.getInt('crash_seen_len') ?? 0;
      final len = _file!.existsSync() ? _file!.lengthSync() : 0;
      if (len < seen) await prefs.setInt('crash_seen_len', 0);
      unseen.value = len > seen ? '\n=== '.allMatches(await _file!.readAsString()).length.clamp(1, 999) : 0;
    } catch (_) {}
    final previous = FlutterError.onError;
    FlutterError.onError = (details) {
      record(details.exception, details.stack, where: details.library ?? 'flutter');
      previous?.call(details);
    };
    PlatformDispatcher.instance.onError = (error, stack) {
      record(error, stack, where: 'dart');
      return true;
    };
  }

  void record(Object error, StackTrace? stack, {String where = 'dart'}) {
    final f = _file;
    if (f == null) return;
    try {
      final lines = (stack?.toString() ?? '').split('\n').take(14).join('\n');
      f.writeAsStringSync(
        '\n=== ${DateTime.now().toIso8601String()} · CamStudio $_version · ${Platform.operatingSystemVersion} · $where\n'
        '$error\n$lines\n',
        mode: FileMode.append,
        flush: true,
      );
      // keep the last ~200 KB
      final len = f.lengthSync();
      if (len > 400 * 1024) {
        final s = f.readAsStringSync();
        f.writeAsStringSync(s.substring(s.length - 200 * 1024));
      }
      unseen.value++;
    } catch (_) {}
  }

  Future<String> read() async {
    final f = _file;
    if (f == null || !f.existsSync()) return '';
    return f.readAsString();
  }

  Future<void> markSeen() async {
    final f = _file;
    final prefs = await SharedPreferences.getInstance();
    await prefs.setInt('crash_seen_len', f != null && f.existsSync() ? f.lengthSync() : 0);
    unseen.value = 0;
  }

  Future<void> clear() async {
    try {
      await _file?.writeAsString('');
    } catch (_) {}
    await markSeen();
  }

  String? get path => _file?.path;
}
