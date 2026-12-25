import 'dart:io';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart' show MethodChannel, MissingPluginException;
import 'package:jpeg_encode/jpeg_encode.dart';
import 'package:material_ui/material_ui.dart';

import 'image_filters.dart';

/// One scanned page and the edits applied to it (non-destructive).
class ScanImage {
  ScanImage(this.path,
      {this.turns = 0, this.crop = const Rect.fromLTWH(0, 0, 1, 1), this.quad, this.filter = ScanFilter.auto});

  String path; // original JPEG from the scanner
  int turns; // quarter turns clockwise
  Rect crop; // 0..1 in the rotated image
  /// Free four-corner crop (TL, TR, BR, BL; 0..1 in the rotated image). When
  /// set it wins over [crop]: the quad is straightened into a rectangle.
  List<Offset>? quad;
  ScanFilter filter;
  int version = 0; // bumps on every edit (cache key)

  /// Adjust panel (tap the chosen filter): 0..100, 50 = unchanged.
  int contrast = 50, brightness = 50, details = 50;
  bool get adjusted => contrast != 50 || brightness != 50 || details != 50;

  /// The whole camera photo this page was cut from (null: [path] is it).
  /// Crop opens it, so a page cut too small can be widened again.
  String? source;

  ScanImage copy() => ScanImage(path, turns: turns, crop: crop, quad: quad == null ? null : [...quad!], filter: filter)
    ..contrast = contrast
    ..brightness = brightness
    ..details = details
    ..source = source;
}

/// Decodes [path] so its longest side is at most [maxSide].
Future<ui.Image> decodeImageFile(String path, {int maxSide = 2400}) async {
  final bytes = await File(path).readAsBytes();
  return decodeImageBytes(bytes, maxSide: maxSide);
}

Future<ui.Image> decodeImageBytes(Uint8List bytes, {int maxSide = 2400}) async {
  final buf = await ui.ImmutableBuffer.fromUint8List(bytes);
  final codec = await PaintingBinding.instance.instantiateImageCodecWithSize(
    buf,
    getTargetSize: (w, h) {
      final s = math.min(1.0, maxSide / math.max(w, h));
      return ui.TargetImageSize(width: math.max(1, (w * s).round()), height: math.max(1, (h * s).round()));
    },
  );
  try {
    return (await codec.getNextFrame()).image;
  } finally {
    codec.dispose();
  }
}

/// Draws [img] rotated by [turns] and cropped to [crop] (0..1 of the rotated image).
Future<ui.Image> transformImage(ui.Image img, int turns, Rect crop) async {
  final t = turns % 4;
  final iw = img.width.toDouble(), ih = img.height.toDouble();
  final rw = t.isOdd ? ih : iw, rh = t.isOdd ? iw : ih;
  final c = Rect.fromLTRB(crop.left * rw, crop.top * rh, crop.right * rw, crop.bottom * rh);
  final ow = math.max(1, c.width.round()), oh = math.max(1, c.height.round());
  final rec = ui.PictureRecorder();
  final canvas = Canvas(rec);
  canvas.translate(-c.left, -c.top);
  switch (t) {
    case 1:
      canvas.translate(rw, 0);
      canvas.rotate(math.pi / 2);
    case 2:
      canvas.translate(rw, rh);
      canvas.rotate(math.pi);
    case 3:
      canvas.translate(0, rh);
      canvas.rotate(3 * math.pi / 2);
  }
  canvas.drawImage(img, Offset.zero, Paint()..filterQuality = FilterQuality.high);
  return rec.endRecording().toImage(ow, oh);
}

Future<Uint8List> imageToRgba(ui.Image img) async =>
    (await img.toByteData(format: ui.ImageByteFormat.rawRgba))!.buffer.asUint8List();

