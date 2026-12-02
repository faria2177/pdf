import 'dart:math' as math;

import 'package:flutter/gestures.dart' show DragStartBehavior;
import 'package:material_ui/material_ui.dart';
import 'package:pdfrx/pdfrx.dart';

import '../pages/tools/tool_base.dart';
import '../services/file_service.dart';
import '../services/pdf_open.dart';
import '../services/pdfbox_service.dart';
import '../widgets/dialogs.dart';
import '../widgets/result_actions.dart';
import '../widgets/tool_widgets.dart';
import 'page_raster.dart';

/// Crop PDF pages: drag the corners or sides of the frame (magnetic to the
/// page edges), Auto finds the printed area, and the same frame can go on
/// every page. Saves a new PDF with the pages' crop box set.
class CropPdfPage extends StatefulWidget {
  const CropPdfPage({required this.path, required this.name, super.key});
  final String path;
  final String name;

  @override
  State<CropPdfPage> createState() => _CropPdfPageState();
}

enum _H { none, tl, tr, br, bl, l, t, r, b, move }

class _CropPdfPageState extends PdfToolState<CropPdfPage> {
  @override
  String get path => widget.path;
  @override
  String get name => widget.name;

  int _page = 0;
  bool _all = true;
  final Map<int, Rect> _crops = {};
  _H _drag = _H.none;
  Offset? _start;
  Rect? _startRect;
  bool _busy = false;

  static const _full = Rect.fromLTRB(0, 0, 1, 1);
  Rect get _rect => _crops[_all ? -1 : _page] ?? _crops[-1] ?? _full;

  set _rect(Rect r) {
    if (_all) {
      _crops[-1] = r;
    } else {
      _crops[_page] = r;
    }
  }

  bool get _changed => _crops.values.any((r) => r != _full);

