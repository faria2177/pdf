import 'dart:convert';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:archive/archive.dart';

import '../utils/office_writers.dart' show xmlEscape, columnName;
import 'layout_analyzer.dart';

/// Excel sheet laid out like the PDF: merged title rows, label/value rows
/// (several "Label: value" pairs on one PDF line become separate rows),
/// numbered instructions as wrapped rows, the original pictures placed where
/// they were, and ruled tables as bordered cells with a shaded header — table
/// columns holding two facts ("10-Oct-2026 / Saturday", "Subject - (101)")
/// are split into their own columns so the data can be sorted and filtered.
class ExactXlsxWriter {
  ExactXlsxWriter({this.sheetName = 'Sheet1'});
  final String sheetName;

  final _rows = <_Row>[];
  final _images = <_Pic>[];
  final _styles = _Styles();
  List<double> _colPt = const [];
  double _left = 0;
  double _contentW = 500;

  /// Columns are fixed by the first page (by its widest table).
  void addPage(PageModel page) {
    if (_colPt.isEmpty) _setupColumns(page);
    if (_rows.isNotEmpty) _rows.add(_Row(12)); // blank row between pages
    double? prevBottom;
    for (final b in page.blocks) {
      if (prevBottom != null) {
        final gap = b.top - prevBottom;
        final size = b is ParaBlock ? b.size : 10.0;
        if (gap > size * 1.3) _rows.add(_Row(math.min(gap * .6, 22)));
      }
      switch (b) {
        case KvBlock():
          _kv(b);
        case TableBlock():
          _table(b);
        case ImageBlock():
          _image(b);
        case ParaBlock():
          _para(b);
      }
      prevBottom = b.bottom;
    }
  }

  int get _n => _colPt.length;

  void _setupColumns(PageModel page) {
    _left = page.left;
    _contentW = page.contentWidth;
    TableBlock? widest;
    for (final b in page.blocks) {
      if (b is TableBlock && (widest == null || b.xs.length > widest.xs.length)) widest = b;
    }
    List<double> cols;
    if (widest != null) {
      cols = [for (final c in _splitTable(widest)) c.width];
    } else {
      cols = List.filled(4, _contentW / 4);
    }
    // a label/value block needs at least label + value (+ photo) columns
    final kv = page.blocks.whereType<KvBlock>().firstOrNull;
    if (kv != null && cols.length < 3) cols = [kv.valueX - kv.labelX, _contentW * .55, _contentW * .25];
    var total = cols.reduce((a, b) => a + b);
    cols = [for (final c in cols) c * _contentW / total];
    // the label column must hold the longest label ("Enrollment No:")
    if (kv != null) {
      var need = 0.0;
      for (final row in kv.rows) {
        final labels = [row.label, for (final v in row.values) if (_labelled(v) != null) _labelled(v)!.$1];
        for (final runs in labels) {
          if (runs.isEmpty) continue;
          need = math.max(need, runsText(runs).length * runs.first.size * .56 + 10);
        }
      }
      if (cols.first < need && cols.length > 1) {
        final extra = need - cols.first;
        final rest = cols.skip(1).reduce((a, b) => a + b);
        cols = [need, for (final c in cols.skip(1)) c - extra * c / rest];
      }
    }
    total = cols.reduce((a, b) => a + b);
    _colPt = [for (final c in cols) c * _contentW / total];
  }

  /// Sheet column whose span holds x (page points).
  int _colAt(double x) {
    var pos = _left;
    for (var i = 0; i < _n; i++) {
      pos += _colPt[i];
      if (x < pos) return i;
    }
    return _n - 1;
  }

  double _colStart(int c) {
    var pos = _left;
    for (var i = 0; i < c; i++) {
      pos += _colPt[i];
    }
    return pos;
  }

  double _width(int c0, int c1) {
    var w = 0.0;
    for (var i = c0; i <= c1; i++) {
      w += _colPt[i];
    }
    return w;
  }

  static double _textHeight(String text, double size, double widthPt) {
    var lines = 0;
    final perLine = math.max(8, widthPt / (size * .5)).floor();
    for (final part in text.split('\n')) {
      lines += math.max(1, (part.length / perLine).ceil());
    }
    return lines * size * 1.28 + 3;
  }

