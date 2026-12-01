import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';

import '../services/file_service.dart';
import '../widgets/dialogs.dart';
import 'signature_store.dart';

const _inkColors = [
  Color(0xFF111111),
  Color(0xFF0B3D91),
  Color(0xFF1565C0),
  Color(0xFF7B1FA2),
  Color(0xFFC62828),
  Color(0xFF2E7D32),
];

/// Create a signature by drawing, typing or importing a photo. Pops with the saved file.
class SignatureCreatorPage extends StatefulWidget {
  const SignatureCreatorPage({this.kind = SignatureKind.signature, super.key});
  final SignatureKind kind;

  @override
  State<SignatureCreatorPage> createState() => _SignatureCreatorPageState();
}

class _SignatureCreatorPageState extends State<SignatureCreatorPage> with SingleTickerProviderStateMixin {
  late final _tabs = TabController(length: 3, vsync: this);
  late SignatureKind _kind = widget.kind;
  Color _color = _inkColors.first;

  // draw
  final _strokes = <List<Offset>>[];
  double _thickness = 3.5;
  Size _padSize = Size.zero;

  // type
  final _typed = TextEditingController();
  int _font = 0;
  static const _fonts = [
    ('Handwritten', 'cursive', false, FontWeight.normal),
    ('Elegant', 'serif', true, FontWeight.normal),
    ('Casual', 'casual', false, FontWeight.normal),
    ('Bold', 'sans-serif-condensed', true, FontWeight.bold),
  ];

  // upload
  Uint8List? _photoRgba;
  int _photoW = 0, _photoH = 0;
  Uint8List? _photoPng;
  /// How much of the faint ink to keep (higher = more of the light strokes).
  double _sensitivity = 50;

  /// Photo: keep the pen's own colour (default), or recolour to [_color].
  bool _recolor = false;

  @override
  void initState() {
    super.initState();
    _tabs.addListener(() => setState(() {}));
  }

  @override
  void dispose() {
    _tabs.dispose();
    _typed.dispose();
    super.dispose();
  }

  // ------------------------------------------------------------- export helpers

  Future<Uint8List> _picturePng(void Function(Canvas c) draw, int w, int h) async {
    final rec = ui.PictureRecorder();
    draw(Canvas(rec));
    final img = await rec.endRecording().toImage(w, h);
    try {
      return (await img.toByteData(format: ui.ImageByteFormat.png))!.buffer.asUint8List();
    } finally {
      img.dispose();
    }
  }

  Future<Uint8List?> _drawPng() async {
    final pts = [for (final s in _strokes) ...s];
    if (pts.isEmpty) return null;
    var l = pts.first.dx, t = pts.first.dy, r = l, b = t;
    for (final p in pts) {
      l = math.min(l, p.dx);
      t = math.min(t, p.dy);
      r = math.max(r, p.dx);
      b = math.max(b, p.dy);
    }
    final pad = _thickness * 2;
    const scale = 3.0;
    final box = Rect.fromLTRB(l - pad, t - pad, r + pad, b + pad);
    final w = (box.width * scale).ceil().clamp(1, 4000);
    final h = (box.height * scale).ceil().clamp(1, 4000);
    return _picturePng((c) {
      c.scale(scale);
      c.translate(-box.left, -box.top);
      _paintStrokes(c, _strokes, _color, _thickness);
    }, w, h);
  }

  Future<Uint8List?> _typePng() async {
    final text = _typed.text.trim();
    if (text.isEmpty) return null;
    final (_, family, italic, weight) = _fonts[_font];
    final tp = TextPainter(
      text: TextSpan(
        text: text,
        style: TextStyle(
          fontSize: 140,
          color: _color,
          fontFamily: family,
          fontStyle: italic ? FontStyle.italic : FontStyle.normal,
          fontWeight: weight,
        ),
      ),
      textDirection: TextDirection.ltr,
    )..layout();
    const pad = 24.0;
    final w = (tp.width + pad * 2).ceil();
    final h = (tp.height + pad * 2).ceil();
    final png = await _picturePng((c) => tp.paint(c, const Offset(pad, pad)), w, h);
    tp.dispose();
    return png;
  }

