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

  // A page with a dark phone shadow in one corner (the Grayscale / Lighten
  // thumbnails showed it as a black blotch).
  Uint8List shadowedPage(int w, int h) {
    final p = Uint8List(w * h * 4);
    for (var y = 0; y < h; y++) {
      for (var x = 0; x < w; x++) {
        final d = math.sqrt(math.pow(x - w, 2) + math.pow(y - h, 2)) / (w * .55);
        final light = d < 1 ? .45 + .55 * d : 1.0; // dark towards bottom-right
        final text = y % 12 == 6 && x > 10 && x < w - 10;
        final base = text ? 40.0 : 225.0;
        final i = (y * w + x) * 4;
        p[i] = (base * light).round();
        p[i + 1] = (base * light).round();
        p[i + 2] = (base * light * .97).round();
        p[i + 3] = 255;
      }
    }
    return p;
  }

  for (final f in [ScanFilter.gray, ScanFilter.lighten, ScanFilter.magic, ScanFilter.enhance]) {
    test('${f.label}: shadowed corner comes out as white paper, text stays dark', () {
      const w = 160, h = 200;
      final out = applyScanFilter((shadowedPage(w, h), w, h, f.index));
      int lum(int x, int y) {
        final i = (y * w + x) * 4;
        return (out[i] * 77 + out[i + 1] * 150 + out[i + 2] * 29) >> 8;
      }
      expect(lum(w - 8, h - 9), greaterThan(225), reason: 'paper in the shadow');
      expect(lum(20, 9), greaterThan(230), reason: 'paper in the light');
      expect(lum(80, 6), lessThan(110), reason: 'text in the light');
      expect(lum(w - 30, h - 26), lessThan(130), reason: 'text in the shadow'); // row 174 is a text line
    });
  }

  test('Auto (CamScanner look): paper stays off-white, text black, a dark side is lifted', () {
    const w = 160, h = 200;
    final src = shadowedPage(w, h);
    final out = applyScanFilter((src, w, h, ScanFilter.auto.index));
    int lum(Uint8List b, int x, int y) {
      final i = (y * w + x) * 4;
      return (b[i] * 77 + b[i + 1] * 150 + b[i + 2] * 29) >> 8;
    }

    // paper in the light: bright but not bleached to pure white
    expect(lum(out, 20, 9), inInclusiveRange(238, 254));
    // text in the light: deep black
    expect(lum(out, 80, 6), lessThan(70));
    // the shadowed corner is lifted well above where it started
    expect(lum(out, w - 8, h - 9), greaterThan(lum(src, w - 8, h - 9) + 40));
    expect(lum(out, w - 8, h - 9), greaterThan(170));
    // far less than the ~80 % pure white of Auto Enhance / Magic Color
    var white = 0;
    for (var i = 0; i < out.length; i += 4) {
      if (out[i] >= 253 && out[i + 1] >= 253 && out[i + 2] >= 253) white++;
    }
    expect(white / (w * h), lessThan(0.6));
  });

  test('adjust at 50/50/50 changes nothing; more contrast/brightness move the right way', () {
    const w = 40, h = 40;
    final p = Uint8List(w * h * 4);
    for (var i = 0; i < p.length; i += 4) {
      final v = (i ~/ 4) % w * 6;
      p[i] = v;
      p[i + 1] = v;
      p[i + 2] = v;
      p[i + 3] = 255;
    }
    expect(applyScanAdjust((p, w, h, 50, 50, 50)), p);
    final mid = 20 * 4; // value 120
    expect(applyScanAdjust((p, w, h, 50, 90, 50))[mid], greaterThan(p[mid]));
    expect(applyScanAdjust((p, w, h, 50, 10, 50))[mid], lessThan(p[mid]));
    final dark = 4 * 4; // value 24
    expect(applyScanAdjust((p, w, h, 90, 50, 50))[dark], lessThan(p[dark]));
  });
}
