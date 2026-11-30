import 'dart:typed_data';
import 'dart:ui';

import 'package:flutter_test/flutter_test.dart';
import 'package:pdf_studio/editor/page_raster.dart';
import 'package:pdf_studio/editor/text_polish.dart';

/// Cream paper (240,232,210) with a soft vertical gradient.
PageRaster _paper(int w, int h) {
  final px = Uint8List(w * h * 4);
  for (var y = 0; y < h; y++) {
    for (var x = 0; x < w; x++) {
      final i = (y * w + x) * 4;
      final shade = (y * 20 ~/ h);
      px[i] = 240 - shade;
      px[i + 1] = 232 - shade;
      px[i + 2] = 210 - shade;
      px[i + 3] = 255;
    }
  }
  return PageRaster(w, h, px);
}

void _paint(PageRaster r, Rect box, int cr, int cg, int cb) {
  for (var y = box.top.toInt(); y < box.bottom.toInt(); y++) {
    for (var x = box.left.toInt(); x < box.right.toInt(); x++) {
      final i = (y * r.w + x) * 4;
      r.px[i] = cr;
      r.px[i + 1] = cg;
      r.px[i + 2] = cb;
    }
  }
}

PageRaster _withMarks() {
  final base = _paper(200, 160);
  final px = Uint8List.fromList(base.px);
  final r0 = PageRaster(200, 160, px);
  // black "printed text" and a blue pen stroke
  _paint(r0, const Rect.fromLTWH(20, 30, 80, 6), 20, 20, 20);
  _paint(r0, const Rect.fromLTWH(20, 90, 120, 4), 30, 50, 190);
  return PageRaster(200, 160, Uint8List.fromList(r0.px));
}

(int, int, int) _at(PageRaster r, int x, int y) {
  final i = (y * r.w + x) * 4;
  return (r.px[i], r.px[i + 1], r.px[i + 2]);
}

void main() {
  test('eraseInk removes text and keeps the paper tone', () {
    final r = _withMarks();
    final n = r.eraseInk(const Rect.fromLTWH(15, 25, 95, 16));
    expect(n, greaterThan(400));
    final (cr, cg, cb) = _at(r, 50, 33);
    expect(cr, inInclusiveRange(225, 245));
    expect(cb, inInclusiveRange(195, 215)); // still cream, not white
    expect(cg, greaterThan(215));
    // the pen stroke outside the box is untouched
    expect(_at(r, 50, 91).$3, 190);
  });

  test('undo and redo restore pixels exactly', () {
    final r = _withMarks();
    final before = Uint8List.fromList(r.px);
    r.eraseInk(const Rect.fromLTWH(15, 25, 95, 16));
    final after = Uint8List.fromList(r.px);
    expect(r.undo(), isTrue);
    expect(r.px, before);
    expect(r.redo(), isTrue);
    expect(r.px, after);
  });

  test('removeHandwriting removes blue pen but keeps black print', () {
    final r = _withMarks();
    final n = r.removeHandwriting();
    expect(n, greaterThan(300));
    expect(_at(r, 60, 91).$3, lessThan(220)); // paper again (cream blue channel ~200)
    expect(_at(r, 60, 91).$1, greaterThan(220));
    expect(_at(r, 50, 33).$1, 20); // print kept
  });

  test('brush mask follows the stroke', () {
    final (rect, m) = PageRaster.brushMask(const [Offset(10, 10), Offset(40, 10)], 3);
    final w = rect.width.ceil();
    int at(double x, double y) => m[(y - rect.top).toInt() * w + (x - rect.left).toInt()];
    expect(at(25, 10), 1);
    expect(at(25, 13), 0);
  });

  test('fillPaper with a mask only paints the brush', () {
    final r = _withMarks();
    final (rect, m) = PageRaster.brushMask(const [Offset(30, 33), Offset(60, 33)], 4);
    r.fillPaper(rect, mask: m);
    expect(_at(r, 45, 33).$1, greaterThan(220));
    expect(_at(r, 90, 33).$1, 20);
    expect(r.changed, isTrue);
  });

  test('proofread fixes spacing, repeats and capitals', () {
    expect(proofread('teh  quick ,brown fox fox.It ran'), 'The quick, brown fox. It ran');
    expect(proofread('Total: 1,000.50 taka'), 'Total: 1,000.50 taka');
    expect(polish('pls send u r info asap'), 'Please send you are information as soon as possible');
  });
}
