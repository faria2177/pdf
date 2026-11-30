import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:jpeg_encode/jpeg_encode.dart';
import 'package:material_ui/material_ui.dart';
import 'package:pdfrx/pdfrx.dart';

import '../../services/file_service.dart';
import '../../utils/pptx_writer.dart';
import '../../widgets/result_actions.dart';
import '../../widgets/tool_widgets.dart';
import 'tool_base.dart';

enum ExportKind { longImage, pptx }

/// PDF → one tall picture (for WhatsApp / Facebook) or PDF → PowerPoint
/// (every page becomes a full-slide picture).
class ExportPage extends StatefulWidget {
  const ExportPage({required this.path, required this.name, required this.kind, super.key});
  final String path;
  final String name;
  final ExportKind kind;

  @override
  State<ExportPage> createState() => _ExportPageState();
}

class _ExportPageState extends PdfToolState<ExportPage> {
  @override
  String get path => widget.path;
  @override
  String get name => widget.name;

  bool get _long => widget.kind == ExportKind.longImage;
  PageSelection _pages = const PageSelection.all();
  int _width = 1240; // long image width in px
  bool _gap = true;
  Uint8List? _result;

  /// Renders a page [w] pixels wide on white.
  static Future<ui.Image> _render(PdfPage page, int w) async {
    final h = (w * page.height / page.width).round();
    final r = await page.render(width: w, height: h, fullWidth: w.toDouble(), fullHeight: h.toDouble(), backgroundColor: 0xFFFFFFFF);
    if (r == null) throw Exception('Could not render page ${page.pageNumber}');
    try {
      return await r.createImage();
    } finally {
      r.dispose();
    }
  }

  static Future<Uint8List> _toJpeg(ui.Image img, int quality) async {
    final rgba = (await img.toByteData(format: ui.ImageByteFormat.rawRgba))!.buffer.asUint8List();
    return compute(_jpeg, (rgba, img.width, img.height, quality));
  }

  Future<void> _run() async {
    final pages = _pages.resolve(pageCount);
    final out = await runWithProgress(context, _long ? 'Making long image' : 'Making slides', (update) async {
      final d = doc!;
      if (_long) {
        // JPEG height limit is 65535 px; keep well below for memory.
        const maxH = 30000;
        var w = _width;
        double totalAt(int w) =>
            pages.fold<double>(0, (s, p) => s + w * d.pages[p - 1].height / d.pages[p - 1].width) + (_gap ? (pages.length - 1) * w * .02 : 0);
        if (totalAt(w) > maxH) w = math.max(300, (w * maxH / totalAt(w)).floor());
        final gap = _gap ? (w * .02).round() : 0;
        final total = totalAt(w).round() + 1;
        final rec = ui.PictureRecorder();
        final c = Canvas(rec);
        c.drawRect(Rect.fromLTWH(0, 0, w.toDouble(), total.toDouble()), Paint()..color = const Color(0xFFE0E0E0));
        var y = 0.0;
        for (var i = 0; i < pages.length; i++) {
          update('Page ${pages[i]} (${i + 1} of ${pages.length})', (i + 1) / (pages.length + 1));
          final img = await _render(d.pages[pages[i] - 1], w);
          c.drawImage(img, Offset(0, y), Paint());
          y += img.height + gap;
          img.dispose();
        }
        update('Saving…', null);
        final big = await rec.endRecording().toImage(w, y.round() - gap);
        try {
          return await _toJpeg(big, 88);
        } finally {
          big.dispose();
        }
      }
      final first = d.pages[pages.first - 1];
      final jpegs = <Uint8List>[];
      for (var i = 0; i < pages.length; i++) {
        update('Page ${pages[i]} (${i + 1} of ${pages.length})', (i + 1) / (pages.length + 1));
        final img = await _render(d.pages[pages[i] - 1], 1600);
        try {
          jpegs.add(await _toJpeg(img, 85));
        } finally {
          img.dispose();
        }
      }
      update('Saving…', null);
      return buildPicturePptx(jpegs, widthPt: first.width, heightPt: first.height, title: FileService.withoutExtension(widget.name));
    });
    if (out != null && mounted) setState(() => _result = out);
  }

  @override
  Widget build(BuildContext context) {
    final err = doc == null ? null : _pages.error(pageCount);
    final base = FileService.withoutExtension(widget.name);
    return Scaffold(
      appBar: AppBar(title: Text(_long ? 'PDF to long image' : 'PDF to PowerPoint')),
      body: doc == null
          ? loading()
          : ListView(
              padding: const EdgeInsets.all(16),
              children: [
                header(),
                const SizedBox(height: 12),
                Text(
                  _long
                      ? 'All pages joined top to bottom into one JPG — easy to send on WhatsApp or Messenger.'
                      : 'Every page becomes one slide (as a picture). Opens in PowerPoint, Google Slides and WPS.',
                  style: Theme.of(context).textTheme.bodyMedium,
                ),
                const SizedBox(height: 16),
                PageRangeSelector(pageCount: pageCount, value: _pages, onChanged: (v) => setState(() {
                      _pages = v;
                      _result = null;
                    })),
                if (_long) ...[
                  const SizedBox(height: 16),
                  const Text('Width'),
                  const SizedBox(height: 6),
                  SegmentedButton<int>(
                    showSelectedIcon: false,
                    segments: const [
                      ButtonSegment(value: 1080, label: Text('1080 px')),
                      ButtonSegment(value: 1240, label: Text('1240 px')),
                      ButtonSegment(value: 1654, label: Text('Sharp')),
                    ],
                    selected: {_width},
                    onSelectionChanged: (s) => setState(() {
                      _width = s.first;
                      _result = null;
                    }),
                  ),
                  SwitchListTile(
                    contentPadding: EdgeInsets.zero,
                    title: const Text('Thin line between pages'),
                    value: _gap,
                    onChanged: (v) => setState(() {
                      _gap = v;
                      _result = null;
                    }),
                  ),
                ],
                const SizedBox(height: 16),
                if (_result == null)
                  FilledButton.icon(
                    icon: Icon(_long ? Icons.view_day_outlined : Icons.slideshow_outlined),
                    label: Text(_long ? 'Make long image' : 'Make PowerPoint'),
                    onPressed: err == null ? _run : null,
                  )
                else
                  ResultActions(
                    bytes: _result!,
                    fileName: _long ? '${base}_long.jpg' : '$base.pptx',
                    allowOpen: false,
                    mimeType: _long ? 'image/jpeg' : 'application/vnd.openxmlformats-officedocument.presentationml.presentation',
                  ),
              ],
            ),
    );
  }
}

Uint8List _jpeg((Uint8List, int, int, int) a) {
  final (rgba, w, h, q) = a;
  return JpegEncoder().compress(rgba, w, h, q);
}
