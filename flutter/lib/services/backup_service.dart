import 'dart:convert';
import 'dart:io';

import 'package:archive/archive.dart';
import 'package:archive/archive_io.dart';
import 'package:file_picker/file_picker.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import 'app_lock.dart';
import 'file_service.dart';
import 'folder_lock.dart';
import 'recent_store.dart';

/// One document listed in a backup's manifest.
class BackupEntry {
  BackupEntry({required this.file, required this.name, this.folder, this.tags = const [], required this.at});
  final String file; // path inside the zip
  final String name;
  final String? folder;
  final List<String> tags;
  final int at;

  Map<String, Object> toJson() => {
        'file': file,
        'name': name,
        if (folder != null) 'folder': folder!,
        if (tags.isNotEmpty) 'tags': tags,
        'at': at,
      };

  static BackupEntry? fromJson(Object? j) {
    if (j is! Map) return null;
    final file = j['file'], name = j['name'];
    if (file is! String || name is! String) return null;
    final folder = j['folder'], tags = j['tags'], at = j['at'];
    return BackupEntry(
      file: file,
      name: name,
      folder: folder is String && folder.isNotEmpty ? folder : null,
      tags: tags is List ? [for (final t in tags) if (t is String && t.isNotEmpty) t] : const [],
      at: at is int ? at : 0,
    );
  }
}

class BackupManifest {
  BackupManifest(this.folders, this.items);
  final List<String> folders;
  final List<BackupEntry> items;

  static const format = 'pdf-studio-backup';

  String encode() => const JsonEncoder.withIndent(' ').convert({
        'format': format,
        'version': 1,
        'created': DateTime.now().toIso8601String(),
        'folders': folders,
        'items': [for (final e in items) e.toJson()],
      });

  /// Null when the text isn't a CamStudio backup manifest.
  static BackupManifest? decode(String text) {
    try {
      final j = jsonDecode(text);
      if (j is! Map || j['format'] != format) return null;
      final folders = j['folders'];
      final items = j['items'];
      return BackupManifest(
        folders is List ? [for (final f in folders) if (f is String && f.isNotEmpty) f] : const [],
        items is List ? [for (final e in items) ?BackupEntry.fromJson(e)] : const [],
      );
    } catch (_) {
      return null;
    }
  }
}

class RestoreResult {
  RestoreResult(this.added, this.skipped);
  final int added, skipped;
}

/// Backup of everything in Recent (files + folders + tags) as one ZIP the
/// user can keep in Google Drive, and restoring from it.
class BackupService {
  /// Writes the backup ZIP into the cache and returns its path.
  static Future<String> createBackup({void Function(int done, int total)? progress}) async {
    final store = RecentStore.instance;
    // documents in a locked folder are left out unless the folder is open now
    final items = [for (final e in FolderLock.instance.visible(store.items)) if (File(e.path).existsSync()) e];
    final dir = Directory(p.join((await getTemporaryDirectory()).path, 'backup'));
    if (dir.existsSync()) dir.deleteSync(recursive: true);
    dir.createSync(recursive: true);
    final t = DateTime.now();
    String two(int v) => v.toString().padLeft(2, '0');
    final out = p.join(dir.path, 'CamStudio backup ${t.year}-${two(t.month)}-${two(t.day)}.zip');

    final entries = <BackupEntry>[];
    final enc = ZipFileEncoder();
    enc.create(out);
    try {
      for (var i = 0; i < items.length; i++) {
        final e = items[i];
        final inZip = 'files/${(i + 1).toString().padLeft(4, '0')}_${FileService.safeName(e.name)}';
        await enc.addFile(File(e.path), inZip);
        entries.add(BackupEntry(file: inZip, name: e.name, folder: e.folder, tags: e.tags, at: e.openedAt.millisecondsSinceEpoch));
        progress?.call(i + 1, items.length);
      }
      final manifest = utf8.encode(BackupManifest(store.folders, entries).encode());
      enc.addArchiveFile(ArchiveFile('manifest.json', manifest.length, manifest));
    } finally {
      await enc.close();
    }
    return out;
  }

  /// Lets the user pick a backup ZIP; null when cancelled.
  static Future<List<int>?> pickBackup() async {
    final f = await AppLock.instance
        .whileAway(() => FilePicker.pickFile(type: FileType.custom, allowedExtensions: const ['zip']));
    if (f == null) return null;
    return f.readAsBytes();
  }

  /// Adds the backup's documents to Recent with their folders and tags.
  /// Documents already listed (same name and size) are skipped.
  /// Throws for a ZIP that isn't a CamStudio backup.
  static Future<RestoreResult> restore(List<int> zipBytes, {void Function(int done, int total)? progress}) async {
    final archive = ZipDecoder().decodeBytes(zipBytes);
    final mf = archive.findFile('manifest.json');
    final manifest = mf == null ? null : BackupManifest.decode(utf8.decode(mf.readBytes() ?? const []));
    if (manifest == null) throw Exception('This ZIP is not a CamStudio backup.');
    final store = RecentStore.instance;
    for (final f in manifest.folders) {
      await store.createFolder(f);
    }
    var added = 0, skipped = 0;
    // oldest first, so the newest ends up on top of Recent
    final items = [...manifest.items]..sort((a, b) => a.at.compareTo(b.at));
    for (var i = 0; i < items.length; i++) {
      final e = items[i];
      progress?.call(i + 1, items.length);
      final bytes = archive.findFile(e.file)?.readBytes();
      if (bytes == null) {
        skipped++;
        continue;
      }
      final dup = store.items.any((r) {
        if (r.name != e.name) return false;
        try {
          return File(r.path).lengthSync() == bytes.length;
        } catch (_) {
          return false;
        }
      });
      if (dup) {
        skipped++;
        continue;
      }
      final path = await FileService.storeInLibrary(bytes, e.name);
      await store.add(path, e.name, folder: e.folder, tags: e.tags);
      added++;
    }
    return RestoreResult(added, skipped);
  }
}
