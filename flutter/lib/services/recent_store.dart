import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;
import 'package:shared_preferences/shared_preferences.dart';

import 'file_service.dart';

class RecentFile {
  RecentFile({required this.path, required this.name, required this.openedAt, this.folder, this.tags = const []});

  final String path;
  final String name;
  final DateTime openedAt;

  /// Folder the document is filed in (null = none).
  final String? folder;
  final List<String> tags;

  /// Filed documents are kept even when Recent grows past its limit.
  bool get filed => folder != null || tags.isNotEmpty;

  RecentFile copyWith({String? path, String? name, DateTime? openedAt, String? folder, bool clearFolder = false, List<String>? tags}) =>
      RecentFile(
        path: path ?? this.path,
        name: name ?? this.name,
        openedAt: openedAt ?? this.openedAt,
        folder: clearFolder ? null : (folder ?? this.folder),
        tags: tags ?? this.tags,
      );

  String get ext => p.extension(name).toLowerCase().replaceFirst('.', '');
  bool get isPdf => ext == 'pdf';
  bool get isImage => const ['jpg', 'jpeg', 'png', 'webp', 'gif', 'bmp'].contains(ext);

  Map<String, Object> toJson() => {
        'path': path,
        'name': name,
        'at': openedAt.millisecondsSinceEpoch,
        if (folder != null) 'folder': folder!,
        if (tags.isNotEmpty) 'tags': tags,
      };

  static RecentFile? fromJson(Object? json) {
    if (json is! Map) return null;
    final path = json['path'];
    final name = json['name'];
    final at = json['at'];
    if (path is! String || name is! String || at is! int) return null;
    final folder = json['folder'];
    final tags = json['tags'];
    return RecentFile(
      path: path,
      name: name,
      openedAt: DateTime.fromMillisecondsSinceEpoch(at),
      folder: folder is String && folder.isNotEmpty ? folder : null,
      tags: tags is List ? [for (final t in tags) if (t is String && t.isNotEmpty) t] : const [],
    );
  }
}

/// Recently opened documents. Files live in the app's own storage (see FileService),
/// so they stay readable after the picker's temporary grant expires.
class RecentStore extends ChangeNotifier {
  RecentStore._();
  static final instance = RecentStore._();

  static const _key = 'recent_files_v1';
  static const _foldersKey = 'folders_v1';

  /// Unfiled documents beyond this many are dropped (oldest first);
  /// documents in a folder or with a tag are always kept.
  static const maxItems = 200;

  final List<RecentFile> _items = [];
  List<RecentFile> get items => List.unmodifiable(_items);

  final List<String> _folders = [];

  /// All folders (also empty ones), sorted.
  List<String> get folders {
    final all = {..._folders, for (final e in _items) if (e.folder != null) e.folder!}.toList()
      ..sort((a, b) => a.toLowerCase().compareTo(b.toLowerCase()));
    return all;
  }

  /// All tags in use, sorted.
  List<String> get tags {
    final all = {for (final e in _items) ...e.tags}.toList()..sort((a, b) => a.toLowerCase().compareTo(b.toLowerCase()));
    return all;
  }

  Future<void> createFolder(String name) async {
    final n = name.trim();
    if (n.isEmpty || folders.contains(n)) return;
    _folders.add(n);
    await _save();
  }

  Future<void> renameFolder(String from, String to) async {
    final n = to.trim();
    if (n.isEmpty) return;
    _folders.remove(from);
    if (!_folders.contains(n)) _folders.add(n);
    for (var i = 0; i < _items.length; i++) {
      if (_items[i].folder == from) _items[i] = _items[i].copyWith(folder: n);
    }
    await _save();
  }

  /// Removes the folder; its documents stay (unfiled).
  Future<void> deleteFolder(String name) async {
    _folders.remove(name);
    for (var i = 0; i < _items.length; i++) {
      if (_items[i].folder == name) _items[i] = _items[i].copyWith(clearFolder: true);
    }
    await _save();
  }

  Future<void> setFolder(Iterable<String> paths, String? folder) async {
    final set = paths.toSet();
    if (folder != null && !_folders.contains(folder)) _folders.add(folder);
    for (var i = 0; i < _items.length; i++) {
      if (set.contains(_items[i].path)) {
        _items[i] = folder == null ? _items[i].copyWith(clearFolder: true) : _items[i].copyWith(folder: folder);
      }
    }
    await _save();
  }

