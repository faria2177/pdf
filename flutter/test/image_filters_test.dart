import 'dart:math' as math;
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

  test('ID card: a faint bluish shadow turns white without blotches; a green panel keeps its colour', () {
    const w = 240, h = 150;
    final p = Uint8List(w * h * 4);
    var seed = 7;
    int noise() {
      seed = (seed * 1103515245 + 12345) & 0x7fffffff;
      return (seed >> 16) % 9 - 4; // -4..4
    }

    for (var y = 0; y < h; y++) {
      for (var x = 0; x < w; x++) {
        final i = (y * w + x) * 4;
        var (r, g, b) = (240, 240, 238);
        // bluish shadow over the lower right
        final m = ((x - 90) / 30).clamp(0.0, 1.0) * ((y - 80) / 20).clamp(0.0, 1.0);
        r = (r * (1 - .11 * m)).round();
        g = (g * (1 - .07 * m)).round();
        b = (b * (1 - .02 * m)).round();
        if (y >= 115 && y < 145 && x >= 5 && x < 75) (r, g, b) = (170, 200, 150); // green panel
        if (y >= 40 && y < 46 && x > 20 && x < 220) (r, g, b) = (40, 90, 70); // text
        final n = noise();
        p[i] = (r + n).clamp(0, 255);
        p[i + 1] = (g + n).clamp(0, 255);
        p[i + 2] = (b + n).clamp(0, 255);
        p[i + 3] = 255;
      }
    }
    final out = applyScanFilter((p, w, h, ScanFilter.enhance.index));
    // shadow area: white and even
    var minV = 255, sumBlueCast = 0, n = 0;
    for (var y = 110; y < 145; y++) {
      for (var x = 140; x < 235; x++) {
        final i = (y * w + x) * 4;
        minV = [minV, out[i], out[i + 1], out[i + 2]].reduce(math.min);
        sumBlueCast += out[i + 2] - out[i];
        n++;
      }
    }
    expect(minV, greaterThan(232), reason: 'shadow should be white, no blotches');
    expect(sumBlueCast / n, lessThan(6), reason: 'no blue cast left');
    // green panel still green
    final gi = (130 * w + 40) * 4;
    expect(out[gi + 1] - out[gi], greaterThan(15));
    expect(out[gi + 1], lessThan(245));
  });
}