  Future<void> _auto() async {
    setState(() => _busy = true);
    try {
      final r = await PageRaster.render(doc!.pages[_page], longSide: 700);
      // printed area: anything clearly darker than the paper
      var l = r.w, t = r.h, rr = -1, b = -1;
      for (var y = 0; y < r.h; y++) {
        for (var x = 0; x < r.w; x++) {
          final i = (y * r.w + x) * 4;
          final lum = (r.px[i] * 77 + r.px[i + 1] * 150 + r.px[i + 2] * 29) >> 8;
          final (pr, pg, pb) = r.paperAt(x, y);
          if (lum < pr * .3 + pg * .59 + pb * .11 - 45) {
            l = math.min(l, x);
            t = math.min(t, y);
            rr = math.max(rr, x);
            b = math.max(b, y);
          }
        }
      }
      if (rr < 0) {
        if (mounted) toast(context, 'This page looks empty');
        return;
      }
      final m = r.w * .03;
      setState(() => _rect = Rect.fromLTRB(
            _cl((l - m) / r.w, 0, 1),
            _cl((t - m) / r.h, 0, 1),
            _cl((rr + m) / r.w, 0, 1),
            _cl((b + m) / r.h, 0, 1),
          ));
    } catch (e) {
      if (mounted) toast(context, '$e');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _save() async {
    if (!_changed) {
      toast(context, 'Move the frame first');
      return;
    }
    final boxes = <int, Rect>{
      for (var i = 0; i < pageCount; i++)
        if ((_crops[i] ?? _crops[-1]) case final r? when r != _full) i: r,
    };
    final bytes = await runWithProgress(context, 'Cropping pages', (update) async {
      update('Writing PDF…', null);
      return PdfBoxService.crop(input: path, boxes: boxes, password: knownPassword(path));
    });
    if (bytes == null || !mounted) return;
    final outName = '${FileService.withoutExtension(name)}_cropped.pdf';
    await showModalBottomSheet<void>(
      context: context,
      showDragHandle: true,
      builder: (_) => SafeArea(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
          child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            ListTile(
              contentPadding: EdgeInsets.zero,
              leading: const Icon(Icons.check_circle, color: Colors.green),
              title: Text(outName),
              subtitle: Text('${boxes.length} page(s) cropped · ${formatBytes(bytes.length)}'),
            ),
            ResultActions(bytes: bytes, fileName: outName),
          ]),
        ),
      ),
    );
  }

  // ------------------------------------------------------------ gestures

  Rect _fit(Size area) {
    final pg = doc!.pages[_page];
    final s = math.min(area.width / pg.width, area.height / pg.height);
    final w = pg.width * s, h = pg.height * s;
    return Rect.fromLTWH((area.width - w) / 2, (area.height - h) / 2, w, h);
  }

  Rect _screen(Rect fit) => Rect.fromLTRB(fit.left + _rect.left * fit.width, fit.top + _rect.top * fit.height,
      fit.left + _rect.right * fit.width, fit.top + _rect.bottom * fit.height);

  /// The handle nearest to the finger: corners first, then sides, then the
  /// inside of the frame (move). Generous reach so a thumb finds it.
  _H _hit(Offset p, Rect s) {
    const tol = 40.0;
    _H best = _H.none;
    var bestD = tol;
    final corners = {_H.tl: s.topLeft, _H.tr: s.topRight, _H.br: s.bottomRight, _H.bl: s.bottomLeft};
    for (final e in corners.entries) {
      final d = (e.value - p).distance;
      if (d < bestD) {
        bestD = d;
        best = e.key;
      }
    }
    if (best != _H.none) return best;
    final sides = <_H, double>{
      if (p.dy > s.top - tol && p.dy < s.bottom + tol) _H.l: (p.dx - s.left).abs(),
      if (p.dy > s.top - tol && p.dy < s.bottom + tol) _H.r: (p.dx - s.right).abs(),
      if (p.dx > s.left - tol && p.dx < s.right + tol) _H.t: (p.dy - s.top).abs(),
      if (p.dx > s.left - tol && p.dx < s.right + tol) _H.b: (p.dy - s.bottom).abs(),
    };
    bestD = tol * .8;
    for (final e in sides.entries) {
      if (e.value < bestD) {
        bestD = e.value;
        best = e.key;
      }
    }
    if (best != _H.none) return best;
    if (s.contains(p)) return _H.move;
    return _H.none;
  }

  void _update(Offset p, Rect fit) {
    final s0 = _startRect!, st = _start!;
    final dx = (p.dx - st.dx) / fit.width, dy = (p.dy - st.dy) / fit.height;
    const minS = .05;
    double snap(double v) => v < .015 ? 0 : (v > .985 ? 1 : v); // magnetic page edges
    var l = s0.left, t = s0.top, r = s0.right, b = s0.bottom;
    switch (_drag) {
      case _H.tl:
        l += dx;
        t += dy;
      case _H.tr:
        r += dx;
        t += dy;
      case _H.br:
        r += dx;
        b += dy;
      case _H.bl:
        l += dx;
        b += dy;
      case _H.l:
        l += dx;
      case _H.r:
        r += dx;
      case _H.t:
        t += dy;
      case _H.b:
        b += dy;
      case _H.move:
        final w = s0.width, h = s0.height;
        l = _cl(s0.left + dx, 0, 1 - w);
        t = _cl(s0.top + dy, 0, 1 - h);
        r = l + w;
        b = t + h;
      case _H.none:
        return;
    }
    if (_drag != _H.move) {
      l = snap(_cl(l, 0, r - minS));
      t = snap(_cl(t, 0, b - minS));
      r = snap(_cl(r, l + minS, 1));
      b = snap(_cl(b, t + minS, 1));
    }
    setState(() => _rect = Rect.fromLTRB(l, t, r, b));
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Scaffold(
      backgroundColor: scheme.surfaceContainerLow,
      appBar: AppBar(
        leading: IconButton(icon: const Icon(Icons.close), onPressed: () => Navigator.of(context).maybePop()),
        title: const Text('Crop'),
        actions: [
          Padding(
            padding: const EdgeInsets.only(right: 8),
            child: FilledButton(onPressed: doc == null || _busy ? null : _save, child: const Text('Save')),
          ),
        ],
      ),
      body: doc == null
          ? loading()
          : Column(children: [
              Expanded(
                child: LayoutBuilder(builder: (context, c) {
                    // The page sits 28 px inside the touch area: a corner
                    // handle on the page corner is still grabbable all round.
                    final fit = _fit(Size(c.maxWidth - 56, c.maxHeight - 56)).shift(const Offset(28, 28));
                    final s = _screen(fit);
                    return GestureDetector(
                      behavior: HitTestBehavior.opaque,
                      // Pick the handle where the finger went down, not
                      // where the drag is recognised (a few pixels later).
                      dragStartBehavior: DragStartBehavior.down,
                      onPanDown: (d) {
                        _drag = _hit(d.localPosition, s);
                        _start = d.localPosition;
                        _startRect = _rect;
                      },
                      onPanStart: (d) {
                        if (_start == null) {
                          _drag = _hit(d.localPosition, s);
                          _start = d.localPosition;
                          _startRect = _rect;
                        }
                      },
                      onPanUpdate: (d) => _update(d.localPosition, fit),
                      onPanEnd: (_) {
                        _drag = _H.none;
                        _start = null;
                      },
                      onPanCancel: () {
                        _drag = _H.none;
                        _start = null;
                      },
                      child: Stack(fit: StackFit.expand, children: [
                        Positioned.fromRect(
                          rect: fit,
                          child: DecoratedBox(
                            decoration: const BoxDecoration(
                                color: Colors.white, boxShadow: [BoxShadow(color: Color(0x33000000), blurRadius: 6)]),
                            child: PdfPageView(key: ValueKey(_page), document: doc, pageNumber: _page + 1, maximumDpi: 150),
                          ),
                        ),
                        Positioned.fill(child: CustomPaint(painter: _FramePainter(fit, s, scheme.primary))),
                        if (_busy) const Center(child: CircularProgressIndicator()),
                      ]),
                    );
                  }),
              ),
              Material(
                color: scheme.surface,
                child: SafeArea(
                  top: false,
                  child: Column(mainAxisSize: MainAxisSize.min, children: [
                    Row(children: [
                      IconButton(
                        icon: const Icon(Icons.chevron_left),
                        onPressed: _page > 0 ? () => setState(() => _page--) : null,
                      ),
                      Expanded(child: Text('Page ${_page + 1} of $pageCount', textAlign: TextAlign.center)),
                      IconButton(
                        icon: const Icon(Icons.chevron_right),
                        onPressed: _page < pageCount - 1 ? () => setState(() => _page++) : null,
                      ),
                    ]),
                    SwitchListTile(
                      dense: true,
                      title: const Text('Same crop on all pages'),
                      value: _all,
                      onChanged: (v) => setState(() {
                        final cur = _rect;
                        _all = v;
                        _rect = cur;
                      }),
                    ),
                    Padding(
                      padding: const EdgeInsets.fromLTRB(12, 0, 12, 10),
                      child: Row(children: [
                        Expanded(
                          child: OutlinedButton.icon(
                            onPressed: _busy ? null : _auto,
                            icon: const Icon(Icons.auto_fix_high),
                            label: const Text('Auto'),
                          ),
                        ),
                        const SizedBox(width: 10),
                        Expanded(
                          child: OutlinedButton.icon(
                            onPressed: () => setState(() => _rect = _full),
                            icon: const Icon(Icons.fullscreen),
                            label: const Text('Full page'),
                          ),
                        ),
                      ]),
                    ),
                  ]),
                ),
              ),
            ]),
    );
  }
}

