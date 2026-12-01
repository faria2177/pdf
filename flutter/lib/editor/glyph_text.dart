import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/painting.dart';

import 'page_raster.dart';

/// A line of text on the page picture, with a box per character (pixels).
class GlyphLine {
  GlyphLine(this.box, this.text, this.chars);
  final Rect box;
  final String text;

  /// One entry per UTF-16 unit of [text]; null for spaces or when unknown.
  final List<Rect?> chars;

  bool get hasChars => chars.length == text.length && chars.any((c) => c != null);

  // measured once
  double? _baseline, _em;

  static const _flat = 'acemnorsuvwxzACEHIKLMNORSTUVWXZ0123456789';
  static const _tall = 'ABCDEFGHIJKLMNOPRSTUVWXYZ0123456789bdfhklt';

  double _median(List<double> v, double fallback) {
    if (v.isEmpty) return fallback;
    v.sort();
    return v[v.length ~/ 2];
  }

  /// Text baseline (y of the bottom of letters without descenders).
  double get baseline => _baseline ??= _median([
        for (var i = 0; i < text.length && i < chars.length; i++)
          if (chars[i] != null && _flat.contains(text[i])) chars[i]!.bottom
      ], box.bottom - box.height * .2);

  /// Height of capitals / tall letters.
  double get em => _em ??= _median([
        for (var i = 0; i < text.length && i < chars.length; i++)
          if (chars[i] != null && _tall.contains(text[i])) chars[i]!.height
      ], box.height * .7);

  /// Vertical band every glyph of this line is cut to (same baseline for all).
  (double, double) get band => (baseline - em * 1.12, baseline + em * .36);

  /// Space between letters inside words.
  double get tracking {
    final g = <double>[];
    for (var i = 0; i + 1 < text.length && i + 1 < chars.length; i++) {
      final a = chars[i], b = chars[i + 1];
      if (a != null && b != null && text[i] != ' ' && text[i + 1] != ' ') g.add(b.left - a.right);
    }
    return _median(g, em * .06).clamp(-em * .1, em * .25);
  }

  /// Width of a space between words.
  double get spaceWidth {
    final g = <double>[];
    for (var i = 1; i + 1 < text.length && i + 1 < chars.length; i++) {
      if (text[i] != ' ') continue;
      final a = chars[i - 1], b = chars[i + 1];
      if (a != null && b != null) g.add(b.left - a.right);
    }
    return _median(g, em * .33).clamp(em * .15, em * 1.2);
  }
}

/// Splits a line without character boxes (OCR) into glyph blobs by the gaps
/// between ink columns. Returns boxes for the non-space characters, or empty
/// when the blob count doesn't match the text.
List<Rect?> segmentLine(PageRaster r, Rect box, String text) {
  final x0 = box.left.floor().clamp(0, r.w - 1), x1 = box.right.ceil().clamp(0, r.w);
  final y0 = box.top.floor().clamp(0, r.h - 1), y1 = box.bottom.ceil().clamp(0, r.h);
  if (x1 - x0 < 4 || y1 - y0 < 4) return const [];
  final col = List<bool>.filled(x1 - x0, false);
  final top = List<int>.filled(x1 - x0, 1 << 30), bot = List<int>.filled(x1 - x0, -1);
  for (var x = x0; x < x1; x++) {
    for (var y = y0; y < y1; y++) {
      final i = (y * r.w + x) * 4;
      final l = (r.px[i] * 77 + r.px[i + 1] * 150 + r.px[i + 2] * 29) >> 8;
      final (pr, pg, pb) = r.paperAt(x, y);
      if (l < pr * .3 + pg * .59 + pb * .11 - 60) {
        col[x - x0] = true;
        top[x - x0] = math.min(top[x - x0], y);
        bot[x - x0] = math.max(bot[x - x0], y);
      }
    }
  }
  final blobs = <Rect>[];
  var start = -1;
  for (var i = 0; i <= col.length; i++) {
    final on = i < col.length && col[i];
    if (on && start < 0) start = i;
    if (!on && start >= 0) {
      var t = 1 << 30, b = -1;
      for (var k = start; k < i; k++) {
        t = math.min(t, top[k]);
        b = math.max(b, bot[k]);
      }
      blobs.add(Rect.fromLTRB((x0 + start).toDouble(), t.toDouble(), (x0 + i).toDouble(), (b + 1).toDouble()));
      start = -1;
    }
  }
  final letters = [for (var i = 0; i < text.length; i++) if (text[i] != ' ') i];
  if (blobs.length != letters.length) return const [];
  final out = List<Rect?>.filled(text.length, null);
  for (var k = 0; k < letters.length; k++) {
    out[letters[k]] = blobs[k];
  }
  return out;
}

