import 'dart:math' as math;
import 'dart:typed_data';

/// Pure pixel tools for scanned pages (RGBA, row-major). Run in an isolate.

/// Book spread: x of the spine (the dark fold between two pages), or null
/// when there is no clear fold in the middle part of the image.
int? findSpine(Uint8List rgba, int w, int h) {
  if (w < 40 || h < 40) return null;
  final y0 = (h * .15).round(), y1 = (h * .85).round();
  final cols = Float64List(w);
  for (var x = 0; x < w; x++) {
    var s = 0.0;
    var n = 0;
    for (var y = y0; y < y1; y += 2) {
      final i = (y * w + x) * 4;
      s += .299 * rgba[i] + .587 * rgba[i + 1] + .114 * rgba[i + 2];
      n++;
    }
    cols[x] = s / n;
  }
  // smooth over ~1 % of the width
  final r = math.max(2, w ~/ 100);
  final sm = Float64List(w);
  for (var x = 0; x < w; x++) {
    var s = 0.0;
    var n = 0;
    for (var k = math.max(0, x - r); k <= math.min(w - 1, x + r); k++) {
      s += cols[k];
      n++;
    }
    sm[x] = s / n;
  }
  final a = (w * .3).round(), b = (w * .7).round();
  var best = a;
  for (var x = a; x < b; x++) {
    if (sm[x] < sm[best]) best = x;
  }
  // The fold must be darker than the pages on both sides of it.
  double around(int from, int to) {
    var s = 0.0;
    var n = 0;
    for (var x = math.max(0, from); x < math.min(w, to); x++) {
      s += sm[x];
      n++;
    }
    return n == 0 ? 0 : s / n;
  }

  final leftPage = around(best - w ~/ 5, best - w ~/ 20);
  final rightPage = around(best + w ~/ 20, best + w ~/ 5);
  if (sm[best] > math.min(leftPage, rightPage) * .93) return null;
  return best;
}

/// Splits a spread at [x] into (left, right) RGBA images.
(Uint8List, int, Uint8List, int) splitAt(Uint8List rgba, int w, int h, int x) {
  final lw = x, rw = w - x;
  final left = Uint8List(lw * h * 4), right = Uint8List(rw * h * 4);
  for (var y = 0; y < h; y++) {
    left.setRange(y * lw * 4, (y + 1) * lw * 4, rgba, y * w * 4);
    right.setRange(y * rw * 4, (y + 1) * rw * 4, rgba, (y * w + x) * 4);
  }
  return (left, lw, right, rw);
}

bool _skin(int r, int g, int b) {
  final y = .299 * r + .587 * g + .114 * b;
  final cb = 128 - .168736 * r - .331264 * g + .5 * b;
  final cr = 128 + .5 * r - .418688 * g - .081312 * b;
  return y > 45 && cr >= 136 && cr <= 178 && cb >= 77 && cb <= 128 && r > g && r > b;
}