  // ------------------------------------------------------------ blocks
  void _para(ParaBlock p) {
    final runs = [
      if (p.listNumber != null) Run('${p.listNumber}. ', size: p.size, font: p.runs.isEmpty ? 'Arial' : p.runs.first.font),
      ...p.runs,
    ];
    final text = runsText(runs);
    var c0 = 0, c1 = _n - 1;
    if (p.align == Align.right) c0 = math.min(_n - 1, (_n / 2).floor());
    final wrap = p.listNumber != null || text.length * p.size * .5 > _width(c0, c1);
    final h = wrap ? _textHeight(text, p.size, _width(c0, c1)) : p.size * 1.45 + 2;
    final style = _styles.cell(runs.first, align: p.align, wrap: wrap);
    _rows.add(_Row(h)..cells.add(_Cell(c0, c1, runs, style)));
  }

  void _kv(KvBlock kv) {
    final valueEnd = kv.side == null ? _n - 1 : math.max(1, _n - 2);
    final firstRow = _rows.length;
    final out = <(List<Run>, List<Run>)>[];
    for (final row in kv.rows) {
      final segs = [for (final s in row.values) if (s.isNotEmpty) s];
      if (row.label.isEmpty) {
        // continuation of the previous value ("Jessore Branch, District: …")
        if (out.isNotEmpty) {
          final v = out.last.$2;
          for (final s in segs) {
            if (v.isNotEmpty) v.add(Run(', ', size: s.first.size, font: s.first.font));
            v.addAll(s);
          }
        }
        continue;
      }
      var label = row.label;
      var value = <Run>[];
      for (final s in segs) {
        final split = _labelled(s);
        if (split != null && value.isNotEmpty) {
          out.add((label, value));
          label = split.$1;
          value = [...split.$2];
        } else {
          if (value.isNotEmpty) value.add(Run('    ', size: s.first.size, font: s.first.font));
          value.addAll(s);
        }
      }
      out.add((label, value));
    }
    for (final (label, value) in out) {
      final r = _Row(math.max(kv.rowGap + 1.5, 15));
      if (label.isNotEmpty) r.cells.add(_Cell(0, 0, label, _styles.cell(label.first)));
      if (value.isNotEmpty) r.cells.add(_Cell(1, valueEnd, value, _styles.cell(value.first)));
      _rows.add(r);
    }
    if (kv.side != null) {
      final im = kv.side!.image;
      _images.add(_Pic(firstRow, _n - 1, 2, 2, im.w, im.h, kv.side!.bytes, im.ext));
      // make sure the rows are tall enough to hold the photo
      var rowsH = 0.0;
      for (var i = firstRow; i < _rows.length; i++) {
        rowsH += _rows[i].height;
      }
      while (rowsH < im.h + 4) {
        _rows.add(_Row(15));
        rowsH += 15;
      }
    }
  }

  /// "Enrollment No: 0000331463" inside a value -> (label, value).
  static (List<Run>, List<Run>)? _labelled(List<Run> seg) {
    if (seg.isEmpty || !seg.first.bold) return null;
    final text = runsText(seg);
    final m = RegExp(r'^([^:]{1,30}:)\s*(.+)$').firstMatch(text);
    if (m == null) return null;
    final labelLen = m[1]!.length;
    final label = <Run>[];
    final value = <Run>[];
    var pos = 0;
    for (final r in seg) {
      final start = pos, end = pos + r.text.length;
      pos = end;
      if (end <= labelLen) {
        label.add(r);
      } else if (start >= labelLen) {
        value.add(r);
      } else {
        label.add(Run(r.text.substring(0, labelLen - start), bold: r.bold, italic: r.italic, underline: r.underline, size: r.size, font: r.font));
        value.add(Run(r.text.substring(labelLen - start), bold: r.bold, italic: r.italic, underline: r.underline, size: r.size, font: r.font));
      }
    }
    return (label, trimRuns(value));
  }

  void _image(ImageBlock b) {
    final im = b.image;
    final c = _colAt(im.x);
    final off = math.max(0.0, im.x - _colStart(c));
    _images.add(_Pic(_rows.length, c, off, 2, im.w, im.h, b.bytes, im.ext));
    _rows.add(_Row(im.h + 4));
  }

