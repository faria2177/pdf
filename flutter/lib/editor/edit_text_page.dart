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
import 'page_raster.dart';
import 'raster_edit_base.dart';
import 'text_polish.dart';

/// One line of text on the page picture (pixels).
class _Line {
  _Line(this.box, this.text, this.fontPx);
  Rect box;
  String text;
  double fontPx;
  Color? color;
  bool bold = false;
  bool removed = false;

  _Line copy() => _Line(box, text, fontPx)
    ..color = color
    ..bold = bold
    ..removed = removed;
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
      found.add(_Line(b.inflate(pad), l.text.trim(), math.max(6, l.charHeight * s * 1.25)));
    }
    if (found.isEmpty) {
      _scanned.add(index);
      found.addAll(await _ocrLines(r));
    }
    for (final l in found) {
      final (c, bold) = r.inkStyle(l.box);
      l.color = c;
      l.bold = bold;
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
    toast(context, 'Copied');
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
    _sel.clear();
    await runEdit('Processing…', (r) async {
      for (final i in idx) {
        final l = _pageLines[i];
        r.eraseInk(l.box);
      }
      return idx.length;
    }, undo: () => _restore(pg, before), redo: () => _restore(pg, after));
    if (mounted) toast(context, 'Processing complete');
  }

  Future<void> _replace(int i, String text) async {
    final l = _pageLines[i];
    if (text.trim() == l.text.trim()) return;
    final pg = page;
    final before = _snapshot();
    final ink = l.color ?? const Color(0xFF111111);
    // match the original line's width with the chosen font
    var font = l.fontPx;
    final measured = PageRaster.textWidth(l.text, font, bold: l.bold);
    if (measured > 0 && l.text.length > 3) {
      final target = l.box.width - l.box.height * .2;
      font *= (target / measured).clamp(.75, 1.35);
    }
    await runEdit('Processing…', (r) async {
      r.eraseInk(l.box);
      if (text.trim().isNotEmpty) {
        final box = Rect.fromLTWH(l.box.left + l.box.height * .1, l.box.top, l.box.width, l.box.height);
        await r.drawText(box, text.trim(), color: ink, fontPx: font, bold: l.bold);
      }
      l.text = text.trim();
      l.removed = text.trim().isEmpty;
      l.fontPx = font;
      return 1;
    }, undo: () => _restore(pg, before), redo: () {});
    // keep redo exact: record the after-state now
    final after = _snapshot();
    if (undoStack.isNotEmpty) {
      final a = undoStack.removeLast();
      undoStack.add(RasterAction(a.page, a.steps, undo: a.undo, redo: () => _restore(pg, after)));
    }
    if (mounted) setState(() => _sel.clear());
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
                  child: Text('Tap text or image to edit', style: Theme.of(context).textTheme.bodySmall),
                ),
                Expanded(
                  child: LayoutBuilder(builder: (context, c) {
                    final area = Size(c.maxWidth - 24, c.maxHeight - 12);
                    final fit = fitRect(area).shift(const Offset(12, 0));
                    final k = raster == null || fit.width == 0 ? 1.0 : fit.width / raster!.w;
                    Rect toScreen(Rect b) =>
                        Rect.fromLTRB(fit.left + b.left * k, fit.top + b.top * k, fit.left + b.right * k, fit.top + b.bottom * k);
                    final sel = _selected;
                    Rect? selBox;
                    for (final l in sel) {
                      selBox = selBox == null ? toScreen(l.box) : selBox.expandToInclude(toScreen(l.box));
                    }
                    return Stack(
                      clipBehavior: Clip.hardEdge,
                      children: [
                        Positioned.fill(
                          child: GestureDetector(
                            behavior: HitTestBehavior.opaque,
                            onTapUp: (d) => _tap(d.localPosition, fit),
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
                        if (selBox != null && busy == null) _menu(selBox, c.biggest),
                        busyCard(),
                      ],
                    );
                  }),
                ),
                if (_copied != null) _copiedChip(scheme),
                Material(
                  color: scheme.surface,
                  child: SafeArea(top: false, child: Center(child: pager())),
                ),
              ],
            ),
    ));
  }

  Widget _menu(Rect sel, Size area) {
    const menuH = 104.0, menuW = 300.0;
    final above = sel.top - menuH - 8 > 0;
    final top = above ? sel.top - menuH - 8 : math.min(sel.bottom + 8, area.height - menuH);
    final left = (sel.center.dx - menuW / 2).clamp(4.0, math.max(4.0, area.width - menuW - 4)).toDouble();
    final one = _sel.length == 1;
    final all = _sel.length == _pageLines.where((l) => !l.removed).length;
    Widget item(String label, VoidCallback? onTap, {IconData? icon}) => InkWell(
          onTap: onTap,
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 9),
            child: Row(mainAxisSize: MainAxisSize.min, children: [
              if (icon != null) ...[Icon(icon, size: 15, color: const Color(0xFF7CF0B0)), const SizedBox(width: 4)],
              Text(label,
                  style: TextStyle(
                      color: onTap == null ? Colors.white38 : Colors.white, fontSize: 13, fontWeight: FontWeight.w500)),
            ]),
          ),
        );
    return Positioned(
      left: left,
      top: top,
      width: menuW,
      child: Material(
        color: const Color(0xFF2B2B2B),
        elevation: 6,
        borderRadius: BorderRadius.circular(12),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Row(mainAxisAlignment: MainAxisAlignment.spaceEvenly, children: [
              item('Copy', _copy),
              item('Delete', _delete),
              item(all ? 'Deselect All' : 'Select All', () {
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
            ]),
            const Divider(height: 1, color: Colors.white12),
            Row(children: [
              Container(
                margin: const EdgeInsets.only(left: 8),
                padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 1),
                decoration: BoxDecoration(
                    gradient: const LinearGradient(colors: [Color(0xFF19C37D), Color(0xFF3E8BFF)]),
                    borderRadius: BorderRadius.circular(4)),
                child: const Text('AI', style: TextStyle(color: Colors.white, fontSize: 10, fontWeight: FontWeight.w700)),
              ),
              Expanded(
                child: Row(mainAxisAlignment: MainAxisAlignment.spaceEvenly, children: [
                  item('Edit Text', one ? () => _editText() : null),
                  item('Proofread', one ? _aiProofread : null, icon: Icons.spellcheck),
                  item('Polish', one ? _aiPolish : null, icon: Icons.auto_awesome),
                ]),
              ),
            ]),
          ],
        ),
      ),
    );
  }

  Widget _copiedChip(ColorScheme scheme) => Container(
        margin: const EdgeInsets.fromLTRB(12, 0, 12, 8),
        padding: const EdgeInsets.fromLTRB(14, 4, 4, 4),
        decoration: BoxDecoration(color: scheme.inverseSurface, borderRadius: BorderRadius.circular(24)),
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
                    toast(context, 'Copied');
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
    const green = Color(0xFF19BC7A);
    final faint = Paint()
      ..color = const Color(0x5519BC7A)
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1;
    final fill = Paint()..color = const Color(0x3319BC7A);
    final border = Paint()
      ..color = green
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.6;
    for (var i = 0; i < boxes.length; i++) {
      final b = boxes[i];
      if (b == null) continue;
      final r = RRect.fromRectAndRadius(
          Rect.fromLTRB(b.left * k, b.top * k, b.right * k, b.bottom * k), const Radius.circular(2));
      if (sel.contains(i)) {
        canvas.drawRRect(r, fill);
        canvas.drawRRect(r, border);
      } else {
        canvas.drawRRect(r, faint);
      }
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
            const Icon(Icons.auto_awesome, size: 16, color: Color(0xFF19BC7A)),
          ]),
          if (widget.caption)
            Padding(
              padding: const EdgeInsets.only(top: 4, bottom: 10),
              child: Text('AI matches your text to the original font style, size and colour.',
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