Future<ui.Image> rgbaToImage(Uint8List rgba, int w, int h) async {
  final buf = await ui.ImmutableBuffer.fromUint8List(rgba);
  final desc = ui.ImageDescriptor.raw(buf, width: w, height: h, pixelFormat: ui.PixelFormat.rgba8888);
  final codec = await desc.instantiateCodec();
  try {
    return (await codec.getNextFrame()).image;
  } finally {
    codec.dispose();
    desc.dispose();
    buf.dispose();
  }
}

/// Solves the homography that maps [from] (4 points) onto [to] (4 points).
/// Returns [a, b, c, d, e, f, g, h] for x' = (a x + b y + c) / (g x + h y + 1),
/// y' = (d x + e y + f) / (g x + h y + 1); null when the points are degenerate.
List<double>? homography(List<Offset> from, List<Offset> to) {
  final m = List.generate(8, (_) => List<double>.filled(9, 0));
  for (var i = 0; i < 4; i++) {
    final x = from[i].dx, y = from[i].dy, u = to[i].dx, v = to[i].dy;
    m[2 * i]..setAll(0, [x, y, 1, 0, 0, 0, -u * x, -u * y, u]);
    m[2 * i + 1]..setAll(0, [0, 0, 0, x, y, 1, -v * x, -v * y, v]);
  }
  for (var c = 0; c < 8; c++) {
    var p = c;
    for (var r = c + 1; r < 8; r++) {
      if (m[r][c].abs() > m[p][c].abs()) p = r;
    }
    if (m[p][c].abs() < 1e-12) return null;
    final tmp = m[c];
    m[c] = m[p];
    m[p] = tmp;
    for (var r = 0; r < 8; r++) {
      if (r == c) continue;
      final k = m[r][c] / m[c][c];
      if (k == 0) continue;
      for (var j = c; j < 9; j++) {
        m[r][j] -= k * m[c][j];
      }
    }
  }
  return [for (var i = 0; i < 8; i++) m[i][8] / m[i][i]];
}

/// Straightens the four-corner [quad] (0..1 of [img]) into a rectangle whose
/// size follows the quad's own side lengths.
/// The quad after one more quarter turn clockwise (cw) or counter-clockwise.
/// The corners stay in the order TL, TR, BR, BL of the *turned* picture:
/// every point moves with the picture, so the old BL becomes the new TL
/// (clockwise), and so on. Keeping the old order made a 90° / 270° turn
/// straighten the page back to where it was, so Rotate did nothing.
List<Offset> rotateQuad(List<Offset> q, {required bool cw}) {
  final r = [for (final p in q) cw ? Offset(1 - p.dy, p.dx) : Offset(p.dy, 1 - p.dx)];
  return cw ? [r[3], r[0], r[1], r[2]] : [r[1], r[2], r[3], r[0]];
}

/// Real width ÷ height of the flat page whose corners (pixels, TL TR BR BL)
/// are [p] in a photo of [iw]×[ih]: Zhang & He, "Whiteboard scanning and
/// image enhancement" (2007), with a phone camera's focal length of about
/// 0.75 × the photo's long side and the optical centre in the middle. The
/// far edge of a tilted page looks shorter; averaging the side lengths
/// therefore squashed pages photographed at an angle.
double? perspectiveRatio(List<Offset> p, double iw, double ih) {
  if (p.length != 4 || iw <= 0 || ih <= 0) return null;
  final u0 = iw / 2, v0 = ih / 2;
  List<double> lift(Offset o) => [o.dx - u0, o.dy - v0, 1.0];
  List<double> cross(List<double> a, List<double> b) =>
      [a[1] * b[2] - a[2] * b[1], a[2] * b[0] - a[0] * b[2], a[0] * b[1] - a[1] * b[0]];
  double dot(List<double> a, List<double> b) => a[0] * b[0] + a[1] * b[1] + a[2] * b[2];
  final m1 = lift(p[0]), m2 = lift(p[1]), m4 = lift(p[2]), m3 = lift(p[3]);
  final d2 = dot(cross(m2, m4), m3), d3 = dot(cross(m3, m4), m2);
  if (d2.abs() < 1e-9 || d3.abs() < 1e-9) return null;
  final k2 = dot(cross(m1, m4), m3) / d2, k3 = dot(cross(m1, m4), m2) / d3;
  if (!k2.isFinite || !k3.isFinite || k2 <= 0 || k3 <= 0) return null;
  final n2 = [for (var i = 0; i < 3; i++) k2 * m2[i] - m1[i]];
  final n3 = [for (var i = 0; i < 3; i++) k3 * m3[i] - m1[i]];
  final f = 0.75 * math.max(iw, ih);
  final f2 = f * f;
  final w2 = (n2[0] * n2[0] + n2[1] * n2[1]) / f2 + n2[2] * n2[2];
  final h2 = (n3[0] * n3[0] + n3[1] * n3[1]) / f2 + n3[2] * n3[2];
  if (w2 <= 0 || h2 <= 0) return null;
  final r = math.sqrt(w2 / h2);
  return r.isFinite && r > 0 ? r : null;
}

