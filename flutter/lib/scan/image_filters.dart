import 'dart:math' as math;
import 'dart:typed_data';

/// Document-scan filters, CamScanner style. All run on raw RGBA in an isolate.
enum ScanFilter {
  original('Original'),
  auto('Auto'),
  magic('Magic Color'),
  enhance('Auto Enhance'),
  noShadow('No Shadow'),
  gray('Grayscale'),
  bw('B&W'),
  lighten('Lighten');

  const ScanFilter(this.label);
  final String label;
}

int _clamp(num v) => v < 0 ? 0 : (v > 255 ? 255 : v.round());

/// Box-blurred luminance (window ≈ 2r+1), computed on a downscaled copy to keep memory low
/// and sampled back at full size with bilinear interpolation.
Float32List _blurLum(Uint8List lum, int w, int h, int r) => _blur(lum, w, h, r);

Float32List _blur(List<num> lum, int w, int h, int r) {
  final f = math.max(1, math.min(w, h) ~/ 500);
  final sw = (w + f - 1) ~/ f, sh = (h + f - 1) ~/ f;
  final small = Float64List(sw * sh);
  final counts = Int32List(sw * sh);
  for (var y = 0; y < h; y++) {
    final sy = y ~/ f;
    for (var x = 0; x < w; x++) {
      final k = sy * sw + x ~/ f;
      small[k] += lum[y * w + x];
      counts[k]++;
    }
  }
  for (var i = 0; i < small.length; i++) {
    small[i] /= math.max(1, counts[i]);
  }
  final sr = math.max(1, r ~/ f);
  final iw = sw + 1;
  final integ = Float64List(iw * (sh + 1));
  for (var y = 0; y < sh; y++) {
    var row = 0.0;
    for (var x = 0; x < sw; x++) {
      row += small[y * sw + x];
      integ[(y + 1) * iw + x + 1] = integ[y * iw + x + 1] + row;
    }
  }
  final blurred = Float64List(sw * sh);
  for (var y = 0; y < sh; y++) {
    final y0 = math.max(0, y - sr), y1 = math.min(sh, y + sr + 1);
    for (var x = 0; x < sw; x++) {
      final x0 = math.max(0, x - sr), x1 = math.min(sw, x + sr + 1);
      final s = integ[y1 * iw + x1] - integ[y0 * iw + x1] - integ[y1 * iw + x0] + integ[y0 * iw + x0];
      blurred[y * sw + x] = s / ((x1 - x0) * (y1 - y0));
    }
  }
  final out = Float32List(w * h);
  for (var y = 0; y < h; y++) {
    final fy = math.min(sh - 1.0, math.max(0.0, (y + 0.5) / f - 0.5));
    final y0 = fy.floor(), y1 = math.min(sh - 1, y0 + 1);
    final ty = fy - y0;
    for (var x = 0; x < w; x++) {
      final fx = math.min(sw - 1.0, math.max(0.0, (x + 0.5) / f - 0.5));
      final x0 = fx.floor(), x1 = math.min(sw - 1, x0 + 1);
      final tx = fx - x0;
      final a = blurred[y0 * sw + x0] * (1 - tx) + blurred[y0 * sw + x1] * tx;
      final b = blurred[y1 * sw + x0] * (1 - tx) + blurred[y1 * sw + x1] * tx;
      out[y * w + x] = a * (1 - ty) + b * ty;
    }
  }
  return out;
}

Uint8List _luminance(Uint8List p, int w, int h) {
  final lum = Uint8List(w * h);
  for (var i = 0, j = 0; j < lum.length; i += 4, j++) {
    lum[j] = (p[i] * 77 + p[i + 1] * 150 + p[i + 2] * 29) >> 8;
  }
  return lum;
}

/// Low/high percentiles of luminance.
(int, int) _percentiles(Uint8List lum, double lo, double hi) {
  final hist = List<int>.filled(256, 0);
  for (final v in lum) {
    hist[v]++;
  }
  final n = lum.length;
  var acc = 0, l = 0, hgh = 255;
  var foundLo = false;
  for (var i = 0; i < 256; i++) {
    acc += hist[i];
    if (!foundLo && acc >= n * lo) {
      l = i;
      foundLo = true;
    }
    if (acc >= n * hi) {
      hgh = i;
      break;
    }
  }
  if (hgh - l < 20) return (0, 255);
  return (l, hgh);
}

