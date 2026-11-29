import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:pdf_studio/scan/page_tools.dart';

Uint8List page(int w, int h, int v) {
  final p = Uint8List(w * h * 4);
  for (var i = 0; i < p.length; i += 4) {
    p[i] = v;
    p[i + 1] = v;
    p[i + 2] = v;
    p[i + 3] = 255;
  }
  return p;
}

void paint(Uint8List p, int w, int x0, int y0, int x1, int y1, List<int> c) {
  for (var y = y0; y < y1; y++) {
    for (var x = x0; x < x1; x++) {
      final i = (y * w + x) * 4;
      p[i] = c[0];
      p[i + 1] = c[1];
      p[i + 2] = c[2];
    }
  }
}

void main() {
  test('finds the fold of an open book', () {
    const w = 400, h = 300;
    final p = page(w, h, 235);
    // shadowed fold at x = 212 (soft, 20 px wide)
    for (var x = 192; x < 232; x++) {
      final v = (235 - 90 * (1 - (x - 212).abs() / 20)).round();
      paint(p, w, x, 0, x + 1, h, [v, v, v]);
    }
    final x = findSpine(p, w, h);
    expect(x, isNotNull);
    expect((x! - 212).abs(), lessThan(6));
    final (l, lw, r, rw) = splitAt(p, w, h, x);
    expect(lw + rw, w);
    expect(l.length, lw * h * 4);
    expect(r.length, rw * h * 4);
  });

  test('plain page has no fold', () {
    expect(findSpine(page(400, 300, 235), 400, 300), isNull);
  });

  test('removes a thumb at the page edge, keeps a full-width colour band', () {
    const w = 300, h = 400;
    final p = page(w, h, 238);
    paint(p, w, 0, 0, w, 30, [200, 120, 90]); // orange header band across the top
    paint(p, w, 0, 180, 45, 230, [205, 150, 120]); // thumb from the left edge
    final n = removeFingers(p, w, h);
    expect(n, greaterThan(45 * 50 * .8));
    final thumb = (200 * w + 10) * 4;
    expect(p[thumb + 2], greaterThan(200), reason: 'thumb painted with paper');
    final band = (10 * w + 150) * 4;
    expect(p[band + 1], 120, reason: 'header band untouched');
  });
}