/// Character boxes estimated from the text alone: the line box split in
/// proportion to each letter's width in a serif font.
List<Rect?> approxChars(Rect box, String text) {
  if (text.isEmpty) return const [];
  final widths = <double>[];
  for (var i = 0; i < text.length; i++) {
    widths.add(text[i] == ' ' ? PageRaster.textWidth('a a', 20) - PageRaster.textWidth('aa', 20) : PageRaster.textWidth(text[i], 20));
  }
  final total = widths.fold(0.0, (a, b) => a + b);
  if (total <= 0) return const [];
  final k = box.width / total;
  final out = <Rect?>[];
  var x = box.left;
  for (var i = 0; i < text.length; i++) {
    final w = widths[i] * k;
    out.add(text[i] == ' ' ? null : Rect.fromLTRB(x, box.top, x + w, box.bottom));
    x += w;
  }
  return out;
}

/// Snaps rough character boxes (from a text layer added by OCR, or estimated)
/// to the real ink on the page: each letter gets the ink between the midpoints
/// to its neighbours, cut tight. When the ink splits into exactly one blob per
/// letter, those blobs are used as they are. Letter shapes cut from these boxes
/// are clean, which is what makes redrawn text match the original.
List<Rect?> refineChars(PageRaster r, Rect box, String text, List<Rect?> rough) {
  if (rough.length != text.length) return rough;
  final exact = segmentLine(r, box, text);
  if (exact.isNotEmpty) return exact;
  final x0 = box.left.floor().clamp(0, r.w - 1), x1 = box.right.ceil().clamp(1, r.w);
  final y0 = box.top.floor().clamp(0, r.h - 1), y1 = box.bottom.ceil().clamp(1, r.h);
  bool inkAt(int x, int y) {
    final i = (y * r.w + x) * 4;
    final (pr, pg, pb) = r.paperAt(x, y);
    return _lum(r.px, i) < pr * .3 + pg * .59 + pb * .11 - 55;
  }

  final idx = [for (var i = 0; i < text.length; i++) if (rough[i] != null) i];
  final out = List<Rect?>.filled(text.length, null);
  for (var k = 0; k < idx.length; k++) {
    final c = rough[idx[k]]!;
    final lo = k == 0 ? box.left : (rough[idx[k - 1]]!.right + c.left) / 2;
    final hi = k == idx.length - 1 ? box.right : (c.right + rough[idx[k + 1]]!.left) / 2;
    var l = 1 << 30, t = 1 << 30, rr = -1, b = -1;
    for (var x = math.max(x0, lo.floor()); x < math.min(x1, hi.ceil()); x++) {
      for (var y = y0; y < y1; y++) {
        if (!inkAt(x, y)) continue;
        l = math.min(l, x);
        rr = math.max(rr, x);
        t = math.min(t, y);
        b = math.max(b, y);
      }
    }
    out[idx[k]] = rr < 0 ? c : Rect.fromLTRB(l.toDouble(), t.toDouble(), rr + 1.0, b + 1.0);
  }
  return out;
}

class _Glyph {
  _Glyph(this.w, this.h, this.alpha);
  final int w, h;
  final Uint8List alpha;
}

double _lum(Uint8List p, int i) => (p[i] * 77 + p[i + 1] * 150 + p[i + 2] * 29) / 256;

