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