  void _table(TableBlock t) {
    final cols = _splitTable(t);
    final header = t.header;
    for (var r = 0; r < t.rows.length; r++) {
      final head = header && r == 0;
      final row = _Row(10);
      var maxH = 0.0;
      for (var c = 0; c < cols.length; c++) {
        final col = cols[c];
        final runs = head ? col.header : col.values[r - (header ? 1 : 0)];
        final align = head ? Align.center : col.align;
        final sheetCol = math.min(c, _n - 1);
        final end = c == cols.length - 1 ? _n - 1 : sheetCol;
        final style = _styles.cell(runs.isEmpty ? null : runs.first, align: align, wrap: !head, border: true, fill: head);
        row.cells.add(_Cell(sheetCol, end, runs, style));
        final size = runs.isEmpty ? 9.0 : runs.first.size;
        maxH = math.max(maxH, _textHeight(runsText(runs), size, _width(sheetCol, end)));
      }
      row.height = math.max(maxH, head ? 16 : 15);
      _rows.add(row);
    }
  }

  /// Table columns, with two-fact columns split (see class doc).
  List<_Col> _splitTable(TableBlock t) {
    final header = t.header;
    final body = header ? t.rows.sublist(1) : t.rows;
    final simple = t.rows.every((r) => r.length == t.xs.length - 1);
    final out = <_Col>[];
    for (var c = 0; c < t.xs.length - 1; c++) {
      final width = t.xs[c + 1] - t.xs[c];
      TableCell? cellAt(List<TableCell> row) => row.where((x) => x.col == c).firstOrNull;
      final headRuns = header ? _join(cellAt(t.rows.first)) : <Run>[];
      final cells = [for (final row in body) cellAt(row)];
      final aligns = [for (final cell in cells) if (cell != null && cell.lines.isNotEmpty) cell.lines.first.align];
      final align = aligns.isNotEmpty && aligns.every((a) => a == Align.center) ? Align.center : Align.left;
      if (simple && cells.isNotEmpty && cells.every((x) => x != null && x.lines.length == 2) &&
          cells.every((x) => _weekday.hasMatch(runsText(x!.lines[1].runs).trim()))) {
        out.add(_Col(width * .55, headRuns, [for (final x in cells) x!.lines[0].runs], align));
        out.add(_Col(width * .45, _headerLike(headRuns, 'DAY'), [for (final x in cells) x!.lines[1].runs], align));
        continue;
      }
      final texts = [for (final x in cells) x == null ? '' : x.text.replaceAll('\n', ' ').trim()];
      if (simple && texts.isNotEmpty && texts.every((s) => _coded.hasMatch(s))) {
        final names = <List<Run>>[];
        final codes = <List<Run>>[];
        final style = cells.first!.lines.first.runs.first;
        var longest = 0;
        for (final s in texts) {
          final m = _coded.firstMatch(s)!;
          names.add([Run(m[1]!, size: style.size, font: style.font, bold: style.bold)]);
          codes.add([Run(m[2]!, size: style.size, font: style.font, bold: style.bold)]);
          longest = math.max(longest, m[2]!.length);
        }
        final (h1, h2) = _splitHeader(headRuns);
        final codeW = math.min(width * .35, math.max(34.0, longest * 7.0 + 14));
        out.add(_Col(width - codeW, h1, names, Align.left));
        out.add(_Col(codeW, h2, codes, Align.center));
        continue;
      }
      out.add(_Col(width, headRuns, [for (final x in cells) _join(x)], align));
    }
    return out;
  }

  static final _weekday = RegExp(r'^(mon|tue|wed|thu|fri|sat|sun)[a-z]*\.?$', caseSensitive: false);
  static final _coded = RegExp(r'^(.*\S)\s*[-–]\s*\(\s*([^()]{1,12}?)\s*\)$');

  static List<Run> _join(TableCell? cell) {
    if (cell == null) return [];
    final out = <Run>[];
    for (final l in cell.lines) {
      if (out.isNotEmpty && l.runs.isNotEmpty) out.add(Run('\n', size: l.runs.first.size, font: l.runs.first.font));
      out.addAll(l.runs);
    }
    return out;
  }

  static List<Run> _headerLike(List<Run> h, String text) =>
      [Run(text, bold: true, size: h.isEmpty ? 9 : h.first.size, font: h.isEmpty ? 'Arial' : h.first.font)];

