import 'dart:io';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/gestures.dart' show DragStartBehavior;
import 'package:flutter/services.dart' show HapticFeedback;
import 'package:material_ui/material_ui.dart';

import '../ds/services/document_edges.dart';
import 'scan_image.dart';

/// Crop & rotate with four free corners (CamScanner style): every corner and
/// every side can be dragged anywhere on the photo, a magnifier shows the
/// spot under the finger, and the page is straightened on Done. A crossed or
/// folded outline turns red and can't be applied.
class CropPage extends StatefulWidget {
  const CropPage({required this.page, super.key});
  final ScanImage page;

  @override
  State<CropPage> createState() => _CropPageState();
}

class _CropPageState extends State<CropPage> {
  static const _teal = Color(0xFF19C37D);

  ui.Image? _img;
  late int _turns = widget.page.turns;
  late List<Offset> _q = widget.page.quad != null ? [...widget.page.quad!] : _rectQuad(widget.page.crop);

  /// The whole camera photo is shown (not just the page cut from it), so a
  /// page that was cut too small can be widened.
  late final bool _fromPhoto = widget.page.source != null &&
      widget.page.source != widget.page.path &&
      File(widget.page.source!).existsSync();
  String get _photo => _fromPhoto ? widget.page.source! : widget.page.path;

  /// Room around the picture so corner handles on its edge are grabbable.
  static const _pad = 24.0;
  List<Offset>? _auto; // detected outline, for snapping
  int? _handle; // 0..3 corners, 4..7 sides (side i = corner i -> i+1), 8 = move all
  Size _view = Size.zero;
  bool _detecting = false;

  static List<Offset> _rectQuad(Rect r) => [r.topLeft, r.topRight, r.bottomRight, r.bottomLeft];

  @override
  void initState() {
    super.initState();
    _load();
    // On the whole photo start from the page found on it.
    if (_fromPhoto) _autoDetect(quiet: true);
  }

  Future<void> _load() async {
    final src = await decodeImageFile(_photo, maxSide: 1600);
    final t = await transformImage(src, _turns, const Rect.fromLTWH(0, 0, 1, 1));
    src.dispose();
    if (!mounted) {
      t.dispose();
      return;
    }
    setState(() {
      _img?.dispose();
      _img = t;
    });
  }

  @override
  void dispose() {
    _img?.dispose();
    super.dispose();
  }

  // ------------------------------------------------------------ geometry

  /// Convex, not crossed, not collapsed.
  static bool valid(List<Offset> q) {
    double? sign;
    var area = 0.0;
    for (var i = 0; i < 4; i++) {
      final a = q[i], b = q[(i + 1) % 4], c = q[(i + 2) % 4];
      if ((a - b).distance < .02) return false;
      area += a.dx * b.dy - b.dx * a.dy;
      final cross = (b.dx - a.dx) * (c.dy - b.dy) - (b.dy - a.dy) * (c.dx - b.dx);
      if (cross.abs() < 1e-6) return false;
      if (sign != null && cross.sign != sign) return false;
      sign = cross.sign;
    }
    return area.abs() / 2 > .01;
  }

  List<Offset> _handles(List<Offset> q) => [
        ...q,
        for (var i = 0; i < 4; i++) Offset.lerp(q[i], q[(i + 1) % 4], .5)!,
      ];

  Offset _px(Offset n) => Offset(n.dx * _view.width, n.dy * _view.height);

  static Offset _clamp(Offset p) => Offset(p.dx.clamp(0.0, 1.0), p.dy.clamp(0.0, 1.0));

  void _start(Offset p) {
    final hs = _handles(_q);
    var best = 34.0;
    _handle = null;
    for (var i = 0; i < hs.length; i++) {
      final d = (_px(hs[i]) - p).distance;
      if (d < best) {
        best = d;
        _handle = i;
      }
    }
    if (_handle == null && _contains(p)) _handle = 8;
    if (_handle != null) {
      HapticFeedback.selectionClick();
      setState(() {});
    }
  }

  bool _contains(Offset p) {
    final path = Path()..addPolygon([for (final q in _q) _px(q)], true);
    return path.contains(p);
  }