/// Ink coverage of [rect] (x) within the line band (y) on the original page.
_Glyph _cut(PageRaster r, Rect rect, (double, double) band, double inkLum) {
  final x0 = (rect.left - 1).floor().clamp(0, r.w - 1), x1 = (rect.right + 1).ceil().clamp(1, r.w);
  final y0 = band.$1.floor().clamp(0, r.h - 1), y1 = band.$2.ceil().clamp(1, r.h);
  final w = math.max(1, x1 - x0), h = math.max(1, y1 - y0);
  final a = Uint8List(w * h);
  for (var y = 0; y < h; y++) {
    for (var x = 0; x < w; x++) {
      final gx = x0 + x, gy = y0 + y;
      if (gx >= r.w || gy >= r.h) continue;
      final (pr, pg, pb) = r.paperAt(gx, gy);
      final paper = pr * .3 + pg * .59 + pb * .11;
      final v = (paper - _lum(r.px, (gy * r.w + gx) * 4)) / math.max(25, paper - inkLum);
      if (v > .1) a[y * w + x] = (v.clamp(0, 1) * 255).round();
    }
  }
  return _Glyph(w, h, a);
}

_Glyph _scale(_Glyph g, double k) {
  if ((k - 1).abs() < .03) return g;
  final w = math.max(1, (g.w * k).round()), h = math.max(1, (g.h * k).round());
  final a = Uint8List(w * h);
  for (var y = 0; y < h; y++) {
    final sy = math.min(g.h - 1.0, (y + .5) / k - .5).clamp(0.0, g.h - 1.0);
    final y0 = sy.floor(), y1 = math.min(g.h - 1, y0 + 1);
    final ty = sy - y0;
    for (var x = 0; x < w; x++) {
      final sx = ((x + .5) / k - .5).clamp(0.0, g.w - 1.0);
      final x0 = sx.floor(), x1 = math.min(g.w - 1, x0 + 1);
      final tx = sx - x0;
      final v = (g.alpha[y0 * g.w + x0] * (1 - tx) + g.alpha[y0 * g.w + x1] * tx) * (1 - ty) +
          (g.alpha[y1 * g.w + x0] * (1 - tx) + g.alpha[y1 * g.w + x1] * tx) * ty;
      a[y * w + x] = v.round();
    }
  }
  return _Glyph(w, h, a);
}

/// A character drawn with a system font, sized to the line's capitals and
/// sitting on its baseline (used only for letters found nowhere on the page).
Future<_Glyph> _render(String ch, GlyphLine line, bool bold, bool serif) async {
  final (top, bottom) = line.band;
  final bandH = math.max(2, (bottom - top).ceil());
  final size = line.em / (serif ? .66 : .71);
  final tp = TextPainter(
    text: TextSpan(
      text: ch,
      style: TextStyle(
        fontSize: size,
        fontFamily: serif ? 'serif' : 'sans-serif',
        fontWeight: bold ? FontWeight.w700 : FontWeight.w400,
        color: const Color(0xFF000000),
        height: 1,
      ),
    ),
    textDirection: TextDirection.ltr,
  )..layout();
  final base = tp.computeDistanceToActualBaseline(TextBaseline.alphabetic);
  final w = math.max(1, tp.width.ceil());
  final rec = ui.PictureRecorder();
  final c = Canvas(rec);
  tp.paint(c, Offset(0, (line.baseline - top) - base));
  final img = await rec.endRecording().toImage(w, bandH);
  final data = (await img.toByteData(format: ui.ImageByteFormat.rawRgba))!.buffer.asUint8List();
  img.dispose();
  final a = Uint8List(w * bandH);
  for (var i = 0; i < a.length; i++) {
    a[i] = data[i * 4 + 3];
  }
  // trim empty columns so spacing matches cut glyphs
  var l = 0, rr = w;
  bool empty(int x) {
    for (var y = 0; y < bandH; y++) {
      if (a[y * w + x] > 20) return false;
    }
    return true;
  }

  while (l < w - 1 && empty(l)) {
    l++;
  }
  while (rr > l + 1 && empty(rr - 1)) {
    rr--;
  }
  // 1 px margin each side, like glyphs cut from the page
  final tw = rr - l + 2;
  final t = Uint8List(tw * bandH);
  for (var y = 0; y < bandH; y++) {
    t.setRange(y * tw + 1, y * tw + 1 + (rr - l), a, y * w + l);
  }
  return _Glyph(tw, bandH, t);
}

