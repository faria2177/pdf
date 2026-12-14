import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// One downloadable APK of a release.
class ReleaseAsset {
  const ReleaseAsset(this.name, this.url, this.size);
  final String name;
  final String url;
  final int size;
}

/// A CamStudio release on GitHub ("studio-v1.15.0-b62").
class AppRelease {
  const AppRelease({
    required this.tag,
    required this.version,
    required this.build,
    required this.notes,
    required this.published,
    required this.assets,
    required this.url,
  });

  final String tag;
  final String version;
  final int build;
  final String notes;
  final DateTime? published;
  final List<ReleaseAsset> assets;
  final String url;

  /// The APK for this phone: arm64 when the CPU supports it, else arm32.
  ReleaseAsset? apkFor(List<String> abis) {
    final apks = assets.where((a) => a.name.toLowerCase().endsWith('.apk')).toList();
    if (apks.isEmpty) return null;
    final arm64 = abis.isEmpty || abis.any((a) => a.contains('arm64'));
    for (final a in apks) {
      if (arm64 && a.name.contains('arm64')) return a;
      if (!arm64 && a.name.contains('arm32')) return a;
    }
    return apks.first;
  }
}

final _tagRe = RegExp(r'^studio-v([0-9.]+)-b(\d+)$');

/// CamStudio releases from the GitHub API answer, newest build first.
@visibleForTesting
List<AppRelease> parseReleases(String json) {
  final list = jsonDecode(json);
  if (list is! List) return const [];
  final out = <AppRelease>[];
  for (final r in list) {
    if (r is! Map) continue;
    if (r['draft'] == true || r['prerelease'] == true) continue;
    final m = _tagRe.firstMatch('${r['tag_name']}');
    if (m == null) continue;
    out.add(AppRelease(
      tag: '${r['tag_name']}',
      version: m[1]!,
      build: int.parse(m[2]!),
      notes: '${r['body'] ?? ''}'.trim(),
      published: DateTime.tryParse('${r['published_at']}'),
      url: '${r['html_url'] ?? ''}',
      assets: [
        for (final a in (r['assets'] as List? ?? const []))
          if (a is Map)
            ReleaseAsset('${a['name']}', '${a['browser_download_url']}', (a['size'] as num?)?.toInt() ?? 0),
      ],
    ));
  }
  out.sort((a, b) => b.build.compareTo(a.build));
  return out;
}

/// Checks GitHub Releases for new versions, downloads the APK and hands it to
/// the system installer. A background job (Android) also checks while the app
/// is closed and posts a notification.
class UpdateService {
  UpdateService._();
  static final instance = UpdateService._();

  static const _api = 'https://api.github.com/repos/faria2177/pdf/releases?per_page=15';
  static const _ch = MethodChannel('pdf_studio/update');

  int currentBuild = 0;
  String currentVersion = '';
  List<String> abis = const [];

  /// Releases seen on the last check, newest first.
  List<AppRelease> releases = const [];

  /// The newest release when it is newer than this app; null otherwise.
  final available = ValueNotifier<AppRelease?>(null);

  /// "Notify me about new versions" (default on).
  final autoCheck = ValueNotifier<bool>(true);

  DateTime? lastCheck;
  int _shownBuild = 0;

  Future<void> load() async {
    try {
      final info = await _ch.invokeMapMethod<String, dynamic>('info');
      currentBuild = (info?['build'] as num?)?.toInt() ?? 0;
      currentVersion = '${info?['version'] ?? ''}';
      abis = [for (final a in (info?['abis'] as List? ?? const [])) '$a'];
    } catch (_) {}
    final prefs = await SharedPreferences.getInstance();
    autoCheck.value = prefs.getBool('update_auto') ?? true;
    _shownBuild = prefs.getInt('update_shown') ?? 0;
    final at = prefs.getInt('update_shown_at');
    if (at != null) _shownAt = DateTime.fromMillisecondsSinceEpoch(at);
    final t = prefs.getInt('update_last');
    if (t != null) lastCheck = DateTime.fromMillisecondsSinceEpoch(t);
    try {
      // the job also posts document expiry reminders, so it always runs
      await _ch.invokeMethod('schedule', {'on': true});
    } catch (_) {}
  }

  Future<void> setAutoCheck(bool on) async {
    autoCheck.value = on;
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool('update_auto', on);
    try {
      if (on) await _ch.invokeMethod('askNotificationPermission');
    } catch (_) {}
  }

  Future<void> askNotificationPermission() async {
    final prefs = await SharedPreferences.getInstance();
    if (prefs.getBool('update_asked_notif') ?? false) return;
    await prefs.setBool('update_asked_notif', true);
    try {
      await _ch.invokeMethod('askNotificationPermission');
    } catch (_) {}
  }

