import 'dart:io';
import 'dart:math' as math;

import 'package:doclens/doclens.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:share_plus/share_plus.dart';

import '../services/ocr_service.dart';
import '../utils/text_layout.dart';
import '../widgets/dialogs.dart';
import 'glyph_text.dart';
import 'page_raster.dart';
import 'raster_edit_base.dart';
import 'text_polish.dart';

/// One line of text on the page picture (pixels).
class _Line {
  _Line(this.box, this.text, this.fontPx, [this.chars = const []]);
  Rect box;
  String text;
  double fontPx;
  Color? color;
  bool bold = false;
  bool removed = false;

  /// Box of every character (pixels), when known: lets edits reuse the page's own letters.
  List<Rect?> chars;

  /// The line's underline (found when the page was read).
  Underline? under;

  GlyphLine get glyphs => GlyphLine(box, text, chars, under: under);

  _Line copy() => _Line(box, text, fontPx, [...chars])
    ..color = color
    ..bold = bold
    ..removed = removed
    ..under = under;
}

/// "Edit Text": tap a line, then Copy / Delete / Select All, or Edit Text,
/// AI Proofread, AI Polish. Changed lines are erased with the paper's own
/// tone kept, and the new text is drawn in the old line's size and colour.
class EditTextPage extends StatefulWidget {
  const EditTextPage({required this.path, required this.name, super.key});
  final String path;
  final String name;

  @override
  State<EditTextPage> createState() => _EditTextPageState();
}

class _EditTextPageState extends RasterEditState<EditTextPage> {
  @override
  String get path => widget.path;
  @override
  String get name => widget.name;
  @override
  String get saveSuffix => 'text_edited';

  final Map<int, List<_Line>> _lines = {};
  final Set<int> _sel = {};
  String? _copied;

  List<_Line> get _pageLines => _lines[page] ?? const [];

  int get _chars => _pageLines.where((l) => !l.removed).fold(0, (n, l) => n + l.text.replaceAll(RegExp(r'\s'), '').length);

  @override
  Future<void> showPage(int index) {
    _sel.clear();
    return super.showPage(index);
  }

  // ------------------------------------------------------------ find lines

  @override
  Future<void> onPageReady(int index, PageRaster r) async {
    if (mounted) setState(() => busy = 'AI is analyzing…');
    final pg = doc!.pages[index];
    final found = <_Line>[];
    final s = r.w / pg.width;
    for (final l in await readingLines(pg)) {
      if (l.text.trim().isEmpty) continue;
      final b = Rect.fromLTRB(l.bounds.left * s, l.bounds.top * s, l.bounds.right * s, l.bounds.bottom * s);
      final pad = b.height * .12;
      final chars = [
        for (final c in l.charBoxes)
          c == null ? null : Rect.fromLTRB(c.left * s, c.top * s, c.right * s, c.bottom * s),
      ];
      found.add(_Line(b.inflate(pad), l.text, math.max(6, l.charHeight * s * 1.25), chars));
    }
    if (found.isEmpty) {
      _scanned.add(index);
      found.addAll(await _ocrLines(r));
    }
    for (final l in found) {
      final (c, bold) = r.inkStyle(l.box);
      l.color = c;
      l.bold = bold;
      // every letter's box snapped to the real ink (text layers added by OCR are
      // only roughly placed; scans have no letter boxes at all)
      final rough = l.chars.length == l.text.length ? l.chars : approxChars(l.box, l.text);
      l.under = detectUnderline(r, l.box);
      l.chars = refineChars(r, l.box, l.text, rough, under: l.under);
    }
    _lines[index] = found;
    if (found.isEmpty && mounted) toast(context, 'No text found on this page');
  }

  /// Pages whose lines came from OCR (scans), so a language change can re-read them.
  final Set<int> _scanned = {};

