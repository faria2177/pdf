import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui';

import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:pdf_studio/editor/glyph_text.dart';
import 'package:pdf_studio/editor/page_raster.dart';

/// Edit Text on a scanned-looking page (Times-like serif, bold underlined
/// heading, regular body): the rewritten line is compared with the same text
/// typeset for real. Letter boxes come from the ink only (like an OCR'd scan).
const dir = 'test/fixtures/glyph';

(Uint8List, int, int) load(String name) {
  final im = img.decodePng(File('$dir/$name').readAsBytesSync())!.convert(numChannels: 4);
  return (im.getBytes(order: img.ChannelOrder.rgba), im.width, im.height);
}

/// Best overlap of dark pixels between [a] (page crop) and [b] (truth) over small shifts.
double iou(Uint8List a, int aw, Rect crop, Uint8List b, int bw, int bh) {
  var best = 0.0;
  for (var dy = -3; dy <= 3; dy++) {
    for (var dx = -6; dx <= 6; dx++) {
      var inter = 0, union = 0;
      for (var y = 0; y < bh; y++) {
        for (var x = 0; x < bw; x++) {
          final ax = crop.left.toInt() + x + dx, ay = crop.top.toInt() + y + dy;
          final ia = ax >= 0 && ay >= 0 && ax < aw && a[(ay * aw + ax) * 4] < 120;
          final ib = b[(y * bw + x) * 4] < 120;
          if (ia && ib) inter++;
          if (ia || ib) union++;
        }
      }
      if (union > 0) best = math.max(best, inter / union);
    }
  }
  return best;
}

void main() {
  final meta = jsonDecode(File('$dir/meta.json').readAsStringSync()) as Map;
  final (page, w, h) = load('page.png');

  (PageRaster, List<GlyphLine>, List<(Color, bool)>) setup() {
    final r = PageRaster(w, h, Uint8List.fromList(page));
    final lines = <GlyphLine>[];
    final styles = <(Color, bool)>[];
    for (final l in meta['lines'] as List) {
      final b = (l['box'] as List).map((v) => (v as num).toDouble()).toList();
      final box = Rect.fromLTRB(b[0], b[1], b[2], b[3]);
      final text = l['text'] as String;
      final under = detectUnderline(r, box);
      final chars = refineChars(r, box, text, approxChars(box, text), under: under);
      lines.add(GlyphLine(box, text, chars, under: under));
      styles.add(r.inkStyle(box));
    }
    return (r, lines, styles);
  }

  test('underline is found and kept out of the letters', () {
    final (_, lines, _) = setup();
    expect(lines[0].under, isNotNull);
    expect(lines[1].under, isNull);
    expect(lines[0].chars.where((c) => c != null).length, 6);
  });

  final cases = meta['cases'] as List;
  final scores = <String, double>{};
  for (var n = 0; n < cases.length; n++) {
    final c = cases[n] as Map;
    test('rewrite "${c['text']}" looks like the real typesetting', () async {
      final (r, lines, styles) = setup();
      final li = c['line'] as int;
      final line = lines[li];
      final (ink, bold) = styles[li];
      await rewriteLine(r, line, c['text'] as String, [for (final l in lines) if (l != line) l], ink: ink, bold: bold);
      final (truth, tw, th) = load(c['truth'] as String);
      final cr = (c['crop'] as List).map((v) => (v as num).toDouble()).toList();
      final crop = Rect.fromLTWH(cr[0], cr[1], tw.toDouble(), th.toDouble());
      final score = iou(r.px, r.w, crop, truth, tw, th);
      scores[c['text'] as String] = score;
      // picture for review: result above, truth below
      final out = img.Image(width: tw, height: th * 2);
      for (var y = 0; y < th; y++) {
        for (var x = 0; x < tw; x++) {
          final i = ((crop.top.toInt() + y) * r.w + crop.left.toInt() + x) * 4;
          out.setPixelRgb(x, y, r.px[i], r.px[i + 1], r.px[i + 2]);
          final t = (y * tw + x) * 4;
          out.setPixelRgb(x, y + th, truth[t], truth[t + 1], truth[t + 2]);
        }
      }
      Directory('build/glyph_out').createSync(recursive: true);
      File('build/glyph_out/case_$n.png').writeAsBytesSync(img.encodePng(out));
      // ignore: avoid_print
      print('GLYPH ${c['text']}: IoU ${score.toStringAsFixed(3)}');
      // a word set with the line's own letters must match almost exactly; one that
      // borrows most letters from a regular line (bold "Monthly") only roughly
      expect(score, greaterThan(c['text'] == 'Monthly Income' ? .42 : .9));
    });
  }
  tearDownAll(() {
    // ignore: avoid_print
    print('GLYPH scores $scores');
  });
}