/// A4, Letter, ID card, Legal (portrait height ÷ width).
const _paperRatios = [1.41421, 1.29412, 1.58577, 1.64706];

/// Pixel size of the straightened page: true proportions (snapped to a
/// standard paper within 2 %), area of the longest sides.
Size straightenedSize(List<Offset> p, double iw, double ih) {
  final w = math.max(math.max((p[1] - p[0]).distance, (p[2] - p[3]).distance), 8.0);
  final h = math.max(math.max((p[3] - p[0]).distance, (p[2] - p[1]).distance), 8.0);
  final naive = w / h;
  final est = perspectiveRatio(p, iw, ih);
  // A strong tilt (40°) makes the averaged shape 1.5× off; beyond 1.6× the
  // corners are more likely wrong than the shape.
  if (est == null) return Size(w, h);
  var r = est.clamp(naive / 1.6, naive * 1.6).toDouble();
  for (final s in _paperRatios) {
    for (final c in [s, 1 / s]) {
      if ((r / c - 1).abs() <= 0.02) {
        r = c;
        break;
      }
    }
  }
  final area = w * h;
  return Size(math.sqrt(area * r), math.sqrt(area / r));
}

Future<ui.Image> warpQuad(ui.Image img, List<Offset> quad, {int maxSide = 1 << 30}) async {
  final iw = img.width.toDouble(), ih = img.height.toDouble();
  final p = [for (final q in quad) Offset(q.dx * iw, q.dy * ih)];
  var size = straightenedSize(p, iw, ih);
  final long = math.max(size.width, size.height);
  if (long > maxSide) size = size * (maxSide / long);
  final ow = math.max(8, size.width.round()), oh = math.max(8, size.height.round());
  final hm = homography(p, [Offset.zero, Offset(ow.toDouble(), 0), Offset(ow.toDouble(), oh.toDouble()), Offset(0, oh.toDouble())]);
  final rec = ui.PictureRecorder();
  final canvas = Canvas(rec);
  canvas.drawRect(Rect.fromLTWH(0, 0, ow.toDouble(), oh.toDouble()), Paint()..color = Colors.white);
  if (hm != null) {
    final [a, b, c, d, e, f, g, hh] = hm;
    // 3x3 projective matrix embedded in a column-major 4x4
    canvas.transform(Float64List.fromList([a, d, 0, g, b, e, 0, hh, 0, 0, 1, 0, c, f, 0, 1]));
    canvas.drawImage(img, Offset.zero, Paint()..filterQuality = FilterQuality.high);
  }
  return rec.endRecording().toImage(ow, oh);
}

/// [img] turned by [rad] (clockwise) about its centre on a white sheet of the
/// same size.
Future<ui.Image> _rotateAbout(ui.Image img, double rad) async {
  final w = img.width.toDouble(), h = img.height.toDouble();
  final rec = ui.PictureRecorder();
  final canvas = Canvas(rec);
  canvas.drawRect(Rect.fromLTWH(0, 0, w, h), Paint()..color = Colors.white);
  canvas.translate(w / 2, h / 2);
  canvas.rotate(rad);
  canvas.translate(-w / 2, -h / 2);
  canvas.drawImage(img, Offset.zero, Paint()..filterQuality = FilterQuality.high);
  return rec.endRecording().toImage(img.width, img.height);
}

