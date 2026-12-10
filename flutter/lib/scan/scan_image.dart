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
      {this.turns = 0, this.crop = const Rect.fromLTWH(0, 0, 1, 1), this.quad, this.filter = ScanFilter.magic});

  String path; // original JPEG from the scanner
  int turns; // quarter turns clockwise
  Rect crop; // 0..1 in the rotated image
  /// Free four-corner crop (TL, TR, BR, BL; 0..1 in the rotated image). When
  /// set it wins over [crop]: the quad is straightened into a rectangle.
  List<Offset>? quad;
  ScanFilter filter;
  int version = 0; // bumps on every edit (cache key)

  ScanImage copy() =>
      ScanImage(path, turns: turns, crop: crop, quad: quad == null ? null : [...quad!], filter: filter);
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
List<Offset> rotateQuad(List<Offset> q, {required bool cw}) => [
      for (final p in q) cw ? Offset(1 - p.dy, p.dx) : Offset(p.dy, 1 - p.dx),
    ];

Future<ui.Image> warpQuad(ui.Image img, List<Offset> quad) async {
  final iw = img.width.toDouble(), ih = img.height.toDouble();
  final p = [for (final q in quad) Offset(q.dx * iw, q.dy * ih)];
  final w = math.max(((p[1] - p[0]).distance + (p[2] - p[3]).distance) / 2, 8.0);
  final h = math.max(((p[3] - p[0]).distance + (p[2] - p[1]).distance) / 2, 8.0);
  final ow = w.round(), oh = h.round();
  final hm = homography(p, [Offset.zero, Offset(ow.toDouble(), 0), Offset(ow.toDouble(), oh.toDouble()), Offset(0, oh.toDouble())]);
  final rec = ui.PictureRecorder();
  final canvas = Canvas(rec);
  if (hm != null) {
    final [a, b, c, d, e, f, g, hh] = hm;
    // 3x3 projective matrix embedded in a column-major 4x4
    canvas.transform(Float64List.fromList([a, d, 0, g, b, e, 0, hh, 0, 0, 1, 0, c, f, 0, 1]));
    canvas.drawImage(img, Offset.zero, Paint()..filterQuality = FilterQuality.high);
  }
  return rec.endRecording().toImage(ow, oh);
}

/// Fully processed page (rotate, crop, filter) as RGBA.
Future<(Uint8List, int, int)> renderScan(ScanImage s, {int maxSide = 2400, ScanFilter? filter}) async {
  final src = await decodeImageFile(s.path, maxSide: maxSide);
  var t = await transformImage(src, s.turns, s.quad != null ? const Rect.fromLTWH(0, 0, 1, 1) : s.crop);
  src.dispose();
  final q = s.quad;
  if (q != null && q.length == 4) {
    final warped = await warpQuad(t, q);
    t.dispose();
    t = warped;
  }
  final rgba = await imageToRgba(t);
  final w = t.width, h = t.height;
  t.dispose();
  final f = filter ?? s.filter;
  if (f == ScanFilter.original) return (rgba, w, h);
  return (await compute(applyScanFilter, (rgba, w, h, f.index)), w, h);
}

Future<ui.Image> renderScanImage(ScanImage s, {int maxSide = 1400, ScanFilter? filter}) async {
  final (rgba, w, h) = await renderScan(s, maxSide: maxSide, filter: filter);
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
