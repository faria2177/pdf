import 'dart:async';
import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart' show compute;
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:pdfrx/pdfrx.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../ds/services/scan_effect_choice.dart';
import '../pages/document_page.dart';
import '../pages/tools/extract_text_page.dart';
import '../pages/tools/ocr_page.dart';
import '../services/file_service.dart';
import '../services/recent_store.dart';
import '../services/text_index.dart';
import '../widgets/dialogs.dart';
import '../widgets/tool_widgets.dart';
import 'crop_page.dart';
import 'image_filters.dart';
import 'page_tools.dart';
import 'scan_image.dart';
import 'scan_service.dart';

enum PaperSize {
  auto('Fit to image', null, null),
  a4('A4', 595.0, 842.0),
  letter('Letter', 612.0, 792.0),
  legal('Legal', 612.0, 1008.0);

  const PaperSize(this.label, this.w, this.h);
  final String label;
  final double? w;
  final double? h;
}

enum ScanQuality {
  small('Small', 'Email & WhatsApp', 1600, 70, 150),
  balanced('Balanced', 'Recommended', 3000, 72, 260),
  high('High', 'Print & archive', 3200, 92, 300);

  const ScanQuality(this.label, this.hint, this.maxSide, this.jpeg, this.dpi);
  final String label;
  final String hint;
  final int maxSide;
  final int jpeg;
  final int dpi;
}

class _Cached {
  _Cached(this.version, this.filter, this.image);
  final int version;
  final ScanFilter filter;
  final ui.Image image;
}

/// CamScanner-style review screen after capturing pages.
class ScanReviewPage extends StatefulWidget {
  const ScanReviewPage({required this.images, this.initialFilter, this.append = false, super.key});
  final List<String> images;

  /// Pages for a document that is already open: ✓ hands back the PDF bytes
  /// of these pages (Navigator result) instead of saving a new file.
  final bool append;

  /// Overrides the remembered filter (pages from DocScanner are already enhanced).
  final ScanFilter? initialFilter;

  @override
  State<ScanReviewPage> createState() => _ScanReviewPageState();
}

class _ScanReviewPageState extends State<ScanReviewPage> {
  final _pages = <ScanImage>[];
  // the next page (or the Add Page slot) peeks in at the side, as in CamScanner
  final _pageCtrl = PageController(viewportFraction: .9);
  bool _atAddSlot = false;
  bool _comparing = false;
  final Map<ScanImage, _Cached> _originals = {};
  int _index = 0;
  late String _name = _defaultName();
  ScanFilter _defaultFilter = ScanFilter.auto;

  final _previews = <ScanImage, _Cached>{};
  final _thumbs = <ScanImage, Map<ScanFilter, _Cached>>{};
  final _busy = <ScanImage>{};
  bool _saved = false;
  bool _discard = false;

  PaperSize _paper = PaperSize.a4;
  ScanQuality _quality = ScanQuality.balanced;
  bool _margins = false;

  static String _defaultName() {
    final t = DateTime.now();
    String two(int v) => v.toString().padLeft(2, '0');
    return 'Scan ${t.year}-${two(t.month)}-${two(t.day)} ${two(t.hour)}.${two(t.minute)}';
  }

  @override
  void initState() {
    super.initState();
    _init();
  }

  Future<void> _init() async {
    final prefs = await SharedPreferences.getInstance();
    _defaultFilter = ScanFilter.values.firstWhere(
      (f) => f.name == prefs.getString('scan_filter_v2'),
      orElse: () => ScanFilter.auto,
    );
    if (widget.initialFilter != null) _defaultFilter = widget.initialFilter!;
    _paper = PaperSize.values.firstWhere((p) => p.name == prefs.getString('scan_paper'), orElse: () => PaperSize.a4);
    _quality =
        ScanQuality.values.firstWhere((q) => q.name == prefs.getString('scan_quality'), orElse: () => ScanQuality.balanced);
    setState(() => _pages.addAll(widget.images.map((p) => ScanImage(p, filter: _defaultFilter)..source = ScanService.sourceOf(p))));
    _warm();
  }

  @override
  void dispose() {
    _disposed = true;
    for (final c in _originals.values) {
      c.image.dispose();
    }
    _exportTimer?.cancel();
    _pageCtrl.dispose();
    for (final c in _previews.values) {
      c.image.dispose();
    }
    for (final m in _thumbs.values) {
      for (final c in m.values) {
        c.image.dispose();
      }
    }
    if (!_saved || _discard) ScanService.deleteQuietly(_pages.map((p) => p.path));
    super.dispose();
  }

  ScanImage? get _current => _pages.isEmpty ? null : _pages[_index.clamp(0, _pages.length - 1)];

  // ------------------------------------------------------------------ preview cache

  void _warm() {
    for (final i in [_index, _index + 1, _index - 1]) {
      if (i >= 0 && i < _pages.length) _preview(_pages[i]);
    }
    final c = _current;
    if (c != null) _filterThumbs(c);
  }

  Future<void> _preview(ScanImage s) async {
    final c = _previews[s];
    if (c != null && c.version == s.version && c.filter == s.filter) return;
    if (_busy.contains(s)) return;
    _busy.add(s);
    try {
      final version = s.version, filter = s.filter;
      final img = await renderScanImage(s, maxSide: 1400);
      if (!mounted) {
        img.dispose();
        return;
      }
      final old = _previews[s];
      setState(() => _previews[s] = _Cached(version, filter, img));
      if (old != null) WidgetsBinding.instance.addPostFrameCallback((_) => old.image.dispose());
    } catch (_) {
    } finally {
      _busy.remove(s);
      // An edit may have happened while we were rendering.
      final c2 = _previews[s];
      if (mounted && _pages.contains(s) && (c2 == null || c2.version != s.version || c2.filter != s.filter)) {
        _preview(s);
      }
    }
  }