  /// "SUBJECTS & CODES" -> ("SUBJECT", "CODE").
  static (List<Run>, List<Run>) _splitHeader(List<Run> h) {
    final text = runsText(h).trim();
    final parts = text.split(RegExp(r'\s*(?:&|/|\band\b)\s*'));
    String single(String s) => s.length > 3 && RegExp(r'[^sS][sS]$').hasMatch(s) ? s.substring(0, s.length - 1) : s;
    if (parts.length == 2 && parts.every((p) => p.isNotEmpty)) {
      return (_headerLike(h, single(parts[0])), _headerLike(h, single(parts[1])));
    }
    return (_headerLike(h, text.isEmpty ? 'NAME' : text), _headerLike(h, 'CODE'));
  }

  // ------------------------------------------------------------ package
  Uint8List build() {
    final a = Archive();
    void add(String name, String s) {
      final bytes = utf8.encode(s);
      a.addFile(ArchiveFile(name, bytes.length, bytes));
    }

    final sheet = StringBuffer('<?xml version="1.0" encoding="UTF-8" standalone="yes"?>'
        '<worksheet xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main" '
        'xmlns:r="http://schemas.openxmlformats.org/officeDocument/2006/relationships">'
        '<sheetPr><pageSetUpPr fitToPage="1"/></sheetPr><sheetViews><sheetView workbookViewId="0"/></sheetViews>'
        '<sheetFormatPr defaultRowHeight="15"/><cols>');
    for (var i = 0; i < _n; i++) {
      final chars = (_colPt[i] / 5.25).clamp(4, 120);
      sheet.write('<col min="${i + 1}" max="${i + 1}" width="${chars.toStringAsFixed(2)}" customWidth="1"/>');
    }
    sheet.write('</cols><sheetData>');
    final merges = <String>[];
    for (var r = 0; r < _rows.length; r++) {
      final row = _rows[r];
      final rn = r + 1;
      sheet.write('<row r="$rn" ht="${row.height.toStringAsFixed(1)}" customHeight="1">');
      final cells = [...row.cells]..sort((a, b) => a.c0.compareTo(b.c0));
      for (final c in cells) {
        final ref = '${columnName(c.c0)}$rn';
        sheet.write('<c r="$ref" s="${c.style}" t="inlineStr"><is>${_rich(c.runs)}</is></c>');
        // bordered merged cells need the border on every covered cell
        for (var k = c.c0 + 1; k <= c.c1; k++) {
          sheet.write('<c r="${columnName(k)}$rn" s="${c.style}"/>');
        }
        if (c.c1 > c.c0) merges.add('$ref:${columnName(c.c1)}$rn');
      }
      sheet.write('</row>');
    }
    sheet.write('</sheetData>');
    if (merges.isNotEmpty) {
      sheet.write('<mergeCells count="${merges.length}">');
      for (final m in merges) {
        sheet.write('<mergeCell ref="$m"/>');
      }
      sheet.write('</mergeCells>');
    }
    sheet.write('<pageMargins left="0.4" right="0.4" top="0.5" bottom="0.5" header="0.3" footer="0.3"/>'
        '<pageSetup paperSize="9" orientation="portrait" fitToWidth="1" fitToHeight="0"/>');
    if (_images.isNotEmpty) sheet.write('<drawing r:id="rId1"/>');
    sheet.write('</worksheet>');
    add('xl/worksheets/sheet1.xml', sheet.toString());

    if (_images.isNotEmpty) {
      final d = StringBuffer('<?xml version="1.0" encoding="UTF-8" standalone="yes"?>'
          '<xdr:wsDr xmlns:xdr="http://schemas.openxmlformats.org/drawingml/2006/spreadsheetDrawing" '
          'xmlns:a="http://schemas.openxmlformats.org/drawingml/2006/main" '
          'xmlns:r="http://schemas.openxmlformats.org/officeDocument/2006/relationships">');
      final rels = StringBuffer('<?xml version="1.0" encoding="UTF-8" standalone="yes"?>'
          '<Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships">');
      for (var i = 0; i < _images.length; i++) {
        final p = _images[i];
        final ext = p.ext == 'png' ? 'png' : 'jpeg';
        final name = 'image${i + 1}.$ext';
        a.addFile(ArchiveFile('xl/media/$name', p.bytes.length, p.bytes));
        rels.write('<Relationship Id="rId${i + 1}" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/image" Target="../media/$name"/>');
        final cx = (p.w * 12700).round(), cy = (p.h * 12700).round();
        d.write('<xdr:oneCellAnchor><xdr:from><xdr:col>${p.col}</xdr:col><xdr:colOff>${(p.colOff * 12700).round()}</xdr:colOff>'
            '<xdr:row>${p.row}</xdr:row><xdr:rowOff>${(p.rowOff * 12700).round()}</xdr:rowOff></xdr:from>'
            '<xdr:ext cx="$cx" cy="$cy"/><xdr:pic><xdr:nvPicPr><xdr:cNvPr id="${i + 2}" name="Picture ${i + 1}"/>'
            '<xdr:cNvPicPr><a:picLocks noChangeAspect="1"/></xdr:cNvPicPr></xdr:nvPicPr>'
            '<xdr:blipFill><a:blip r:embed="rId${i + 1}"/><a:stretch><a:fillRect/></a:stretch></xdr:blipFill>'
            '<xdr:spPr><a:xfrm><a:off x="0" y="0"/><a:ext cx="$cx" cy="$cy"/></a:xfrm><a:prstGeom prst="rect"><a:avLst/></a:prstGeom></xdr:spPr>'
            '</xdr:pic><xdr:clientData/></xdr:oneCellAnchor>');
      }
      d.write('</xdr:wsDr>');
      rels.write('</Relationships>');
      add('xl/drawings/drawing1.xml', d.toString());
      add('xl/drawings/_rels/drawing1.xml.rels', rels.toString());
      add('xl/worksheets/_rels/sheet1.xml.rels',
          '<?xml version="1.0" encoding="UTF-8" standalone="yes"?>'
          '<Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships">'
          '<Relationship Id="rId1" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/drawing" Target="../drawings/drawing1.xml"/>'
          '</Relationships>');
    }

    final hasJpeg = _images.any((p) => p.ext != 'png');
    final hasPng = _images.any((p) => p.ext == 'png');
    add('[Content_Types].xml',
        '<?xml version="1.0" encoding="UTF-8" standalone="yes"?>'
        '<Types xmlns="http://schemas.openxmlformats.org/package/2006/content-types">'
        '<Default Extension="rels" ContentType="application/vnd.openxmlformats-package.relationships+xml"/>'
        '<Default Extension="xml" ContentType="application/xml"/>'
        '${hasJpeg ? '<Default Extension="jpeg" ContentType="image/jpeg"/>' : ''}'
        '${hasPng ? '<Default Extension="png" ContentType="image/png"/>' : ''}'
        '<Override PartName="/xl/workbook.xml" ContentType="application/vnd.openxmlformats-officedocument.spreadsheetml.sheet.main+xml"/>'
        '<Override PartName="/xl/worksheets/sheet1.xml" ContentType="application/vnd.openxmlformats-officedocument.spreadsheetml.worksheet+xml"/>'
        '<Override PartName="/xl/styles.xml" ContentType="application/vnd.openxmlformats-officedocument.spreadsheetml.styles+xml"/>'
        '${_images.isNotEmpty ? '<Override PartName="/xl/drawings/drawing1.xml" ContentType="application/vnd.openxmlformats-officedocument.drawing+xml"/>' : ''}'
        '</Types>');
    add('_rels/.rels',
        '<?xml version="1.0" encoding="UTF-8" standalone="yes"?>'
        '<Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships">'
        '<Relationship Id="rId1" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/officeDocument" Target="xl/workbook.xml"/>'
        '</Relationships>');
    add('xl/workbook.xml',
        '<?xml version="1.0" encoding="UTF-8" standalone="yes"?>'
        '<workbook xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main" '
        'xmlns:r="http://schemas.openxmlformats.org/officeDocument/2006/relationships">'
        '<sheets><sheet name="${xmlEscape(_safeSheet(sheetName))}" sheetId="1" r:id="rId1"/></sheets></workbook>');
    add('xl/_rels/workbook.xml.rels',
        '<?xml version="1.0" encoding="UTF-8" standalone="yes"?>'
        '<Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships">'
        '<Relationship Id="rId1" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/worksheet" Target="worksheets/sheet1.xml"/>'
        '<Relationship Id="rId2" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/styles" Target="styles.xml"/>'
        '</Relationships>');
    add('xl/styles.xml', _styles.xml());
    return ZipEncoder().encodeBytes(a);
  }