  Future<void> _pickPhoto() async {
    final files = await FileService.pickImages();
    if (files.isEmpty) return;
    final bytes = await File(files.first.path).readAsBytes();
    final buf = await ui.ImmutableBuffer.fromUint8List(bytes);
    final codec = await PaintingBinding.instance.instantiateImageCodecWithSize(
      buf,
      getTargetSize: (w, h) {
        final s = math.min(1.0, 1600 / math.max(w, h));
        return ui.TargetImageSize(width: (w * s).round(), height: (h * s).round());
      },
    );
    final frame = await codec.getNextFrame();
    final img = frame.image;
    final rgba = (await img.toByteData(format: ui.ImageByteFormat.rawRgba))!.buffer.asUint8List();
    _photoW = img.width;
    _photoH = img.height;
    img.dispose();
    codec.dispose();
    _photoRgba = rgba;
    await _processPhoto();
  }

  Future<void> _processPhoto() async {
    final src = _photoRgba;
    if (src == null) return;
    final (out, w, h) =
        await compute(_extractSignature, (src, _photoW, _photoH, _sensitivity, _recolor ? _color.toARGB32() : null));
    final buf = await ui.ImmutableBuffer.fromUint8List(out);
    final desc = ui.ImageDescriptor.raw(buf, width: w, height: h, pixelFormat: ui.PixelFormat.rgba8888);
    final codec = await desc.instantiateCodec();
    final frame = await codec.getNextFrame();
    final png = (await frame.image.toByteData(format: ui.ImageByteFormat.png))!.buffer.asUint8List();
    frame.image.dispose();
    codec.dispose();
    desc.dispose();
    if (mounted) setState(() => _photoPng = png);
  }

  Future<void> _save() async {
    final png = switch (_tabs.index) {
      0 => await _drawPng(),
      1 => await _typePng(),
      _ => _photoPng,
    };
    if (png == null) {
      if (mounted) toast(context, 'Create your ${_kind == SignatureKind.initials ? 'initials' : 'signature'} first');
      return;
    }
    final f = await SignatureStore.save(png, _kind);
    if (mounted) Navigator.of(context).pop(f);
  }

  // ------------------------------------------------------------- UI

  Widget _colorRow() => Row(
        children: [
          for (final c in _inkColors)
            GestureDetector(
              onTap: () {
                setState(() => _color = c);
                if (_tabs.index == 2) _processPhoto();
              },
              child: Container(
                margin: const EdgeInsets.only(right: 10),
                width: 30,
                height: 30,
                decoration: BoxDecoration(
                  color: c,
                  shape: BoxShape.circle,
                  border: Border.all(color: c == _color ? Theme.of(context).colorScheme.primary : Colors.transparent, width: 3),
                ),
              ),
            ),
        ],
      );