  Future<void> _filterThumbs(ScanImage s) async {
    final map = _thumbs.putIfAbsent(s, () => {});
    if (map.values.isNotEmpty && map.values.first.version == s.version) return;
    final old = [...map.values];
    map.clear();
    if (mounted) setState(() {});
    WidgetsBinding.instance.addPostFrameCallback((_) {
      for (final o in old) {
        o.image.dispose();
      }
    });
    final version = s.version;
    // Render the small base once, then filter it for each option.
    final t = await renderScanImage(ScanImage(s.path, turns: s.turns, crop: s.crop, quad: s.quad, filter: ScanFilter.original),
        maxSide: 260);
    final rgba = await imageToRgba(t);
    final w = t.width, h = t.height;
    t.dispose();
    for (final f in ScanFilter.values) {
      if (!mounted || s.version != version) return;
      final out = f == ScanFilter.original ? rgba : applyScanFilter((rgba, w, h, f.index));
      final img = await rgbaToImage(out, w, h);
      if (!mounted) {
        img.dispose();
        return;
      }
      setState(() => map[f] = _Cached(version, f, img));
    }
  }

  void _edited(ScanImage s) {
    s.version++;
    _preview(s);
    _filterThumbs(s);
    setState(() {});
  }

  // ------------------------------------------------------------------ actions

  Future<void> _setFilter(ScanFilter f, {bool all = false}) async {
    // Tapping the filter already chosen opens its fine tuning (CamScanner).
    if (!all && _current?.filter == f) return _openAdjust(_current!);
    final targets = all ? _pages : [_current!];
    for (final s in targets) {
      s.filter = f;
      _preview(s);
    }
    setState(() {});
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString('scan_filter_v2', f.name);
    _defaultFilter = f;
    if (all && mounted) toast(context, '${f.label} applied to all ${_pages.length} pages');
  }

  // ------------------------------------------------------------------ adjust

  ScanImage? _adjusting;
  Uint8List? _adjBase; // filtered page without adjustments, preview size
  int _adjW = 0, _adjH = 0;
  ui.Image? _adjImg;
  int _adjTab = 0; // 0 contrast, 1 brightness, 2 details
  (int, int, int) _adjBefore = (50, 50, 50);
  bool _adjRendering = false, _adjAgain = false;

  Future<void> _openAdjust(ScanImage s) async {
    if (_adjusting != null) return;
    setState(() {
      _adjusting = s;
      _adjBefore = (s.contrast, s.brightness, s.details);
    });
    try {
      final (rgba, w, h) = await renderScan(s, maxSide: 1100, adjust: false);
      if (!mounted || _adjusting != s) return;
      _adjBase = rgba;
      _adjW = w;
      _adjH = h;
      await _renderAdjust();
    } catch (e) {
      if (mounted) {
        toast(context, "Couldn't open adjust: $e");
        setState(() => _adjusting = null);
      }
    }
  }

  int _adjValue(ScanImage s) => switch (_adjTab) { 0 => s.contrast, 1 => s.brightness, _ => s.details };

  void _setAdjValue(ScanImage s, int v) {
    setState(() {
      switch (_adjTab) {
        case 0:
          s.contrast = v;
        case 1:
          s.brightness = v;
        default:
          s.details = v;
      }
    });
    _renderAdjust();
  }

  Future<void> _renderAdjust() async {
    final s = _adjusting, base = _adjBase;
    if (s == null || base == null) return;
    if (_adjRendering) {
      _adjAgain = true;
      return;
    }
    _adjRendering = true;
    try {
      do {
        _adjAgain = false;
        final out = s.adjusted ? await compute(applyScanAdjust, (base, _adjW, _adjH, s.contrast, s.brightness, s.details)) : base;
        final img = await rgbaToImage(out, _adjW, _adjH);
        if (!mounted || _adjusting != s) {
          img.dispose();
          return;
        }
        final old = _adjImg;
        setState(() => _adjImg = img);
        if (old != null) WidgetsBinding.instance.addPostFrameCallback((_) => old.dispose());
      } while (_adjAgain);
    } finally {
      _adjRendering = false;
    }
  }

  void _closeAdjust({required bool keep}) {
    final s = _adjusting;
    if (s == null) return;
    if (!keep) {
      s
        ..contrast = _adjBefore.$1
        ..brightness = _adjBefore.$2
        ..details = _adjBefore.$3;
    }
    final changed = (s.contrast, s.brightness, s.details) != _adjBefore;
    final old = _adjImg;
    setState(() {
      _adjusting = null;
      _adjBase = null;
      _adjImg = null;
    });
    if (old != null) WidgetsBinding.instance.addPostFrameCallback((_) => old.dispose());
    if (changed) _edited(s);
  }

