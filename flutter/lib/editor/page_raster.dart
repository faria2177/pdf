import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/painting.dart';
import 'package:pdfrx/pdfrx.dart';

/// One PDF page as an editable picture, for Edit Text and Smart Erase.
///
/// Edits change pixels only: ink is replaced by the paper colour measured
/// around it ("remove text and keep the background"), new text is drawn in
/// the old text's size and colour. Every edit is a patch (the rectangle's
/// pixels before and after), so undo/redo is cheap. On save only the changed
/// pixels go onto the PDF page as a transparent overlay, the rest of the page
/// stays as it was (vector text, images, links).
class PageRaster {
  PageRaster(this.w, this.h, this.px) : original = Uint8List.fromList(px) {
    _buildBackground();
  }

  final int w, h;
  final Uint8List px; // RGBA
  final Uint8List original;

  final List<_Patch> _undo = [];
  final List<_Patch> _redo = [];

  /// Edited areas that dropped off the undo list (still part of the result).
  final List<_PatchRect> _baked = [];

  bool get canUndo => _undo.isNotEmpty;
  bool get canRedo => _redo.isNotEmpty;
  bool get changed {
    if (_undo.isNotEmpty || _baked.isNotEmpty) return true;
    for (var i = 0; i < px.length; i += 4) {
      if (px[i] != original[i] || px[i + 1] != original[i + 1] || px[i + 2] != original[i + 2]) return true;
    }
    return false;
  }

  /// Number of edits ever committed (grows by one per edit).
  int edits = 0;

  /// Renders [page] with its longest side at [longSide] px.
  static Future<PageRaster> render(PdfPage page, {int longSide = 2400}) async {
    final s = longSide / math.max(page.width, page.height);
    final w = (page.width * s).round(), h = (page.height * s).round();
    final img = await page.render(
        width: w, height: h, fullWidth: w.toDouble(), fullHeight: h.toDouble(), backgroundColor: 0xFFFFFFFF);
    if (img == null) throw Exception('Could not render page ${page.pageNumber}');
    try {
      final ui.Image im = await img.createImage();
      final data = await im.toByteData(format: ui.ImageByteFormat.rawRgba);
      im.dispose();
      return PageRaster(w, h, data!.buffer.asUint8List());
    } finally {
      img.dispose();
    }
  }

  // ------------------------------------------------------------ paper colour

  static const _block = 16;
  late int _gw, _gh;
  late Float32List _bg; // gw*gh*3

  /// The paper colour per 16×16 block: the average of the brightest pixels,
  /// spread from neighbours where a block is all ink.
  void _buildBackground() {
    _gw = (w + _block - 1) ~/ _block;
    _gh = (h + _block - 1) ~/ _block;
    _bg = Float32List(_gw * _gh * 3);
    final lum = Float32List(_gw * _gh);
    final hist = List<int>.filled(256, 0);
    for (var gy = 0; gy < _gh; gy++) {
      for (var gx = 0; gx < _gw; gx++) {
        hist.fillRange(0, 256, 0);
        var n = 0;
        final x1 = math.min(w, (gx + 1) * _block), y1 = math.min(h, (gy + 1) * _block);
        for (var y = gy * _block; y < y1; y++) {
          for (var x = gx * _block; x < x1; x++) {
            final i = (y * w + x) * 4;
            hist[(px[i] * 77 + px[i + 1] * 150 + px[i + 2] * 29) >> 8]++;
            n++;
          }
        }
        var acc = 0, cut = 255;
        while (cut > 0 && (acc += hist[cut]) < n * .25) {
          cut--;
        }
        double r = 0, g = 0, b = 0;
        var k = 0;
        for (var y = gy * _block; y < y1; y++) {
          for (var x = gx * _block; x < x1; x++) {
            final i = (y * w + x) * 4;
            if (((px[i] * 77 + px[i + 1] * 150 + px[i + 2] * 29) >> 8) >= cut) {
              r += px[i];
              g += px[i + 1];
              b += px[i + 2];
              k++;
            }
          }
        }
        final j = gy * _gw + gx;
        k = math.max(k, 1);
        _bg[j * 3] = r / k;
        _bg[j * 3 + 1] = g / k;
        _bg[j * 3 + 2] = b / k;
        lum[j] = (r * .3 + g * .59 + b * .11) / k;
      }
    }
    // A block that is mostly ink (a bold heading) takes its brightest neighbour.
    final copy = Float32List.fromList(_bg);
    for (var gy = 0; gy < _gh; gy++) {
      for (var gx = 0; gx < _gw; gx++) {
        var best = gy * _gw + gx;
        for (var dy = -1; dy <= 1; dy++) {
          for (var dx = -1; dx <= 1; dx++) {
            final x = gx + dx, y = gy + dy;
            if (x < 0 || y < 0 || x >= _gw || y >= _gh) continue;
            if (lum[y * _gw + x] > lum[best] + 25) best = y * _gw + x;
          }
        }
        final j = gy * _gw + gx;
        _bg[j * 3] = copy[best * 3];
        _bg[j * 3 + 1] = copy[best * 3 + 1];
        _bg[j * 3 + 2] = copy[best * 3 + 2];
      }
    }
  }