/// Underline under the line: (top row, bottom row, left x, right x), or null.
(int, int, double, double)? findUnderline(PageRaster r, GlyphLine line) {
  final x0 = line.box.left.floor().clamp(0, r.w - 1), x1 = line.box.right.ceil().clamp(1, r.w);
  final width = x1 - x0;
  if (width < 10) return null;
  final ys = (line.baseline - line.em * .05).floor(), ye = (line.baseline + line.em * .55).ceil();
  final rows = <int>[];
  var left = x1.toDouble(), right = x0.toDouble();
  for (var y = math.max(0, ys); y < math.min(r.h, ye); y++) {
    var run = 0, best = 0, bestEnd = 0;
    for (var x = x0; x < x1; x++) {
      final i = (y * r.w + x) * 4;
      final (pr, pg, pb) = r.paperAt(x, y);
      if (_lum(r.px, i) < pr * .3 + pg * .59 + pb * .11 - 60) {
        run++;
        if (run > best) {
          best = run;
          bestEnd = x;
        }
      } else {
        run = 0;
      }
    }
    if (best > width * .5) {
      rows.add(y);
      left = math.min(left, (bestEnd - best + 1).toDouble());
      right = math.max(right, bestEnd + 1.0);
    }
  }
  if (rows.isEmpty) return null;
  return (rows.first, rows.last, left, right);
}