  /// Reads a scanned page. Tesseract when a non-English language (Bengali…) is
  /// chosen and downloaded, else ML Kit (fast, English/Latin).
  Future<List<_Line>> _ocrLines(PageRaster r) async {
    final out = <_Line>[];
    final tmp = await getTemporaryDirectory();
    final f = File(p.join(tmp.path, 'edit_text_${DateTime.now().microsecondsSinceEpoch}.png'));
    await f.writeAsBytes(await r.png(original: true), flush: true);
    try {
      final (langs, model) = await OcrService.loadPrefs();
      final ready = [for (final l in langs) if (await OcrService.isInstalled(l, model)) l];
      final useTess = ready.any((l) => l != 'eng');
      if (!useTess) {
        try {
          final ocr = await DoclensPlatform.instance.recognizeText(imagePath: f.path);
          final k = ocr.imageSize.width > 0 ? r.w / ocr.imageSize.width : 1.0;
          for (final l in ocr.lines) {
            if (l.text.trim().isEmpty) continue;
            final b = Rect.fromLTRB(
                l.boundingBox.left * k, l.boundingBox.top * k, l.boundingBox.right * k, l.boundingBox.bottom * k);
            out.add(_Line(b.inflate(b.height * .08), l.text.trim(), math.max(6, b.height * .82)));
          }
        } catch (_) {}
      }
      if (out.isEmpty && ready.isNotEmpty) {
        final boxes = await OcrService.boxes(image: f.path, languages: ready, model: model);
        for (final l in boxes) {
          if (l.text.trim().isEmpty || l.confidence < 25) continue;
          final b = l.rect;
          out.add(_Line(b.inflate(b.height * .08), l.text.trim(), math.max(6, b.height * .78)));
        }
      }
    } finally {
      try {
        f.deleteSync();
      } catch (_) {}
    }
    return out;
  }

