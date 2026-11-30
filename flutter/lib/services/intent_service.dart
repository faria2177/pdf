import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import 'app_lock.dart';

/// Receives PDFs that other apps send to us ("Open with" / "Share").
/// The Android side (MainActivity.kt) copies the content:// stream into the cache
/// and hands us a plain file path.
class IntentService {
  IntentService._();
  static final instance = IntentService._();

  static const _channel = MethodChannel('pdf_studio/intent');

  /// Opens [path] in another installed app. Returns false if nothing can open it.
  static Future<bool> openWith(String path, String name, String mime) async {
    try {
      return await AppLock.instance
              .whileAway<bool?>(() => _channel.invokeMethod<bool>('openWith', {'path': path, 'name': name, 'mime': mime})) ??
          false;
    } catch (_) {
      return false;
    }
  }

  void Function(String path)? _onFile;
  String? _pending;

  /// Launcher shortcut (long-press the app icon): scan, idcard, open, search.
  final shortcut = ValueNotifier<String?>(null);

  void start(void Function(String path) onFile) {
    _onFile = onFile;
    _channel.setMethodCallHandler((call) async {
      if (call.method == 'onFile' && call.arguments is String) {
        _deliver(call.arguments as String);
      } else if (call.method == 'onShortcut' && call.arguments is String) {
        shortcut.value = call.arguments as String;
      }
      return null;
    });
    _fetchInitial();
    _fetchShortcut();
  }

  Future<void> _fetchShortcut() async {
    try {
      final a = await _channel.invokeMethod<String>('getShortcut');
      if (a != null && a.isNotEmpty) shortcut.value = a;
    } on PlatformException catch (_) {
    } on MissingPluginException catch (_) {}
  }

  /// HomePage takes the shortcut once it can act on it.
  String? takeShortcut() {
    final a = shortcut.value;
    shortcut.value = null;
    return a;
  }

  Future<void> _fetchInitial() async {
    try {
      final path = await _channel.invokeMethod<String>('getInitialFile');
      if (path != null && path.isNotEmpty) _deliver(path);
    } on PlatformException catch (_) {
    } on MissingPluginException catch (_) {}
  }

  /// HomePage calls this once its first frame is up, in case a file arrived earlier.
  String? takePending() {
    final p = _pending;
    _pending = null;
    return p;
  }

  void _deliver(String path) {
    final cb = _onFile;
    if (cb == null) {
      _pending = path;
    } else {
      // The navigator may not exist yet during cold start; keep it until HomePage asks.
      _pending = path;
      Future.delayed(const Duration(milliseconds: 300), () {
        final p = takePending();
        if (p != null) cb(p);
      });
    }
  }
}