void _stretch(Uint8List p, int lo, int hi, {double gamma = 1}) {
  final lut = Uint8List(256);
  for (var v = 0; v < 256; v++) {
    var t = (v - lo) / math.max(1, hi - lo);
    t = t.clamp(0.0, 1.0);
    if (gamma != 1) t = math.pow(t, gamma).toDouble();
    lut[v] = _clamp(t * 255);
  }
  for (var i = 0; i < p.length; i += 4) {
    p[i] = lut[p[i]];
    p[i + 1] = lut[p[i + 1]];
    p[i + 2] = lut[p[i + 2]];
  }
}

/// Contrast for documents that keeps colours, the way CamScanner's
/// Enhance does: only grey pixels (text, lines) get the strong black/white
/// stretch. Coloured pixels — a green title band, a logo, a blue stamp,
/// coloured ink — keep their brightness (a little darker so white text on a
/// band stays readable) and get more saturation. A band is usually about as
/// dark as the text, so a stretch on brightness alone turned it black.
void _documentContrast(Uint8List p, int w, int h,
    {required int hi, required int maxLo, double gamma = 1, double colourDark = .85, double satBoost = .6}) {
  final n = w * h;
  // chroma, smoothed a little so JPEG colour noise doesn't speckle bands
  final chroma = Uint8List(n);
  for (var i = 0, j = 0; j < n; i += 4, j++) {
    final r = p[i], g = p[i + 1], b = p[i + 2];
    chroma[j] = math.max(r, math.max(g, b)) - math.min(r, math.min(g, b));
  }
  final ch = _box(chroma, w, h, 3);
  // black point from grey pixels only
  final hist = List<int>.filled(256, 0);
  var greys = 0;
  for (var i = 0, j = 0; j < n; i += 4, j++) {
    if (ch[j] < 15) {
      hist[(p[i] * 77 + p[i + 1] * 150 + p[i + 2] * 29) >> 8]++;
      greys++;
    }
  }
  var lo = 0;
  if (greys > 100) {
    var acc = 0;
    while (lo < 255 && (acc += hist[lo]) < greys * .01) {
      lo++;
    }
  }
  lo = math.min(lo, maxLo);
  final lut = Float32List(256);
  for (var v = 0; v < 256; v++) {
    var t = ((v - lo) / math.max(1, hi - lo)).clamp(0.0, 1.0);
    if (gamma != 1) t = math.pow(t, gamma).toDouble();
    lut[v] = t * 255;
  }
  for (var i = 0, j = 0; j < n; i += 4, j++) {
    final r = p[i], g = p[i + 1], b = p[i + 2];
    final l = (r * 77 + g * 150 + b * 29) >> 8;
    // smooth, no hard cut between "paper" and "colour" (that made blotches)
    final wc = ((ch[j] - 9) / 12).clamp(0.0, 1.0);
    final pale = ((l - 120) / (hi - 120)).clamp(0.0, 1.0);
    final keep = 255 / hi * (colourDark + (1 - colourDark) * pale);
    final target = lut[l] * (1 - wc) + math.min(255.0, l * keep) * wc;
    final k = target / math.max(1, l);
    var nr = r * k, ng = g * k, nb = b * k;
    if (wc > 0) {
      final nl = (nr * 77 + ng * 150 + nb * 29) / 256;
      // pale tints get little extra saturation (noise would show as patches)
      final a = 1 + satBoost * wc * (1 - .7 * pale);
      nr = nl + (nr - nl) * a;
      ng = nl + (ng - nl) * a;
      nb = nl + (nb - nl) * a;
    }
    p[i] = _clamp(nr);
    p[i + 1] = _clamp(ng);
    p[i + 2] = _clamp(nb);
  }
}