  /// Paper colour at pixel (x, y), smoothly interpolated.
  (double, double, double) paperAt(int x, int y) {
    final fx = ((x + .5) / _block - .5).clamp(0.0, _gw - 1.0), fy = ((y + .5) / _block - .5).clamp(0.0, _gh - 1.0);
    final x0 = fx.floor(), y0 = fy.floor();
    final x1 = math.min(x0 + 1, _gw - 1), y1 = math.min(y0 + 1, _gh - 1);
    final ax = fx - x0, ay = fy - y0;
    double c(int gx, int gy, int ch) => _bg[(gy * _gw + gx) * 3 + ch];
    double mix(int ch) =>
        (c(x0, y0, ch) * (1 - ax) + c(x1, y0, ch) * ax) * (1 - ay) + (c(x0, y1, ch) * (1 - ax) + c(x1, y1, ch) * ax) * ay;
    return (mix(0), mix(1), mix(2));
  }

  // ------------------------------------------------------------ patches

  _Patch _begin(Rect r) {
    final rr = _clip(r);
    final before = Uint8List(rr.width * rr.height * 4);
    for (var y = 0; y < rr.height; y++) {
      final src = ((rr.top + y) * w + rr.left) * 4;
      before.setRange(y * rr.width * 4, (y + 1) * rr.width * 4, px, src);
    }
    return _Patch(rr, before);
  }

  void _commit(_Patch p) {
    final rr = p.rect;
    final after = Uint8List(rr.width * rr.height * 4);
    for (var y = 0; y < rr.height; y++) {
      after.setRange(y * rr.width * 4, (y + 1) * rr.width * 4, px, ((rr.top + y) * w + rr.left) * 4);
    }
    p.after = after;
    edits++;
    _undo.add(p);
    _redo.clear();
    // at most 40 steps and ~120 MB of undo data per page
    var bytes = 0;
    for (final q in _undo) {
      bytes += q.before.length * 2;
    }
    while (_undo.length > 1 && (_undo.length > 40 || bytes > 120 * 1024 * 1024)) {
      final old = _undo.removeAt(0);
      bytes -= old.before.length * 2;
      if (old.area) _baked.add(old.rect);
    }
  }

  void _put(_PatchRect rr, Uint8List data) {
    for (var y = 0; y < rr.height; y++) {
      px.setRange(((rr.top + y) * w + rr.left) * 4, ((rr.top + y) * w + rr.left + rr.width) * 4, data, y * rr.width * 4);
    }
  }

  bool undo() {
    if (_undo.isEmpty) return false;
    final p = _undo.removeLast();
    _put(p.rect, p.before);
    _redo.add(p);
    return true;
  }

  bool redo() {
    if (_redo.isEmpty) return false;
    final p = _redo.removeLast();
    _put(p.rect, p.after!);
    _undo.add(p);
    return true;
  }

  _PatchRect _clip(Rect r) {
    final l = r.left.floor().clamp(0, w), t = r.top.floor().clamp(0, h);
    final rt = r.right.ceil().clamp(0, w), b = r.bottom.ceil().clamp(0, h);
    return _PatchRect(l, t, math.max(0, rt - l), math.max(0, b - t));
  }

  // ------------------------------------------------------------ edits

  bool _grouping = false;

  /// Runs several edits inside [area] as one undo step.
  void group(Rect area, void Function() body) {
    final p = _begin(area);
    _grouping = true;
    try {
      body();
    } finally {
      _grouping = false;
    }
    _commit(p);
  }