/// Removes fingers/thumbs holding the page: skin-coloured areas that touch
/// the page border (and stay within 22 % of it) are painted over with the
/// surrounding paper. Returns how many pixels were changed (0 = none found).
int removeFingers(Uint8List rgba, int w, int h) {
  final n = w * h;
  final band = (math.min(w, h) * .22).round();
  final skin = Uint8List(n);
  for (var y = 0; y < h; y++) {
    for (var x = 0; x < w; x++) {
      final edge = math.min(math.min(x, w - 1 - x), math.min(y, h - 1 - y));
      if (edge > band) continue;
      final i = (y * w + x) * 4;
      if (_skin(rgba[i], rgba[i + 1], rgba[i + 2])) skin[y * w + x] = 1;
    }
  }
  // Keep skin regions that touch the border and are finger-sized: they run
  // in from one edge and cover only part of it (a coloured header band
  // across the whole top is not a finger).
  final keep = Uint8List(n);
  final seen = Uint8List(n);
  var area = 0;
  final comp = <int>[];
  void flood(int start) {
    if (skin[start] == 0 || seen[start] == 1) return;
    comp.clear();
    final stack = <int>[start];
    seen[start] = 1;
    var minX = w, maxX = 0, minY = h, maxY = 0;
    while (stack.isNotEmpty) {
      final p = stack.removeLast();
      comp.add(p);
      final x = p % w, y = p ~/ w;
      if (x < minX) minX = x;
      if (x > maxX) maxX = x;
      if (y < minY) minY = y;
      if (y > maxY) maxY = y;
      for (final q in [if (x > 0) p - 1, if (x < w - 1) p + 1, if (y > 0) p - w, if (y < h - 1) p + w]) {
        if (skin[q] == 1 && seen[q] == 0) {
          seen[q] = 1;
          stack.add(q);
        }
      }
    }
    final bw = maxX - minX + 1, bh = maxY - minY + 1;
    final horizontalEdge = minY == 0 || maxY == h - 1; // touches top/bottom
    final along = horizontalEdge ? bw / w : bh / h;
    if (comp.length < n * .001 || along > .35) return;
    for (final p in comp) {
      keep[p] = 1;
    }
    area += comp.length;
  }

  for (var x = 0; x < w; x++) {
    flood(x);
    flood((h - 1) * w + x);
  }
  for (var y = 0; y < h; y++) {
    flood(y * w);
    flood(y * w + w - 1);
  }
  if (area == 0) return 0;

  // Grow the mask a little (finger shadow / soft edge).
  final grow = math.max(2, (math.min(w, h) * .012).round());
  final mask = _dilate(keep, w, h, grow);

  // Paper colour around each hole: mean of unmasked pixels in a box
  // (normalized box filter via integral images).
  final rad = math.max(6, (math.min(w, h) * .06).round());
  final sums = [for (var c = 0; c < 3; c++) Float64List((w + 1) * (h + 1))];
  final cnt = Float64List((w + 1) * (h + 1));
  for (var y = 0; y < h; y++) {
    final rs = [0.0, 0.0, 0.0];
    var rc = 0.0;
    for (var x = 0; x < w; x++) {
      final p = y * w + x;
      if (mask[p] == 0) {
        final i = p * 4;
        rs[0] += rgba[i];
        rs[1] += rgba[i + 1];
        rs[2] += rgba[i + 2];
        rc += 1;
      }
      final o = (y + 1) * (w + 1) + x + 1, up = y * (w + 1) + x + 1;
      for (var c = 0; c < 3; c++) {
        sums[c][o] = sums[c][up] + rs[c];
      }
      cnt[o] = cnt[up] + rc;
    }
  }
  double box(Float64List t, int x0, int y0, int x1, int y1) =>
      t[y1 * (w + 1) + x1] - t[y0 * (w + 1) + x1] - t[y1 * (w + 1) + x0] + t[y0 * (w + 1) + x0];
  var changed = 0;
  for (var y = 0; y < h; y++) {
    for (var x = 0; x < w; x++) {
      final p = y * w + x;
      if (mask[p] == 0) continue;
      var r = rad;
      double c = 0;
      int x0 = 0, y0 = 0, x1 = 0, y1 = 0;
      // widen the box until it reaches enough paper
      while (true) {
        x0 = math.max(0, x - r);
        y0 = math.max(0, y - r);
        x1 = math.min(w, x + r + 1);
        y1 = math.min(h, y + r + 1);
        c = box(cnt, x0, y0, x1, y1);
        if (c >= (x1 - x0) * (y1 - y0) * .15 || r > math.max(w, h)) break;
        r *= 2;
      }
      if (c <= 0) continue;
      final i = p * 4;
      for (var k = 0; k < 3; k++) {
        rgba[i + k] = (box(sums[k], x0, y0, x1, y1) / c).round().clamp(0, 255);
      }
      changed++;
    }
  }
  return changed;
}

Uint8List _dilate(Uint8List m, int w, int h, int r) {
  // separable max filter
  final tmp = Uint8List(w * h);
  for (var y = 0; y < h; y++) {
    var last = -1 << 30;
    for (var x = 0; x < w; x++) {
      if (m[y * w + x] == 1) last = x;
      if (x - last <= r) tmp[y * w + x] = 1;
    }
    last = 1 << 30;
    for (var x = w - 1; x >= 0; x--) {
      if (m[y * w + x] == 1) last = x;
      if (last - x <= r) tmp[y * w + x] = 1;
    }
  }
  final out = Uint8List(w * h);
  for (var x = 0; x < w; x++) {
    var last = -1 << 30;
    for (var y = 0; y < h; y++) {
      if (tmp[y * w + x] == 1) last = y;
      if (y - last <= r) out[y * w + x] = 1;
    }
    last = 1 << 30;
    for (var y = h - 1; y >= 0; y--) {
      if (tmp[y * w + x] == 1) last = y;
      if (last - y <= r) out[y * w + x] = 1;
    }
  }
  return out;
}