/// Box mean with radius [r] (separable, edges clamped).
Uint8List _box(Uint8List src, int w, int h, int r) {
  final tmp = Uint8List(w * h);
  final out = Uint8List(w * h);
  final span = 2 * r + 1;
  for (var y = 0; y < h; y++) {
    final row = y * w;
    var sum = 0;
    for (var k = -r; k <= r; k++) {
      sum += src[row + k.clamp(0, w - 1)];
    }
    for (var x = 0; x < w; x++) {
      tmp[row + x] = sum ~/ span;
      sum += src[row + math.min(w - 1, x + r + 1)] - src[row + math.max(0, x - r)];
    }
  }
  for (var x = 0; x < w; x++) {
    var sum = 0;
    for (var k = -r; k <= r; k++) {
      sum += tmp[k.clamp(0, h - 1) * w + x];
    }
    for (var y = 0; y < h; y++) {
      out[y * w + x] = sum ~/ span;
      sum += tmp[math.min(h - 1, y + r + 1) * w + x] - tmp[math.max(0, y - r) * w + x];
    }
  }
  return out;
}

/// Removes a colour cast: the brightest 15 % (the paper) is made neutral.
void _whiteBalance(Uint8List p, int w, int h) {
  final lum = _luminance(p, w, h);
  final (_, cut) = _percentiles(lum, 0.01, 0.85);
  var r = 0.0, g = 0.0, b = 0.0, l = 0.0;
  var n = 0;
  for (var i = 0, j = 0; j < lum.length; i += 4, j++) {
    if (lum[j] < cut) continue;
    r += p[i];
    g += p[i + 1];
    b += p[i + 2];
    l += lum[j];
    n++;
  }
  if (n < 100) return;
  double gain(double c) => (l / math.max(1.0, c)).clamp(0.8, 1.25);
  final gr = gain(r), gg = gain(g), gb = gain(b);
  for (var i = 0; i < p.length; i += 4) {
    p[i] = _clamp(p[i] * gr);
    p[i + 1] = _clamp(p[i + 1] * gg);
    p[i + 2] = _clamp(p[i + 2] * gb);
  }
}

/// Divides out uneven lighting/shadows. The paper level is estimated only from pixels
/// that look like plain paper — brighter than their surroundings and not coloured — so
/// text leaves no halo and a coloured area (an ID card's green background, a title
/// band) is not mistaken for paper and bleached. Where too little paper is nearby,
/// a 4× wider estimate (or the page's own paper level) fills in.
void _flattenLighting(Uint8List p, int w, int h) {
  final lum = _luminance(p, w, h);
  final r = math.max(8, math.max(w, h) ~/ 24);
  final mean = _blurLum(lum, w, h, r);
  final paper = Float32List(w * h);
  final mask = Float32List(w * h);
  final hist = List<int>.filled(256, 0);
  var nMask = 0;
  for (var i = 0, j = 0; j < lum.length; i += 4, j++) {
    final ch = math.max(p[i], math.max(p[i + 1], p[i + 2])) - math.min(p[i], math.min(p[i + 1], p[i + 2]));
    if (lum[j] > mean[j] * 0.92 && ch < 25) {
      paper[j] = lum[j].toDouble();
      mask[j] = 1;
      hist[lum[j]]++;
      nMask++;
    }
  }
  var global = 240.0;
  if (nMask > 100) {
    var acc = 0, v = 0;
    while (v < 255 && (acc += hist[v]) < nMask * .6) {
      v++;
    }
    global = v.toDouble();
  }
  final sum = _blur(paper, w, h, r);
  final cnt = _blur(mask, w, h, r);
  final sum2 = _blur(paper, w, h, r * 4);
  final cnt2 = _blur(mask, w, h, r * 4);
  for (var i = 0, j = 0; j < lum.length; i += 4, j++) {
    final wide = cnt2[j] < 0.05 ? global : sum2[j] / cnt2[j];
    final local = cnt[j] < 1e-3 ? wide : sum[j] / cnt[j];
    final a = (cnt[j] / 0.3).clamp(0.0, 1.0);
    final bg = local * a + wide * (1 - a);
    final k = 240 / math.max(bg, 1.0);
    p[i] = _clamp(p[i] * k);
    p[i + 1] = _clamp(p[i + 1] * k);
    p[i + 2] = _clamp(p[i + 2] * k);
  }
}

