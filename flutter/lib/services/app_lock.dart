import 'dart:convert';
import 'dart:math';

import 'package:crypto/crypto.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// PIN (and fingerprint) lock for the whole app, plus "secure screen"
/// (no screenshots, blank preview in recent apps).
class AppLock extends ChangeNotifier with WidgetsBindingObserver {
  AppLock._();
  static final instance = AppLock._();

  static const _channel = MethodChannel('pdf_studio/security');
  static const _kHash = 'lock_pin_hash_v1';
  static const _kSalt = 'lock_pin_salt_v1';
  static const _kBio = 'lock_biometric_v1';
  static const _kDelay = 'lock_delay_s_v1';
  static const _kSecure = 'secure_screen_v1';

  String? _hash;
  String _salt = '';
  bool biometric = false;
  bool biometricAvailable = false;
  bool secureScreen = false;

  /// Seconds in the background before the lock comes back (0 = at once).
  int delay = 0;

  bool _locked = false;
  bool get locked => _locked;
  bool get enabled => _hash != null;
  DateTime? _pausedAt;

  /// While a picker / share sheet / camera is open the app goes to the
  /// background on purpose; don't lock for that.
  int _suspend = 0;
  Future<T> whileAway<T>(Future<T> Function() f) async {
    _suspend++;
    try {
      return await f();
    } finally {
      _suspend--;
      _pausedAt = null;
    }
  }

  Future<void> load() async {
    final p = await SharedPreferences.getInstance();
    _hash = p.getString(_kHash);
    _salt = p.getString(_kSalt) ?? '';
    biometric = p.getBool(_kBio) ?? false;
    delay = p.getInt(_kDelay) ?? 30;
    secureScreen = p.getBool(_kSecure) ?? false;
    try {
      biometricAvailable = await _channel.invokeMethod<bool>('biometricAvailable') ?? false;
    } catch (_) {}
    if (secureScreen) await _applySecure();
    _locked = enabled;
    WidgetsBinding.instance.addObserver(this);
  }

  static String hashPin(String pin, String salt) => sha256.convert(utf8.encode('$salt:$pin')).toString();

  bool check(String pin) => _hash != null && hashPin(pin, _salt) == _hash;

  Future<void> setPin(String pin) async {
    final r = Random.secure();
    _salt = base64Url.encode(List.generate(16, (_) => r.nextInt(256)));
    _hash = hashPin(pin, _salt);
    final p = await SharedPreferences.getInstance();
    await p.setString(_kSalt, _salt);
    await p.setString(_kHash, _hash!);
    notifyListeners();
  }

  Future<void> disable() async {
    _hash = null;
    biometric = false;
    final p = await SharedPreferences.getInstance();
    await p.remove(_kHash);
    await p.remove(_kSalt);
    await p.setBool(_kBio, false);
    _locked = false;
    notifyListeners();
  }

  Future<void> setBiometric(bool v) async {
    biometric = v;
    (await SharedPreferences.getInstance()).setBool(_kBio, v);
    notifyListeners();
  }

  Future<void> setDelay(int s) async {
    delay = s;
    (await SharedPreferences.getInstance()).setInt(_kDelay, s);
    notifyListeners();
  }

  Future<void> setSecureScreen(bool v) async {
    secureScreen = v;
    (await SharedPreferences.getInstance()).setBool(_kSecure, v);
    await _applySecure();
    notifyListeners();
  }

  Future<void> _applySecure() async {
    try {
      await _channel.invokeMethod('setSecure', {'on': secureScreen});
    } catch (_) {}
  }

  /// Fingerprint / face prompt. True when it succeeded.
  Future<bool> authenticate() async {
    if (!biometric || !biometricAvailable) return false;
    try {
      return await _channel.invokeMethod<bool>('authenticate', {'title': 'Unlock PDF Studio'}) ?? false;
    } catch (_) {
      return false;
    }
  }

  void unlock() {
    _locked = false;
    notifyListeners();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (!enabled) return;
    if (state == AppLifecycleState.paused || state == AppLifecycleState.hidden) {
      if (_suspend == 0) _pausedAt ??= DateTime.now();
    } else if (state == AppLifecycleState.resumed) {
      final at = _pausedAt;
      _pausedAt = null;
      if (at != null && _suspend == 0 && DateTime.now().difference(at).inSeconds >= delay && !_locked) {
        _locked = true;
        notifyListeners();
      }
    }
  }
}