  Widget _adjustPanel(ScanImage s, Color accent) {
    Widget tab(int i, IconData icon, String label) {
      final on = _adjTab == i;
      return InkWell(
        onTap: () => setState(() => _adjTab = i),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            Icon(icon, color: on ? accent : Colors.white, size: 26),
            const SizedBox(height: 4),
            Text(label, style: TextStyle(color: on ? accent : Colors.white, fontSize: 13)),
          ]),
        ),
      );
    }

    final v = _adjValue(s);
    return Container(
      color: Colors.black,
      padding: const EdgeInsets.fromLTRB(8, 14, 8, 8),
      child: SafeArea(
        top: false,
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          Row(children: [
            Expanded(
              child: SliderTheme(
                data: SliderTheme.of(context).copyWith(
                  activeTrackColor: accent,
                  inactiveTrackColor: Colors.white24,
                  thumbColor: accent,
                  overlayColor: accent.withValues(alpha: .2),
                  trackHeight: 3,
                ),
                child: Slider(
                  value: v.toDouble(),
                  max: 100,
                  onChanged: (x) => _setAdjValue(s, x.round()),
                ),
              ),
            ),
            SizedBox(
              width: 44,
              child: Text('$v', textAlign: TextAlign.center, style: const TextStyle(color: Colors.white, fontSize: 18)),
            ),
            const SizedBox(width: 8),
          ]),
          const SizedBox(height: 10),
          Row(children: [
            IconButton(
              tooltip: 'Cancel',
              icon: const Icon(Icons.close, color: Colors.white, size: 28),
              onPressed: () => _closeAdjust(keep: false),
            ),
            Expanded(
              child: Row(mainAxisAlignment: MainAxisAlignment.spaceEvenly, children: [
                tab(0, Icons.contrast, 'Contrast'),
                tab(1, Icons.light_mode, 'Brightness'),
                tab(2, Icons.auto_awesome, 'Details'),
              ]),
            ),
            IconButton(
              tooltip: 'Apply',
              icon: const Icon(Icons.check, color: Colors.white, size: 30),
              onPressed: () => _closeAdjust(keep: true),
            ),
          ]),
        ]),
      ),
    );
  }

  void _rotate(int dir) {
    final s = _current;
    if (s == null) return;
    final c = s.crop;
    if (s.quad != null) s.quad = rotateQuad(s.quad!, cw: dir > 0);
    if (dir > 0) {
      s.crop = Rect.fromLTRB(1 - c.bottom, c.left, 1 - c.top, c.right);
      s.turns = (s.turns + 1) % 4;
    } else {
      s.crop = Rect.fromLTRB(c.top, 1 - c.right, c.bottom, 1 - c.left);
      s.turns = (s.turns + 3) % 4;
    }
    _edited(s);
  }

  Future<void> _crop() async {
    final s = _current;
    if (s == null) return;
    final ok = await Navigator.of(context).push<bool>(MaterialPageRoute(builder: (_) => CropPage(page: s)));
    if (ok == true) _edited(s);
  }

  /// The page as it looks now (turned and cropped), without filter.
  Future<(Uint8List, int, int)> _pixels(ScanImage s) async {
    final img = await renderScanImage(ScanImage(s.path, turns: s.turns, crop: s.crop, quad: s.quad, filter: ScanFilter.original), maxSide: 2600);
    final rgba = await imageToRgba(img);
    final r = (rgba, img.width, img.height);
    img.dispose();
    return r;
  }

  Future<String> _writeJpeg(Uint8List rgba, int w, int h, String from, String tag) async {
    final bytes = await rgbaToJpeg(rgba, w, h, 92);
    final path = '${from.replaceAll(RegExp(r'\.jpe?g$', caseSensitive: false), '')}_$tag${DateTime.now().microsecondsSinceEpoch}.jpg';
    await File(path).writeAsBytes(bytes, flush: true);
    return path;
  }

  /// Book: an open book shot as one picture becomes its left and right pages.
  Future<void> _splitBook() async {
    final s = _current;
    if (s == null) return;
    final done = await withProgress(context, 'Finding the book fold…', () async {
      final (rgba, w, h) = await _pixels(s);
      final spine = await compute(_spineJob, (rgba, w, h));
      return (rgba, w, h, spine);
    });
    if (done == null || !mounted) return;
    var (rgba, w, h, spine) = done;
    if (spine == null) {
      if (!await confirm(context, 'No clear book fold was found. Split the page down the middle?', ok: 'Split', title: 'Two pages')) return;
      spine = w ~/ 2;
    }
    final x = spine;
    final paths = await withProgress(context, 'Splitting and flattening pages…', () async {
      final (l, lw, r, rw) = splitAt(rgba, w, h, x);
      // each half: fingers at the edges out, curved lines near the spine straightened
      final lf = await compute(_bookPageJob, (l, lw, h));
      final rf = await compute(_bookPageJob, (r, rw, h));
      return [await _writeJpeg(lf, lw, h, s.path, 'L'), await _writeJpeg(rf, rw, h, s.path, 'R')];
    });
    if (paths == null || !mounted) return;
    final at = _pages.indexOf(s);
    setState(() {
      _pages.removeAt(at);
      _previews.remove(s)?.image.dispose();
      _thumbs.remove(s)?.values.forEach((c) => c.image.dispose());
      _pages.insertAll(at, [for (final p in paths) ScanImage(p, filter: s.filter)]);
      _index = at;
    });
    _warm();
    if (mounted) toast(context, 'Split into 2 pages');
  }

  /// Paints over fingers/thumbs holding the page at its edges.
  /// Straightens text lines that bend near a book's spine.
  Future<void> _dewarp() async {
    final s = _current;
    if (s == null) return;
    final out = await withProgress(context, 'Straightening lines…', () async {
      final (rgba, w, h) = await _pixels(s);
      final (moved, fixed) = await compute(_dewarpJob, (rgba, w, h));
      if (moved == 0) return null;
      return await _writeJpeg(fixed, w, h, s.path, 'D');
    });
    if (!mounted) return;
    if (out == null) {
      toast(context, 'Lines are already straight');
      return;
    }
    s.path = out;
    s.turns = 0;
    s.crop = const Rect.fromLTWH(0, 0, 1, 1);
    s.quad = null;
    _edited(s);
    toast(context, 'Curved lines straightened');
  }

  Future<void> _removeFingers() async {
    final s = _current;
    if (s == null) return;
    final out = await withProgress(context, 'Looking for fingers…', () async {
      final (rgba, w, h) = await _pixels(s);
      final (changed, fixed) = await compute(_fingerJob, (rgba, w, h));
      if (changed == 0) return null;
      return await _writeJpeg(fixed, w, h, s.path, 'F');
    });
    if (!mounted) return;
    if (out == null) {
      toast(context, 'No fingers found at the page edges');
      return;
    }
    s.path = out;
    s.turns = 0;
    s.crop = const Rect.fromLTWH(0, 0, 1, 1);
    s.quad = null;
    _edited(s);
    toast(context, 'Fingers removed');
  }

  Future<void> _delete() async {
    final s = _current;
    if (s == null) return;
    if (_pages.length == 1) {
      if (await confirm(context, 'Discard this scan?', ok: 'Discard') && mounted) Navigator.pop(context);
      return;
    }
    setState(() {
      _pages.remove(s);
      _previews.remove(s)?.image.dispose();
      _thumbs.remove(s)?.values.forEach((c) => c.image.dispose());
      _index = _index.clamp(0, _pages.length - 1);
    });
    ScanService.deleteQuietly([s.path]);
    _warm();
  }

  Future<void> _addPages() async {
    try {
      final more = await ScanService.captureOrPick(context);
      if (more.isEmpty || !mounted) return;
      final start = _pages.length;
      final f = ScanEffectChoice.take() ?? widget.initialFilter ?? _defaultFilter;
      setState(() => _pages.addAll(more.map((p) => ScanImage(p, filter: f)..source = ScanService.sourceOf(p))));
      _pageCtrl.jumpToPage(start);
    } catch (e) {
      if (mounted) toast(context, 'Scanner unavailable: $e');
    }
  }

  Future<void> _retake() async {
    final s = _current;
    if (s == null) return;
    try {
      final shot = await ScanService.captureOrPick(context, pageLimit: 1);
      ScanEffectChoice.take(); // the page keeps its own filter
      if (shot.isEmpty || !mounted) return;
      ScanService.deleteQuietly([s.path]);
      s
        ..path = shot.first
        ..source = ScanService.sourceOf(shot.first)
        ..turns = 0
        ..crop = const Rect.fromLTWH(0, 0, 1, 1)
        ..quad = null;
      _edited(s);
    } catch (e) {
      if (mounted) toast(context, 'Scanner unavailable: $e');
    }
  }

  Future<void> _reorder() async {
    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      builder: (sheet) => StatefulBuilder(
        builder: (sheet, setSheet) => SizedBox(
          height: MediaQuery.sizeOf(sheet).height * 0.75,
          child: Column(
            children: [
              const Text('Drag to reorder', style: TextStyle(fontWeight: FontWeight.w600)),
              Expanded(
                child: ReorderableListView.builder(
                  itemCount: _pages.length,
                  onReorder: (a, b) {
                    if (b > a) b--;
                    final s = _pages.removeAt(a);
                    _pages.insert(b, s);
                    setSheet(() {});
                    setState(() {});
                  },
                  itemBuilder: (_, i) {
                    final s = _pages[i];
                    final img = _previews[s]?.image;
                    return ListTile(
                      key: ObjectKey(s),
                      leading: SizedBox(
                        width: 44,
                        height: 58,
                        child: img == null ? const Icon(Icons.image_outlined) : RawImage(image: img, fit: BoxFit.contain),
                      ),
                      title: Text('Page ${i + 1}'),
                      subtitle: Text(s.filter.label),
                      trailing: const Icon(Icons.drag_handle),
                    );
                  },
                ),
              ),
            ],
          ),
        ),
      ),
    );
    if (mounted) {
      _pageCtrl.jumpToPage(_index.clamp(0, _pages.length - 1));
      _warm();
    }
  }

  Future<void> _rename() async {
    final v = await askText(context, title: 'Document name', initial: _name, okLabel: 'Save');
    if (v != null && v.trim().isNotEmpty) setState(() => _name = v.trim());
  }

  // ------------------------------------------------------------------ export

  Future<Uint8List> _pageJpeg(ScanImage s, ProgressUpdate update, int n) async {
    final (rgba, w, h) = await renderScan(s, maxSide: _quality.maxSide);
    return rgbaToJpeg(rgba, w, h, _quality.jpeg);
  }

  // Finished PDF pages are made in the background while the pages are being
  // looked at, so Save PDF is (nearly) instant. Key = everything that changes
  // the page picture.
  final Map<String, Future<(Uint8List, double, double)>> _exportCache = {};
  Timer? _exportTimer;
  bool _exportBusy = false;
  bool _disposed = false;

  String _exportKey(ScanImage s) => '${s.path}|${s.version}|${s.turns}|${s.crop}|${s.quad}|${s.filter.index}|${s.contrast},${s.brightness},${s.details}'
      '|${_quality.name}|${_paper.name}|$_margins';

  @override
  void setState(VoidCallback fn) {
    super.setState(fn);
    _scheduleExportWarm();
  }

  void _scheduleExportWarm() {
    _exportTimer?.cancel();
    _exportTimer = Timer(const Duration(milliseconds: 900), _warmExport);
  }

  Future<void> _warmExport() async {
    if (_exportBusy || _disposed) return;
    _exportBusy = true;
    try {
      final live = {for (final pg in _pages) _exportKey(pg)};
      _exportCache.removeWhere((k, _) => !live.contains(k));
      for (final pg in [..._pages]) {
        if (_disposed) return;
        final k = _exportKey(pg);
        if (_exportCache.containsKey(k)) continue;
        final f = _pageForPdf(pg.copy());
        _exportCache[k] = f;
        try {
          await f;
        } catch (_) {
          _exportCache.remove(k);
        }
      }
    } finally {
      _exportBusy = false;
    }
  }

  /// One finished page: JPEG and its PDF size in points.
  Future<(Uint8List, double, double)> _pageForPdf(ScanImage page) async {
    final (rgba, w, h) = await renderScan(page, maxSide: _quality.maxSide);
    if (_paper == PaperSize.auto) {
      final pw = w > h ? 842.0 : 595.0;
      return (await rgbaToJpeg(rgba, w, h, _quality.jpeg), pw, pw * h / w);
    }
    final landscape = w > h;
    final pw = landscape ? _paper.h! : _paper.w!;
    final ph = landscape ? _paper.w! : _paper.h!;
    final scale = _quality.dpi / 72;
    final cw = (pw * scale).round(), ch = (ph * scale).round();
    final margin = _margins ? 28 * scale : 0.0;
    final img = await rgbaToImage(rgba, w, h);
    final rec = ui.PictureRecorder();
    final canvas = Canvas(rec);
    canvas.drawRect(Rect.fromLTWH(0, 0, cw.toDouble(), ch.toDouble()), Paint()..color = Colors.white);
    final boxW = cw - margin * 2, boxH = ch - margin * 2;
    final sc = (boxW / w) < (boxH / h) ? boxW / w : boxH / h;
    final dw = w * sc, dh = h * sc;
    canvas.drawImageRect(
      img,
      Rect.fromLTWH(0, 0, w.toDouble(), h.toDouble()),
      Rect.fromLTWH((cw - dw) / 2, (ch - dh) / 2, dw, dh),
      Paint()..filterQuality = FilterQuality.high,
    );
    img.dispose();
    final pic = await rec.endRecording().toImage(cw, ch);
    try {
      return (await imageToJpeg(pic, _quality.jpeg), pw.toDouble(), ph.toDouble());
    } finally {
      pic.dispose();
    }
  }

  Future<Uint8List> _buildPdf(ProgressUpdate update) async {
    _exportTimer?.cancel();
    final docs = <PdfDocument>[];
    try {
      final n = _pages.length;
      Future<(Uint8List, double, double)> page(int i) =>
          _exportCache[_exportKey(_pages[i])] ??= _pageForPdf(_pages[i].copy());
      for (var i = 0; i < n; i++) {
        update('Processing page ${i + 1} of $n', (i + 1) / n * 0.9);
        if (i + 1 < n) unawaited(page(i + 1).then((_) {}, onError: (_) {})); // next one alongside
        (Uint8List, double, double) r;
        try {
          r = await page(i);
        } catch (_) {
          _exportCache.remove(_exportKey(_pages[i]));
          r = await page(i);
        }
        final (jpeg, pw, ph) = r;
        docs.add(await PdfDocument.createFromJpegData(jpeg, width: pw, height: ph, sourceName: 'scan_$i'));
      }
      update('Writing PDF…', null);
      final out = await PdfDocument.createNew(sourceName: '$_name.pdf');
      try {
        out.pages = [for (final d in docs) d.pages.first];
        return await out.encodePdf();
      } finally {
        await out.dispose();
      }
    } finally {
      for (final d in docs) {
        await d.dispose();
      }
    }
  }

  Future<void> _savePrefs() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString('scan_paper', _paper.name);
    await prefs.setString('scan_quality', _quality.name);
  }

  Future<void> _savePdf({bool ocr = false, bool share = false}) async {
    await _savePrefs();
    if (!mounted) return;
    final bytes = await runWithProgress(context, 'Creating PDF', _buildPdf);
    if (bytes == null || !mounted) return;
    final fileName = '${FileService.safeName(_name)}.pdf';
    final r = await RecentStore.instance.addBytes(bytes, fileName);
    _saved = true;
    // Searchable scans: OCR runs in the background after saving.
    if (!ocr && TextIndex.instance.autoOcr.value) {
      unawaited(TextIndex.instance.makeSearchable(r.path));
    }
    ScanService.deleteQuietly(_pages.map((p) => p.path));
    if (!mounted) return;
    if (share) await FileService.shareBytes([(bytes, fileName)]);
    if (!mounted) return;
    final nav = Navigator.of(context);
    nav.pop();
    if (ocr) {
      await nav.push(MaterialPageRoute(builder: (_) => OcrPage(path: r.path, name: r.name)));
    } else if (!share) {
      await nav.push(MaterialPageRoute<void>(builder: (_) => DocumentPage(path: r.path, name: r.name)));
    }
  }

  /// ✓ — save straight away with the last used settings (CamScanner) and
  /// open the document; the full options stay under ⋮ → Save options.
  Future<void> _finish() async {
    if (_pages.isEmpty) return;
    if (widget.append) {
      final bytes = await runWithProgress(context, 'Adding pages', _buildPdf);
      if (bytes == null || !mounted) return;
      _saved = true;
      ScanService.deleteQuietly(_pages.map((p) => p.path));
      Navigator.of(context).pop(bytes);
      return;
    }
    await _savePdf();
  }

  /// Sign: save, then open the saved PDF ready for a signature.
  Future<void> _sign() async {
    await _savePrefs();
    if (!mounted) return;
    final bytes = await runWithProgress(context, 'Creating PDF', _buildPdf);
    if (bytes == null || !mounted) return;
    final r = await RecentStore.instance.addBytes(bytes, '${FileService.safeName(_name)}.pdf');
    _saved = true;
    ScanService.deleteQuietly(_pages.map((p) => p.path));
    if (!mounted) return;
    final nav = Navigator.of(context);
    nav.pop();
    await nav.push(MaterialPageRoute<void>(builder: (_) => DocumentPage(path: r.path, name: r.name)));
  }

  /// Extract Text of the page shown: it is made into a one-page PDF and the
  /// text tool opens on it (recognition, languages, copy and share there).
  Future<void> _extractText() async {
    final s = _current;
    if (s == null) return;
    final bytes = await runWithProgress(context, 'Preparing page', (update) async {
      final (jpeg, pw, ph) = await _pageForPdf(s.copy());
      final one = await PdfDocument.createFromJpegData(jpeg, width: pw, height: ph, sourceName: 'page');
      final out = await PdfDocument.createNew(sourceName: 'page.pdf');
      try {
        out.pages = [one.pages.first];
        return await out.encodePdf();
      } finally {
        await out.dispose();
        await one.dispose();
      }
    });
    if (bytes == null || !mounted) return;
    final dir = await getTemporaryDirectory();
    final f = File(p.join(dir.path, 'scan_page_${DateTime.now().millisecondsSinceEpoch}.pdf'));
    await f.writeAsBytes(bytes);
    if (!mounted) return;
    await Navigator.of(context).push(MaterialPageRoute<void>(
        builder: (_) => ExtractTextPage(path: f.path, name: '${FileService.safeName(_name)} · page ${_index + 1}.pdf')));
  }

  /// Compare: hold to see the page as photographed (no filter).
  Future<void> _compare(bool on) async {
    final s = _current;
    if (s == null) return;
    setState(() => _comparing = on);
    if (!on || _originals[s]?.version == s.version) return;
    try {
      final img = await renderScanImage(s, filter: ScanFilter.original, adjust: false);
      if (!mounted) {
        img.dispose();
        return;
      }
      setState(() {
        _originals.remove(s)?.image.dispose();
        _originals[s] = _Cached(s.version, ScanFilter.original, img);
      });
    } catch (_) {}
  }

  Future<void> _saveJpgs() async {
    await _savePrefs();
    if (!mounted) return;
    final files = await runWithProgress(context, 'Saving images', (update) async {
      final out = <(Uint8List, String)>[];
      for (var i = 0; i < _pages.length; i++) {
        update('Page ${i + 1} of ${_pages.length}', (i + 1) / _pages.length);
        final jpg = await _pageJpeg(_pages[i], update, i);
        final name = _pages.length == 1 ? '${FileService.safeName(_name)}.jpg' : '${FileService.safeName(_name)}_${i + 1}.jpg';
        await RecentStore.instance.addBytes(jpg, name);
        out.add((jpg, name));
      }
      return out;
    });
    if (files == null || !mounted) return;
    _saved = true;
    toast(context, '${files.length} image${files.length == 1 ? '' : 's'} added to Recent');
    await FileService.shareBytes(files, mimeType: 'image/jpeg');
  }

  Future<void> _exportSheet() async {
    var ocr = false;
    final compact = ButtonStyle(
      padding: const WidgetStatePropertyAll(EdgeInsets.symmetric(horizontal: 10)),
      minimumSize: const WidgetStatePropertyAll(Size(0, 52)),
      iconSize: const WidgetStatePropertyAll(20),
    );
    Widget oneLine(String t) => FittedBox(fit: BoxFit.scaleDown, child: Text(t, maxLines: 1, softWrap: false));
    final nameCtrl = TextEditingController(text: _name);
    final action = await showModalBottomSheet<String>(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      builder: (sheet) => StatefulBuilder(
        builder: (sheet, setSheet) => Padding(
          padding: EdgeInsets.fromLTRB(16, 0, 16, 16 + MediaQuery.viewInsetsOf(sheet).bottom),
          child: SingleChildScrollView(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text('Save ${_pages.length} page${_pages.length == 1 ? '' : 's'}', style: Theme.of(sheet).textTheme.titleLarge),
                const SizedBox(height: 12),
                TextField(
                  controller: nameCtrl,
                  decoration: const InputDecoration(labelText: 'File name', border: OutlineInputBorder(), suffixText: '.pdf'),
                ),
                const SectionTitle('Page size'),
                Wrap(
                  spacing: 8,
                  children: [
                    for (final p in PaperSize.values)
                      ChoiceChip(label: Text(p.label), selected: _paper == p, onSelected: (_) => setSheet(() => _paper = p)),
                  ],
                ),
                if (_paper != PaperSize.auto)
                  SwitchListTile(
                    contentPadding: EdgeInsets.zero,
                    title: const Text('White margins'),
                    value: _margins,
                    onChanged: (v) => setSheet(() => _margins = v),
                  ),
                const SectionTitle('Quality'),
                SegmentedButton<ScanQuality>(
                  segments: [
                    for (final q in ScanQuality.values)
                      ButtonSegment(value: q, label: Text('${q.label}\n${q.hint}', textAlign: TextAlign.center, style: const TextStyle(fontSize: 11))),
                  ],
                  selected: {_quality},
                  onSelectionChanged: (s) => setSheet(() => _quality = s.first),
                ),
                SwitchListTile(
                  contentPadding: EdgeInsets.zero,
                  title: const Text('Make text searchable (OCR)'),
                  subtitle: const Text('Recognize text after saving — Bengali, English and more'),
                  value: ocr,
                  onChanged: (v) => setSheet(() => ocr = v),
                ),
                const SizedBox(height: 8),
                // One line each, whatever the font size: the labels shrink to
                // fit instead of breaking ("Shar / e").
                Row(
                  children: [
                    Expanded(
                      flex: 3,
                      child: OutlinedButton.icon(
                        style: compact,
                        onPressed: () => Navigator.pop(sheet, 'jpg'),
                        icon: const Icon(Icons.image_outlined, size: 20),
                        label: oneLine('JPG'),
                      ),
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      flex: 3,
                      child: OutlinedButton.icon(
                        style: compact,
                        onPressed: () => Navigator.pop(sheet, 'share'),
                        icon: const Icon(Icons.share, size: 20),
                        label: oneLine('Share'),
                      ),
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      flex: 4,
                      child: FilledButton.icon(
                        style: compact,
                        onPressed: () => Navigator.pop(sheet, 'pdf'),
                        icon: const Icon(Icons.picture_as_pdf, size: 20),
                        label: oneLine('Save PDF'),
                      ),
                    ),
                  ],
                ),
              ],
            ),
          ),
        ),
      ),
    );
    if (nameCtrl.text.trim().isNotEmpty) _name = nameCtrl.text.trim();
    nameCtrl.dispose();
    if (!mounted) return;
    setState(() {});
    switch (action) {
      case 'pdf':
        await _savePdf(ocr: ocr);
      case 'share':
        await _savePdf(share: true);
      case 'jpg':
        await _saveJpgs();
    }
  }

  // ------------------------------------------------------------------ UI

  /// Last slot of the pages: a dashed card to scan more.
  Widget _addSlot(Color accent) => Padding(
        padding: const EdgeInsets.fromLTRB(8, 12, 8, 12),
        child: InkWell(
          onTap: _addPages,
          child: CustomPaint(
            painter: _DashedBox(),
            child: Center(
              child: Column(mainAxisSize: MainAxisSize.min, children: [
                Icon(Icons.add_a_photo_outlined, color: accent, size: 40),
                const SizedBox(height: 10),
                Text('Add Page', style: TextStyle(color: accent, fontSize: 17)),
              ]),
            ),
          ),
        ),
      );

  Widget _tool(IconData icon, String label, VoidCallback onTap) => InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(10),
        child: SizedBox(
          width: 70,
          child: Padding(
            padding: const EdgeInsets.symmetric(vertical: 6),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(icon, color: Colors.white),
                const SizedBox(height: 3),
                FittedBox(
                  fit: BoxFit.scaleDown,
                  child: Text(label, style: const TextStyle(color: Colors.white70, fontSize: 11), maxLines: 1),
                ),
              ],
            ),
          ),
        ),
      );

  @override
  Widget build(BuildContext context) {
    const bg = Color(0xFF1C1C1E);
    const panel = Color(0xFF2C2C2E);
    const accent = Color(0xFF19C37D);
    final cur = _current;
    final thumbs = cur == null ? null : _thumbs[cur];
    return PopScope(
      canPop: (_saved || _pages.isEmpty) && _adjusting == null,
      onPopInvokedWithResult: (didPop, _) async {
        if (didPop) return;
        if (_adjusting != null) return _closeAdjust(keep: false);
        if (await confirm(context, 'Discard ${_pages.length} scanned page(s)?', ok: 'Discard', title: 'Leave scan?') &&
            context.mounted) {
          setState(() => _saved = true); // allow pop; files are deleted in dispose below
          _discard = true;
          Navigator.of(context).pop();
        }
      },
      child: Scaffold(
        backgroundColor: bg,
        appBar: AppBar(
          backgroundColor: bg,
          foregroundColor: Colors.white,
          titleSpacing: 0,
          title: InkWell(
            onTap: _rename,
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Flexible(
                  child: Text(
                    _name,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                      fontSize: 17,
                      decoration: TextDecoration.underline,
                      decorationStyle: TextDecorationStyle.dashed,
                      decorationColor: Colors.white54,
                    ),
                  ),
                ),
                const SizedBox(width: 6),
                const Icon(Icons.edit_outlined, size: 18, color: Colors.white70),
              ],
            ),
          ),
          actions: [
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 10, horizontal: 4),
              child: Material(
                color: accent.withValues(alpha: 0.16),
                shape: StadiumBorder(
                  side: BorderSide(color: accent.withValues(alpha: 0.55)),
                ),
                clipBehavior: Clip.antiAlias,
                child: InkWell(
                  onTap: _addPages,
                  child: Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 6),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(Icons.add_rounded, color: accent, size: 20),
                        const SizedBox(width: 4),
                        Text(
                          'Add',
                          style: TextStyle(
                            color: accent,
                            fontSize: 15,
                            fontWeight: FontWeight.w700,
                            letterSpacing: 0.3,
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
            PopupMenuButton<String>(
              icon: const Icon(Icons.more_vert),
              onSelected: (v) {
                if (v == 'options') _exportSheet();
                if (v == 'jpg') _saveJpgs();
              },
              itemBuilder: (_) => [
                if (!widget.append) const PopupMenuItem(value: 'options', child: Text('Save options…')),
                const PopupMenuItem(value: 'jpg', child: Text('Save as JPG')),
              ],
            ),
          ],
        ),
        body: _pages.isEmpty
            ? const Center(child: CircularProgressIndicator())
            : Column(
                children: [
                  Expanded(
                    // the page settles in from the camera picture
                    child: TweenAnimationBuilder<double>(
                      tween: Tween(begin: 0, end: 1),
                      duration: const Duration(milliseconds: 420),
                      curve: Curves.easeOutCubic,
                      builder: (_, t, child) => Opacity(
                        opacity: (0.3 + .7 * t).clamp(0.0, 1.0),
                        child: Transform.scale(scale: 1.14 - .14 * t, child: child),
                      ),
                      child: Stack(
                      children: [
                        PageView.builder(
                          controller: _pageCtrl,
                          physics: _adjusting != null ? const NeverScrollableScrollPhysics() : null,
                          itemCount: _pages.length + 1,
                          onPageChanged: (i) {
                            setState(() {
                              _atAddSlot = i >= _pages.length;
                              _index = i.clamp(0, _pages.length - 1);
                            });
                            _warm();
                          },
                          itemBuilder: (_, i) {
                            if (i >= _pages.length) return _addSlot(accent);
                            final s = _pages[i];
                            final c0 = _previews[s];
                            if (c0 == null) _preview(s);
                            final adj = s == _adjusting ? _adjImg : null;
                            final orig = _comparing && s == _current ? _originals[s] : null;
                            final c = adj != null ? _Cached(s.version, s.filter, adj) : (orig ?? c0);
                            final stale = adj == null && c != null && (c.version != s.version || c.filter != s.filter);
                            return Padding(
                              padding: const EdgeInsets.fromLTRB(8, 12, 8, 12),
                              child: Center(
                                child: c == null
                                    ? const CircularProgressIndicator(color: accent)
                                    : Stack(
                                        alignment: Alignment.center,
                                        children: [
                                          InteractiveViewer(
                                            maxScale: 5,
                                            child: DecoratedBox(
                                              decoration: const BoxDecoration(
                                                boxShadow: [BoxShadow(color: Colors.black54, blurRadius: 10)],
                                              ),
                                              child: RawImage(image: c.image, fit: BoxFit.contain),
                                            ),
                                          ),
                                          if (stale) const CircularProgressIndicator(color: accent),
                                          // delete this page
                                          Positioned(
                                            left: 8,
                                            top: 8,
                                            child: Material(
                                              color: Colors.black.withValues(alpha: .45),
                                              shape: const CircleBorder(),
                                              child: InkWell(
                                                customBorder: const CircleBorder(),
                                                onTap: _delete,
                                                child: const Padding(
                                                  padding: EdgeInsets.all(6),
                                                  child: Icon(Icons.delete_outline, color: Colors.white, size: 18),
                                                ),
                                              ),
                                            ),
                                          ),
                                        ],
                                      ),
                              ),
                            );
                          },
                        ),
                      ],
                    ),
                    ),
                  ),
                  // ◀ 1/2 ▶   and   Compare (hold)
                  Padding(
                    padding: const EdgeInsets.fromLTRB(16, 2, 16, 8),
                    child: Row(
                      children: [
                        const Spacer(),
                        Container(
                          decoration: BoxDecoration(color: panel, borderRadius: BorderRadius.circular(8)),
                          child: Row(mainAxisSize: MainAxisSize.min, children: [
                            IconButton(
                              visualDensity: VisualDensity.compact,
                              icon: Icon(Icons.arrow_left, color: _index > 0 || _atAddSlot ? Colors.white : Colors.white24),
                              onPressed: () => _pageCtrl.previousPage(
                                  duration: const Duration(milliseconds: 250), curve: Curves.easeOut),
                            ),
                            Text('${_index + 1}/${_pages.length}', style: const TextStyle(color: Colors.white)),
                            IconButton(
                              visualDensity: VisualDensity.compact,
                              icon: Icon(Icons.arrow_right, color: _atAddSlot ? Colors.white24 : Colors.white),
                              onPressed: () => _pageCtrl.nextPage(
                                  duration: const Duration(milliseconds: 250), curve: Curves.easeOut),
                            ),
                          ]),
                        ),
                        Expanded(
                          child: Align(
                            alignment: Alignment.centerRight,
                            child: _atAddSlot
                                ? const SizedBox.shrink()
                                : GestureDetector(
                                    onTapDown: (_) => _compare(true),
                                    onTapUp: (_) => _compare(false),
                                    onTapCancel: () => _compare(false),
                                    child: Container(
                                      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                                      decoration: BoxDecoration(
                                        color: _comparing ? accent.withValues(alpha: .3) : panel,
                                        borderRadius: BorderRadius.circular(8),
                                      ),
                                      child: const Row(mainAxisSize: MainAxisSize.min, children: [
                                        Icon(Icons.compare, color: Colors.white, size: 18),
                                        SizedBox(width: 6),
                                        Text('Compare', style: TextStyle(color: Colors.white)),
                                      ]),
                                    ),
                                  ),
                          ),
                        ),
                      ],
                    ),
                  ),
                  if (_adjusting != null) _adjustPanel(_adjusting!, accent) else ...[
                  // Filter strip
                  Container(
                    color: panel,
                    height: 112,
                    child: ListView(
                      scrollDirection: Axis.horizontal,
                      padding: const EdgeInsets.fromLTRB(8, 8, 8, 6),
                      children: [
                        for (final f in ScanFilter.values)
                          GestureDetector(
                            onTap: () => _setFilter(f),
                            onLongPress: () => _setFilter(f, all: true),
                            child: Container(
                              width: 68,
                              margin: const EdgeInsets.symmetric(horizontal: 4),
                              child: Column(
                                children: [
                                  Container(
                                    width: 64,
                                    height: 70,
                                    decoration: BoxDecoration(
                                      border: Border.all(color: cur?.filter == f ? accent : Colors.transparent, width: 2.5),
                                      borderRadius: BorderRadius.circular(8),
                                      color: Colors.black26,
                                    ),
                                    clipBehavior: Clip.antiAlias,
                                    child: thumbs?[f] == null
                                        ? const Center(
                                            child: SizedBox(
                                              width: 14,
                                              height: 14,
                                              child: CircularProgressIndicator(strokeWidth: 1.5, color: Colors.white38),
                                            ),
                                          )
                                        : RawImage(image: thumbs![f]!.image, fit: BoxFit.cover),
                                  ),
                                  const SizedBox(height: 4),
                                  Text(
                                    f.label,
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: TextStyle(
                                      color: cur?.filter == f ? accent : Colors.white70,
                                      fontSize: 11,
                                      fontWeight: cur?.filter == f ? FontWeight.bold : null,
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          ),
                      ],
                    ),
                  ),
                  Container(
                    color: panel,
                    padding: const EdgeInsets.only(left: 12, bottom: 4),
                    alignment: Alignment.centerLeft,
                    child: TextButton.icon(
                      style: TextButton.styleFrom(foregroundColor: accent, visualDensity: VisualDensity.compact),
                      onPressed: cur == null ? null : () => _setFilter(cur.filter, all: true),
                      icon: const Icon(Icons.done_all, size: 18),
                      label: Text('Apply "${cur?.filter.label ?? ''}" to all pages'),
                    ),
                  ),
                  Container(
                    color: bg,
                    child: SafeArea(
                      top: false,
                      child: Row(
                        children: [
                          Expanded(
                            child: SingleChildScrollView(
                              scrollDirection: Axis.horizontal,
                              padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 4),
                              child: Row(
                                children: [
                                  _tool(Icons.camera_alt_outlined, 'Retake', _retake),
                                  _tool(Icons.rotate_left, 'Left', () => _rotate(-1)),
                                  _tool(Icons.crop, 'Crop', _crop),
                                  _tool(Icons.document_scanner_outlined, 'Extract Text', _extractText),
                                  if (!widget.append) _tool(Icons.draw_outlined, 'Sign', _sign),
                                  _tool(Icons.library_books_outlined, 'Manage Pages', _reorder),
                                  _tool(Icons.rotate_right, 'Right', () => _rotate(1)),
                                  _tool(Icons.menu_book_outlined, 'Book', _splitBook),
                                  _tool(Icons.back_hand_outlined, 'Fingers', _removeFingers),
                                  _tool(Icons.waves, 'Curves', _dewarp),
                                  _tool(Icons.delete_outline, 'Delete', _delete),
                                ],
                              ),
                            ),
                          ),
                          // ✓ — done: save and open the document
                          Padding(
                            padding: const EdgeInsets.fromLTRB(4, 6, 12, 6),
                            child: Material(
                              color: accent,
                              borderRadius: BorderRadius.circular(8),
                              child: InkWell(
                                borderRadius: BorderRadius.circular(8),
                                onTap: _pages.isEmpty ? null : _finish,
                                child: const SizedBox(
                                  width: 56,
                                  height: 40,
                                  child: Icon(Icons.check, color: Colors.white, size: 28),
                                ),
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                  ],
                ],
              ),
      ),
    );
  }
}

int? _spineJob((Uint8List, int, int) a) => findSpine(a.$1, a.$2, a.$3);

(int, Uint8List) _dewarpJob((Uint8List, int, int) a) {
  final copy = Uint8List.fromList(a.$1);
  return (dewarpLines(copy, a.$2, a.$3), copy);
}

Uint8List _bookPageJob((Uint8List, int, int) a) {
  final copy = Uint8List.fromList(a.$1);
  removeFingers(copy, a.$2, a.$3);
  dewarpLines(copy, a.$2, a.$3);
  return copy;
}

(int, Uint8List) _fingerJob((Uint8List, int, int) a) {
  final copy = Uint8List.fromList(a.$1);
  return (removeFingers(copy, a.$2, a.$3), copy);
}

class _DashedBox extends CustomPainter {
  @override
  void paint(Canvas canvas, Size size) {
    final paint = Paint()
      ..color = Colors.white38
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.2;
    void dash(Offset a, Offset b) {
      final len = (b - a).distance;
      final dir = (b - a) / len;
      for (var d = 0.0; d < len; d += 9) {
        canvas.drawLine(a + dir * d, a + dir * (d + 5 < len ? d + 5 : len), paint);
      }
    }

    final r = Offset.zero & size;
    dash(r.topLeft, r.topRight);
    dash(r.topRight, r.bottomRight);
    dash(r.bottomRight, r.bottomLeft);
    dash(r.bottomLeft, r.topLeft);
  }

  @override
  bool shouldRepaint(_DashedBox old) => false;
}
