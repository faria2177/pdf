import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:pdf_studio/scan/image_filters.dart';

void main() {
  test('Auto Enhance keeps a green title band green (not black)', () {
    const w = 120, h = 120;
    final p = Uint8List(w * h * 4);
    void put(int x, int y, int r, int g, int b) {
      final i = (y * w + x) * 4;
      p[i] = r;
      p[i + 1] = g;
      p[i + 2] = b;
      p[i + 3] = 255;
    }

    for (var y = 0; y < h; y++) {
      for (var x = 0; x < w; x++) {
        if (y >= 4 && y < 12) {
          put(x, y, 45, 105, 70); // green header band (~7 % of the page)
        } else if (y % 10 == 5 && x > 10 && x < 100) {
          put(x, y, 45, 45, 45); // text line
        } else {
          put(x, y, 232, 228, 218); // paper
        }
      }
    }
    final out = applyScanFilter((p, w, h, ScanFilter.enhance.index));
    int at(int x, int y, int c) => out[(y * w + x) * 4 + c];
    // band: still clearly green and not crushed to black
    expect(at(60, 8, 1), greaterThan(45));
    expect(at(60, 8, 1) - at(60, 8, 0), greaterThan(25));
    // text dark, paper white
    expect(at(50, 25, 1), lessThan(70));
    expect(at(50, 40, 0), greaterThan(245));
  });

  test('a pale, dark green band as dark as the text stays green; text goes black', () {
    // Like the Pubali Bank form: bar RGB ~(70,102,95), text ~(88,88,88).
    const w = 120, h = 120;
    final p = Uint8List(w * h * 4);
    for (var y = 0; y < h; y++) {
      for (var x = 0; x < w; x++) {
        final i = (y * w + x) * 4;
        final (r, g, b) = (y >= 20 && y < 30)
            ? (70, 102, 95)
            : (y % 8 == 3 && x > 10 && x < 100)
                ? (88, 88, 88)
                : (226, 228, 222);
        p[i] = r;
        p[i + 1] = g;
        p[i + 2] = b;
        p[i + 3] = 255;
      }
    }
    final out = applyScanFilter((p, w, h, ScanFilter.enhance.index));
    int at(int x, int y, int c) => out[(y * w + x) * 4 + c];
    expect(at(60, 25, 1) - at(60, 25, 0), greaterThan(20)); // green, not grey/black
    expect(at(60, 25, 1), greaterThan(60));
    expect(at(50, 43, 0), lessThan(60)); // text black
    expect(at(50, 46, 0), greaterThan(245)); // paper white
  });
}