  static String _safeSheet(String s) {
    final clean = s.replaceAll(RegExp(r'[\\/?*\[\]:]'), ' ').trim();
    if (clean.isEmpty) return 'Sheet1';
    return clean.length > 31 ? clean.substring(0, 31) : clean;
  }

  String _rich(List<Run> runs) {
    if (runs.isEmpty) return '<t></t>';
    final plain = runs.every((r) => r.sameStyle(runs.first));
    if (plain) return '<t xml:space="preserve">${xmlEscape(runsText(runs))}</t>';
    final b = StringBuffer();
    for (final r in runs) {
      if (r.text.isEmpty) continue;
      b.write('<r><rPr>${r.bold ? '<b/>' : ''}${r.italic ? '<i/>' : ''}${r.underline ? '<u/>' : ''}'
          '<sz val="${r.size}"/><rFont val="${xmlEscape(r.font)}"/></rPr>'
          '<t xml:space="preserve">${xmlEscape(r.text)}</t></r>');
    }
    return b.toString();
  }
}

class _Row {
  _Row(this.height);
  double height;
  final cells = <_Cell>[];
}

class _Cell {
  _Cell(this.c0, this.c1, this.runs, this.style);
  final int c0, c1;
  final List<Run> runs;
  final int style;
}

class _Col {
  _Col(this.width, this.header, this.values, this.align);
  final double width;
  final List<Run> header;
  final List<List<Run>> values;
  final Align align;
}