  Widget _drawTab() => Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          children: [
            Expanded(
              child: LayoutBuilder(builder: (context, c) {
                _padSize = c.biggest;
                return Container(
                  decoration: BoxDecoration(
                    color: Colors.white,
                    borderRadius: BorderRadius.circular(12),
                    border: Border.all(color: Theme.of(context).colorScheme.outlineVariant),
                  ),
                  child: ClipRRect(
                    borderRadius: BorderRadius.circular(12),
                    child: GestureDetector(
                      onPanStart: (d) => setState(() => _strokes.add([d.localPosition])),
                      onPanUpdate: (d) => setState(() => _strokes.last.add(d.localPosition)),
                      child: CustomPaint(
                        size: _padSize,
                        painter: _StrokesPainter(_strokes, _color, _thickness, _strokes.fold(0, (s, e) => s + e.length)),
                        child: _strokes.isEmpty
                            ? const Center(child: Text('Sign here', style: TextStyle(color: Colors.black26, fontSize: 28)))
                            : null,
                      ),
                    ),
                  ),
                );
              }),
            ),
            const SizedBox(height: 12),
            Row(
              children: [
                _colorRow(),
                const Spacer(),
                IconButton(
                  tooltip: 'Undo',
                  icon: const Icon(Icons.undo),
                  onPressed: _strokes.isEmpty ? null : () => setState(() => _strokes.removeLast()),
                ),
                IconButton(
                  tooltip: 'Clear',
                  icon: const Icon(Icons.delete_sweep_outlined),
                  onPressed: _strokes.isEmpty ? null : () => setState(_strokes.clear),
                ),
              ],
            ),
            Row(
              children: [
                const Icon(Icons.line_weight, size: 20),
                Expanded(
                  child: Slider(value: _thickness, min: 1.5, max: 8, onChanged: (v) => setState(() => _thickness = v)),
                ),
              ],
            ),
          ],
        ),
      );

  Widget _typeTab() => ListView(
        padding: const EdgeInsets.all(16),
        children: [
          TextField(
            controller: _typed,
            textCapitalization: TextCapitalization.words,
            decoration: InputDecoration(
              labelText: _kind == SignatureKind.initials ? 'Your initials' : 'Your name',
              border: const OutlineInputBorder(),
            ),
            onChanged: (_) => setState(() {}),
          ),
          const SizedBox(height: 12),
          _colorRow(),
          const SizedBox(height: 12),
          for (final (i, (label, family, italic, weight)) in _fonts.indexed)
            Card(
              color: i == _font ? Theme.of(context).colorScheme.primaryContainer : Colors.white,
              child: InkWell(
                borderRadius: BorderRadius.circular(12),
                onTap: () => setState(() => _font = i),
                child: Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
                  child: Row(
                    children: [
                      Expanded(
                        child: Text(
                          _typed.text.trim().isEmpty ? 'Your Name' : _typed.text.trim(),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: 30,
                            color: _color,
                            fontFamily: family,
                            fontStyle: italic ? FontStyle.italic : FontStyle.normal,
                            fontWeight: weight,
                          ),
                        ),
                      ),
                      Text(label, style: Theme.of(context).textTheme.bodySmall),
                    ],
                  ),
                ),
              ),
            ),
        ],
      );

  Widget _uploadTab() => ListView(
        padding: const EdgeInsets.all(16),
        children: [
          Container(
            height: 200,
            decoration: BoxDecoration(
              color: const Color(0xFFF3F3F3),
              borderRadius: BorderRadius.circular(12),
              border: Border.all(color: Theme.of(context).colorScheme.outlineVariant),
            ),
            alignment: Alignment.center,
            child: _photoPng == null
                ? TextButton.icon(
                    onPressed: _pickPhoto,
                    icon: const Icon(Icons.add_photo_alternate_outlined),
                    label: const Text('Choose a photo of your signature'),
                  )
                : Padding(padding: const EdgeInsets.all(8), child: Image.memory(_photoPng!, fit: BoxFit.contain)),
          ),
          const SizedBox(height: 8),
          const Text("Sign on paper, take a photo: the paper and shadows are removed and the pen's own colour is kept."),
          if (_photoRgba != null) ...[
            const SizedBox(height: 14),
            Text('Colour', style: Theme.of(context).textTheme.titleSmall),
            const SizedBox(height: 8),
            Wrap(spacing: 10, runSpacing: 10, crossAxisAlignment: WrapCrossAlignment.center, children: [
              ChoiceChip(
                avatar: const Icon(Icons.photo_outlined, size: 18),
                label: const Text('Original'),
                selected: !_recolor,
                onSelected: (_) {
                  setState(() => _recolor = false);
                  _processPhoto();
                },
              ),
              for (final c in _inkColors)
                GestureDetector(
                  onTap: () {
                    setState(() {
                      _recolor = true;
                      _color = c;
                    });
                    _processPhoto();
                  },
                  child: Container(
                    width: 32,
                    height: 32,
                    decoration: BoxDecoration(
                      color: c,
                      shape: BoxShape.circle,
                      border: Border.all(
                          color: _recolor && c == _color ? Theme.of(context).colorScheme.primary : Colors.transparent,
                          width: 3),
                    ),
                  ),
                ),
            ]),
            const SizedBox(height: 12),
            Text('Faint strokes', style: Theme.of(context).textTheme.titleSmall),
            Slider(
              value: _sensitivity,
              min: 10,
              max: 100,
              label: _sensitivity.round().toString(),
              onChanged: (v) => setState(() => _sensitivity = v),
              onChangeEnd: (_) => _processPhoto(),
            ),
            TextButton.icon(onPressed: _pickPhoto, icon: const Icon(Icons.photo), label: const Text('Choose another photo')),
          ],
        ],
      );

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: Text(_kind == SignatureKind.initials ? 'Create initials' : 'Create signature'),
        bottom: TabBar(
          controller: _tabs,
          tabs: const [
            Tab(icon: Icon(Icons.gesture), text: 'Draw'),
            Tab(icon: Icon(Icons.keyboard_outlined), text: 'Type'),
            Tab(icon: Icon(Icons.photo_camera_outlined), text: 'Photo'),
          ],
        ),
      ),
      body: Column(
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 12, 16, 0),
            child: SegmentedButton<SignatureKind>(
              segments: const [
                ButtonSegment(value: SignatureKind.signature, label: Text('Signature')),
                ButtonSegment(value: SignatureKind.initials, label: Text('Initials')),
              ],
              selected: {_kind},
              onSelectionChanged: (s) => setState(() => _kind = s.first),
            ),
          ),
          Expanded(
            child: TabBarView(
              controller: _tabs,
              physics: const NeverScrollableScrollPhysics(),
              children: [_drawTab(), _typeTab(), _uploadTab()],
            ),
          ),
          SafeArea(
            top: false,
            child: Padding(
              padding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
              child: SizedBox(
                width: double.infinity,
                child: FilledButton.icon(onPressed: _save, icon: const Icon(Icons.check), label: const Text('Save & use')),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

void _paintStrokes(Canvas c, List<List<Offset>> strokes, Color color, double width) {
  final paint = Paint()
    ..color = color
    ..strokeWidth = width
    ..style = PaintingStyle.stroke
    ..strokeCap = StrokeCap.round
    ..strokeJoin = StrokeJoin.round;
  for (final s in strokes) {
    if (s.isEmpty) continue;
    if (s.length == 1) {
      c.drawCircle(s.first, width / 2, Paint()..color = color);
      continue;
    }
    final path = Path()..moveTo(s.first.dx, s.first.dy);
    for (var i = 1; i < s.length - 1; i++) {
      final p = s[i], n = s[i + 1];
      path.quadraticBezierTo(p.dx, p.dy, (p.dx + n.dx) / 2, (p.dy + n.dy) / 2);
    }
    path.lineTo(s.last.dx, s.last.dy);
    c.drawPath(path, paint);
  }
}

class _StrokesPainter extends CustomPainter {
  _StrokesPainter(this.strokes, this.color, this.width, this.version);
  final List<List<Offset>> strokes;
  final Color color;
  final double width;
  final int version;

  @override
  void paint(Canvas canvas, Size size) {
    // Baseline guide
    canvas.drawLine(
      Offset(size.width * 0.08, size.height * 0.72),
      Offset(size.width * 0.92, size.height * 0.72),
      Paint()
        ..color = Colors.black12
        ..strokeWidth = 1.5,
    );
    _paintStrokes(canvas, strokes, color, width);
  }

  @override
  bool shouldRepaint(covariant _StrokesPainter old) =>
      old.version != version || old.color != color || old.width != width || old.strokes.length != strokes.length;
}

/// Lifts a signature off a photo: the paper (and its shadows) is measured
/// locally and becomes transparent, each pixel's opacity is how much darker
/// than the paper it is, and its colour is the pen's real colour recovered
/// from under the paper tint (or [ink] when recolouring). Cropped to the ink.
(Uint8List, int, int) _extractSignature((Uint8List, int, int, double, int?) a) {
  final (src, w, h, sensitivity, ink) = a;
  // paper colour per block: the brightest part of each 24 px block, smoothed
  const bs = 24;
  final gw = (w + bs - 1) ~/ bs, gh = (h + bs - 1) ~/ bs;
  final bg = Float32List(gw * gh * 3);
  double lumAt(int i) => (src[i] * 299 + src[i + 1] * 587 + src[i + 2] * 114) / 1000;
  for (var gy = 0; gy < gh; gy++) {
    for (var gx = 0; gx < gw; gx++) {
      final ls = <double>[];
      for (var y = gy * bs; y < math.min(h, (gy + 1) * bs); y += 2) {
        for (var x = gx * bs; x < math.min(w, (gx + 1) * bs); x += 2) {
          ls.add(lumAt((y * w + x) * 4));
        }
      }
      if (ls.isEmpty) continue;
      ls.sort();
      final cut = ls[(ls.length * .7).floor().clamp(0, ls.length - 1)];
      double r = 0, g = 0, b = 0;
      var n = 0;
      for (var y = gy * bs; y < math.min(h, (gy + 1) * bs); y += 2) {
        for (var x = gx * bs; x < math.min(w, (gx + 1) * bs); x += 2) {
          final i = (y * w + x) * 4;
          if (lumAt(i) >= cut) {
            r += src[i];
            g += src[i + 1];
            b += src[i + 2];
            n++;
          }
        }
      }
      n = math.max(1, n);
      final j = (gy * gw + gx) * 3;
      bg[j] = r / n;
      bg[j + 1] = g / n;
      bg[j + 2] = b / n;
    }
  }
  (double, double, double) paper(int x, int y) {
    final fx = ((x + .5) / bs - .5).clamp(0.0, gw - 1.0), fy = ((y + .5) / bs - .5).clamp(0.0, gh - 1.0);
    final x0 = fx.floor(), y0 = fy.floor(), x1 = math.min(gw - 1, x0 + 1), y1 = math.min(gh - 1, y0 + 1);
    final ax = fx - x0, ay = fy - y0;
    double c(int gx, int gy, int ch) => bg[(gy * gw + gx) * 3 + ch];
    double m(int ch) =>
        (c(x0, y0, ch) * (1 - ax) + c(x1, y0, ch) * ax) * (1 - ay) + (c(x0, y1, ch) * (1 - ax) + c(x1, y1, ch) * ax) * ay;
    return (m(0), m(1), m(2));
  }

  // darkest ink level (the pen at full strength)
  final darks = <double>[for (var i = 0; i < src.length; i += 16) lumAt(i)]..sort();
  final inkLum = darks[(darks.length * .01).floor()];
  final out = Uint8List(w * h * 4);
  final ir = ink == null ? 0 : (ink >> 16) & 0xFF, ig = ink == null ? 0 : (ink >> 8) & 0xFF, ib = ink == null ? 0 : ink & 0xFF;
  // below this darkness (vs paper) a pixel is paper grain or shadow, not ink
  final floor = 60 - sensitivity * .5; // 10..55
  var l = w, t = h, rr = -1, bb = -1;
  for (var y = 0; y < h; y++) {
    for (var x = 0; x < w; x++) {
      final i = (y * w + x) * 4;
      final (pr, pg, pb) = paper(x, y);
      final pl = pr * .299 + pg * .587 + pb * .114;
      final d = pl - lumAt(i);
      if (d <= floor) continue;
      final range = math.max(30.0, pl - inkLum - floor);
      final alpha = ((d - floor) / range).clamp(0.0, 1.0);
      if (alpha < .04) continue;
      if (ink != null) {
        out[i] = ir;
        out[i + 1] = ig;
        out[i + 2] = ib;
      } else {
        // pixel = paper * (1 - a) + pen * a  ->  pen = (pixel - paper * (1 - a)) / a
        final k = math.max(alpha, .35);
        out[i] = ((src[i] - pr * (1 - k)) / k).clamp(0, 255).round();
        out[i + 1] = ((src[i + 1] - pg * (1 - k)) / k).clamp(0, 255).round();
        out[i + 2] = ((src[i + 2] - pb * (1 - k)) / k).clamp(0, 255).round();
      }
      out[i + 3] = (alpha * 255).round();
      if (alpha > .25) {
        l = math.min(l, x);
        t = math.min(t, y);
        rr = math.max(rr, x);
        bb = math.max(bb, y);
      }
    }
  }
  if (rr < 0) return (out, w, h);
  // crop to the signature with a small margin
  const m = 10;
  l = math.max(0, l - m);
  t = math.max(0, t - m);
  rr = math.min(w - 1, rr + m);
  bb = math.min(h - 1, bb + m);
  final cw = rr - l + 1, ch = bb - t + 1;
  final crop = Uint8List(cw * ch * 4);
  for (var y = 0; y < ch; y++) {
    crop.setRange(y * cw * 4, (y + 1) * cw * 4, out, ((t + y) * w + l) * 4);
  }
  return (crop, cw, ch);
}