  /// Blends [alpha] (one byte 0..255 per pixel, [aw] wide) in [color] at (x, y).
  void blendAlpha(int x, int y, int aw, int ah, Uint8List alpha, Color color) {
    final cr = (color.r * 255).round(), cg = (color.g * 255).round(), cb = (color.b * 255).round();
    for (var j = 0; j < ah; j++) {
      final gy = y + j;
      if (gy < 0 || gy >= h) continue;
      for (var i = 0; i < aw; i++) {
        final a = alpha[j * aw + i];
        if (a == 0) continue;
        final gx = x + i;
        if (gx < 0 || gx >= w) continue;
        final o = (gy * w + gx) * 4;
        px[o] = (px[o] + (cr - px[o]) * a ~/ 255).clamp(0, 255);
        px[o + 1] = (px[o + 1] + (cg - px[o + 1]) * a ~/ 255).clamp(0, 255);
        px[o + 2] = (px[o + 2] + (cb - px[o + 2]) * a ~/ 255).clamp(0, 255);
      }
    }
  }

  /// Removes ink (text, lines, marks) inside [r] — optionally only where
  /// [mask] (rect-sized, 1 = brush) is set — and keeps the paper's own tone.
  /// Returns the number of pixels changed.
  int eraseInk(Rect r, {Uint8List? mask, int threshold = 26}) {
    final p = _grouping ? null : _begin(r.inflate(2));
    final (rr, fill, n) = _inkFill(r, mask, threshold);
    if (n > 0) _inpaint(rr, fill);
    if (n > 0 && p != null) _commit(p);
    return n;
  }

  /// The pixels [eraseInk] replaces: ink (darker than the paper by more than
  /// [threshold]) inside [r] / the brush [mask], grown by 1 px so anti-aliased
  /// edges go too. Returns the area, the mask over it and the pixel count.
  (_PatchRect, Uint8List, int) _inkFill(Rect r, Uint8List? mask, int threshold) {
    final rr = _clip(r.inflate(2));
    final W = rr.width, H = rr.height;
    final ink = Uint8List(W * H);
    for (var y = 0; y < H; y++) {
      for (var x = 0; x < W; x++) {
        if (mask != null && !_maskAt(mask, r, rr, x, y)) continue;
        final gx = rr.left + x, gy = rr.top + y;
        final i = (gy * w + gx) * 4;
        final l = (px[i] * 77 + px[i + 1] * 150 + px[i + 2] * 29) >> 8;
        final (pr, pg, pb) = paperAt(gx, gy);
        if (l < pr * .3 + pg * .59 + pb * .11 - threshold) ink[y * W + x] = 1;
      }
    }
    final fill = Uint8List(W * H);
    var n = 0;
    for (var y = 0; y < H; y++) {
      for (var x = 0; x < W; x++) {
        var hit = false;
        for (var dy = -1; dy <= 1 && !hit; dy++) {
          for (var dx = -1; dx <= 1; dx++) {
            final xx = x + dx, yy = y + dy;
            if (xx < 0 || yy < 0 || xx >= W || yy >= H) continue;
            if (ink[yy * W + xx] == 1) {
              hit = true;
              break;
            }
          }
        }
        if (!hit) continue;
        if (mask != null && !_maskAt(mask, r, rr, x, y)) continue;
        fill[y * W + x] = 1;
        n++;
      }
    }
    return (rr, fill, n);
  }

  /// True when the pixels just around [fill] are one even colour.
  bool _flatAround(_PatchRect rr, Uint8List fill) {
    final W = rr.width, H = rr.height;
    double s0 = 0, s1 = 0, s2 = 0, q0 = 0, q1 = 0, q2 = 0;
    var n = 0;
    for (var y = 0; y < H; y++) {
      for (var x = 0; x < W; x++) {
        if (fill[y * W + x] == 1) continue;
        var near = false;
        for (var dy = -2; dy <= 2 && !near; dy++) {
          for (var dx = -2; dx <= 2; dx++) {
            final xx = x + dx, yy = y + dy;
            if (xx >= 0 && yy >= 0 && xx < W && yy < H && fill[yy * W + xx] == 1) {
              near = true;
              break;
            }
          }
        }
        if (!near) continue;
        final i = ((rr.top + y) * w + rr.left + x) * 4;
        s0 += px[i];
        s1 += px[i + 1];
        s2 += px[i + 2];
        q0 += px[i] * px[i];
        q1 += px[i + 1] * px[i + 1];
        q2 += px[i + 2] * px[i + 2];
        n++;
      }
    }
    if (n < 20) return false;
    double sd(double s, double q) => math.sqrt(math.max(0, q / n - (s / n) * (s / n)));
    return sd(s0, q0) < 9 && sd(s1, q1) < 9 && sd(s2, q2) < 9;
  }

