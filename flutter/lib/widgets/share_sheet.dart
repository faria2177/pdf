import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;
import 'package:shared_preferences/shared_preferences.dart';

import '../main.dart' show navigatorKey;
import '../services/app_lock.dart';
import 'dialogs.dart';
import 'result_actions.dart' show formatBytes;

/// An app that takes the shared file(s).
class ShareTarget {
  ShareTarget(this.package, this.activity, this.label, this.icon);
  final String package;
  final String activity;
  final String label;
  final Uint8List? icon;
}

/// CamScanner-style "Share via" sheet: Gmail / WhatsApp / Save to device on
/// top, then every app that takes the file, then the system chooser.
class ShareSheet {
  ShareSheet._();

  static const _channel = MethodChannel('pdf_studio/share');
  static const _recentKey = 'share_recent_apps';

  /// Shown first when installed (after the apps used last).
  static const _pinned = ['com.google.android.gm', 'com.whatsapp', 'com.whatsapp.w4b'];

  static final Map<String, List<ShareTarget>> _cache = {};

  static String mimeOf(List<String> mimes) {
    final set = mimes.toSet();
    if (set.length == 1) return set.first;
    if (set.every((m) => m.startsWith('image/'))) return 'image/*';
    return '*/*';
  }

  static Future<List<ShareTarget>> _targets(String mime, bool multiple) async {
    final key = '$mime|$multiple';
    final cached = _cache[key];
    if (cached != null) return cached;
    final raw = await _channel.invokeListMethod<Map<Object?, Object?>>('targets', {'mime': mime, 'multiple': multiple});
    final list = [
      for (final m in raw ?? const <Map<Object?, Object?>>[])
        ShareTarget(m['package'] as String, m['activity'] as String, m['label'] as String, m['icon'] as Uint8List?),
    ];
    if (list.isNotEmpty) _cache[key] = list;
    return list;
  }

  /// Opens the sheet for files already written under their final names.
  /// Returns false when the sheet can't be shown (caller falls back to the
  /// system share sheet).
  static Future<bool> show(List<String> paths, String mime) async {
    if (!Platform.isAndroid || paths.isEmpty) return false;
    final context = navigatorKey.currentContext;
    if (context == null) return false;
    final multiple = paths.length > 1;
    final List<ShareTarget> targets;
    try {
      targets = await _targets(mime, multiple);
    } catch (_) {
      return false;
    }
    final prefs = await SharedPreferences.getInstance();
    final recent = prefs.getStringList(_recentKey) ?? const <String>[];
    if (!context.mounted) return false;

    // top row: last used apps, then Gmail / WhatsApp (max 3 apps + Save to device)
    final top = <ShareTarget>[];
    for (final pkg in [...recent, ..._pinned]) {
      if (top.length >= 3) break;
      if (top.any((t) => t.package == pkg)) continue;
      final t = targets.where((t) => t.package == pkg).firstOrNull;
      if (t != null) top.add(t);
    }
    final rest = targets.where((t) => !top.contains(t)).toList();

    final size = paths.fold<int>(0, (s, f) {
      try {
        return s + File(f).lengthSync();
      } catch (_) {
        return s;
      }
    });
    final title = multiple ? '${paths.length} files' : p.basename(paths.first);

    final picked = await showModalBottomSheet<Object>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      builder: (sheet) => _ShareSheetView(
        title: title,
        subtitle: formatBytes(size),
        top: top,
        rest: rest,
      ),
    );
    if (picked == null || !context.mounted) return true;

    if (picked == _save) {
      final ok = await AppLock.instance.whileAway(
          () async => await _channel.invokeMethod<bool>('saveToDevice', {'paths': paths, 'mime': mime}) ?? false);
      if (ok && context.mounted) toast(context, multiple ? 'Saved ${paths.length} files' : 'Saved to device');
      return true;
    }
    if (picked == _more) {
      await AppLock.instance.whileAway(() async => _channel.invokeMethod<bool>('send', {'paths': paths, 'mime': mime}));
      return true;
    }
    final t = picked as ShareTarget;
    await prefs.setStringList(_recentKey, [t.package, ...recent.where((e) => e != t.package)].take(2).toList());
    try {
      await AppLock.instance.whileAway(() async => _channel.invokeMethod<bool>(
          'send', {'paths': paths, 'mime': mime, 'package': t.package, 'activity': t.activity}));
    } catch (e) {
      if (context.mounted) toast(context, "Couldn't open ${t.label}");
    }
    return true;
  }

  static const _save = 'save';
  static const _more = 'more';
}

