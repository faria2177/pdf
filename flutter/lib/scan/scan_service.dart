import 'dart:io';

import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import '../ds/screens/camera_screen.dart';
import '../ds/screens/id_card_templates.dart';

export '../ds/screens/id_card_templates.dart' show IdCardTemplate;

/// Opens DocScanner's camera (live green four-corner detection, auto/manual
/// shutter, batch mode, import from gallery, adjust corners) and returns the
/// cropped page images, copied into app storage. Empty when cancelled.
class ScanService {
  ScanService._();

  static Future<Directory> _scanDir() async {
    final base = await getApplicationSupportDirectory();
    final dir = Directory(p.join(base.path, 'scans'));
    if (!dir.existsSync()) dir.createSync(recursive: true);
    return dir;
  }

  /// Whole camera photo behind each kept page (see [ScanImage.source]).
  static final _sources = <String, String>{};
  static String? sourceOf(String page) => _sources[page];

  static Future<List<String>> _keep(List<String>? paths, [List<String>? sources]) async {
    if (paths == null || paths.isEmpty) return const [];
    final dir = await _scanDir();
    final out = <String>[];
    for (final (i, src) in paths.indexed) {
      if (src.isEmpty || !File(src).existsSync()) continue;
      final ext = p.extension(src).isEmpty ? '.jpg' : p.extension(src);
      final stamp = DateTime.now().microsecondsSinceEpoch;
      final dst = p.join(dir.path, 'scan_${stamp}_$i$ext');
      await File(src).copy(dst);
      out.add(dst);
      final raw = sources != null && i < sources.length ? sources[i] : null;
      if (raw != null && raw.isNotEmpty && raw != src && File(raw).existsSync()) {
        try {
          final keep = p.join(dir.path, 'scan_${stamp}_${i}_photo${p.extension(raw).isEmpty ? '.jpg' : p.extension(raw)}');
          await File(raw).copy(keep);
          _sources[dst] = keep;
        } catch (_) {}
      }
    }
    return out;
  }

  /// Document scan (single or batch, chosen inside the camera).
  static Future<List<String>> scanDocuments(BuildContext context) async {
    List<String>? sources;
    final paths = await Navigator.of(context).push<List<String>>(
      MaterialPageRoute(builder: (_) => CameraScreen(onOutputSourcePaths: (s) => sources = s)),
    );
    return _keep(paths, sources);
  }

  /// Card scan: [sides] = 2 captures Front then Back in one camera session.
  static Future<List<String>> scanCard(
    BuildContext context, {
    required IdCardTemplate template,
    required int sides,
    String? side,
  }) async {
    List<String>? sources;
    final paths = await Navigator.of(context).push<List<String>>(
      MaterialPageRoute(
        builder: (_) => CameraScreen(
          cardMode: true,
          cardTemplate: template,
          side: side ?? template.sideName(0),
          cardCaptureLimit: sides,
          // the whole photos too: Crop opens them, not the cut-out card
          onOutputSourcePaths: (s) => sources = s,
        ),
      ),
    );
    return _keep(paths, sources);
  }

  /// Kept for callers that add or retake pages: opens the scanner and returns at
  /// most [pageLimit] pages.
  static Future<List<String>> captureOrPick(BuildContext context, {int pageLimit = 100}) async {
    final pages = await scanDocuments(context);
    if (pages.length <= pageLimit) return pages;
    deleteQuietly(pages.skip(pageLimit));
    return pages.take(pageLimit).toList();
  }

  static void deleteQuietly(Iterable<String> paths) {
    for (final path in [...paths]) {
      for (final f in [path, _sources.remove(path)]) {
        if (f == null) continue;
        try {
          File(f).deleteSync();
        } catch (_) {}
      }
    }
  }
}