class _Pic {
  _Pic(this.row, this.col, this.colOff, this.rowOff, this.w, this.h, this.bytes, this.ext);
  final int row, col;
  final double colOff, rowOff, w, h;
  final Uint8List bytes;
  final String ext;
}

class _Styles {
  final _fonts = <String>['<font><sz val="10"/><name val="Arial"/></font>'];
  final _xfs = <String>['<xf numFmtId="0" fontId="0" fillId="0" borderId="0" xfId="0"/>'];
  final _xfIndex = <String, int>{};
  final _fontIndex = <String, int>{};

  int cell(Run? r, {Align align = Align.left, bool wrap = false, bool border = false, bool fill = false}) {
    final font = r == null
        ? '<font><sz val="10"/><name val="Arial"/></font>'
        : '<font>${r.bold ? '<b/>' : ''}${r.italic ? '<i/>' : ''}${r.underline ? '<u/>' : ''}'
            '<sz val="${r.size}"/><name val="${xmlEscape(r.font)}"/></font>';
    final fid = _fontIndex.putIfAbsent(font, () {
      _fonts.add(font);
      return _fonts.length - 1;
    });
    final h = switch (align) { Align.center => 'center', Align.right => 'right', Align.left => 'left' };
    final xf = '<xf numFmtId="0" fontId="$fid" fillId="${fill ? 2 : 0}" borderId="${border ? 1 : 0}" xfId="0" applyFont="1"'
        '${fill ? ' applyFill="1"' : ''}${border ? ' applyBorder="1"' : ''} applyAlignment="1">'
        '<alignment horizontal="$h" vertical="center"${wrap ? ' wrapText="1"' : ''}/></xf>';
    return _xfIndex.putIfAbsent(xf, () {
      _xfs.add(xf);
      return _xfs.length - 1;
    });
  }

  String xml() => '<?xml version="1.0" encoding="UTF-8" standalone="yes"?>'
      '<styleSheet xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main">'
      '<fonts count="${_fonts.length}">${_fonts.join()}</fonts>'
      '<fills count="3"><fill><patternFill patternType="none"/></fill><fill><patternFill patternType="gray125"/></fill>'
      '<fill><patternFill patternType="solid"><fgColor rgb="FFF2F2F2"/><bgColor indexed="64"/></patternFill></fill></fills>'
      '<borders count="2"><border><left/><right/><top/><bottom/><diagonal/></border>'
      '<border><left style="thin"><color auto="1"/></left><right style="thin"><color auto="1"/></right>'
      '<top style="thin"><color auto="1"/></top><bottom style="thin"><color auto="1"/></bottom><diagonal/></border></borders>'
      '<cellStyleXfs count="1"><xf numFmtId="0" fontId="0" fillId="0" borderId="0"/></cellStyleXfs>'
      '<cellXfs count="${_xfs.length}">${_xfs.join()}</cellXfs>'
      '<cellStyles count="1"><cellStyle name="Normal" xfId="0" builtinId="0"/></cellStyles></styleSheet>';
}