class _ShareSheetView extends StatelessWidget {
  const _ShareSheetView({required this.title, required this.subtitle, required this.top, required this.rest});

  final String title;
  final String subtitle;
  final List<ShareTarget> top;
  final List<ShareTarget> rest;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return DraggableScrollableSheet(
      expand: false,
      initialChildSize: .62,
      minChildSize: .35,
      maxChildSize: .95,
      builder: (context, scroll) => CustomScrollView(
        controller: scroll,
        slivers: [
          SliverToBoxAdapter(
            child: Padding(
              padding: const EdgeInsets.fromLTRB(20, 14, 10, 4),
              child: Row(
                children: [
                  Expanded(child: Text('Share via', style: Theme.of(context).textTheme.titleLarge)),
                  IconButton.filledTonal(
                    tooltip: 'Close',
                    onPressed: () => Navigator.pop(context),
                    icon: const Icon(Icons.close),
                  ),
                ],
              ),
            ),
          ),
          SliverToBoxAdapter(
            child: Container(
              margin: const EdgeInsets.fromLTRB(16, 4, 16, 8),
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
              decoration: BoxDecoration(
                color: scheme.surfaceContainerHighest,
                borderRadius: BorderRadius.circular(12),
              ),
              child: Row(
                children: [
                  Icon(Icons.insert_drive_file_outlined, color: scheme.primary),
                  const SizedBox(width: 10),
                  Expanded(child: Text(title, maxLines: 1, overflow: TextOverflow.ellipsis)),
                  const SizedBox(width: 8),
                  Text(subtitle, style: Theme.of(context).textTheme.bodySmall),
                ],
              ),
            ),
          ),
          SliverPadding(
            padding: const EdgeInsets.symmetric(horizontal: 8),
            sliver: SliverGrid.count(
              crossAxisCount: 4,
              childAspectRatio: .82,
              children: [
                for (final t in top) _AppTile(label: t.label, icon: _icon(t), onTap: () => Navigator.pop(context, t)),
                _AppTile(
                  label: 'Save to device',
                  icon: _symbol(context, Icons.save_alt),
                  onTap: () => Navigator.pop(context, ShareSheet._save),
                ),
              ],
            ),
          ),
          const SliverToBoxAdapter(child: Divider(indent: 20, endIndent: 20, height: 20)),
          SliverPadding(
            padding: const EdgeInsets.fromLTRB(8, 0, 8, 16),
            sliver: SliverGrid.count(
              crossAxisCount: 4,
              childAspectRatio: .82,
              children: [
                for (final t in rest) _AppTile(label: t.label, icon: _icon(t), onTap: () => Navigator.pop(context, t)),
                _AppTile(
                  label: 'More',
                  icon: _symbol(context, Icons.more_horiz),
                  onTap: () => Navigator.pop(context, ShareSheet._more),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _icon(ShareTarget t) => t.icon == null
      ? const Icon(Icons.apps, size: 40)
      : Image.memory(t.icon!, width: 52, height: 52, gaplessPlayback: true);

  Widget _symbol(BuildContext context, IconData icon) {
    final scheme = Theme.of(context).colorScheme;
    return Container(
      width: 52,
      height: 52,
      decoration: BoxDecoration(color: scheme.primaryContainer, borderRadius: BorderRadius.circular(14)),
      child: Icon(icon, color: scheme.onPrimaryContainer, size: 28),
    );
  }
}

class _AppTile extends StatelessWidget {
  const _AppTile({required this.label, required this.icon, required this.onTap});
  final String label;
  final Widget icon;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) => InkWell(
        borderRadius: BorderRadius.circular(14),
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.symmetric(vertical: 8, horizontal: 2),
          child: Column(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              SizedBox(width: 56, height: 56, child: Center(child: icon)),
              const SizedBox(height: 6),
              Text(label,
                  maxLines: 2,
                  textAlign: TextAlign.center,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(fontSize: 12.5, height: 1.15)),
            ],
          ),
        ),
      );
}