/// Book pages bulge near the spine, so text lines bend up or down towards it.
/// Measures how far each vertical strip's text lines are shifted against the
/// middle of the page (cross-correlating row ink profiles strip to strip), fits
/// a smooth curve and moves every column back so the lines run straight.
/// Returns the largest shift in pixels (0 = nothing to do; [rgba] unchanged).
int dewarpLines(Uint8List rgba, int w, int h) {
  if (w < 80 || h < 80) return 0;
  // work on a small grey copy
  final f = math.max(1, (w / 420).floor());
  final sw = w ~/ f, sh = h ~/ f;
  final g = Float32List(sw * sh);
  for (var y = 0; y < sh; y++) {
    for (var x = 0; x < sw; x++) {
      final i = ((y * f) * w + x * f) * 4;
      g[y * sw + x] = 255 - (.299 * rgba[i] + .587 * rgba[i + 1] + .114 * rgba[i + 2]);
    }
  }
  const strips = 20;
  final stripW = sw / strips;
  final profiles = <Float64List>[];
  final ink = Float64List(strips);
  for (var s = 0; s < strips; s++) {
    final x0 = (s * stripW).round(), x1 = ((s + 1) * stripW).round();
    final prof = Float64List(sh);
    for (var y = 0; y < sh; y++) {
      var v = 0.0;
      for (var x = x0; x < x1; x++) {
        v += g[y * sw + x];
      }
      prof[y] = v / math.max(1, x1 - x0);
    }
    // remove the slow background trend so only text lines count
    final smooth = Float64List(sh);
    const rad = 12;
    for (var y = 0; y < sh; y++) {
      var t = 0.0;
      var n = 0;
      for (var k = math.max(0, y - rad); k <= math.min(sh - 1, y + rad); k++) {
        t += prof[k];
        n++;
      }
      smooth[y] = t / n;
    }
    var e = 0.0;
    for (var y = 0; y < sh; y++) {
      prof[y] = math.max(0, prof[y] - smooth[y]);
      e += prof[y];
    }
    ink[s] = e;
    profiles.add(prof);
  }
  final maxInk = ink.reduce(math.max);
  if (maxInk <= 0) return 0;
  // shift of strip b against strip a (rows), small steps strip to strip
  final maxStep = math.max(2, (sh * .02).round());
  int bestShift(Float64List a, Float64List b) {
    var best = 0;
    var bestV = -1.0;
    for (var d = -maxStep; d <= maxStep; d++) {
      var v = 0.0;
      for (var y = maxStep; y < sh - maxStep; y++) {
        v += a[y] * b[y + d];
      }
      if (v > bestV) {
        bestV = v;
        best = d;
      }
    }
    return best;
  }

  final shift = Float64List(strips);
  final mid = strips ~/ 2;
  for (var s = mid + 1; s < strips; s++) {
    shift[s] = shift[s - 1] + (ink[s] > maxInk * .15 && ink[s - 1] > maxInk * .15 ? bestShift(profiles[s - 1], profiles[s]) : 0);
  }
  for (var s = mid - 1; s >= 0; s--) {
    shift[s] = shift[s + 1] + (ink[s] > maxInk * .15 && ink[s + 1] > maxInk * .15 ? bestShift(profiles[s + 1], profiles[s]) : 0);
  }
  // smooth curve: weighted least squares, cubic in x
  final xs = [for (var s = 0; s < strips; s++) (s + .5) / strips - .5];
  final ws = [for (var s = 0; s < strips; s++) ink[s] > maxInk * .15 ? ink[s] / maxInk : 0.0];
  if (ws.where((v) => v > 0).length < 6) return 0;
  final coef = _polyFit(xs, shift, ws, 3);
  double curve(double x) => coef[0] + coef[1] * x + coef[2] * x * x + coef[3] * x * x * x;
  final c0 = curve(0);
  var maxAbs = 0.0;
  final colShift = Float64List(w);
  for (var x = 0; x < w; x++) {
    final v = (curve(x / w - .5) - c0) * f;
    colShift[x] = v;
    maxAbs = math.max(maxAbs, v.abs());
  }
  if (maxAbs < 2) return 0;
  final src = Uint8List.fromList(rgba);
  for (var x = 0; x < w; x++) {
    final d = colShift[x];
    for (var y = 0; y < h; y++) {
      final sy = (y + d).clamp(0.0, h - 1.0);
      final y0 = sy.floor(), y1 = math.min(h - 1, y0 + 1);
      final t = sy - y0;
      final o = (y * w + x) * 4, a = (y0 * w + x) * 4, b = (y1 * w + x) * 4;
      for (var c = 0; c < 3; c++) {
        rgba[o + c] = (src[a + c] * (1 - t) + src[b + c] * t).round();
      }
    }
  }
  return maxAbs.round();
}

List<double> _polyFit(List<double> xs, List<double> ys, List<double> ws, int deg) {
  final n = deg + 1;
  final m = List.generate(n, (_) => List<double>.filled(n + 1, 0));
  for (var i = 0; i < xs.length; i++) {
    if (ws[i] <= 0) continue;
    for (var r = 0; r < n; r++) {
      for (var c = 0; c < n; c++) {
        m[r][c] += ws[i] * math.pow(xs[i], r + c);
      }
      m[r][n] += ws[i] * ys[i] * math.pow(xs[i], r);
    }
  }
  for (var r = 0; r < n; r++) {
    m[r][r] += 1e-6;
  }
  for (var col = 0; col < n; col++) {
    var piv = col;
    for (var r = col + 1; r < n; r++) {
      if (m[r][col].abs() > m[piv][col].abs()) piv = r;
    }
    final tmp = m[col];
    m[col] = m[piv];
    m[piv] = tmp;
    for (var r = 0; r < n; r++) {
      if (r == col || m[col][col] == 0) continue;
      final k = m[r][col] / m[col][col];
      for (var c = col; c <= n; c++) {
        m[r][c] -= k * m[col][c];
      }
    }
  }
  return [for (var r = 0; r < n; r++) m[r][r] == 0 ? 0 : m[r][n] / m[r][r]];
}
