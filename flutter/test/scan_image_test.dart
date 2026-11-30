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
}
