// Host test for the exact-layout Word/Excel converter on an (anonymised)
// admit-card PDF layout made by tool/make_layout_fixture.py.
//
// Prints the model and, with EXACT_DUMP=1, the .docx/.xlsx as base64 so CI
// output can be inspected.
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:pdf_studio/convert/exact_convert.dart';
import 'package:pdf_studio/convert/layout_analyzer.dart';
import 'package:pdf_studio/convert/layout_model.dart';

void main() {
  final json = jsonDecode(File('test/fixtures/admit_card_layout.json').readAsStringSync()) as Map;
  final pages = [for (final p in json['pages'] as List) PPage.fromMap(p as Map)];

  test('admit card structure', () {
    final m = ExactConvert.analyze(pages).first;
    for (final b in m.blocks) {
      // ignore: avoid_print
      print(switch (b) {
        ParaBlock() => 'PARA ${b.align.name}${b.listNumber != null ? ' #${b.listNumber}' : ''} '
            '${runsText(b.runs).substring(0, runsText(b.runs).length.clamp(0, 70))}',
        KvBlock() => 'KV ${b.rows.length} rows side=${b.side != null} '
            '${b.rows.map((r) => '${runsText(r.label)}=${r.values.map(runsText).join('|')}').join(' ; ')}',
        TableBlock() => 'TABLE ${b.rows.length}x${b.xs.length - 1} header=${b.header} '
            '${b.rows.map((r) => r.map((c) => c.text.replaceAll('\n', '/')).join(' | ')).join(' // ')}',
        ImageBlock() => 'IMAGE ${b.align.name} ${b.image.w.round()}x${b.image.h.round()}',
        _ => 'BLOCK',
      });
    }
    final kinds = m.blocks.map((b) => b.runtimeType.toString()).toList();
    expect(kinds.where((k) => k == 'KvBlock').length, 1);
    expect(kinds.where((k) => k == 'TableBlock').length, 1);
    final kv = m.blocks.whereType<KvBlock>().single;
    expect(kv.side, isNotNull, reason: 'photo beside the details');
    expect(kv.rows.length, 7);
    final list = m.blocks.whereType<ParaBlock>().where((p) => p.listNumber != null).toList();
    expect(list.map((p) => p.listNumber), [1, 2, 3, 4, 5, 6, 7, 8, 9, 10]);
    expect(list[1].runs.any((r) => r.bold && r.text.contains('copying')), isTrue);
    final table = m.blocks.whereType<TableBlock>().single;
    expect(table.header, isTrue);
    expect(table.rows.length, 3);
    expect(table.rows[1][0].lines.length, 2);
    final titles = m.blocks.whereType<ParaBlock>().where((p) => p.align == Align.center).map((p) => runsText(p.runs)).toList();
    expect(titles, contains('TIME-TABLE'));
    expect(m.blocks.whereType<ImageBlock>().length, 2);
  });

  test('writes docx and xlsx', () {
    final docx = ExactConvert.docx(pages, title: 'Admit Card');
    final xlsx = ExactConvert.xlsx(pages, sheetName: 'Admit Card');
    expect(docx.length, greaterThan(2000));
    expect(xlsx.length, greaterThan(2000));
    if (Platform.environment['EXACT_DUMP'] == '1') {
      for (final (name, bytes) in [('docx', docx), ('xlsx', xlsx)]) {
        final b64 = base64Encode(bytes);
        for (var i = 0; i < b64.length; i += 800) {
          // ignore: avoid_print
          print('DUMP $name ${i ~/ 800} ${b64.substring(i, (i + 800).clamp(0, b64.length))}');
        }
      }
    }
  });
}