/// Removes a faint colour cast that varies over the page — a bluish shadow of the
/// phone, a yellow lamp on one side — so it turns white instead of a pale blotch.
/// Only weak casts are corrected (local paper chroma < 30); a page or card that is
/// really coloured keeps its colour.
void _removeColourCast(Uint8List p, int w, int h) {
  final n = w * h;
  final lum = _luminance(p, w, h);
  final r = math.max(8, math.max(w, h) ~/ 24);
  final mean = _blurLum(lum, w, h, r);
  final mask = Float32List(n);
  final cr = Float32List(n), cg = Float32List(n), cb = Float32List(n);
  for (var i = 0, j = 0; j < n; i += 4, j++) {
    final ch = math.max(p[i], math.max(p[i + 1], p[i + 2])) - math.min(p[i], math.min(p[i + 1], p[i + 2]));
    if (lum[j] > mean[j] * 0.92 && ch < 25) {
      mask[j] = 1;
      cr[j] = p[i].toDouble();
      cg[j] = p[i + 1].toDouble();
      cb[j] = p[i + 2].toDouble();
    }
  }
  final c = _blur(mask, w, h, r);
  final sr = _blur(cr, w, h, r), sg = _blur(cg, w, h, r), sb = _blur(cb, w, h, r);
  for (var i = 0, j = 0; j < n; i += 4, j++) {
    final cov = c[j];
    if (cov < 1e-3) continue;
    final pr = sr[j] / cov, pg = sg[j] / cov, pb = sb[j] / cov;
    final bgc = math.max(pr, math.max(pg, pb)) - math.min(pr, math.min(pg, pb));
    final wgt = ((30 - bgc) / 15).clamp(0.0, 1.0) * (cov / 0.3).clamp(0.0, 1.0);
    if (wgt <= 0) continue;
    final pl = (pr + pg + pb) / 3;
    p[i] = _clamp(p[i] * (1 + (pl / math.max(pr, 1) - 1) * wgt));
    p[i + 1] = _clamp(p[i + 1] * (1 + (pl / math.max(pg, 1) - 1) * wgt));
    p[i + 2] = _clamp(p[i + 2] * (1 + (pl / math.max(pb, 1) - 1) * wgt));
  }
}

/// Evens out only the strong lighting gradient (one side of the page darker,
/// a phone's shadow), the way CamScanner's Auto does, but leaves the paper's
/// own tone, creases and printed watermarks. Paper level per ~6 px block =
/// the brightest grey-ish pixel; blocks inside a coloured area (a card's
/// green background, a title band) have no paper and keep gain 1.
void _softShade(Uint8List p, int w, int h, {double strength = .85}) {
  final f = math.max(1, math.max(w, h) ~/ 480);
  final gw = (w + f - 1) ~/ f, gh = (h + f - 1) ~/ f;
  final grid = Uint8List(gw * gh); // 0 = no paper seen
  for (var y = 0; y < h; y++) {
    final row = (y ~/ f) * gw;
    for (var x = 0; x < w; x++) {
      final o = (y * w + x) * 4;
      final r = p[o], g = p[o + 1], b = p[o + 2];
      if (math.max(r, math.max(g, b)) - math.min(r, math.min(g, b)) > 40) continue;
      final l = (r * 77 + g * 150 + b * 29) >> 8;
      final gi = row + x ~/ f;
      if (l > grid[gi]) grid[gi] = l;
    }
  }
  // fill gaps (text-only blocks) from the neighbourhood
  final rd = math.max(2, gw ~/ 100);
  var bg = _maxFilter(grid, gw, gh, rd);
  final known = <int>[for (final v in bg) if (v > 0) v]..sort();
  if (known.length < gw * gh * 0.2) return; // hardly any paper: leave it
  final ref = known[(known.length * .7).floor()];
  for (var i = 0; i < bg.length; i++) {
    if (bg[i] == 0) bg[i] = ref;
  }
  final br = math.max(2, gw ~/ 14);
  bg = _box(_box(bg, gw, gh, br), gw, gh, br);
  final gain = Float32List(gw * gh);
  for (var i = 0; i < gain.length; i++) {
    gain[i] = math.pow((ref / math.max(1, bg[i])).clamp(1.0, 1.8), strength).toDouble();
  }
  for (var y = 0; y < h; y++) {
    final fy = ((y + .5) / f - .5).clamp(0.0, gh - 1.0);
    final y0 = fy.floor(), y1 = math.min(gh - 1, y0 + 1);
    final ty = fy - y0;
    for (var x = 0; x < w; x++) {
      final fx = ((x + .5) / f - .5).clamp(0.0, gw - 1.0);
      final x0 = fx.floor(), x1 = math.min(gw - 1, x0 + 1);
      final tx = fx - x0;
      final top = gain[y0 * gw + x0] * (1 - tx) + gain[y0 * gw + x1] * tx;
      final bot = gain[y1 * gw + x0] * (1 - tx) + gain[y1 * gw + x1] * tx;
      final k = top * (1 - ty) + bot * ty;
      if (k <= 1.002) continue;
      final o = (y * w + x) * 4;
      p[o] = _clamp(p[o] * k);
      p[o + 1] = _clamp(p[o + 1] * k);
      p[o + 2] = _clamp(p[o + 2] * k);
    }
  }
}