/// How far the text lines of a page still run off level, in degrees
/// (positive: they run down to the right), or null when the page is level
/// enough (under 0.5°), has no clear text lines, or is tilted beyond 6°.
/// Projection profile: the angle at which the dark pixels pile up into the
/// sharpest rows. A level page is left alone (CamScanner's own output
/// measures 0.0–0.35°, the uncorrected import 1.7–2.0°).
double? estimateSkew((Uint8List, int, int) a) {
  final (rgba, w, h) = a;
  final f = math.max(1, w ~/ 520);
  final gw = w ~/ f, gh = h ~/ f;
  if (gw < 60 || gh < 60) return null;
  final gray = Uint8List(gw * gh);
  for (var y = 0; y < gh; y++) {
    for (var x = 0; x < gw; x++) {
      var sum = 0;
      for (var dy = 0; dy < f; dy++) {
        final row = ((y * f + dy) * w + x * f) * 4;
        for (var dx = 0; dx < f; dx++) {
          final o = row + dx * 4;
          sum += (rgba[o] * 77 + rgba[o + 1] * 150 + rgba[o + 2] * 29) >> 8;
        }
      }
      gray[y * gw + x] = sum ~/ (f * f);
    }
  }
  // local mean over a 15x15 window (integral image)
  final iw = gw + 1;
  final integral = Int32List(iw * (gh + 1));
  for (var y = 0; y < gh; y++) {
    var run = 0;
    for (var x = 0; x < gw; x++) {
      run += gray[y * gw + x];
      integral[(y + 1) * iw + x + 1] = integral[y * iw + x + 1] + run;
    }
  }
  const r = 7;
  final xs = <int>[], ys = <int>[];
  for (var y = 0; y < gh; y++) {
    final y0 = math.max(0, y - r), y1 = math.min(gh, y + r + 1);
    for (var x = 0; x < gw; x++) {
      final x0 = math.max(0, x - r), x1 = math.min(gw, x + r + 1);
      final sum = integral[y1 * iw + x1] - integral[y0 * iw + x1] - integral[y1 * iw + x0] + integral[y0 * iw + x0];
      final mean = sum / ((x1 - x0) * (y1 - y0));
      if (gray[y * gw + x] < mean - 18) {
        xs.add(x);
        ys.add(y);
      }
    }
  }
  if (xs.length < 400) return null;
  final cx = gw / 2, cy = gh / 2;
  final bins = math.sqrt(gw * gw + gh * gh).ceil() + 4;
  double score(double deg) {
    final rad = deg * math.pi / 180, c = math.cos(rad), s = math.sin(rad);
    final hist = List<int>.filled(bins, 0);
    for (var i = 0; i < xs.length; i++) {
      final yp = ((ys[i] - cy) * c - (xs[i] - cx) * s + bins / 2).floor();
      if (yp >= 0 && yp < bins) hist[yp]++;
    }
    var sum = 0.0;
    for (final v in hist) {
      sum += v * v;
    }
    return sum;
  }

  const span = 6.0;
  final coarse = <double>[for (var a = -span; a <= span + 1e-9; a += .25) a];
  final cs = [for (final a in coarse) score(a)];
  var best = 0;
  for (var i = 1; i < cs.length; i++) {
    if (cs[i] > cs[best]) best = i;
  }
  if (best == 0 || best == cs.length - 1) return null; // tilted beyond the search range: not a text page
  var angle = coarse[best], top = cs[best];
  for (var a = coarse[best] - .25; a <= coarse[best] + .25 + 1e-9; a += .05) {
    final sc = score(a);
    if (sc > top) {
      top = sc;
      angle = a;
    }
  }
  final sorted = [...cs]..sort();
  final median = sorted[sorted.length ~/ 2];
  // a clear peak, and clearly sharper than the page as it is now
  if (top / median < 1.3 || top / score(0) < 1.10) return null;
  return angle.abs() < 0.5 ? null : angle;
}