  Future<void> setTags(String path, List<String> tags) async {
    final clean = [for (final t in tags) if (t.trim().isNotEmpty) t.trim()].toSet().toList();
    for (var i = 0; i < _items.length; i++) {
      if (_items[i].path == path) _items[i] = _items[i].copyWith(tags: clean);
    }
    await _save();
  }

  /// Changes only the shown (and shared) name; the file stays where it is,
  /// so a viewer that has it open is unaffected.
  Future<void> setName(String path, String name) async {
    final i = _items.indexWhere((e) => e.path == path);
    if (i < 0) return;
    _items[i] = _items[i].copyWith(name: name);
    await _save();
  }

  RecentFile? byPath(String path) => _items.where((e) => e.path == path).firstOrNull;

  Future<void> load() async {
    final prefs = await SharedPreferences.getInstance();
    final raw = prefs.getString(_key);
    _items.clear();
    _folders
      ..clear()
      ..addAll(prefs.getStringList(_foldersKey) ?? const []);
    if (raw != null) {
      try {
        for (final e in jsonDecode(raw) as List) {
          final r = RecentFile.fromJson(e);
          if (r != null && File(r.path).existsSync()) _items.add(r);
        }
      } catch (_) {}
    }
    notifyListeners();
  }

  /// Lists (or moves to the top) a document. Folder and tags of an entry
  /// already listed are kept; new entries can be filed with [folder]/[tags].
  Future<void> add(String path, String name, {String? folder, List<String>? tags}) async {
    final old = byPath(path);
    _items.removeWhere((e) => e.path == path);
    _items.insert(0, RecentFile(path: path, name: name, openedAt: DateTime.now(),
        folder: folder ?? old?.folder, tags: tags ?? old?.tags ?? const []));
    var unfiled = _items.where((e) => !e.filed).length;
    for (var i = _items.length - 1; i >= 0 && unfiled > maxItems; i--) {
      if (_items[i].filed) continue;
      final removed = _items.removeAt(i);
      _deleteQuietly(removed.path);
      unfiled--;
    }
    await _save();
  }

  /// Stores a produced file (PDF, image, Word, Excel, text…) in the library and lists it.
  /// The same name + size already listed is moved to the top instead of duplicated.
  Future<RecentFile> addBytes(Uint8List bytes, String name) async {
    for (final e in [..._items]) {
      if (e.name == name) {
        try {
          final f = File(e.path);
          if (f.existsSync() && f.lengthSync() == bytes.length) {
            await add(e.path, e.name);
            return _items.first;
          }
        } catch (_) {}
      }
    }
    final path = await FileService.storeInLibrary(bytes, name);
    await add(path, name);
    return _items.first;
  }

  Future<void> remove(RecentFile item, {bool deleteFile = true}) async {
    _items.removeWhere((e) => e.path == item.path);
    if (deleteFile) _deleteQuietly(item.path);
    await _save();
  }

  /// Renames the entry and its file in app storage. Returns the updated entry.
  Future<RecentFile> rename(RecentFile item, String newName) async {
    var name = newName.trim().replaceAll(RegExp(r'[\\/:*?"<>|\x00-\x1f]'), '_');
    final ext = p.extension(item.name);
    if (ext.isNotEmpty && !name.toLowerCase().endsWith(ext.toLowerCase())) name = '$name$ext';
    final old = File(item.path);
    final stamp = DateTime.now().millisecondsSinceEpoch;
    final newPath = '${old.parent.path}${Platform.pathSeparator}${stamp}_$name';
    var path = item.path;
    if (old.existsSync()) {
      path = (await old.rename(newPath)).path;
    }
    final current = byPath(item.path) ?? item;
    final updated = current.copyWith(path: path, name: name);
    final i = _items.indexWhere((e) => e.path == item.path);
    if (i >= 0) {
      _items[i] = updated;
    } else {
      _items.insert(0, updated);
    }
    await _save();
    return updated;
  }

  Future<void> clear() async {
    for (final e in _items) {
      _deleteQuietly(e.path);
    }
    _items.clear();
    await _save();
  }

  void _deleteQuietly(String path) {
    try {
      final f = File(path);
      if (f.existsSync()) f.deleteSync();
    } catch (_) {}
  }

  Future<void> _save() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_key, jsonEncode(_items.map((e) => e.toJson()).toList()));
    await prefs.setStringList(_foldersKey, _folders);
    notifyListeners();
  }
}
