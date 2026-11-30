import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:pdf_studio/utils/pptx_writer.dart';

void main() {
  test('picture pptx has every part', () {
    final jpg = Uint8List.fromList(img.encodeJpg(img.Image(width: 60, height: 80)));
    final pptx = buildPicturePptx([jpg, jpg], widthPt: 595, heightPt: 842, title: 'A & B');
    final a = ZipDecoder().decodeBytes(pptx);
    for (final n in [
      '[Content_Types].xml',
      'ppt/presentation.xml',
      'ppt/slides/slide1.xml',
      'ppt/slides/slide2.xml',
      'ppt/media/image2.jpeg',
      'ppt/theme/theme1.xml',
    ]) {
      expect(a.findFile(n), isNotNull, reason: n);
    }
    expect(utf8.decode(a.findFile('ppt/presentation.xml')!.readBytes()!), contains('cx="7556500"'));
    if (Platform.environment['EXACT_DUMP'] == '1') {
      // ignore: avoid_print
      print('PPTX_B64 ${base64.encode(pptx)}');
    }
  });
}