/// Separable maximum filter (radius [r], edges clamped).
Uint8List _maxFilter(Uint8List src, int w, int h, int r) {
  final tmp = Uint8List(w * h);
  final out = Uint8List(w * h);
  for (var y = 0; y < h; y++) {
    for (var x = 0; x < w; x++) {
      var m = 0;
      for (var k = math.max(0, x - r); k <= math.min(w - 1, x + r); k++) {
        final v = src[y * w + k];
        if (v > m) m = v;
      }
      tmp[y * w + x] = m;
    }
  }
  for (var y = 0; y < h; y++) {
    for (var x = 0; x < w; x++) {
      var m = 0;
      for (var k = math.max(0, y - r); k <= math.min(h - 1, y + r); k++) {
        final v = tmp[k * w + x];
        if (v > m) m = v;
      }
      out[y * w + x] = m;
    }
  }
  return out;
}

/// CamScanner's "Auto" look: levels only. Black = the darkest 1 % (text goes
/// deep black), white = each colour channel's paper level (its 60th
/// percentile) with a little headroom, so the paper stays a natural off-white
/// instead of pure 255, and the faint watermark, creases and the paper's own
/// tint survive. About a third of the pixels end up white, as in CamScanner;
/// Auto Enhance / Magic Color bleach about 80 %.
void _autoLevels(Uint8List p, int w, int h) {
  final n = w * h;
  final step = math.max(1, n ~/ 150000);
  final hist = List.generate(3, (_) => List<int>.filled(256, 0));
  final lumHist = List<int>.filled(256, 0);
  var count = 0;
  for (var i = 0; i < n; i += step) {
    final o = i * 4;
    hist[0][p[o]]++;
    hist[1][p[o + 1]]++;
    hist[2][p[o + 2]]++;
    lumHist[(p[o] * 77 + p[o + 1] * 150 + p[o + 2] * 29) >> 8]++;
    count++;
  }
  int at(List<int> hs, double q) {
    var acc = 0;
    for (var v = 0; v < 256; v++) {
      acc += hs[v];
      if (acc >= count * q) return v;
    }
    return 255;
  }

  final black = math.min(at(lumHist, .01), 50);
  final luts = <Uint8List>[];
  for (var c = 0; c < 3; c++) {
    final white = (math.max(at(hist[c], .6), black + 60) * 1.015).round();
    final lut = Uint8List(256);
    for (var v = 0; v < 256; v++) {
      lut[v] = _clamp((v - black) * 255 / math.max(1, white - black));
    }
    luts.add(lut);
  }
  for (var i = 0; i < p.length; i += 4) {
    p[i] = luts[0][p[i]];
    p[i + 1] = luts[1][p[i + 1]];
    p[i + 2] = luts[2][p[i + 2]];
  }
}

