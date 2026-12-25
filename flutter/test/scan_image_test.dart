import 'dart:typed_data';
import 'dart:math' as math;

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:pdf_studio/scan/scan_image.dart';

void main() {
  test('homography maps the four corners exactly', () {
    const from = [Offset(10, 20), Offset(210, 5), Offset(230, 300), Offset(0, 280)];
    const to = [Offset(0, 0), Offset(200, 0), Offset(200, 290), Offset(0, 290)];
    final h = homography(from, to)!;
    Offset apply(Offset p) {
      final w = h[6] * p.dx + h[7] * p.dy + 1;
      return Offset((h[0] * p.dx + h[1] * p.dy + h[2]) / w, (h[3] * p.dx + h[4] * p.dy + h[5]) / w);
    }

    for (var i = 0; i < 4; i++) {
      final m = apply(from[i]);
      expect(m.dx, closeTo(to[i].dx, 1e-6));
      expect(m.dy, closeTo(to[i].dy, 1e-6));
    }
  });

  test('degenerate points give null', () {
    const p = [Offset(0, 0), Offset(0, 0), Offset(0, 0), Offset(0, 0)];
    expect(homography(p, const [Offset(0, 0), Offset(1, 0), Offset(1, 1), Offset(0, 1)]), isNull);
  });

  test('rotating a quad four times returns it', () {
    var q = const [Offset(.1, .2), Offset(.8, .15), Offset(.9, .85), Offset(.05, .9)];
    final start = [...q];
    for (var i = 0; i < 4; i++) {
      q = rotateQuad(q, cw: true);
    }
    for (var i = 0; i < 4; i++) {
      expect((q[i] - start[i]).distance, lessThan(1e-9));
    }
    expect(rotateQuad(rotateQuad(start, cw: true), cw: false)[2], start[2]);
  });

  test('rotating a quad keeps the corners in TL, TR, BR, BL order', () {
    bool upright(List<Offset> q) =>
        q[0].dx < q[1].dx && q[3].dx < q[2].dx && q[0].dy < q[3].dy && q[1].dy < q[2].dy;
    for (final cw in [true, false]) {
      var q = const [Offset(.1, .2), Offset(.8, .15), Offset(.85, .7), Offset(.12, .75)];
      for (var i = 0; i < 4; i++) {
        q = rotateQuad(q, cw: cw);
        expect(upright(q), isTrue, reason: 'turn ${i + 1} (cw: $cw)');
      }
    }
    // one clockwise turn: the old bottom-left corner is now top-left
    final q = rotateQuad(const [Offset(0, 0), Offset(1, 0), Offset(1, .5), Offset(0, .5)], cw: true);
    expect((q[0] - const Offset(.5, 0)).distance, lessThan(1e-9));
    expect((q[2] - const Offset(1, 1)).distance, lessThan(1e-9));
  });

  group('skew estimate', () {
    // a page of text-like bars, every line tilted by [deg] degrees
    (Uint8List, int, int) page(double deg) {
      const w = 600, h = 800;
      final p = Uint8List(w * h * 4)..fillRange(0, w * h * 4, 255);
      final k = math.tan(deg * math.pi / 180);
      for (var line = 0; line < 30; line++) {
        for (var x = 50; x < w - 50; x++) {
          if ((x ~/ 9) % 5 == 4) continue; // word gaps
          final y = 60 + line * 22 + ((x - w / 2) * k).round();
          for (var dy = 0; dy < 4; dy++) {
            final yy = y + dy;
            if (yy < 0 || yy >= h) continue;
            final i = (yy * w + x) * 4;
            p[i] = p[i + 1] = p[i + 2] = 40;
          }
        }
      }
      return (p, w, h);
    }

    test('finds a 2 degree tilt in either direction', () {
      expect(estimateSkew(page(2.0))!, closeTo(2.0, 0.3));
      expect(estimateSkew(page(-1.5))!, closeTo(-1.5, 0.3));
    });

    test('a level page, or an empty one, is left alone', () {
      expect(estimateSkew(page(0.0)), isNull);
      expect(estimateSkew(page(0.3)), isNull);
      final blank = (Uint8List(600 * 800 * 4)..fillRange(0, 600 * 800 * 4, 255), 600, 800);
      expect(estimateSkew(blank), isNull);
    });
  });

  group('straightened page proportions', () {
    // A flat page photographed by a pinhole camera (focal 0.75 × long side,
    // centre in the middle), tilted [tilt] degrees about its horizontal axis.
    List<Offset> photo(double pw, double ph, double tiltDeg, {double turnDeg = 0}) {
      const iw = 4000.0, ih = 3000.0, f = 3000.0;
      final t = tiltDeg * math.pi / 180, r = turnDeg * math.pi / 180;
      Offset project(double x, double y) {
        // page plane: x right, y down; rotate about x (tilt) then about z (turn)
        final y1 = y * math.cos(t), z1 = y * math.sin(t) + 700;
        final x2 = x * math.cos(r) - y1 * math.sin(r), y2 = x * math.sin(r) + y1 * math.cos(r);
        return Offset(iw / 2 + f * x2 / z1, ih / 2 + f * y2 / z1);
      }
      return [project(-pw / 2, -ph / 2), project(pw / 2, -ph / 2), project(pw / 2, ph / 2), project(-pw / 2, ph / 2)];
    }

    for (final tilt in [0.0, 25.0, 40.0]) {
      test('A4 tilted $tilt° keeps 1:1.414', () {
        final s = straightenedSize(photo(210, 297, tilt, turnDeg: 8), 4000, 3000);
        expect(s.height / s.width, closeTo(1.41421, 0.01));
      });
    }

    test('odd page (not a standard size) gets its own true shape', () {
      final s = straightenedSize(photo(200, 260, 35), 4000, 3000);
      expect(s.height / s.width, closeTo(1.3, 0.03));
    });

    test('averaging the sides would have squashed it', () {
      final p = photo(210, 297, 40);
      final naiveH = ((p[3] - p[0]).distance + (p[2] - p[1]).distance) / 2;
      final naiveW = ((p[1] - p[0]).distance + (p[2] - p[3]).distance) / 2;
      expect(naiveH / naiveW, lessThan(1.3));
    });
  });
}