double _cl(double v, double a, double b) => v < a ? a : (v > b ? b : v);

class _FramePainter extends CustomPainter {
  _FramePainter(this.page, this.frame, this.accent);
  final Rect page, frame;
  final Color accent;

  @override
  void paint(Canvas canvas, Size size) {
    // dim what will be cut away
    final dim = Path()
      ..fillType = PathFillType.evenOdd
      ..addRect(page)
      ..addRect(frame);
    canvas.drawPath(dim, Paint()..color = const Color(0x88000000));
    canvas.drawRect(
        frame,
        Paint()
          ..color = accent
          ..style = PaintingStyle.stroke
          ..strokeWidth = 2);
    // thirds
    final grid = Paint()
      ..color = accent.withValues(alpha: .35)
      ..strokeWidth = 1;
    for (var i = 1; i < 3; i++) {
      final x = frame.left + frame.width * i / 3, y = frame.top + frame.height * i / 3;
      canvas.drawLine(Offset(x, frame.top), Offset(x, frame.bottom), grid);
      canvas.drawLine(Offset(frame.left, y), Offset(frame.right, y), grid);
    }
    final dot = Paint()..color = accent;
    final ring = Paint()
      ..color = Colors.white
      ..style = PaintingStyle.stroke
      ..strokeWidth = 2;
    for (final c in [frame.topLeft, frame.topRight, frame.bottomRight, frame.bottomLeft]) {
      canvas.drawCircle(c, 9, dot);
      canvas.drawCircle(c, 9, ring);
    }
    for (final c in [frame.centerLeft, frame.centerRight, frame.topCenter, frame.bottomCenter]) {
      canvas.drawRRect(
          RRect.fromRectAndRadius(Rect.fromCenter(center: c, width: 14, height: 14), const Radius.circular(4)), dot);
    }
  }

  @override
  bool shouldRepaint(_FramePainter old) => true;
}
