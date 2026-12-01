import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/painting.dart';

import 'page_raster.dart';

/// A horizontal rule under a line of text: rows [top]..[bottom], from [left] to [right].
class Underline {
  const Underline(this.top, this.bottom, this.left, this.right);
  final int top, bottom;
  final double left, right;

  bool covers(int y) => y >= top - 1 && y <= bottom + 1;
}

/// A line of text on the page picture, with a box per character (pixels).
class GlyphLine {
  GlyphLine(this.box, this.text, this.chars, {this.under});
  final Rect box;
  final String text;

  /// One entry per UTF-16 unit of [text]; null for spaces or when unknown.
  final List<Rect?> chars;

  /// The line's underline, if it has one (kept out of the letter shapes).
  final Underline? under;

  bool get hasChars => chars.length == text.length && chars.any((c) => c != null);

  // measured once
  double? _baseline, _em;
  double? stroke;

  static const flat = 'acemnorsuvwxzACEHIKLMNORSTUVWXZ0123456789';
  static const _tall = 'ABCDEFGHIJKLMNOPRSTUVWXYZ0123456789bdfhklt';

  double _median(List<double> v, double fallback) {
    if (v.isEmpty) return fallback;
    v.sort();
    return v[v.length ~/ 2];
  }

  /// Text baseline (y of the bottom of letters without descenders).
  double get baseline => _baseline ??= _median([
        for (var i = 0; i < text.length && i < chars.length; i++)
          if (chars[i] != null && flat.contains(text[i])) chars[i]!.bottom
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

double _lum(Uint8List p, int i) => (p[i] * 77 + p[i + 1] * 150 + p[i + 2] * 29) / 256;

bool _ink(PageRaster r, int x, int y, [double margin = 55]) {
  final (pr, pg, pb) = r.paperAt(x, y);
  return _lum(r.px, (y * r.w + x) * 4) < pr * .3 + pg * .59 + pb * .11 - margin;
}

/// Finds a rule under the text in [box] (or just below it): rows where one
/// unbroken run of ink spans most of the line. Letters never do that, so this
/// tells an underline apart from the text itself.
Underline? detectUnderline(PageRaster r, Rect box) {
  final x0 = box.left.floor().clamp(0, r.w - 1), x1 = box.right.ceil().clamp(1, r.w);
  final width = x1 - x0;
  if (width < 16) return null;
  final ys = (box.top + box.height * .45).floor(), ye = (box.bottom + box.height * .35).ceil();
  final rows = <int>[];
  var left = x1.toDouble(), right = x0.toDouble();
  for (var y = math.max(0, ys); y < math.min(r.h, ye); y++) {
    var run = 0, best = 0, bestEnd = 0;
    for (var x = x0; x < x1; x++) {
      if (_ink(r, x, y, 60)) {
        run++;
        if (run > best) {
          best = run;
          bestEnd = x;
        }
      } else {
        run = 0;
      }
    }
    if (best > math.max(16, width * .45)) {
      if (rows.isNotEmpty && y - rows.last > 2) break; // a second rule further down: not ours
      rows.add(y);
      left = math.min(left, (bestEnd - best + 1).toDouble());
      right = math.max(right, bestEnd + 1.0);
    }
  }
  if (rows.isEmpty || rows.length > math.max(3, box.height * .25)) return null;
  return Underline(rows.first, rows.last, left, right);
}

/// Splits a line into glyph blobs by the gaps between ink columns (the
/// underline left out). Returns boxes for the non-space characters, or empty
/// when the blob count doesn't match the text.
List<Rect?> segmentLine(PageRaster r, Rect box, String text, {Underline? under}) {
  final x0 = box.left.floor().clamp(0, r.w - 1), x1 = box.right.ceil().clamp(0, r.w);
  final y0 = box.top.floor().clamp(0, r.h - 1), y1 = box.bottom.ceil().clamp(0, r.h);
  if (x1 - x0 < 4 || y1 - y0 < 4) return const [];
  final col = List<bool>.filled(x1 - x0, false);
  final top = List<int>.filled(x1 - x0, 1 << 30), bot = List<int>.filled(x1 - x0, -1);
  for (var x = x0; x < x1; x++) {
    for (var y = y0; y < y1; y++) {
      if (under != null && under.covers(y)) continue;
      if (_ink(r, x, y, 60)) {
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
    widths.add(text[i] == ' '
        ? PageRaster.textWidth('a a', 20) - PageRaster.textWidth('aa', 20)
        : PageRaster.textWidth(text[i], 20));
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
/// to its neighbours, cut tight (the underline left out). When the ink splits
/// into exactly one blob per letter, those blobs are used as they are.
List<Rect?> refineChars(PageRaster r, Rect box, String text, List<Rect?> rough, {Underline? under}) {
  if (rough.length != text.length) return rough;
  final exact = segmentLine(r, box, text, under: under);
  if (exact.isNotEmpty) return exact;
  final x0 = box.left.floor().clamp(0, r.w - 1), x1 = box.right.ceil().clamp(1, r.w);
  final y0 = box.top.floor().clamp(0, r.h - 1), y1 = box.bottom.ceil().clamp(1, r.h);
  final idx = [for (var i = 0; i < text.length; i++) if (rough[i] != null) i];
  final out = List<Rect?>.filled(text.length, null);
  for (var k = 0; k < idx.length; k++) {
    final c = rough[idx[k]]!;
    final lo = k == 0 ? box.left : (rough[idx[k - 1]]!.right + c.left) / 2;
    final hi = k == idx.length - 1 ? box.right : (c.right + rough[idx[k + 1]]!.left) / 2;
    var l = 1 << 30, t = 1 << 30, rr = -1, b = -1;
    for (var x = math.max(x0, lo.floor()); x < math.min(x1, hi.ceil()); x++) {
      for (var y = y0; y < y1; y++) {
        if (under != null && under.covers(y)) continue;
        if (!_ink(r, x, y)) continue;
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

  /// First and last row with solid ink (-1 when empty).
  (int, int) get rows {
    var t = -1, b = -1;
    for (var y = 0; y < h; y++) {
      for (var x = 0; x < w; x++) {
        if (alpha[y * w + x] > 110) {
          if (t < 0) t = y;
          b = y;
          break;
        }
      }
    }
    return (t, b);
  }

  /// Typical thickness of vertical strokes (median horizontal run of ink in
  /// the middle of the letter), in pixels.
  double get stroke {
    final (t, b) = rows;
    if (t < 0) return 0;
    final runs = <int>[];
    final y0 = t + ((b - t) * .3).round(), y1 = t + ((b - t) * .75).round();
    for (var y = y0; y <= y1; y++) {
      var run = 0;
      for (var x = 0; x <= w; x++) {
        if (x < w && alpha[y * w + x] > 110) {
          run++;
        } else if (run > 0) {
          runs.add(run);
          run = 0;
        }
      }
    }
    if (runs.isEmpty) return 0;
    runs.sort();
    return runs[runs.length ~/ 2].toDouble();
  }
}

/// Ink coverage of [rect] (x) within the line band (y); rows of [skip] (the
/// underline) are left empty so no piece of rule travels with the letter.
_Glyph _cut(PageRaster r, Rect rect, (double, double) band, double inkLum, {Underline? skip}) {
  final x0 = (rect.left - 1).floor().clamp(0, r.w - 1), x1 = (rect.right + 1).ceil().clamp(1, r.w);
  final y0 = band.$1.floor().clamp(0, r.h - 1), y1 = band.$2.ceil().clamp(1, r.h);
  final w = math.max(1, x1 - x0), h = math.max(1, y1 - y0);
  final a = Uint8List(w * h);
  for (var y = 0; y < h; y++) {
    final gy = y0 + y;
    if (gy >= r.h || (skip != null && skip.covers(gy))) continue;
    for (var x = 0; x < w; x++) {
      final gx = x0 + x;
      if (gx >= r.w) continue;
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
    final sy = ((y + .5) / k - .5).clamp(0.0, g.h - 1.0);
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

/// Thicker strokes: each pixel takes the strongest of its [n] left neighbours
/// (the letter grows [n] px wider, like a bolder cut of the same font).
_Glyph _dilate(_Glyph g, int n) {
  final w = g.w + n;
  final a = Uint8List(w * g.h);
  for (var y = 0; y < g.h; y++) {
    for (var x = 0; x < w; x++) {
      var m = 0;
      for (var k = 0; k <= n; k++) {
        final sx = x - k;
        if (sx >= 0 && sx < g.w) m = math.max(m, g.alpha[y * g.w + sx]);
      }
      a[y * w + x] = m;
    }
  }
  return _Glyph(w, g.h, a);
}

/// Thinner strokes: each pixel takes the weakest of itself and its side neighbours.
_Glyph _erode(_Glyph g) {
  final a = Uint8List(g.w * g.h);
  for (var y = 0; y < g.h; y++) {
    for (var x = 0; x < g.w; x++) {
      var m = g.alpha[y * g.w + x];
      if (x > 0) m = math.min(m, g.alpha[y * g.w + x - 1]);
      if (x + 1 < g.w) m = math.min(m, g.alpha[y * g.w + x + 1]);
      a[y * g.w + x] = m;
    }
  }
  return _Glyph(g.w, g.h, a);
}

/// Brings a borrowed letter to the stroke weight of the line it goes into.
_Glyph _matchWeight(_Glyph g, double target) {
  if (target <= 0) return g;
  final s = g.stroke;
  if (s <= 0) return g;
  final d = target - s;
  if (d >= .8) return _dilate(g, d.round().clamp(1, 6));
  if (d <= -.8 && s > 2) return _erode(g);
  return g;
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

/// The line's underline (as found when the page was read, or looked up now).
Underline? findUnderline(PageRaster r, GlyphLine line) => line.under ?? detectUnderline(r, line.box);

const _descenders = 'gjpqyQ,;()[]{}|/@_';

/// Stroke weight of [line]: the median over a few of its own letters.
double lineStroke(PageRaster r, GlyphLine line, double inkLum) {
  if (line.stroke != null) return line.stroke!;
  final s = <double>[];
  for (var i = 0; i < line.text.length && i < line.chars.length && s.length < 8; i++) {
    final c = line.chars[i];
    if (c == null || !'nmuhoadbpqcexrIilTHN'.contains(line.text[i])) continue;
    final v = _cut(r, c, line.band, inkLum, skip: line.under).stroke;
    if (v > 0) s.add(v);
  }
  if (s.isEmpty) return line.stroke = 0;
  s.sort();
  return line.stroke = s[s.length ~/ 2];
}

/// Rewrites [line] as [newText] in the page's own lettering: the unchanged
/// start stays as it is, every other letter is cut from the same line (or
/// another line of the same size), so the font, size, weight and colour match.
/// Borrowed letters are scaled to the line's size, set on its baseline and
/// brought to its stroke weight. Letters that appear nowhere on the page are
/// drawn with a close system font. One undo step. Returns the new letter boxes
/// and line box.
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
  final targetStroke = lineStroke(r, line, inkLum);
  final baselineInBand = line.baseline - band.$1.floor();

  // cut / borrow / render the glyphs first (rendering is async)
  final cache = <String, _Glyph>{};
  final targetH = band.$2 - band.$1;
  Future<_Glyph> glyphFor(String ch, int oldIndex) async {
    if (oldIndex >= 0 && oldIndex < line.chars.length && line.chars[oldIndex] != null && old[oldIndex] == ch) {
      return _cut(r, line.chars[oldIndex]!, band, inkLum, skip: under);
    }
    final hit = cache[ch];
    if (hit != null) return hit;
    _Glyph? g;
    for (var i = 0; i < old.length && i < line.chars.length; i++) {
      if (old[i] == ch && line.chars[i] != null) {
        g = _cut(r, line.chars[i]!, band, inkLum, skip: under);
        break;
      }
    }
    if (g == null) {
      // borrow the letter from the line closest in size and weight (scaled to fit)
      GlyphLine? best;
      var bestI = -1;
      var bestD = double.infinity;
      for (final other in pageLines) {
        if (identical(other, line) || !other.hasChars) continue;
        final k = line.em / other.em;
        if (k < .6 || k > 1.7) continue;
        final i = other.text.indexOf(ch);
        if (i < 0 || i >= other.chars.length || other.chars[i] == null) continue;
        final ts = targetStroke > 0 ? targetStroke : 1;
        final os = lineStroke(r, other, inkLum) * k;
        final d = (math.log(k)).abs() + (os > 0 ? (math.log(os / ts)).abs() * .8 : .5);
        if (d < bestD) {
          bestD = d;
          best = other;
          bestI = i;
        }
      }
      if (best != null) {
        final src = _cut(r, best.chars[bestI]!, best.band, inkLum, skip: best.under);
        g = _matchWeight(_scale(src, targetH / (best.band.$2 - best.band.$1)), targetStroke);
      }
    }
    g ??= _matchWeight(await _render(ch, line, bold, serif), targetStroke);
    return cache[ch] = g;
  }

  final suffixStart = () {
    var s = 0;
    while (s < old.length - p && s < newText.length - p && old[old.length - 1 - s] == newText[newText.length - 1 - s]) {
      s++;
    }
    return s;
  }();
  final placed = <(int, int, _Glyph)>[]; // x, y, glyph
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
  var lastGlyphRight = cursor;
  for (var i = p; i < newText.length; i++) {
    final ch = newText[i];
    if (ch == ' ') {
      cursor += line.spaceWidth;
      continue;
    }
    final fromEnd = newText.length - i;
    final oldIndex = fromEnd <= suffixStart ? old.length - fromEnd : -1;
    final g = await glyphFor(ch, oldIndex);
    // sit the letter on the baseline (letters without a descender)
    var dy = 0;
    if (!_descenders.contains(ch)) {
      final (_, bottom) = g.rows;
      if (bottom >= 0) dy = (baselineInBand - (bottom + 1)).round().clamp(-(g.h ~/ 3), g.h ~/ 3);
    }
    final x = cursor.round() - 1, y = band.$1.floor() + dy;
    placed.add((x, y, g));
    newChars[i] = _inkBox(g, x, y);
    lastGlyphRight = newChars[i]!.right;
    cursor += g.w - 2 + line.tracking;
  }

  final area = Rect.fromLTRB(
    math.min(eraseLeft, line.box.left),
    math.min(band.$1, line.box.top) - 4,
    math.max(line.box.right, cursor) + 6,
    math.max(band.$2, under == null ? line.box.bottom : under.bottom + 2.0) + 4,
  );
  r.group(area, () {
    // clear the changed part (and its piece of underline)
    r.eraseInk(Rect.fromLTRB(eraseLeft, math.min(band.$1, line.box.top), line.box.right + 2,
        math.max(band.$2, under == null ? line.box.bottom : under.bottom + 1.0)));
    for (final (x, y, g) in placed) {
      r.blendAlpha(x, y, g.w, g.h, g.alpha, ink);
    }
    if (under != null && newText.trim().isNotEmpty) {
      // the rule runs as far past the last letter as it did before
      var oldLast = line.box.left;
      for (final c in line.chars) {
        if (c != null) oldLast = math.max(oldLast, c.right);
      }
      final overhang = (under.right - oldLast).clamp(0.0, line.em);
      final right = (placed.isEmpty ? oldLast : lastGlyphRight) + overhang;
      final uw = (right - under.left).round();
      final uh = under.bottom - under.top + 1;
      if (uw > 0) r.blendAlpha(under.left.round(), under.top, uw, uh, Uint8List(uw * uh)..fillRange(0, uw * uh, 255), ink);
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