  (_PatchRect, Uint8List, int) _wholeFill(Rect r, Uint8List? mask) {
    final rr = _clip(r);
    final fill = Uint8List(rr.width * rr.height);
    var n = 0;
    for (var y = 0; y < rr.height; y++) {
      for (var x = 0; x < rr.width; x++) {
        if (mask != null && !_maskAt(mask, r, rr, x, y)) continue;
        fill[y * rr.width + x] = 1;
        n++;
      }
    }
    return (rr, fill, n);
  }

  /// Erases with the AI model ([model] fills one 512 x 512 tile): the ink in
  /// [r] / [mask] — or everything there when [whole] — is replaced with what
  /// the model paints from the surroundings (pictures, patterns, shading).
  /// The tile is cut around the spot with room for context. One undo step.
  Future<int> eraseAi(Rect r, Future<Uint8List> Function(Uint8List rgb, Uint8List mask) model,
      {Uint8List? mask, int threshold = 26, bool whole = false}) async {
    final (rr, fill, n) = whole ? _wholeFill(r, mask) : _inkFill(r, mask, threshold);
    if (n == 0) return 0;
    if (_flatAround(rr, fill)) {
      // plain paper or a flat colour around the spot: the classic fill is exact
      // there (the model can leave faint ghosts of the letters on flat areas)
      final p = _grouping ? null : _begin(Rect.fromLTWH(rr.left.toDouble(), rr.top.toDouble(), rr.width.toDouble(), rr.height.toDouble()));
      _inpaint(rr, fill);
      if (p != null) _commit(p);
      return n;
    }
    // bounds of what is filled
    var bx0 = rr.width, by0 = rr.height, bx1 = -1, by1 = -1;
    for (var y = 0; y < rr.height; y++) {
      for (var x = 0; x < rr.width; x++) {
        if (fill[y * rr.width + x] == 0) continue;
        bx0 = math.min(bx0, x);
        bx1 = math.max(bx1, x);
        by0 = math.min(by0, y);
        by1 = math.max(by1, y);
      }
    }
    bx0 += rr.left;
    bx1 += rr.left;
    by0 += rr.top;
    by1 += rr.top;
    // a tile around it, about twice its size (context for the model)
    final side = math.max(192, (math.max(bx1 - bx0, by1 - by0) * 2.2).round());
    final cw = math.min(side, w), ch = math.min(side, h);
    final cx0 = ((bx0 + bx1) ~/ 2 - cw ~/ 2).clamp(0, w - cw), cy0 = ((by0 + by1) ~/ 2 - ch ~/ 2).clamp(0, h - ch);
    const t = 512;
    final rgb = Uint8List(t * t * 3);
    for (var y = 0; y < t; y++) {
      final sy = ((y + .5) * ch / t - .5).clamp(0.0, ch - 1.0);
      final y0 = sy.floor(), y1 = math.min(ch - 1, y0 + 1);
      final fy = sy - y0;
      for (var x = 0; x < t; x++) {
        final sx = ((x + .5) * cw / t - .5).clamp(0.0, cw - 1.0);
        final x0 = sx.floor(), x1 = math.min(cw - 1, x0 + 1);
        final fx = sx - x0;
        for (var c = 0; c < 3; c++) {
          double v(int xx, int yy) => px[((cy0 + yy) * w + cx0 + xx) * 4 + c].toDouble();
          final val = (v(x0, y0) * (1 - fx) + v(x1, y0) * fx) * (1 - fy) + (v(x0, y1) * (1 - fx) + v(x1, y1) * fx) * fy;
          rgb[(y * t + x) * 3 + c] = val.round();
        }
      }
    }
    // mask on the tile: any filled pixel marks its tile pixel, then grown 3 px
    final m0 = Uint8List(t * t);
    for (var y = 0; y < rr.height; y++) {
      for (var x = 0; x < rr.width; x++) {
        if (fill[y * rr.width + x] == 0) continue;
        final gx = rr.left + x - cx0, gy = rr.top + y - cy0;
        if (gx < 0 || gy < 0 || gx >= cw || gy >= ch) continue;
        m0[(gy * t ~/ ch) * t + gx * t ~/ cw] = 1;
      }
    }
    final m = Uint8List(t * t);
    for (var y = 0; y < t; y++) {
      for (var x = 0; x < t; x++) {
        var on = false;
        for (var dy = -3; dy <= 3 && !on; dy++) {
          final yy = y + dy;
          if (yy < 0 || yy >= t) continue;
          for (var dx = -3; dx <= 3; dx++) {
            final xx = x + dx;
            if (xx >= 0 && xx < t && m0[yy * t + xx] == 1) {
              on = true;
              break;
            }
          }
        }
        if (on) m[y * t + x] = 1;
      }
    }
    final out = await model(rgb, m);
    final p = _grouping ? null : _begin(Rect.fromLTWH(cx0.toDouble(), cy0.toDouble(), cw.toDouble(), ch.toDouble()));
    // paint the filled pixels (grown 1 px) from the model's tile
    for (var y = 0; y < rr.height; y++) {
      for (var x = 0; x < rr.width; x++) {
        var on = false;
        for (var dy = -1; dy <= 1 && !on; dy++) {
          for (var dx = -1; dx <= 1; dx++) {
            final xx = x + dx, yy = y + dy;
            if (xx >= 0 && yy >= 0 && xx < rr.width && yy < rr.height && fill[yy * rr.width + xx] == 1) {
              on = true;
              break;
            }
          }
        }
        if (!on) continue;
        final gx = rr.left + x, gy = rr.top + y;
        final lx = gx - cx0, ly = gy - cy0;
        if (lx < 0 || ly < 0 || lx >= cw || ly >= ch) continue;
        final u = ((lx + .5) * t / cw - .5).clamp(0.0, t - 1.0), v = ((ly + .5) * t / ch - .5).clamp(0.0, t - 1.0);
        final u0 = u.floor(), v0 = v.floor(), u1 = math.min(t - 1, u0 + 1), v1 = math.min(t - 1, v0 + 1);
        final fu = u - u0, fv = v - v0;
        final i = (gy * w + gx) * 4;
        // the rim pixel (not filled itself) is blended half-way, so no seam shows
        final rim = fill[y * rr.width + x] == 0;
        for (var c = 0; c < 3; c++) {
          double o(int a, int b) => out[(b * t + a) * 3 + c].toDouble();
          final val = (o(u0, v0) * (1 - fu) + o(u1, v0) * fu) * (1 - fv) + (o(u0, v1) * (1 - fu) + o(u1, v1) * fu) * fv;
          px[i + c] = (rim ? (px[i + c] + val) / 2 : val).round().clamp(0, 255);
        }
      }
    }
    if (p != null) _commit(p);
    return n;
  }