/// Entry point for `compute`: (rgba, width, height, filter index). Returns a new buffer.
Uint8List applyScanFilter((Uint8List, int, int, int) args) {
  final (src, w, h, fi) = args;
  final filter = ScanFilter.values[fi];
  final p = Uint8List.fromList(src);
  switch (filter) {
    case ScanFilter.original:
      break;
    case ScanFilter.auto:
      // CamScanner's Auto: only a strong lighting gradient is evened out, then
      // plain levels. Natural off-white paper, deep black text, nothing
      // bleached (tuned against a CamScanner scan of the same photos).
      _softShade(p, w, h);
      _autoLevels(p, w, h);
    case ScanFilter.enhance:
      // CamScanner-style: neutral, evenly lit white paper; colours natural.
      _whiteBalance(p, w, h);
      _flattenLighting(p, w, h);
      _removeColourCast(p, w, h);
      _documentContrast(p, w, h, hi: 236, maxLo: 120, gamma: 1.0, colourDark: .96, satBoost: .15);
    case ScanFilter.magic:
      // Brighter paper and crisper text than Auto Enhance; colours a touch
      // richer but still true to the original.
      _whiteBalance(p, w, h);
      _flattenLighting(p, w, h);
      _removeColourCast(p, w, h);
      _documentContrast(p, w, h, hi: 228, maxLo: 135, gamma: 1.06, colourDark: .94, satBoost: .3);
    case ScanFilter.noShadow:
      _flattenLighting(p, w, h);
      final (lo, _) = _percentiles(_luminance(p, w, h), 0.01, 0.99);
      _stretch(p, math.min(lo, 180), 245);
    case ScanFilter.gray:
      // Shadows and uneven light out first (the dark corner of a phone
      // shadow stayed dark before), then white paper and deep grey text.
      _flattenLighting(p, w, h);
      final lum = _luminance(p, w, h);
      final (lo, _) = _percentiles(lum, 0.01, 0.98);
      final black = math.min(lo, 110);
      for (var i = 0, j = 0; j < lum.length; i += 4, j++) {
        var t = ((lum[j] - black) / math.max(1, 232 - black)).clamp(0.0, 1.0);
        t = math.pow(t, 1.12).toDouble();
        final v = _clamp(t * 255);
        p[i] = v;
        p[i + 1] = v;
        p[i + 2] = v;
      }
    case ScanFilter.bw:
      // Adaptive (local-mean) threshold: crisp text even with shadows.
      final lum = _luminance(p, w, h);
      final r = math.max(7, math.max(w, h) ~/ 60);
      final mean = _blurLum(lum, w, h, r);
      for (var i = 0, j = 0; j < lum.length; i += 4, j++) {
        final v = lum[j] < mean[j] * 0.88 ? 0 : 255;
        p[i] = v;
        p[i + 1] = v;
        p[i + 2] = v;
      }
    case ScanFilter.lighten:
      // Even, bright page with the colours kept: shadows out, paper white,
      // mid-tones lifted (faint or dark photos become easy to read).
      _whiteBalance(p, w, h);
      _flattenLighting(p, w, h);
      _removeColourCast(p, w, h);
      final (lo, _) = _percentiles(_luminance(p, w, h), 0.005, 0.97);
      _stretch(p, math.min(lo, 60), 236, gamma: 0.8);
  }
  for (var i = 3; i < p.length; i += 4) {
    p[i] = 255;
  }
  return p;
}

/// Brightness / Contrast / Details of the adjust panel, each 0..100 with 50
/// = unchanged. Entry point for `compute`: (rgba, w, h, contrast,
/// brightness, details). Returns a new buffer.
Uint8List applyScanAdjust((Uint8List, int, int, int, int, int) args) {
  final (src, w, h, contrast, brightness, details) = args;
  final p = Uint8List.fromList(src);
  final c = (contrast - 50) / 50; // -1..1
  final b = (brightness - 50) / 50;
  final k = c >= 0 ? 1 + c * 1.2 : 1 + c * .6;
  final lut = Uint8List(256);
  for (var v = 0; v < 256; v++) {
    var x = v / 255;
    // brightness: lift/lower mid-tones, keep black and white
    if (b != 0) x = math.pow(x, b > 0 ? 1 / (1 + b * .9) : 1 + -b * .9).toDouble();
    x = (x - .5) * k + .5;
    lut[v] = _clamp(x * 255);
  }
  for (var i = 0; i < p.length; i += 4) {
    p[i] = lut[p[i]];
    p[i + 1] = lut[p[i + 1]];
    p[i + 2] = lut[p[i + 2]];
  }
  final d = (details - 50) / 50;
  if (d != 0) {
    // unsharp mask (or a soft blur below 50) on a small radius
    final r = math.max(1, math.max(w, h) ~/ 900);
    final lum = _luminance(p, w, h);
    final blur = _box(lum, w, h, r);
    final amount = d > 0 ? d * 1.6 : d;
    for (var i = 0, j = 0; j < lum.length; i += 4, j++) {
      final delta = (lum[j] - blur[j]) * amount;
      p[i] = _clamp(p[i] + delta);
      p[i + 1] = _clamp(p[i + 1] + delta);
      p[i + 2] = _clamp(p[i + 2] + delta);
    }
  }
  return p;
}