/// Fully processed page (rotate, crop, filter) as RGBA.
Future<(Uint8List, int, int)> renderScan(ScanImage s,
    {int maxSide = 2400, ScanFilter? filter, bool adjust = true, bool straighten = true}) async {
  final q = s.quad;
  // The page is only part of the photo: read the photo bigger so the
  // straightened page itself gets the full resolution (sharper text).
  var decodeSide = maxSide;
  if (q != null && q.length == 4) {
    final xs = q.map((o) => o.dx), ys = q.map((o) => o.dy);
    final span = math.max(xs.reduce(math.max) - xs.reduce(math.min), ys.reduce(math.max) - ys.reduce(math.min));
    decodeSide = math.min(4096, (maxSide / span.clamp(0.4, 1.0)).round());
  }
  final src = await decodeImageFile(s.path, maxSide: decodeSide);
  var t = await transformImage(src, s.turns, q != null ? const Rect.fromLTWH(0, 0, 1, 1) : s.crop);
  src.dispose();
  if (q != null && q.length == 4) {
    final warped = await warpQuad(t, q, maxSide: maxSide);
    t.dispose();
    t = warped;
  }
  var rgba = await imageToRgba(t);
  // CamScanner turns a page whose text still runs a degree or two off level
  // (the four corners are never exact) until it is straight.
  if (straighten && maxSide >= 900) {
    final tilt = await compute(estimateSkew, (rgba, t.width, t.height));
    if (tilt != null) {
      final turned = await _rotateAbout(t, -tilt * math.pi / 180);
      t.dispose();
      t = turned;
      rgba = await imageToRgba(t);
    }
  }
  final w = t.width, h = t.height;
  t.dispose();
  final f = filter ?? s.filter;
  final filtered = f == ScanFilter.original ? rgba : await compute(applyScanFilter, (rgba, w, h, f.index));
  if (!adjust || !s.adjusted) return (filtered, w, h);
  return (await compute(applyScanAdjust, (filtered, w, h, s.contrast, s.brightness, s.details)), w, h);
}

Future<ui.Image> renderScanImage(ScanImage s,
    {int maxSide = 1400, ScanFilter? filter, bool adjust = true, bool straighten = true}) async {
  final (rgba, w, h) = await renderScan(s, maxSide: maxSide, filter: filter, adjust: adjust, straighten: straighten);
  return rgbaToImage(rgba, w, h);
}

Uint8List _jpeg((Uint8List, int, int, int) a) {
  final (rgba, w, h, q) = a;
  return JpegEncoder().compress(rgba, w, h, q);
}

const _codec = MethodChannel('doclens/methods');
bool _nativeJpeg = true;

/// JPEG of an RGBA buffer: Android's own encoder (libjpeg-turbo, many times
/// faster), the Dart encoder in an isolate as fallback.
Future<Uint8List> rgbaToJpeg(Uint8List rgba, int w, int h, int quality) async {
  if (_nativeJpeg && Platform.isAndroid) {
    try {
      final r = await _codec.invokeMethod<Uint8List>(
          'nativeRgbaJpeg', {'rgba': rgba, 'width': w, 'height': h, 'quality': quality});
      if (r != null && r.isNotEmpty) return r;
    } on MissingPluginException {
      _nativeJpeg = false;
    } catch (_) {
      // fall through to Dart
    }
  }
  return compute(_jpeg, (rgba, w, h, quality));
}

Future<Uint8List> imageToJpeg(ui.Image img, int quality) async {
  final rgba = await imageToRgba(img);
  return rgbaToJpeg(rgba, img.width, img.height, quality);
}