  /// Fills the [fill] pixels of [rr] from their surroundings, outside in (each
  /// pixel takes the average of the neighbours already known), so a coloured
  /// box, a shaded table cell or a line crossing the text continues through the
  /// erased spot. On plain paper the measured paper colour is used, which keeps
  /// the area clean.
  void _inpaint(_PatchRect rr, Uint8List fill) {
    final W = rr.width, H = rr.height;
    final state = Uint8List.fromList(fill); // 1 = still to fill, 2 = queued
    final queue = <int>[];
    bool known(int x, int y) => x >= 0 && y >= 0 && x < W && y < H && state[y * W + x] == 0;
    for (var y = 0; y < H; y++) {
      for (var x = 0; x < W; x++) {
        if (state[y * W + x] != 1) continue;
        if (known(x - 1, y) || known(x + 1, y) || known(x, y - 1) || known(x, y + 1)) {
          state[y * W + x] = 2;
          queue.add(y * W + x);
        }
      }
    }
    var head = 0;
    while (head < queue.length) {
      final j = queue[head++];
      final x = j % W, y = j ~/ W;
      var sr = 0.0, sg = 0.0, sb = 0.0, sw = 0.0;
      for (var dy = -1; dy <= 1; dy++) {
        for (var dx = -1; dx <= 1; dx++) {
          if ((dx | dy) == 0 || !known(x + dx, y + dy)) continue;
          final wt = (dx == 0 || dy == 0) ? 1.0 : .7;
          final i = ((rr.top + y + dy) * w + rr.left + x + dx) * 4;
          sr += px[i] * wt;
          sg += px[i + 1] * wt;
          sb += px[i + 2] * wt;
          sw += wt;
        }
      }
      final gx = rr.left + x, gy = rr.top + y;
      final i = (gy * w + gx) * 4;
      final (pr, pg, pb) = paperAt(gx, gy);
      if (sw == 0) {
        px[i] = pr.round();
        px[i + 1] = pg.round();
        px[i + 2] = pb.round();
      } else {
        final vr = sr / sw, vg = sg / sw, vb = sb / sw;
        final near = (vr - pr).abs() + (vg - pg).abs() + (vb - pb).abs() < 54;
        px[i] = (near ? pr : vr).round();
        px[i + 1] = (near ? pg : vg).round();
        px[i + 2] = (near ? pb : vb).round();
      }
      state[j] = 0;
      for (var dy = -1; dy <= 1; dy++) {
        for (var dx = -1; dx <= 1; dx++) {
          final xx = x + dx, yy = y + dy;
          if (xx < 0 || yy < 0 || xx >= W || yy >= H) continue;
          if (state[yy * W + xx] == 1) {
            state[yy * W + xx] = 2;
            queue.add(yy * W + xx);
          }
        }
      }
    }
    // a region with no known border at all (whole rect selected): paper
    for (var j = 0; j < state.length; j++) {
      if (state[j] == 0) continue;
      final gx = rr.left + j % W, gy = rr.top + j ~/ W;
      final (pr, pg, pb) = paperAt(gx, gy);
      final i = (gy * w + gx) * 4;
      px[i] = pr.round();
      px[i + 1] = pg.round();
      px[i + 2] = pb.round();
    }
  }