  /// Asks GitHub for releases. Throws when offline (for "Check for updates").
  Future<AppRelease?> check() async {
    final client = HttpClient()..connectionTimeout = const Duration(seconds: 20);
    try {
      final req = await client.getUrl(Uri.parse(_api));
      req.headers
        ..set('Accept', 'application/vnd.github+json')
        ..set('User-Agent', 'CamStudio');
      final res = await req.close().timeout(const Duration(seconds: 30));
      final body = await res.transform(utf8.decoder).join();
      if (res.statusCode != 200) throw Exception('Update server answered ${res.statusCode}. Try again later.');
      releases = parseReleases(body);
    } on SocketException {
      throw Exception('No internet connection');
    } finally {
      client.close(force: true);
    }
    lastCheck = DateTime.now();
    final prefs = await SharedPreferences.getInstance();
    await prefs.setInt('update_last', lastCheck!.millisecondsSinceEpoch);
    final newest = releases.isEmpty ? null : releases.first;
    available.value = newest != null && currentBuild > 0 && newest.build > currentBuild ? newest : null;
    if (available.value != null) {
      try {
        // the background job won't announce this one again
        await _ch.invokeMethod('markNotified', {'build': available.value!.build});
      } catch (_) {}
    }
    return available.value;
  }

  /// Quiet check when the app opens or comes back (GitHub at most every
  /// hour). Returns the newest release when it should be offered: not shown
  /// yet, or shown more than a day ago and still not installed.
  Future<AppRelease?> startupCheck() async {
    if (!autoCheck.value) return null;
    final last = lastCheck;
    final fresh = last != null && DateTime.now().difference(last) < const Duration(hours: 1) && releases.isNotEmpty;
    if (!fresh) {
      try {
        await check();
      } catch (_) {
        // offline: fall back to what the last check found
      }
    }
    final r = available.value;
    if (r == null || r.build <= currentBuild) return null;
    final again = _shownAt == null || DateTime.now().difference(_shownAt!) > const Duration(hours: 24);
    if (r.build <= _shownBuild && !again) return null;
    return r;
  }

  DateTime? _shownAt;

  Future<void> markShown(AppRelease r) async {
    _shownBuild = r.build;
    _shownAt = DateTime.now();
    final prefs = await SharedPreferences.getInstance();
    await prefs.setInt('update_shown', r.build);
    await prefs.setInt('update_shown_at', _shownAt!.millisecondsSinceEpoch);
  }

  /// Releases newer than the installed build (for "What's new"), newest first.
  List<AppRelease> get newer => [for (final r in releases) if (r.build > currentBuild) r];

  Future<bool> canInstall() async {
    try {
      return await _ch.invokeMethod<bool>('canInstall') ?? true;
    } catch (_) {
      return true;
    }
  }

  Future<void> openInstallSettings() async {
    try {
      await _ch.invokeMethod('openInstallSettings');
    } catch (_) {}
  }

  HttpClient? _download;

  /// Downloads the APK for this phone. [progress] gets 0..1 (null while unknown).
  Future<File> download(AppRelease r, void Function(double? fraction, int received, int total) progress) async {
    final asset = r.apkFor(abis);
    if (asset == null) throw Exception('This release has no APK');
    final dir = Directory(p.join((await getTemporaryDirectory()).path, 'updates'));
    if (await dir.exists()) await dir.delete(recursive: true);
    await dir.create(recursive: true);
    final out = File(p.join(dir.path, asset.name));
    final client = HttpClient()..connectionTimeout = const Duration(seconds: 20);
    _download = client;
    try {
      final req = await client.getUrl(Uri.parse(asset.url));
      req.headers.set('User-Agent', 'CamStudio');
      final res = await req.close();
      if (res.statusCode != 200) throw Exception('Download failed (${res.statusCode})');
      final total = res.contentLength > 0 ? res.contentLength : asset.size;
      final sink = out.openWrite();
      var got = 0;
      try {
        await for (final chunk in res) {
          sink.add(chunk);
          got += chunk.length;
          progress(total > 0 ? got / total : null, got, total);
        }
      } finally {
        await sink.close();
      }
      if (total > 0 && got < total) throw Exception('Download was cut off. Try again.');
      return out;
    } on SocketException {
      throw Exception('No internet connection');
    } finally {
      _download = null;
      client.close(force: true);
    }
  }

  void cancelDownload() => _download?.close(force: true);

  Future<bool> install(File apk) async {
    try {
      return await _ch.invokeMethod<bool>('install', {'path': apk.path}) ?? false;
    } catch (_) {
      return false;
    }
  }
}