  /// "Text language": English (built-in) or Bengali + English (Tesseract, downloaded once).
  Future<void> _language() async {
    final (langs, model) = await OcrService.loadPrefs();
    if (!mounted) return;
    final bn = langs.contains('ben');
    final pick = await showModalBottomSheet<bool>(
      context: context,
      showDragHandle: true,
      builder: (sheet) => SafeArea(
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          const ListTile(title: Text('Text language for scanned pages')),
          ListTile(
            leading: Icon(bn ? Icons.radio_button_off : Icons.radio_button_checked),
            title: const Text('English'),
            subtitle: const Text('Built in, fastest'),
            onTap: () => Navigator.pop(sheet, false),
          ),
          ListTile(
            leading: Icon(bn ? Icons.radio_button_checked : Icons.radio_button_off),
            title: const Text('বাংলা + English'),
            subtitle: const Text('Language data is downloaded once (about 2 MB)'),
            onTap: () => Navigator.pop(sheet, true),
          ),
        ]),
      ),
    );
    if (pick == null || pick == bn) return;
    final next = pick ? ['ben', 'eng'] : ['eng'];
    if (pick) {
      setState(() => busy = 'Downloading Bengali…');
      try {
        for (final l in await OcrService.missing(next, model)) {
          await OcrService.download(l, model);
        }
      } catch (e) {
        if (mounted) {
          setState(() => busy = null);
          toast(context, "Couldn't download: ${'$e'.replaceFirst('Exception: ', '')}");
        }
        return;
      }
    }
    await OcrService.savePrefs(next, model);
    final r = raster;
    if (r == null || !_scanned.contains(page) || !mounted) {
      if (mounted) setState(() => busy = null);
      return;
    }
    setState(() => busy = 'AI is analyzing…');
    final found = await _ocrLines(r);
    for (final l in found) {
      final (c, bold) = r.inkStyle(l.box);
      l.color = c;
      l.bold = bold;
      l.under = detectUnderline(r, l.box);
      l.chars = refineChars(r, l.box, l.text, approxChars(l.box, l.text), under: l.under);
    }
    if (!mounted) return;
    setState(() {
      _lines[page] = found;
      _sel.clear();
      busy = null;
    });
    if (found.isEmpty) toast(context, 'No text found on this page');
  }

  // ------------------------------------------------------------ actions

  List<_Line> get _selected => [for (final i in _sel) if (i < _pageLines.length) _pageLines[i]];

  String get _selectedText => _selected.map((l) => l.text).join('\n');

  void _copy() {
    final t = _selectedText;
    Clipboard.setData(ClipboardData(text: t));
    editorToast('Copied', check: true);
    setState(() {
      _copied = t;
      _sel.clear();
    });
  }

  Map<int, _Line> _snapshot() => {for (var i = 0; i < _pageLines.length; i++) i: _pageLines[i].copy()};

  void _restore(int pg, Map<int, _Line> snap) {
    final list = _lines[pg];
    if (list == null) return;
    snap.forEach((i, l) {
      if (i < list.length) list[i] = l.copy();
    });
    if (mounted) setState(() => _sel.clear());
  }

  Future<void> _delete() async {
    final idx = _sel.toList()..sort();
    if (idx.isEmpty) return;
    final pg = page;
    final before = _snapshot();
    for (final i in idx) {
      _pageLines[i].removed = true;
    }
    final after = _snapshot();
    Rect? area;
    for (final i in idx) {
      area = area == null ? _pageLines[i].box : area.expandToInclude(_pageLines[i].box);
    }
    _sel.clear();
    await runEdit('AI is processing', (r) async {
      final all = Rect.fromLTRB(area!.left - 4, area.top - 4, area.right + 4, area.bottom + area.height * .3);
      r.group(all, () {
        for (final i in idx) {
          final l = _pageLines[i];
          final u = findUnderline(r, l.glyphs);
          r.eraseInk(u == null ? l.box : l.box.expandToInclude(Rect.fromLTRB(u.left, u.top.toDouble(), u.right, u.bottom + 1.0)));
        }
      });
      return idx.length;
    }, undo: () => _restore(pg, before), redo: () => _restore(pg, after), target: area);
    if (mounted) editorToast('Processing complete');
  }

  Future<void> _replace(int i, String text) async {
    final l = _pageLines[i];
    final newText = text.trim();
    if (newText == l.text.trim()) return;
    final pg = page;
    final before = _snapshot();
    final ink = l.color ?? const Color(0xFF111111);
    await runEdit('AI is processing', (r) async {
      if (newText.isEmpty) {
        final u = findUnderline(r, l.glyphs);
        r.eraseInk(u == null ? l.box : l.box.expandToInclude(Rect.fromLTRB(u.left, u.top.toDouble(), u.right, u.bottom + 1.0)));
      } else if (l.chars.length == l.text.length && l.chars.any((c) => c != null)) {
        // the page's own letters: same font, size, weight and colour
        final (chars, box) = await rewriteLine(
          r,
          l.glyphs,
          newText,
          [for (final o in _pageLines) if (!o.removed && o != l) o.glyphs],
          ink: ink,
          bold: l.bold,
        );
        l.chars = chars;
        l.box = box;
      } else {
        // no letter positions known: draw it in a close system font, sized to the old line
        var font = l.fontPx;
        final measured = PageRaster.textWidth(l.text, font, bold: l.bold);
        if (measured > 0 && l.text.length > 3) {
          final target = l.box.width - l.box.height * .2;
          font *= (target / measured).clamp(.75, 1.35);
        }
        r.eraseInk(l.box);
        final box = Rect.fromLTWH(l.box.left + l.box.height * .1, l.box.top, l.box.width, l.box.height);
        await r.drawText(box, newText, color: ink, fontPx: font, bold: l.bold);
        l.fontPx = font;
      }
      l.text = newText;
      l.removed = newText.isEmpty;
      return 1;
    }, undo: () => _restore(pg, before), redo: () {}, target: l.box);
    // keep redo exact: record the after-state now
    final after = _snapshot();
    if (undoStack.isNotEmpty) {
      final a = undoStack.removeLast();
      undoStack.add(RasterAction(a.page, a.steps, undo: a.undo, redo: () => _restore(pg, after)));
    }
    if (mounted) {
      setState(() => _sel.clear());
      editorToast('Processing complete');
    }
  }

  Future<void> _editText({String? suggestion, String title = 'Edit Text'}) async {
    if (_sel.length != 1) {
      toast(context, 'Select one line to edit');
      return;
    }
    final i = _sel.first;
    final text = await showModalBottomSheet<String>(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      builder: (_) => _EditSheet(original: _pageLines[i].text, initial: suggestion, title: title),
    );
    if (text != null) await _replace(i, text);
  }

  void _aiProofread() {
    if (_sel.length != 1) return toast(context, 'Select one line');
    final t = _pageLines[_sel.first].text;
    final fixed = proofread(t);
    if (fixed == t) return toast(context, 'No mistakes found');
    _editText(suggestion: fixed, title: 'AI Proofread');
  }

  void _aiPolish() {
    if (_sel.length != 1) return toast(context, 'Select one line');
    final t = _pageLines[_sel.first].text;
    final fixed = polish(t);
    if (fixed == t) return toast(context, 'This line already reads well');
    _editText(suggestion: fixed, title: 'AI Polish');
  }

  void _tap(Offset local, Rect fit) {
    final r = raster;
    if (r == null) return;
    final k = r.w / fit.width;
    final pt = Offset((local.dx - fit.left) * k, (local.dy - fit.top) * k);
    int? hit;
    var best = double.infinity;
    for (var i = 0; i < _pageLines.length; i++) {
      final l = _pageLines[i];
      if (l.removed) continue;
      final b = l.box.inflate(6 * k);
      if (b.contains(pt)) {
        final d = (b.center - pt).distance;
        if (d < best) {
          best = d;
          hit = i;
        }
      }
    }
    setState(() {
      _copied = null;
      if (hit == null) {
        _sel.clear();
      } else if (_sel.length == 1 && _sel.contains(hit)) {
        _sel.clear();
      } else {
        _sel
          ..clear()
          ..add(hit);
      }
    });
  }

  // ------------------------------------------------------------ UI

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return guard(Scaffold(
      backgroundColor: scheme.surfaceContainerLow,
      appBar: AppBar(
        leading: IconButton(icon: const Icon(Icons.close), onPressed: () => Navigator.of(context).maybePop()),
        title: const Text('Edit Text'),
        actions: [
          IconButton(tooltip: 'Text language', icon: const Icon(Icons.translate), onPressed: busy == null ? _language : null),
          Padding(
            padding: const EdgeInsets.only(right: 8),
            child: FilledButton(onPressed: busy == null && doc != null ? save : null, child: const Text('Save')),
          ),
        ],
      ),
      body: doc == null
          ? loading()
          : Column(
              children: [
                Container(
                  color: scheme.surface,
                  padding: const EdgeInsets.symmetric(horizontal: 4),
                  child: Row(
                    children: [
                      IconButton(
                          tooltip: 'Undo',
                          icon: const Icon(Icons.undo),
                          onPressed: undoStack.isEmpty || busy != null ? null : undoAction),
                      IconButton(
                          tooltip: 'Redo',
                          icon: const Icon(Icons.redo),
                          onPressed: redoStack.isEmpty || busy != null ? null : redoAction),
                      const Spacer(),
                      Text('$_chars characters', style: Theme.of(context).textTheme.bodySmall),
                      const SizedBox(width: 12),
                    ],
                  ),
                ),
                Padding(
                  padding: const EdgeInsets.symmetric(vertical: 6),
                  child: Text('Tap text or image to edit · pinch to zoom', style: Theme.of(context).textTheme.bodySmall),
                ),
                Expanded(
                  child: LayoutBuilder(builder: (context, c) {
                    final area = Size(c.maxWidth - 24, c.maxHeight - 12);
                    // pinch with two fingers to zoom; drag to move while zoomed
                    final fit = zoomed(fitRect(area).shift(const Offset(12, 0)), c.biggest);
                    final k = raster == null || fit.width == 0 ? 1.0 : fit.width / raster!.w;
                    Rect toScreen(Rect b) =>
                        Rect.fromLTRB(fit.left + b.left * k, fit.top + b.top * k, fit.left + b.right * k, fit.top + b.bottom * k);
                    final sel = _selected;
                    Rect? selBox;
                    for (final l in sel) {
                      selBox = selBox == null ? toScreen(l.box) : selBox.expandToInclude(toScreen(l.box));
                    }
                    return Stack(
                      fit: StackFit.expand,
                      clipBehavior: Clip.hardEdge,
                      children: [
                        Positioned.fill(
                          child: GestureDetector(
                            behavior: HitTestBehavior.opaque,
                            onTapUp: (d) => _tap(d.localPosition, fit),
                            onScaleStart: (d) => zoomStart(d.localFocalPoint),
                            onScaleUpdate: (d) {
                              if (d.pointerCount >= 2 || zoom > 1.01) zoomUpdate(d.scale, d.localFocalPoint);
                            },
                          ),
                        ),
                        if (image != null)
                          IgnorePointer(
                            child: Stack(children: [
                              pagePicture(fit,
                                  overlay: _LinesPainter(
                                    [for (final l in _pageLines) l.removed ? null : l.box],
                                    _sel,
                                    k,
                                    scheme.primary,
                                  )),
                            ]),
                          ),
                        zoomBadge(),
                        if (selBox != null && busy == null) _menu(selBox, c.biggest, scheme),
                        if (_copied != null && busy == null)
                          Positioned(left: 12, right: 12, bottom: 10, child: _copiedChip(scheme)),
                        ...busyLayers(fit),
                      ],
                    );
                  }),
                ),
                Material(
                  color: scheme.surface,
                  child: SafeArea(top: false, child: Center(child: pager())),
                ),
              ],
            ),
    ));
  }

  /// Vertical menu under (or over) the selected line, like a text-selection toolbar.
  Widget _menu(Rect sel, Size area, ColorScheme scheme) {
    const menuW = 172.0, menuH = 262.0;
    final below = sel.bottom + 10 + menuH < area.height;
    final top = below ? sel.bottom + 10 : math.max(4.0, sel.top - menuH - 10);
    final left = (sel.left + 8).clamp(4.0, math.max(4.0, area.width - menuW - 4)).toDouble();
    final one = _sel.length == 1;
    final all = _sel.length == _pageLines.where((l) => !l.removed).length;
    final fg = scheme.onInverseSurface;
    final accent = scheme.inversePrimary;
    Widget item(IconData icon, String label, VoidCallback? onTap, {bool ai = false}) => InkWell(
          onTap: onTap,
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
            child: Row(children: [
              Icon(icon, size: 19, color: onTap == null ? fg.withValues(alpha: .35) : (ai ? accent : fg)),
              const SizedBox(width: 12),
              Text(label,
                  style: TextStyle(
                      color: onTap == null ? fg.withValues(alpha: .35) : fg, fontSize: 14, fontWeight: FontWeight.w500)),
            ]),
          ),
        );
    return Positioned(
      left: left,
      top: top,
      width: menuW,
      child: TweenAnimationBuilder<double>(
        tween: Tween(begin: 0, end: 1),
        duration: const Duration(milliseconds: 180),
        builder: (context, v, child) => Opacity(
          opacity: v,
          child: Transform.translate(offset: Offset(0, (1 - v) * (below ? -8 : 8)), child: child),
        ),
        child: Material(
          color: scheme.inverseSurface,
          elevation: 8,
          borderRadius: BorderRadius.circular(12),
          clipBehavior: Clip.antiAlias,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              const SizedBox(height: 4),
              item(Icons.copy_outlined, 'Copy', _copy),
              item(Icons.delete_outline, 'Delete', _delete),
              item(Icons.select_all, all ? 'Deselect All' : 'Select All', () {
                setState(() {
                  if (all) {
                    _sel.clear();
                  } else {
                    _sel
                      ..clear()
                      ..addAll([for (var i = 0; i < _pageLines.length; i++) if (!_pageLines[i].removed) i]);
                  }
                });
              }),
              Padding(
                padding: const EdgeInsets.fromLTRB(14, 4, 14, 2),
                child: Row(children: [
                  Icon(Icons.auto_awesome, size: 12, color: fg.withValues(alpha: .5)),
                  const SizedBox(width: 4),
                  Text('AI', style: TextStyle(color: fg.withValues(alpha: .5), fontSize: 11)),
                  const SizedBox(width: 6),
                  Expanded(child: Divider(color: fg.withValues(alpha: .15), height: 1)),
                ]),
              ),
              item(Icons.edit_note, 'Edit Text', one ? () => _editText() : null, ai: true),
              item(Icons.spellcheck, 'AI Proofread', one ? _aiProofread : null, ai: true),
              item(Icons.auto_fix_high, 'AI Polish', one ? _aiPolish : null, ai: true),
              const SizedBox(height: 4),
            ],
          ),
        ),
      ),
    );
  }

  Widget _copiedChip(ColorScheme scheme) => Container(
        padding: const EdgeInsets.fromLTRB(16, 6, 4, 6),
        decoration: BoxDecoration(
          color: scheme.inverseSurface,
          borderRadius: BorderRadius.circular(18),
          boxShadow: const [BoxShadow(color: Color(0x33000000), blurRadius: 10, offset: Offset(0, 3))],
        ),
        child: Row(
          children: [
            Expanded(
              child: Text(_copied!.replaceAll('\n', ' '),
                  maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(color: scheme.onInverseSurface)),
            ),
            TextButton(
              onPressed: () async {
                final t = await showModalBottomSheet<String>(
                  context: context,
                  isScrollControlled: true,
                  showDragHandle: true,
                  builder: (_) => _EditSheet(original: _copied!, title: 'Edit copied text', caption: false),
                );
                if (t != null) {
                  await Clipboard.setData(ClipboardData(text: t));
                  if (mounted) {
                    setState(() => _copied = t);
                    editorToast('Copied', check: true);
                  }
                }
              },
              child: Text('Edit', style: TextStyle(color: scheme.inversePrimary)),
            ),
            TextButton(
              onPressed: () => SharePlus.instance.share(ShareParams(text: _copied)),
              child: Text('Share', style: TextStyle(color: scheme.inversePrimary)),
            ),
            IconButton(
                visualDensity: VisualDensity.compact,
                icon: Icon(Icons.close, size: 18, color: scheme.onInverseSurface),
                onPressed: () => setState(() => _copied = null)),
          ],
        ),
      );
}