  /// [mask] is laid over the original (un-inflated) rect [r].
  bool _maskAt(Uint8List mask, Rect r, _PatchRect rr, int x, int y) {
    final mx = rr.left + x - r.left.floor(), my = rr.top + y - r.top.floor();
    final mw = r.width.ceil();
    final mh = r.height.ceil();
    if (mx < 0 || my < 0 || mx >= mw || my >= mh) return false;
    return mask[my * mw + mx] == 1;
  }

  /// Paints the paper colour over [r] (or the brush [mask] in it) — like
  /// correction fluid, removes everything.
  void fillPaper(Rect r, {Uint8List? mask}) {
    final rr = _clip(r);
    final p = _grouping ? null : _begin(r);
    if (rr.width == 0 || rr.height == 0) return;
    for (var y = 0; y < rr.height; y++) {
      for (var x = 0; x < rr.width; x++) {
        if (mask != null && !_maskAt(mask, r, rr, x, y)) continue;
        final gx = rr.left + x, gy = rr.top + y;
        final (pr, pg, pb) = paperAt(gx, gy);
        final i = (gy * w + gx) * 4;
        px[i] = pr.round();
        px[i + 1] = pg.round();
        px[i + 2] = pb.round();
      }
    }
    if (p != null) _commit(p);
  }

  /// Removes pen handwriting: coloured ink (blue, red, green pens) on the
  /// page; printed black text stays. Returns the number of pixels removed.
  int removeHandwriting() {
    final p = _begin(Rect.fromLTWH(0, 0, w.toDouble(), h.toDouble()));
    final ink = Uint8List(w * h);
    for (var y = 0; y < h; y++) {
      for (var x = 0; x < w; x++) {
        final i = (y * w + x) * 4;
        final r = px[i], g = px[i + 1], b = px[i + 2];
        final l = (r * 77 + g * 150 + b * 29) >> 8;
        final (pr, pg, pb) = paperAt(x, y);
        final pl = pr * .3 + pg * .59 + pb * .11;
        if (l > pl - 18) continue;
        final mx = math.max(r, math.max(g, b)), mn = math.min(r, math.min(g, b));
        // pen ink: clearly coloured, unlike black/grey print
        final blue = b > r + 22 && b >= g;
        final red = r > g + 40 && r > b + 25;
        final green = g > r + 30 && g > b + 10 && l < 150;
        if ((mx - mn) > 38 && (blue || red || green)) ink[y * w + x] = 1;
      }
    }
    var n = 0;
    for (var y = 0; y < h; y++) {
      for (var x = 0; x < w; x++) {
        var hit = false;
        for (var dy = -1; dy <= 1 && !hit; dy++) {
          for (var dx = -1; dx <= 1; dx++) {
            final xx = x + dx, yy = y + dy;
            if (xx >= 0 && yy >= 0 && xx < w && yy < h && ink[yy * w + xx] == 1) {
              hit = true;
              break;
            }
          }
        }
        if (!hit) continue;
        final i = (y * w + x) * 4;
        // only pixels darker than paper (keep the paper under the stroke edge)
        final (pr, pg, pb) = paperAt(x, y);
        px[i] = pr.round();
        px[i + 1] = pg.round();
        px[i + 2] = pb.round();
        n++;
      }
    }
    if (n > 0) _commit(p..area = false); // whole page: only the changed pixels go into the overlay
    return n;
  }

