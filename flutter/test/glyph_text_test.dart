import 'dart:typed_data';
import 'dart:ui';

import 'package:flutter_test/flutter_test.dart';
import 'package:pdf_studio/editor/glyph_text.dart';
import 'package:pdf_studio/editor/page_raster.dart';

const w = 300, h = 60;

/// "A" = solid block, "B" = hollow block (2 px border), on light paper.
(PageRaster, GlyphLine) page() {
  final px = Uint8List(w * h * 4)..fillRange(0, w * h * 4, 240);
  void block(int x0, bool hollow) {
    for (var y = 20; y < 34; y++) {
      for (var x = x0; x < x0 + 10; x++) {
        final edge = x < x0 + 2 || x >= x0 + 8 || y < 22 || y >= 32;
        if (hollow && !edge) continue;
        final i = (y * w + x) * 4;
        px[i] = px[i + 1] = px[i + 2] = 15;
      }
    }
  }

  block(20, false);
  block(34, true);
  block(60, false);
  block(74, true);
  final r = PageRaster(w, h, px);
  Rect c(int x) => Rect.fromLTRB(x.toDouble(), 20, x + 10.0, 34);
  final line = GlyphLine(const Rect.fromLTRB(18, 18, 86, 36), 'AB AB', [c(20), c(34), null, c(60), c(74)]);
  return (r, line);
}

int lum(PageRaster r, int x, int y) => r.px[(y * w + x) * 4];

void main() {
  test('deleting a word keeps the rest of the line untouched', () async {
    final (r, line) = page();
    final (chars, _) = await rewriteLine(r, line, 'AB', const [], ink: const Color(0xFF0F0F0F), bold: false);
    expect(lum(r, 25, 27), lessThan(60)); // first A stays
    expect(lum(r, 65, 27), greaterThan(200)); // second word gone
    expect(lum(r, 79, 23), greaterThan(200));
    expect(chars.length, 2);
  });

  test('new text reuses the page letters', () async {
    final (r, line) = page();
    await rewriteLine(r, line, 'BA', const [], ink: const Color(0xFF0F0F0F), bold: false);
    expect(lum(r, 25, 27), greaterThan(200)); // B (hollow) now first
    expect(lum(r, 21, 27), lessThan(80)); // its border
    expect(lum(r, 39, 27), lessThan(80)); // A (solid) second
    expect(r.undo(), isTrue); // one undo step
    expect(lum(r, 25, 27), 15);
  });
}