/// Rewrites [line] as [newText] in the page's own lettering: the unchanged
/// start stays as it is, every other letter is cut from the same line (or
/// another line of the same size), so the font, size, weight and colour match.
/// Letters that appear nowhere on the page are drawn with a close system font.
/// One undo step. Returns the new letter boxes and line box.
Future<(List<Rect?>, Rect)> rewriteLine(
  PageRaster r,
  GlyphLine line,
  String newText,
  List<GlyphLine> pageLines, {
  required Color ink,
  required bool bold,
  bool serif = true,
}) async {
  final old = line.text;
  var p = 0;
  while (p < old.length && p < newText.length && old[p] == newText[p]) {
    p++;
  }
  // keep whole words of the unchanged start only (letters inside a changed word are redrawn)
  bool intact(int k) => (k >= old.length || old[k] == ' ') && (k >= newText.length || newText[k] == ' ');
  if (!intact(p)) {
    while (p > 0 && old[p - 1] != ' ') {
      p--;
    }
  }
  final band = line.band;
  final inkLum = (ink.r * 255) * .3 + (ink.g * 255) * .59 + (ink.b * 255) * .11;
  final under = findUnderline(r, line);

  // cut / borrow / render the glyphs first (rendering is async)
  final cache = <String, _Glyph>{};
  final targetH = band.$2 - band.$1;
  Future<_Glyph> glyphFor(String ch, int oldIndex) async {
    if (oldIndex >= 0 && oldIndex < line.chars.length && line.chars[oldIndex] != null && old[oldIndex] == ch) {
      return _cut(r, line.chars[oldIndex]!, band, inkLum);
    }
    final hit = cache[ch];
    if (hit != null) return hit;
    _Glyph? g;
    for (var i = 0; i < old.length && i < line.chars.length; i++) {
      if (old[i] == ch && line.chars[i] != null) {
        g = _cut(r, line.chars[i]!, band, inkLum);
        break;
      }
    }
    if (g == null) {
      // borrow the letter from the line whose size is closest (scaled to fit)
      GlyphLine? best;
      var bestI = -1;
      var bestD = double.infinity;
      for (final other in pageLines) {
        if (identical(other, line) || !other.hasChars) continue;
        final k = line.em / other.em;
        if (k < .6 || k > 1.7) continue;
        final i = other.text.indexOf(ch);
        if (i < 0 || i >= other.chars.length || other.chars[i] == null) continue;
        final d = (math.log(k)).abs();
        if (d < bestD) {
          bestD = d;
          best = other;
          bestI = i;
        }
      }
      if (best != null) {
        final src = _cut(r, best.chars[bestI]!, best.band, inkLum);
        g = _scale(src, targetH / (best.band.$2 - best.band.$1));
      }
    }
    g ??= await _render(ch, line, bold, serif);
    return cache[ch] = g;
  }

  final suffixStart = () {
    var s = 0;
    while (s < old.length - p && s < newText.length - p && old[old.length - 1 - s] == newText[newText.length - 1 - s]) {
      s++;
    }
    return s;
  }();
  final placed = <(int, _Glyph)>[]; // x, glyph
  final newChars = List<Rect?>.filled(newText.length, null);
  for (var i = 0; i < p && i < line.chars.length; i++) {
    newChars[i] = line.chars[i];
  }
  // cursor after the kept start
  double cursor;
  double eraseLeft;
  if (p == 0) {
    cursor = line.chars.firstWhere((c) => c != null, orElse: () => line.box)!.left;
    eraseLeft = line.box.left;
  } else {
    var lastRight = line.box.left;
    for (var i = 0; i < p && i < line.chars.length; i++) {
      if (line.chars[i] != null) lastRight = line.chars[i]!.right;
    }
    cursor = lastRight + (old[p - 1] == ' ' ? line.spaceWidth : line.tracking);
    // eraseInk grows its rect by 2 px and the ink by 1 px: stay clear of the kept letters
    eraseLeft = lastRight + 3;
  }
  for (var i = p; i < newText.length; i++) {
    final ch = newText[i];
    if (ch == ' ') {
      cursor += line.spaceWidth;
      continue;
    }
    final fromEnd = newText.length - i;
    final oldIndex = fromEnd <= suffixStart ? old.length - fromEnd : -1;
    final g = await glyphFor(ch, oldIndex);
    placed.add((cursor.round() - 1, g));
    newChars[i] = _inkBox(g, cursor.round() - 1, band.$1.floor());
    cursor += g.w - 2 + line.tracking;
  }
  final newRight = cursor - line.tracking;

  final area = Rect.fromLTRB(
    math.min(eraseLeft, line.box.left),
    math.min(band.$1, line.box.top) - 2,
    math.max(line.box.right, newRight) + 4,
    math.max(band.$2, under == null ? line.box.bottom : under.$2 + 2.0) + 2,
  );
  r.group(area, () {
    // clear the changed part (and its piece of underline)
    r.eraseInk(Rect.fromLTRB(eraseLeft, math.min(band.$1, line.box.top), line.box.right + 2,
        math.max(band.$2, under == null ? line.box.bottom : under.$2 + 1.0)));
    for (final (x, g) in placed) {
      r.blendAlpha(x, band.$1.floor(), g.w, g.h, g.alpha, ink);
    }
    if (under != null && newText.trim().isNotEmpty) {
      final right = newRight + (under.$4 - line.box.right).clamp(0, line.em);
      final uw = (right - under.$3).round();
      final uh = under.$2 - under.$1 + 1;
      if (uw > 0) r.blendAlpha(under.$3.round(), under.$1, uw, uh, Uint8List(uw * uh)..fillRange(0, uw * uh, 255), ink);
    }
  });
  Rect? box;
  for (final c in newChars) {
    if (c != null) box = box == null ? c : box.expandToInclude(c);
  }
  final pad = line.em * .15;
  return (newChars, (box ?? line.box).inflate(pad));
}

/// Where the ink of a placed glyph is (for the next edit of the same line).
Rect _inkBox(_Glyph g, int x, int y) {
  var t = g.h, b = -1, l = g.w, rr = -1;
  for (var j = 0; j < g.h; j++) {
    for (var i = 0; i < g.w; i++) {
      if (g.alpha[j * g.w + i] > 90) {
        t = math.min(t, j);
        b = math.max(b, j);
        l = math.min(l, i);
        rr = math.max(rr, i);
      }
    }
  }
  if (b < 0) return Rect.fromLTWH(x.toDouble(), y.toDouble(), g.w.toDouble(), g.h.toDouble());
  return Rect.fromLTRB((x + l).toDouble(), (y + t).toDouble(), (x + rr + 1).toDouble(), (y + b + 1).toDouble());
}
