import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:pdfrx/pdfrx.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'auto_title.dart';
import 'file_service.dart';
import 'expiry_service.dart';
import 'ocr_service.dart';
import 'recent_store.dart';

/// Searchable text of the documents in Recent.
///
/// PDFs with a text layer are read directly; scanned PDFs are made
/// searchable with OCR (in the background, one at a time) and the file is
/// replaced by the searchable version. Text is cached per file version.
class TextIndex extends ChangeNotifier {
  TextIndex._();
  static final instance = TextIndex._();

  static const _autoKey = 'auto_ocr_scans_v1';
  static const _titleKey = 'auto_title_scans_v1';

  /// "Name scans from their text" (Settings).
  final autoTitle = ValueNotifier<bool>(true);

  /// "Make scans searchable automatically" (Settings).
  final autoOcr = ValueNotifier<bool>(true);

  /// Files currently being OCR'd in the background.
  final busy = ValueNotifier<Set<String>>({});

  final _cache = <String, List<String>>{};
  Future<void> _queue = Future.value();

  Future<void> load() async {
    final prefs = await SharedPreferences.getInstance();
    autoOcr.value = prefs.getBool(_autoKey) ?? true;
    autoTitle.value = prefs.getBool(_titleKey) ?? true;
  }

  Future<void> setAutoTitle(bool v) async {
    autoTitle.value = v;
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool(_titleKey, v);
  }

  Future<void> setAutoOcr(bool v) async {
    autoOcr.value = v;
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool(_autoKey, v);
  }

  static String _key(String path) {
    final f = File(path);
    final st = f.existsSync() ? f.statSync() : null;
    final raw = '$path|${st?.size}|${st?.modified.millisecondsSinceEpoch}';
    // short stable hash
    var h = 0xcbf29ce484222325;
    for (final c in utf8.encode(raw)) {
      h = (h ^ c) * 0x100000001b3 & 0xFFFFFFFFFFFFFFF;
    }
    return h.toRadixString(16);
  }

  static Future<Directory> _dir() async {
    final d = Directory(p.join((await getApplicationSupportDirectory()).path, 'text_index'));
    if (!d.existsSync()) d.createSync(recursive: true);
    return d;
  }

  /// Cached page texts, or null if this version of the file isn't indexed.
  Future<List<String>?> cached(String path) async {
    final key = _key(path);
    final mem = _cache[key];
    if (mem != null) return mem;
    final f = File(p.join((await _dir()).path, '$key.json'));
    if (!f.existsSync()) return null;
    try {
      final pages = [for (final s in jsonDecode(await f.readAsString()) as List) s as String];
      return _cache[key] = pages;
    } catch (_) {
      return null;
    }
  }

  Future<void> _store(String path, List<String> pages) async {
    final key = _key(path);
    _cache[key] = pages;
    await File(p.join((await _dir()).path, '$key.json')).writeAsString(jsonEncode(pages));
  }

  /// Text of each page from the PDF's own text layer (fast). Empty strings
  /// for pages without text.
  static Future<List<String>> _pdfText(String path) async {
    final doc = await PdfDocument.openFile(path);
    try {
      final out = <String>[];
      for (final page in doc.pages) {
        // big documents: let the UI breathe between pages
        if (out.length % 8 == 7) await Future<void>.delayed(Duration.zero);
        try {
          final t = await page.loadText();
          out.add(t?.fullText ?? '');
        } catch (_) {
          out.add('');
        }
      }
      return out;
    } finally {
      await doc.dispose();
    }
  }

  static bool _hasText(List<String> pages) => pages.join().replaceAll(RegExp(r'\s'), '').length > 20;

  /// Indexes a file's text layer if needed. Returns the page texts, or null
  /// when it has none (a scan) or can't be opened (password).
  Future<List<String>?> ensureText(String path) async {
    final known = await cached(path);
    if (known != null) return known;
    try {
      final pages = await _pdfText(path);
      if (!_hasText(pages)) return null;
      await _store(path, pages);
      await ExpiryService.instance.autoDetect(path, RecentStore.instance.byPath(path)?.name ?? p.basename(path), pages);
      return pages;
    } catch (_) {
      return null;
    }
  }