  /// Typical ink colour and darkness inside [r] (for redrawing text alike).
  (Color, bool) inkStyle(Rect r) {
    final rr = _clip(r);
    // colour of the darkest tenth of the ink: the stroke cores, not the grey
    // anti-aliased edges (using the average made redrawn text look grey)
    final hist = List<int>.filled(256, 0);
    var n = 0, total = 0;
    for (var y = rr.top; y < rr.top + rr.height; y++) {
      for (var x = rr.left; x < rr.left + rr.width; x++) {
        total++;
        final i = (y * w + x) * 4;
        final l = (px[i] * 77 + px[i + 1] * 150 + px[i + 2] * 29) >> 8;
        final (pr, pg, pb) = paperAt(x, y);
        if (l < (pr * .3 + pg * .59 + pb * .11) - 70) {
          hist[l]++;
          n++;
        }
      }
    }
    if (n == 0) return (const Color(0xFF111111), false);
    var cut = 0, acc = 0;
    while (cut < 255 && (acc += hist[cut]) < math.max(1, n * .12)) {
      cut++;
    }
    double sr = 0, sg = 0, sb = 0;
    var k = 0;
    for (var y = rr.top; y < rr.top + rr.height; y++) {
      for (var x = rr.left; x < rr.left + rr.width; x++) {
        final i = (y * w + x) * 4;
        if (((px[i] * 77 + px[i + 1] * 150 + px[i + 2] * 29) >> 8) <= cut) {
          sr += px[i];
          sg += px[i + 1];
          sb += px[i + 2];
          k++;
        }
      }
    }
    k = math.max(1, k);
    final c = Color.fromARGB(255, (sr / k).round(), (sg / k).round(), (sb / k).round());
    return (c, n / math.max(1, total) > .2);
  }

  /// Draws [text] into [box] in the given style (after the old line was erased).
  Future<void> drawText(Rect box, String text,
      {required Color color, required double fontPx, bool bold = false, bool serif = true, bool underline = false}) async {
    final tp = TextPainter(
      text: TextSpan(
        text: text,
        style: TextStyle(
          color: color,
          fontSize: fontPx,
          fontWeight: bold ? FontWeight.w700 : FontWeight.w400,
          fontFamily: serif ? 'serif' : 'sans-serif',
          decoration: underline ? TextDecoration.underline : null,
          decorationColor: color,
          height: 1.0,
        ),
      ),
      textDirection: TextDirection.ltr,
      maxLines: 1,
    )..layout();
    final tw = tp.width.ceil() + 4, th = math.max(tp.height.ceil(), box.height.ceil()) + 4;
    final left = box.left - 2, top = box.top + (box.height - tp.height) / 2 - 2;
    final target = Rect.fromLTWH(left, top, tw.toDouble(), th.toDouble());
    final p = _begin(target.expandToInclude(box));
    final rec = ui.PictureRecorder();
    final c = Canvas(rec);
    tp.paint(c, const Offset(2, 2));
    final img = await rec.endRecording().toImage(tw, th);
    final data = (await img.toByteData(format: ui.ImageByteFormat.rawRgba))!.buffer.asUint8List();
    img.dispose();
    // premultiplied → straight alpha-over
    for (var y = 0; y < th; y++) {
      final gy = (top + y).round();
      if (gy < 0 || gy >= h) continue;
      for (var x = 0; x < tw; x++) {
        final gx = (left + x).round();
        if (gx < 0 || gx >= w) continue;
        final s = (y * tw + x) * 4;
        final a = data[s + 3];
        if (a == 0) continue;
        final i = (gy * w + gx) * 4;
        final ia = 255 - a;
        px[i] = (data[s] + px[i] * ia ~/ 255).clamp(0, 255);
        px[i + 1] = (data[s + 1] + px[i + 1] * ia ~/ 255).clamp(0, 255);
        px[i + 2] = (data[s + 2] + px[i + 2] * ia ~/ 255).clamp(0, 255);
      }
    }
    _commit(p);
  }