  void _update(DragUpdateDetails d) {
    final h = _handle;
    if (h == null) return;
    final delta = Offset(d.delta.dx / _view.width, d.delta.dy / _view.height);
    final q = [..._q];
    if (h < 4) {
      q[h] = _clamp(q[h] + delta);
    } else if (h < 8) {
      final a = h - 4, b = (a + 1) % 4;
      q[a] = _clamp(q[a] + delta);
      q[b] = _clamp(q[b] + delta);
    } else {
      // move the whole outline, keeping it on the photo
      var dx = delta.dx, dy = delta.dy;
      for (final p in q) {
        dx = dx.clamp(-p.dx, 1 - p.dx);
        dy = dy.clamp(-p.dy, 1 - p.dy);
      }
      for (var i = 0; i < 4; i++) {
        q[i] = q[i] + Offset(dx, dy);
      }
    }
    setState(() => _q = q);
  }

  void _end() {
    final h = _handle;
    if (h != null && h < 4) {
      // magnetic: snap onto the detected corner or the photo's edge
      final auto = _auto;
      var p = _q[h];
      if (auto != null && (auto[h] - p).distance < .035) p = auto[h];
      double edge(double v) => v < .012 ? 0 : (v > .988 ? 1 : v);
      p = Offset(edge(p.dx), edge(p.dy));
      if (p != _q[h]) {
        _q[h] = p;
        HapticFeedback.selectionClick();
      }
    }
    setState(() => _handle = null);
  }

  // ------------------------------------------------------------ tools

  bool _rotating = false;

  /// Turns the picture and the outline together. The shown image is turned
  /// itself (no new decode), so the corners never sit on a half-turned photo
  /// and quick double taps can't race each other.
  Future<void> _rotate() async {
    final img = _img;
    if (img == null || _rotating) return;
    _rotating = true;
    try {
      final t = await transformImage(img, 1, const Rect.fromLTWH(0, 0, 1, 1));
      if (!mounted) {
        t.dispose();
        return;
      }
      setState(() {
        _turns = (_turns + 1) % 4;
        _q = rotateQuad(_q, cw: true);
        if (_auto != null) _auto = rotateQuad(_auto!, cw: true);
        _img = t;
      });
      // the old picture may still be painted this frame
      WidgetsBinding.instance.addPostFrameCallback((_) => img.dispose());
    } finally {
      _rotating = false;
    }
  }

  void _aspect(double? ratio) {
    final img = _img;
    if (img == null) return;
    if (ratio == null) {
      setState(() => _q = _rectQuad(const Rect.fromLTWH(0, 0, 1, 1)));
      return;
    }
    final iw = img.width.toDouble(), ih = img.height.toDouble();
    var w = iw, h = iw / ratio;
    if (h > ih) {
      h = ih;
      w = ih * ratio;
    }
    final nw = w / iw * 0.94, nh = h / ih * 0.94;
    setState(() => _q = _rectQuad(Rect.fromLTWH((1 - nw) / 2, (1 - nh) / 2, nw, nh)));
  }

  /// Finds the page's four corners on the photo.
  Future<void> _autoDetect({bool quiet = false}) async {
    if (_detecting) return;
    setState(() => _detecting = true);
    try {
      final r = await DocumentEdges.detectSafeStillOutline(_photo);
      final pts = r?.quad?.points;
      if (!mounted) return;
      if (pts == null || pts.length != 4) {
        if (quiet) return;
        ScaffoldMessenger.of(context).showSnackBar(
            const SnackBar(content: Text('No page edge found — drag the corners yourself')));
        return;
      }
      // detected on the upright photo; turn it like the view
      var q = [...pts];
      for (var i = 0; i < _turns % 4; i++) {
        q = rotateQuad(q, cw: true);
      }
      HapticFeedback.selectionClick();
      setState(() {
        _q = q;
        _auto = [...q];
      });
    } catch (_) {
      if (mounted && !quiet) {
        ScaffoldMessenger.of(context)
            .showSnackBar(const SnackBar(content: Text('Auto detection unavailable — drag the corners')));
      }
    } finally {
      if (mounted) setState(() => _detecting = false);
    }
  }

