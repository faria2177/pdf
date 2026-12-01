import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:pdf_studio/scan/page_tools.dart';

const w = 600, h = 420;

double bend(int x) => 24 * math.pow((x / w - .5) * 2, 2).toDouble();

Uint8List curvedPage() {
  final px = Uint8List(w * h * 4)..fillRange(0, w * h * 4, 245);
  for (var line = 60; line < 380; line += 28) {
    for (var x = 20; x < w - 20; x++) {
      if ((x ~/ 9) % 4 == 3) continue; // word gaps
      final y0 = (line + bend(x)).round();
      for (var y = y0; y < y0 + 4; y++) {
        final i = (y * w + x) * 4;
        px[i] = px[i + 1] = px[i + 2] = 30;
      }
    }
  }
  return px;
}

/// Row of the first dark pixel at or below [from] in column [x].
int lineAt(Uint8List px, int x, int from) {
  for (var y = from; y < h; y++) {
    if (px[(y * w + x) * 4] < 120) return y;
  }
  return -1;
}

void main() {
  test('curved book lines become straight', () {
    final px = curvedPage();
    final before = (lineAt(px, 30, 150) - lineAt(px, 300, 150)).abs();
    expect(before, greaterThan(15));
    final moved = dewarpLines(px, w, h);
    expect(moved, greaterThan(10));
    // the same text line now sits on the same row at the edge and in the middle
    final mid = lineAt(px, 300, 150);
    final edge = lineAt(px, 30, mid - 10);
    expect((edge - mid).abs(), lessThanOrEqualTo(4));
  });

  test('straight page is left alone', () {
    final px = Uint8List(w * h * 4)..fillRange(0, w * h * 4, 245);
    for (var line = 60; line < 380; line += 28) {
      for (var x = 20; x < w - 20; x++) {
        for (var y = line; y < line + 4; y++) {
          px[(y * w + x) * 4] = px[(y * w + x) * 4 + 1] = px[(y * w + x) * 4 + 2] = 30;
        }
      }
    }
    final copy = Uint8List.fromList(px);
    expect(dewarpLines(px, w, h), 0);
    expect(px, copy);
  });
}