  /// Makes a scanned PDF searchable with OCR in the background (queued).
  /// The file in Recent is replaced by the searchable version. Languages are
  /// the ones chosen in OCR PDF (English by default); missing language data
  /// is downloaded once.
  Future<bool> makeSearchable(String path) {
    final c = Completer<bool>();
    _queue = _queue.then((_) async {
      try {
        c.complete(await _ocr(path));
      } catch (e) {
        debugPrint('[TextIndex] OCR failed for $path: $e');
        c.complete(false);
      }
    });
    return c.future;
  }

  Future<bool> _ocr(String path) async {
    if (!File(path).existsSync()) return false;
    if (await ensureText(path) != null) return true; // already has text
    busy.value = {...busy.value, path};
    List<String> images = const [];
    try {
      final (langs, model) = await OcrService.loadPrefs();
      for (final l in await OcrService.missing(langs, model)) {
        await OcrService.download(l, model);
      }
      final doc = await PdfDocument.openFile(path);
      try {
        images = await OcrService.renderPages(doc, [for (var i = 1; i <= doc.pages.length; i++) i], dpi: 200);
      } finally {
        await doc.dispose();
      }
      final texts = await OcrService.toText(images: images, languages: langs, model: model, dpi: 200);
      final out = await OcrService.toSearchablePdf(
          images: images, languages: langs, model: model, dpi: 200, title: p.basenameWithoutExtension(path));
      // replace the scan with its searchable twin (same name, same place)
      // atomic replace: an open viewer keeps reading the old file
      try {
        await File(out).rename(path);
      } catch (_) {
        await File(out).copy(path);
        try {
          await File(out).delete();
        } catch (_) {}
      }
      await _store(path, [for (final t in texts) t.text]);
      final item = RecentStore.instance.byPath(path);
      if (item != null) {
        var name = item.name;
        // "Scan 2026-11-29 12.15.pdf" -> "Application Form.pdf"
        if (autoTitle.value && isAutoScanName(name) && texts.isNotEmpty) {
          final title = titleFromText(texts.first.text);
          if (title != null) name = '${FileService.safeName(title)}.pdf';
        }
        await RecentStore.instance.add(item.path, name);
      }
      await ExpiryService.instance
          .autoDetect(path, RecentStore.instance.byPath(path)?.name ?? p.basename(path), [for (final t in texts) t.text]);
      notifyListeners();
      return true;
    } finally {
      OcrService.cleanup(images);
      busy.value = {...busy.value}..remove(path);
    }
  }
}

class SearchHit {
  SearchHit(this.file, this.page, this.snippet, this.inName);
  final RecentFile file;
  final int page; // 1-based, 0 = name match
  final String snippet;
  final bool inName;
}

/// Case-insensitive search of names and indexed text.
Future<List<SearchHit>> searchDocuments(String query, List<RecentFile> files) async {
  final q = query.trim().toLowerCase();
  if (q.isEmpty) return const [];
  final hits = <SearchHit>[];
  for (final f in files) {
    if (f.name.toLowerCase().contains(q)) hits.add(SearchHit(f, 0, f.name, true));
    if (!f.isPdf) continue;
    final pages = await TextIndex.instance.cached(f.path);
    if (pages == null) continue;
    var perFile = 0;
    for (var i = 0; i < pages.length && perFile < 5; i++) {
      final text = pages[i];
      final at = text.toLowerCase().indexOf(q);
      if (at < 0) continue;
      final start = (at - 40).clamp(0, text.length);
      final end = (at + q.length + 60).clamp(0, text.length);
      final snippet = '${start > 0 ? '…' : ''}${text.substring(start, end).replaceAll(RegExp(r'\s+'), ' ')}${end < text.length ? '…' : ''}';
      hits.add(SearchHit(f, i + 1, snippet, false));
      perFile++;
    }
  }
  return hits;
}