  void _done() {
    if (!valid(_q)) {
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
          content: Text('The outline is crossed or folded. Move the red corners so they form a page.')));
      return;
    }
    final isRect = (_q[0].dy - _q[1].dy).abs() < 1e-4 &&
        (_q[2].dy - _q[3].dy).abs() < 1e-4 &&
        (_q[0].dx - _q[3].dx).abs() < 1e-4 &&
        (_q[1].dx - _q[2].dx).abs() < 1e-4;
    widget.page
      ..turns = _turns
      ..version += 1;
    // The page is now cut from the whole photo.
    if (_fromPhoto) widget.page.path = widget.page.source!;
    if (isRect) {
      widget.page
        ..crop = Rect.fromPoints(_q[0], _q[2])
        ..quad = null;
    } else {
      widget.page
        ..crop = const Rect.fromLTWH(0, 0, 1, 1)
        ..quad = [..._q];
    }
    Navigator.pop(context, true);
  }

  // ------------------------------------------------------------ UI

  @override
  Widget build(BuildContext context) {
    final img = _img;
    final ok = valid(_q);
    return Scaffold(
      backgroundColor: const Color(0xFF1C1C1E),
      appBar: AppBar(
        backgroundColor: const Color(0xFF1C1C1E),
        foregroundColor: Colors.white,
        title: const Text('Crop & rotate'),
        actions: [
          TextButton(
            onPressed: _done,
            child: Text('Done',
                style: TextStyle(color: ok ? Colors.white : Colors.white38, fontWeight: FontWeight.bold)),
          ),
        ],
      ),
      body: Column(
        children: [
          if (_detecting) const LinearProgressIndicator(color: _teal),
          Expanded(
            child: img == null
                ? const Center(child: CircularProgressIndicator())
                : LayoutBuilder(builder: (context, c) {
                    final aspect = img.width / img.height;
                    var w = c.maxWidth - 48;
                    var h = w / aspect;
                    if (h > c.maxHeight - 48) {
                      h = c.maxHeight - 48;
                      w = h * aspect;
                    }
                    _view = Size(w, h);
                    final drag = _handle;
                    final focus = drag == null ? null : (drag < 8 ? _handles(_q)[drag] : null);
                    return Center(
                      child: GestureDetector(
                        behavior: HitTestBehavior.opaque,
                        // the handle under the finger where it went down, not
                        // where the drag was recognised a few pixels later
                        dragStartBehavior: DragStartBehavior.down,
                        onPanStart: (d) => _start(d.localPosition - const Offset(_pad, _pad)),
                        onPanUpdate: _update,
                        onPanEnd: (_) => _end(),
                        onPanCancel: _end,
                        child: Padding(
                         padding: const EdgeInsets.all(_pad),
                         child: SizedBox(
                          width: w,
                          height: h,
                          child: Stack(
                            clipBehavior: Clip.none,
                            children: [
                              Positioned.fill(
                                child: CustomPaint(painter: _QuadPainter(img, _q, ok: ok, active: drag)),
                              ),
                              if (focus != null)
                                Positioned(
                                  left: focus.dx > .5 ? 6 : w - 122,
                                  top: focus.dy > .5 ? 6 : h - 122,
                                  child: IgnorePointer(
                                    child: SizedBox(
                                      width: 116,
                                      height: 116,
                                      child: CustomPaint(
                                          painter: _Loupe(img, focus, _q, viewScale: w / img.width, ok: ok)),
                                    ),
                                  ),
                                ),
                            ],
                          ),
                         ),
                        ),
                      ),
                    );
                  }),
          ),
          if (!ok)
            const Padding(
              padding: EdgeInsets.only(bottom: 6),
              child: Text('Corners crossed — drag them back into a page shape',
                  style: TextStyle(color: Color(0xFFFF6B6B), fontSize: 12)),
            ),
          Container(
            color: const Color(0xFF2C2C2E),
            child: SafeArea(
              top: false,
              child: SingleChildScrollView(
                scrollDirection: Axis.horizontal,
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
                child: Row(
                  children: [
                    _btn(Icons.auto_fix_high, 'Auto', _autoDetect),
                    _btn(Icons.rotate_right, 'Rotate', _rotate),
                    _btn(Icons.crop_free, 'Full', () => _aspect(null)),
                    _btn(Icons.crop_portrait, 'A4', () => _aspect(210 / 297)),
                    _btn(Icons.credit_card, 'Card', () => _aspect(85.6 / 54)),
                    _btn(Icons.crop_square, 'Square', () => _aspect(1)),
                    _btn(Icons.crop_16_9, '16:9', () => _aspect(16 / 9)),
                  ],
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _btn(IconData icon, String label, VoidCallback onTap) => InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(10),
        child: SizedBox(
          width: 68,
          child: Padding(
            padding: const EdgeInsets.symmetric(vertical: 6),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(icon, color: Colors.white),
                const SizedBox(height: 2),
                Text(label, style: const TextStyle(color: Colors.white70, fontSize: 11)),
              ],
            ),
          ),
        ),
      );
}

class _QuadPainter extends CustomPainter {
  _QuadPainter(this.img, this.q, {required this.ok, this.active});
  final ui.Image img;
  final List<Offset> q;
  final bool ok;
  final int? active;

  @override
  void paint(Canvas canvas, Size size) {
    final dst = Offset.zero & size;
    canvas.drawImageRect(img, Rect.fromLTWH(0, 0, img.width.toDouble(), img.height.toDouble()), dst,
        Paint()..filterQuality = FilterQuality.medium);
    final pts = [for (final p in q) Offset(p.dx * size.width, p.dy * size.height)];
    final poly = Path()..addPolygon(pts, true);
    final shade = Path()
      ..fillType = PathFillType.evenOdd
      ..addRect(dst)
      ..addPath(poly, Offset.zero);
    canvas.drawPath(shade, Paint()..color = Colors.black.withValues(alpha: 0.55));
    final colour = ok ? _CropPageState._teal : const Color(0xFFFF5252);
    canvas.drawPath(
        poly,
        Paint()
          ..color = colour
          ..style = PaintingStyle.stroke
          ..strokeWidth = 2.2
          ..strokeJoin = StrokeJoin.round);
    if (active != null) {
      final thin = Paint()
        ..color = Colors.white30
        ..strokeWidth = 1;
      for (var i = 1; i < 3; i++) {
        canvas.drawLine(Offset.lerp(pts[0], pts[1], i / 3)!, Offset.lerp(pts[3], pts[2], i / 3)!, thin);
        canvas.drawLine(Offset.lerp(pts[0], pts[3], i / 3)!, Offset.lerp(pts[1], pts[2], i / 3)!, thin);
      }
    }
    for (var i = 0; i < 8; i++) {
      final c = i < 4 ? pts[i] : Offset.lerp(pts[i - 4], pts[(i - 3) % 4], .5)!;
      final on = active == i;
      if (i < 4) {
        final r = on ? 12.0 : 9.0;
        canvas.drawCircle(c, r, Paint()..color = on ? colour : Colors.white);
        canvas.drawCircle(c, r, Paint()..color = colour..style = PaintingStyle.stroke..strokeWidth = 2.5);
      } else {
        // pill along the side
        final a = pts[i - 4], b = pts[(i - 3) % 4];
        final ang = math.atan2(b.dy - a.dy, b.dx - a.dx);
        canvas.save();
        canvas.translate(c.dx, c.dy);
        canvas.rotate(ang);
        final rr = RRect.fromRectAndRadius(Rect.fromCenter(center: Offset.zero, width: on ? 30 : 24, height: 8),
            const Radius.circular(4));
        canvas.drawRRect(rr, Paint()..color = on ? colour : Colors.white);
        canvas.drawRRect(rr, Paint()..color = colour..style = PaintingStyle.stroke..strokeWidth = 2);
        canvas.restore();
      }
    }
  }

  @override
  bool shouldRepaint(covariant _QuadPainter old) => true;
}

/// Magnifier: the photo under the dragged handle at 2.6×, with the outline
/// and a crosshair.
class _Loupe extends CustomPainter {
  _Loupe(this.image, this.point, this.q, {required this.viewScale, required this.ok});
  final ui.Image image;
  final Offset point;
  final List<Offset> q;
  final double viewScale;
  final bool ok;

  @override
  void paint(Canvas canvas, Size size) {
    const zoom = 2.6;
    final r = size.width / 2;
    final iw = image.width.toDouble(), ih = image.height.toDouble();
    final span = size.width / (zoom * viewScale);
    final src = Rect.fromCenter(center: Offset(point.dx * iw, point.dy * ih), width: span, height: span);
    canvas.save();
    canvas.clipPath(Path()..addOval(Offset.zero & size));
    canvas.drawColor(const Color(0xFF1C1C1E), BlendMode.src);
    canvas.drawImageRect(image, src, Offset.zero & size, Paint()..filterQuality = FilterQuality.medium);
    Offset map(Offset n) =>
        Offset((n.dx * iw - src.left) / span * size.width, (n.dy * ih - src.top) / span * size.height);
    canvas.drawPath(
        Path()..addPolygon([for (final p in q) map(p)], true),
        Paint()
          ..color = ok ? _CropPageState._teal : const Color(0xFFFF5252)
          ..style = PaintingStyle.stroke
          ..strokeWidth = 2);
    final cross = Paint()
      ..color = Colors.white
      ..strokeWidth = 1.2;
    canvas.drawLine(Offset(r - 10, r), Offset(r + 10, r), cross);
    canvas.drawLine(Offset(r, r - 10), Offset(r, r + 10), cross);
    canvas.restore();
    canvas.drawCircle(
        Offset(r, r),
        r - 1.5,
        Paint()
          ..color = Colors.white
          ..style = PaintingStyle.stroke
          ..strokeWidth = 3);
  }

  @override
  bool shouldRepaint(covariant _Loupe old) => true;
}