class _LinesPainter extends CustomPainter {
  _LinesPainter(this.boxes, this.sel, this.k, this.accent);
  final List<Rect?> boxes;
  final Set<int> sel;
  final double k;
  final Color accent;

  @override
  void paint(Canvas canvas, Size size) {
    final faint = Paint()
      ..color = accent.withValues(alpha: .28)
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1;
    final fill = Paint()..color = accent.withValues(alpha: .2);
    final handle = Paint()..color = accent;
    Rect? first, last;
    for (var i = 0; i < boxes.length; i++) {
      final b = boxes[i];
      if (b == null) continue;
      final r = Rect.fromLTRB(b.left * k, b.top * k, b.right * k, b.bottom * k);
      if (sel.contains(i)) {
        canvas.drawRect(r, fill);
        first ??= r;
        last = r;
      } else {
        canvas.drawRRect(RRect.fromRectAndRadius(r, const Radius.circular(2)), faint);
      }
    }
    // selection handles: a stem with a drop at the start (top) and the end (bottom)
    if (first != null && last != null) {
      final stem = Paint()
        ..color = accent
        ..strokeWidth = 2;
      canvas.drawLine(first.topLeft, first.bottomLeft, stem);
      canvas.drawCircle(first.topLeft.translate(0, -4), 4.5, handle);
      canvas.drawLine(last.topRight, last.bottomRight, stem);
      canvas.drawCircle(last.bottomRight.translate(0, 4), 4.5, handle);
    }
  }