  /// A brush stroke through [pts] with [radius] as a mask: the integer
  /// rectangle it covers and one byte per pixel (1 = painted).
  static (Rect, Uint8List) brushMask(List<Offset> pts, double radius) {
    if (pts.isEmpty) return (Rect.zero, Uint8List(0));
    var l = pts.first.dx, t = pts.first.dy, r = l, b = t;
    for (final q in pts) {
      l = math.min(l, q.dx);
      t = math.min(t, q.dy);
      r = math.max(r, q.dx);
      b = math.max(b, q.dy);
    }
    final rect = Rect.fromLTRB((l - radius - 1).floorToDouble(), (t - radius - 1).floorToDouble(),
        (r + radius + 1).ceilToDouble(), (b + radius + 1).ceilToDouble());
    final mw = rect.width.ceil(), mh = rect.height.ceil();
    final m = Uint8List(mw * mh);
    void disc(double cx, double cy) {
      final x0 = math.max(0, (cx - radius - rect.left).floor()), x1 = math.min(mw - 1, (cx + radius - rect.left).ceil());
      final y0 = math.max(0, (cy - radius - rect.top).floor()), y1 = math.min(mh - 1, (cy + radius - rect.top).ceil());
      final r2 = radius * radius;
      for (var y = y0; y <= y1; y++) {
        final dy = y + rect.top + .5 - cy;
        for (var x = x0; x <= x1; x++) {
          final dx = x + rect.left + .5 - cx;
          if (dx * dx + dy * dy <= r2) m[y * mw + x] = 1;
        }
      }
    }

    disc(pts.first.dx, pts.first.dy);
    final step = math.max(1.0, radius / 2);
    for (var i = 1; i < pts.length; i++) {
      final a = pts[i - 1], c = pts[i];
      final d = (c - a).distance;
      final n = math.max(1, (d / step).ceil());
      for (var k = 1; k <= n; k++) {
        disc(a.dx + (c.dx - a.dx) * k / n, a.dy + (c.dy - a.dy) * k / n);
      }
    }
    return (rect, m);
  }

  // ------------------------------------------------------------ output

  Future<ui.Image> toImage({bool showOriginal = false}) async {
    final src = showOriginal ? original : px;
    final buf = await ui.ImmutableBuffer.fromUint8List(Uint8List.fromList(src));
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

  /// The current picture as PNG (for OCR).
  Future<Uint8List> png({bool original = false}) async {
    final img = await toImage(showOriginal: original);
    final d = await img.toByteData(format: ui.ImageByteFormat.png);
    img.dispose();
    return d!.buffer.asUint8List();
  }

  /// Width of [text] in the given style, for matching a line's original size.
  static double textWidth(String text, double fontPx, {bool bold = false, bool serif = true}) {
    final tp = TextPainter(
      text: TextSpan(
          text: text,
          style: TextStyle(
              fontSize: fontPx,
              fontWeight: bold ? FontWeight.w700 : FontWeight.w400,
              fontFamily: serif ? 'serif' : 'sans-serif',
              height: 1.0)),
      textDirection: TextDirection.ltr,
      maxLines: 1,
    )..layout();
    return tp.width;
  }

  /// Transparent PNG with only the pixels that differ from the original.
  Future<Uint8List> overlayPng() async {
    // Every edited area is covered completely, not just the pixels that changed:
    // a transparent pixel inside an erased word would let the original page show
    // through when the PDF is zoomed in (faint "ghost" letters).
    final mask = Uint8List(w * h);
    void mark(_PatchRect r) {
      for (var y = r.top; y < r.top + r.height && y < h; y++) {
        mask.fillRange(y * w + r.left, y * w + math.min(w, r.left + r.width), 1);
      }
    }

    for (final r in _baked) {
      mark(r);
    }
    for (final p in _undo) {
      if (p.area) mark(p.rect);
    }
    final out = Uint8List(w * h * 4);
    for (var j = 0, i = 0; j < mask.length; j++, i += 4) {
      final diff = px[i] != original[i] || px[i + 1] != original[i + 1] || px[i + 2] != original[i + 2];
      if (mask[j] == 1 || diff) {
        out[i] = px[i];
        out[i + 1] = px[i + 1];
        out[i + 2] = px[i + 2];
        out[i + 3] = 255;
      }
    }
    final buf = await ui.ImmutableBuffer.fromUint8List(out);
    final desc = ui.ImageDescriptor.raw(buf, width: w, height: h, pixelFormat: ui.PixelFormat.rgba8888);
    final codec = await desc.instantiateCodec();
    try {
      final img = (await codec.getNextFrame()).image;
      final png = await img.toByteData(format: ui.ImageByteFormat.png);
      img.dispose();
      return png!.buffer.asUint8List();
    } finally {
      codec.dispose();
      desc.dispose();
      buf.dispose();
    }
  }
}

class _PatchRect {
  const _PatchRect(this.left, this.top, this.width, this.height);
  final int left, top, width, height;
}

class _Patch {
  _Patch(this.rect, this.before);
  final _PatchRect rect;

  /// Cover the whole rect in the saved overlay (false: only changed pixels).
  bool area = true;
  final Uint8List before;
  Uint8List? after;
}