  @override
  bool shouldRepaint(_LinesPainter old) => true;
}

class _EditSheet extends StatefulWidget {
  const _EditSheet({required this.original, this.initial, this.title = 'Edit Text', this.caption = true});
  final String original;
  final String? initial;
  final String title;
  final bool caption;

  @override
  State<_EditSheet> createState() => _EditSheetState();
}

class _EditSheetState extends State<_EditSheet> {
  late final _c = TextEditingController(text: widget.initial ?? widget.original);

  @override
  void initState() {
    super.initState();
    _c.addListener(() => setState(() {}));
  }

  @override
  void dispose() {
    _c.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final changed = _c.text != widget.original;
    return Padding(
      padding: EdgeInsets.fromLTRB(16, 0, 16, MediaQuery.viewInsetsOf(context).bottom + 16),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(children: [
            Text(widget.title, style: Theme.of(context).textTheme.titleMedium),
            const SizedBox(width: 6),
            Icon(Icons.auto_awesome, size: 16, color: Theme.of(context).colorScheme.primary),
          ]),
          if (widget.caption)
            Padding(
              padding: const EdgeInsets.only(top: 4, bottom: 10),
              child: Text('AI matches your text to the original font style.',
                  style: Theme.of(context).textTheme.bodySmall),
            )
          else
            const SizedBox(height: 10),
          TextField(
            controller: _c,
            autofocus: true,
            minLines: 1,
            maxLines: 4,
            decoration: const InputDecoration(border: OutlineInputBorder()),
          ),
          const SizedBox(height: 12),
          Row(children: [
            Expanded(child: OutlinedButton(onPressed: () => Navigator.pop(context), child: const Text('Cancel'))),
            const SizedBox(width: 12),
            Expanded(
                child: FilledButton(
                    onPressed: changed ? () => Navigator.pop(context, _c.text.replaceAll('\n', ' ')) : null,
                    child: const Text('Confirm'))),
          ]),
        ],
      ),
    );
  }
}
