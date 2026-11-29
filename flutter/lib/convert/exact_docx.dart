import 'dart:convert';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:archive/archive.dart';

import '../utils/office_writers.dart' show xmlEscape;
import 'layout_analyzer.dart';

/// Word document that rebuilds the PDF's layout with real Word structure:
/// centred titles, a borderless label/value table with the photo beside it,
/// numbered lists with bold words and links, right-aligned signature blocks,
/// ruled tables with a shaded header row, and the original images — sized and
/// spaced as in the PDF.
class ExactDocxWriter {
  final _body = StringBuffer();
  final _media = <(String, Uint8List)>[];
  final _links = <String>[];
  final _lists = <int, int>{}; // listId -> first number
  final _listIndent = <int, (double, double)>{}; // listId -> (number, text) indents
  final _listFont = <int, Run>{}; // listId -> style of its numbers
  int _drawing = 0;
  double _pageW = 595, _pageH = 842, _left = 36, _right = 36, _top = 36;
  bool _first = true;

  static const _hlColor = '0563C1';

  void addPage(PageModel page) {
    if (_first) {
      _pageW = page.w;
      _pageH = page.h;
      _left = math.max(18, page.left - 2);
      _right = math.max(18, page.w - page.right - 2);
      final firstTop = page.blocks.isEmpty ? 36.0 : page.blocks.first.top;
      _top = math.max(18, math.min(firstTop - 4, 72));
    } else {
      _body.write('<w:p><w:r><w:br w:type="page"/></w:r></w:p>');
    }
    var prevBottom = _first ? _top : page.blocks.isEmpty ? 0.0 : page.blocks.first.top - 4;
    _first = false;
    for (final b in page.blocks) {
      final gap = math.max(0.0, b.top - prevBottom);
      switch (b) {
        case KvBlock():
          _kv(b, page, gap);
        case TableBlock():
          _table(b, page, gap);
        case ImageBlock():
          _imagePara(b, page, gap);
        case ParaBlock():
          _para(b, gap);
      }
      prevBottom = b.bottom;
    }
  }

  // ------------------------------------------------------------ helpers
  static int _tw(double pt) => (pt * 20).round();

  String _rPr(Run r, {bool link = false}) {
    final b = StringBuffer('<w:rPr>');
    b.write('<w:rFonts w:ascii="${xmlEscape(r.font)}" w:hAnsi="${xmlEscape(r.font)}" w:eastAsia="${xmlEscape(r.font)}" w:cs="Nirmala UI"/>');
    if (r.bold) b.write('<w:b/><w:bCs/>');
    if (r.italic) b.write('<w:i/><w:iCs/>');
    final hp = (r.size * 2).round();
    b.write('<w:sz w:val="$hp"/><w:szCs w:val="$hp"/>');
    if (r.underline) b.write('<w:u w:val="single"/>');
    b.write('</w:rPr>');
    return b.toString();
  }

  /// Numbers look like the item text (font and size), never bold/underlined.
  String _numberRPr(Run? r) {
    if (r == null) return '';
    final hp = (r.size * 2).round();
    return '<w:rPr><w:rFonts w:ascii="${xmlEscape(r.font)}" w:hAnsi="${xmlEscape(r.font)}"/>'
        '<w:b w:val="0"/><w:sz w:val="$hp"/><w:szCs w:val="$hp"/><w:u w:val="none"/></w:rPr>';
  }

  static final _url = RegExp(r'(https?://[^\s]+|www\.[^\s]+)');

  /// Runs as Word XML; web addresses become clickable links (style kept).
  String _runs(List<Run> runs) {
    final b = StringBuffer();
    for (final r in runs) {
      if (r.text.isEmpty) continue;
      var pos = 0;
      for (final m in _url.allMatches(r.text)) {
        if (m.start > pos) b.write(_r(r, r.text.substring(pos, m.start)));
        var url = m[0]!;
        var tail = '';
        while (url.isNotEmpty && '.,;:)'.contains(url[url.length - 1])) {
          tail = url[url.length - 1] + tail;
          url = url.substring(0, url.length - 1);
        }
        final target = url.startsWith('www.') ? 'http://$url' : url;
        _links.add(target);
        b.write('<w:hyperlink r:id="rIdLink${_links.length}" w:history="1">${_r(r, url, link: true)}</w:hyperlink>');
        if (tail.isNotEmpty) b.write(_r(r, tail));
        pos = m.end;
      }
      if (pos < r.text.length) b.write(_r(r, r.text.substring(pos)));
    }
    return b.toString();
  }

  String _r(Run r, String text, {bool link = false}) =>
      '<w:r>${_rPr(r, link: link)}<w:t xml:space="preserve">${xmlEscape(text)}</w:t></w:r>';

  String _spacing(double before, {double? line}) {
    final l = line == null ? 'w:line="240" w:lineRule="auto"' : 'w:line="${_tw(line)}" w:lineRule="exact"';
    return '<w:spacing w:before="${_tw(before)}" w:after="0" $l/>';
  }

  String _jc(Align a) => switch (a) {
        Align.center => '<w:jc w:val="center"/>',
        Align.right => '<w:jc w:val="right"/>',
        Align.left => '',
      };

  /// Word puts ~0.2 of the font size above the glyphs; take it off the gap.
  double _before(double gap, double size) => math.max(0, gap - size * .15);

  // ------------------------------------------------------------ blocks
  void _para(ParaBlock p, double gap) {
    final ppr = StringBuffer('<w:pPr>');
    if (p.listNumber != null) {
      _lists.putIfAbsent(p.listId, () => p.listNumber!);
      // one indent for the whole list: the widest number ("10.") decides
      final old = _listIndent[p.listId];
      _listIndent[p.listId] = old == null
          ? (p.numberIndent, p.textIndent)
          : (math.min(old.$1, p.numberIndent), math.max(old.$2, p.textIndent));
      if (p.runs.isNotEmpty) _listFont.putIfAbsent(p.listId, () => p.runs.firstWhere((r) => !r.bold, orElse: () => p.runs.first));
      ppr.write('<w:numPr><w:ilvl w:val="0"/><w:numId w:val="${p.listId}"/></w:numPr>');
    }
    ppr.write(_spacing(_before(gap, p.size), line: p.lineGap));
    if (p.listNumber == null && p.indent > 1) ppr.write('<w:ind w:left="${_tw(p.indent)}"/>');
    ppr.write(_jc(p.align));
    ppr.write('</w:pPr>');
    _body.write('<w:p>$ppr${_runs(p.runs)}</w:p>');
  }

  String _drawingXml(ImageBlock im, {double? maxW}) {
    final id = ++_drawing;
    final ext = im.image.ext == 'png' ? 'png' : 'jpeg';
    final name = 'image$id.$ext';
    _media.add((name, im.bytes));
    var w = im.image.w, h = im.image.h;
    if (maxW != null && w > maxW) {
      h = h * maxW / w;
      w = maxW;
    }
    final cx = (w * 12700).round();
    final cy = (h * 12700).round();
    return '<w:r><w:drawing><wp:inline distT="0" distB="0" distL="0" distR="0">'
        '<wp:extent cx="$cx" cy="$cy"/><wp:docPr id="$id" name="Picture $id"/>'
        '<wp:cNvGraphicFramePr><a:graphicFrameLocks noChangeAspect="1"/></wp:cNvGraphicFramePr>'
        '<a:graphic><a:graphicData uri="http://schemas.openxmlformats.org/drawingml/2006/picture">'
        '<pic:pic><pic:nvPicPr><pic:cNvPr id="$id" name="$name"/><pic:cNvPicPr/></pic:nvPicPr>'
        '<pic:blipFill><a:blip r:embed="rIdImg$id"/><a:stretch><a:fillRect/></a:stretch></pic:blipFill>'
        '<pic:spPr><a:xfrm><a:off x="0" y="0"/><a:ext cx="$cx" cy="$cy"/></a:xfrm>'
        '<a:prstGeom prst="rect"><a:avLst/></a:prstGeom></pic:spPr></pic:pic>'
        '</a:graphicData></a:graphic></wp:inline></w:drawing></w:r>';
  }

  void _imagePara(ImageBlock im, PageModel page, double gap) {
    final ind = im.align == Align.left && im.indent > 1 ? '<w:ind w:left="${_tw(im.indent)}"/>' : '';
    final right = im.align == Align.right ? '<w:ind w:right="${_tw(math.max(0, page.right - im.image.x1))}"/>' : '';
    _body.write('<w:p><w:pPr>${_spacing(gap)}$ind$right${_jc(im.align)}</w:pPr>'
        '${_drawingXml(im, maxW: page.contentWidth)}</w:p>');
  }

  static const _noBorders = '<w:tblBorders><w:top w:val="nil"/><w:left w:val="nil"/><w:bottom w:val="nil"/>'
      '<w:right w:val="nil"/><w:insideH w:val="nil"/><w:insideV w:val="nil"/></w:tblBorders>';

  String _cellPr(double w, {String extra = '', String vAlign = 'top'}) =>
      '<w:tcPr><w:tcW w:w="${_tw(w)}" w:type="dxa"/>$extra<w:vAlign w:val="$vAlign"/></w:tcPr>';

  void _kv(KvBlock kv, PageModel page, double gap) {
    if (gap > 2) {
      _body.write('<w:p><w:pPr>${_spacing(0, line: math.max(1, gap - 2))}</w:pPr></w:p>');
    }
    final labelW = kv.valueX - kv.labelX;
    final imgW = kv.side == null ? 0.0 : (page.right - kv.side!.image.x) + 6;
    final valueW = math.max(40.0, (kv.side == null ? page.right : kv.side!.image.x - 6) - kv.valueX);
    final cols = [labelW, valueW, if (kv.side != null) imgW];
    final total = cols.reduce((a, b) => a + b);
    final b = StringBuffer('<w:tbl><w:tblPr><w:tblW w:w="${_tw(total)}" w:type="dxa"/>'
        '<w:tblInd w:w="${_tw(kv.labelX - page.left)}" w:type="dxa"/>$_noBorders'
        '<w:tblLayout w:type="fixed"/><w:tblCellMar><w:left w:w="0" w:type="dxa"/><w:right w:w="40" w:type="dxa"/></w:tblCellMar>'
        '<w:tblLook w:val="0000"/></w:tblPr><w:tblGrid>');
    for (final c in cols) {
      b.write('<w:gridCol w:w="${_tw(c)}"/>');
    }
    b.write('</w:tblGrid>');
    for (var i = 0; i < kv.rows.length; i++) {
      final row = kv.rows[i];
      b.write('<w:tr><w:trPr><w:trHeight w:val="${_tw(kv.rowGap)}" w:hRule="atLeast"/></w:trPr>');
      b.write('<w:tc>${_cellPr(labelW, vAlign: 'center')}<w:p><w:pPr>${_spacing(0)}</w:pPr>${_runs(row.label)}</w:p></w:tc>');
      final value = <Run>[];
      for (var s = 0; s < row.values.length; s++) {
        if (s > 0 && row.values[s].isNotEmpty) {
          value.add(Run('          ', size: row.values[s].first.size, font: row.values[s].first.font));
        }
        value.addAll(row.values[s]);
      }
      b.write('<w:tc>${_cellPr(valueW, vAlign: 'center')}<w:p><w:pPr>${_spacing(0)}</w:pPr>${_runs(value)}</w:p></w:tc>');
      if (kv.side != null) {
        if (i == 0) {
          b.write('<w:tc>${_cellPr(imgW, extra: '<w:vMerge w:val="restart"/>', vAlign: 'center')}'
              '<w:p><w:pPr>${_spacing(0)}<w:jc w:val="right"/></w:pPr>${_drawingXml(kv.side!)}</w:p></w:tc>');
        } else {
          b.write('<w:tc>${_cellPr(imgW, extra: '<w:vMerge/>')}<w:p/></w:tc>');
        }
      }
      b.write('</w:tr>');
    }
    b.write('</w:tbl>');
    _body.write(b);
  }

  void _table(TableBlock t, PageModel page, double gap) {
    _body.write('<w:p><w:pPr>${_spacing(0, line: math.max(1, gap))}</w:pPr></w:p>');
    final sz = math.max(2, (t.lineWidth * 8).round());
    final border = 'w:val="single" w:sz="$sz" w:space="0" w:color="000000"';
    final b = StringBuffer('<w:tbl><w:tblPr><w:tblW w:w="${_tw(t.xs.last - t.xs.first)}" w:type="dxa"/>'
        '<w:tblInd w:w="${_tw(t.xs.first - page.left)}" w:type="dxa"/>'
        '<w:tblBorders><w:top $border/><w:left $border/><w:bottom $border/><w:right $border/>'
        '<w:insideH $border/><w:insideV $border/></w:tblBorders><w:tblLayout w:type="fixed"/>'
        '<w:tblCellMar><w:top w:w="40" w:type="dxa"/><w:left w:w="80" w:type="dxa"/><w:bottom w:w="40" w:type="dxa"/><w:right w:w="80" w:type="dxa"/></w:tblCellMar>'
        '<w:tblLook w:val="0000"/></w:tblPr><w:tblGrid>');
    for (var c = 0; c < t.xs.length - 1; c++) {
      b.write('<w:gridCol w:w="${_tw(t.xs[c + 1] - t.xs[c])}"/>');
    }
    b.write('</w:tblGrid>');
    final header = t.header;
    for (var r = 0; r < t.rows.length; r++) {
      final h = t.ys[r + 1] - t.ys[r];
      final head = header && r == 0;
      b.write('<w:tr><w:trPr>${head ? '<w:tblHeader/>' : ''}<w:trHeight w:val="${_tw(h)}" w:hRule="atLeast"/></w:trPr>');
      for (final cell in t.rows[r]) {
        final w = t.xs[cell.col + cell.span] - t.xs[cell.col];
        final extra = StringBuffer();
        if (cell.span > 1) extra.write('<w:gridSpan w:val="${cell.span}"/>');
        if (head) extra.write('<w:shd w:val="clear" w:color="auto" w:fill="F2F2F2"/>');
        b.write('<w:tc>${_cellPr(w, extra: extra.toString(), vAlign: head ? 'center' : 'top')}');
        if (cell.lines.isEmpty) {
          b.write('<w:p><w:pPr>${_spacing(0)}</w:pPr></w:p>');
        }
        for (final l in cell.lines) {
          b.write('<w:p><w:pPr>${_spacing(0)}${_jc(l.align)}</w:pPr>${_runs(l.runs)}</w:p>');
        }
        b.write('</w:tc>');
      }
      b.write('</w:tr>');
    }
    b.write('</w:tbl>');
    _body.write(b);
  }

  // ------------------------------------------------------------ package
  Uint8List build({String title = ''}) {
    final a = Archive();
    void add(String name, String s) {
      final bytes = utf8.encode(s);
      a.addFile(ArchiveFile(name, bytes.length, bytes));
    }

    final hasJpeg = _media.any((m) => m.$1.endsWith('.jpeg'));
    final hasPng = _media.any((m) => m.$1.endsWith('.png'));
    add('[Content_Types].xml',
        '<?xml version="1.0" encoding="UTF-8" standalone="yes"?>'
        '<Types xmlns="http://schemas.openxmlformats.org/package/2006/content-types">'
        '<Default Extension="rels" ContentType="application/vnd.openxmlformats-package.relationships+xml"/>'
        '<Default Extension="xml" ContentType="application/xml"/>'
        '${hasJpeg ? '<Default Extension="jpeg" ContentType="image/jpeg"/>' : ''}'
        '${hasPng ? '<Default Extension="png" ContentType="image/png"/>' : ''}'
        '<Override PartName="/word/document.xml" ContentType="application/vnd.openxmlformats-officedocument.wordprocessingml.document.main+xml"/>'
        '<Override PartName="/word/styles.xml" ContentType="application/vnd.openxmlformats-officedocument.wordprocessingml.styles+xml"/>'
        '<Override PartName="/word/numbering.xml" ContentType="application/vnd.openxmlformats-officedocument.wordprocessingml.numbering+xml"/>'
        '<Override PartName="/docProps/core.xml" ContentType="application/vnd.openxmlformats-package.core-properties+xml"/>'
        '</Types>');
    add('_rels/.rels',
        '<?xml version="1.0" encoding="UTF-8" standalone="yes"?>'
        '<Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships">'
        '<Relationship Id="rId1" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/officeDocument" Target="word/document.xml"/>'
        '<Relationship Id="rId2" Type="http://schemas.openxmlformats.org/package/2006/relationships/metadata/core-properties" Target="docProps/core.xml"/>'
        '</Relationships>');
    final now = DateTime.now().toUtc().toIso8601String().split('.').first;
    add('docProps/core.xml',
        '<?xml version="1.0" encoding="UTF-8" standalone="yes"?>'
        '<cp:coreProperties xmlns:cp="http://schemas.openxmlformats.org/package/2006/metadata/core-properties" '
        'xmlns:dc="http://purl.org/dc/elements/1.1/" xmlns:dcterms="http://purl.org/dc/terms/" '
        'xmlns:xsi="http://www.w3.org/2001/XMLSchema-instance">'
        '<dc:title>${xmlEscape(title)}</dc:title><dc:creator>PDF Studio</dc:creator>'
        '<dcterms:created xsi:type="dcterms:W3CDTF">${now}Z</dcterms:created></cp:coreProperties>');

    final rels = StringBuffer('<?xml version="1.0" encoding="UTF-8" standalone="yes"?>'
        '<Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships">'
        '<Relationship Id="rIdStyles" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/styles" Target="styles.xml"/>'
        '<Relationship Id="rIdNum" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/numbering" Target="numbering.xml"/>');
    for (var i = 0; i < _media.length; i++) {
      final (name, bytes) = _media[i];
      rels.write('<Relationship Id="rIdImg${i + 1}" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/image" Target="media/$name"/>');
      a.addFile(ArchiveFile('word/media/$name', bytes.length, bytes));
    }
    for (var i = 0; i < _links.length; i++) {
      rels.write('<Relationship Id="rIdLink${i + 1}" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/hyperlink" '
          'Target="${xmlEscape(_links[i])}" TargetMode="External"/>');
    }
    rels.write('</Relationships>');
    add('word/_rels/document.xml.rels', rels.toString());

    add('word/styles.xml',
        '<?xml version="1.0" encoding="UTF-8" standalone="yes"?>'
        '<w:styles xmlns:w="http://schemas.openxmlformats.org/wordprocessingml/2006/main">'
        '<w:docDefaults><w:rPrDefault><w:rPr><w:rFonts w:ascii="Arial" w:hAnsi="Arial" w:eastAsia="Arial" w:cs="Nirmala UI"/>'
        '<w:sz w:val="20"/><w:szCs w:val="20"/><w:lang w:val="en-US" w:bidi="bn-BD"/></w:rPr></w:rPrDefault>'
        '<w:pPrDefault><w:pPr><w:spacing w:after="0" w:line="240" w:lineRule="auto"/></w:pPr></w:pPrDefault></w:docDefaults>'
        '<w:style w:type="paragraph" w:default="1" w:styleId="Normal"><w:name w:val="Normal"/><w:qFormat/></w:style>'
        '<w:style w:type="paragraph" w:styleId="ListParagraph"><w:name w:val="List Paragraph"/><w:basedOn w:val="Normal"/></w:style>'
        '<w:style w:type="character" w:styleId="Hyperlink"><w:name w:val="Hyperlink"/><w:rPr><w:color w:val="$_hlColor"/></w:rPr></w:style>'
        '<w:style w:type="table" w:default="1" w:styleId="TableNormal"><w:name w:val="Normal Table"/>'
        '<w:tblPr><w:tblInd w:w="0" w:type="dxa"/><w:tblCellMar><w:top w:w="0" w:type="dxa"/><w:left w:w="108" w:type="dxa"/>'
        '<w:bottom w:w="0" w:type="dxa"/><w:right w:w="108" w:type="dxa"/></w:tblCellMar></w:tblPr></w:style>'
        '</w:styles>');

    final num = StringBuffer('<?xml version="1.0" encoding="UTF-8" standalone="yes"?>'
        '<w:numbering xmlns:w="http://schemas.openxmlformats.org/wordprocessingml/2006/main">');
    for (final id in _lists.keys) {
      final (n, t) = _listIndent[id]!;
      final left = math.max(t, n + 10);
      num.write('<w:abstractNum w:abstractNumId="$id"><w:multiLevelType w:val="singleLevel"/>'
          '<w:lvl w:ilvl="0"><w:start w:val="${_lists[id]}"/><w:numFmt w:val="decimal"/><w:lvlText w:val="%1."/>'
          '<w:lvlJc w:val="left"/><w:pPr><w:tabs><w:tab w:val="num" w:pos="${_tw(left)}"/></w:tabs>'
          '<w:ind w:left="${_tw(left)}" w:hanging="${_tw(left - n)}"/></w:pPr>'
          '${_numberRPr(_listFont[id])}</w:lvl></w:abstractNum>');
    }
    for (final id in _lists.keys) {
      num.write('<w:num w:numId="$id"><w:abstractNumId w:val="$id"/></w:num>');
    }
    num.write('</w:numbering>');
    add('word/numbering.xml', num.toString());

    add('word/document.xml',
        '<?xml version="1.0" encoding="UTF-8" standalone="yes"?>'
        '<w:document xmlns:w="http://schemas.openxmlformats.org/wordprocessingml/2006/main" '
        'xmlns:r="http://schemas.openxmlformats.org/officeDocument/2006/relationships" '
        'xmlns:wp="http://schemas.openxmlformats.org/drawingml/2006/wordprocessingDrawing" '
        'xmlns:a="http://schemas.openxmlformats.org/drawingml/2006/main" '
        'xmlns:pic="http://schemas.openxmlformats.org/drawingml/2006/picture"><w:body>$_body'
        '<w:sectPr><w:pgSz w:w="${_tw(_pageW)}" w:h="${_tw(_pageH)}"${_pageW > _pageH ? ' w:orient="landscape"' : ''}/>'
        '<w:pgMar w:top="${_tw(_top)}" w:right="${_tw(_right)}" w:bottom="${_tw(18)}" w:left="${_tw(_left)}" w:header="0" w:footer="0" w:gutter="0"/>'
        '</w:sectPr></w:body></w:document>');
    return ZipEncoder().encodeBytes(a);
  }
}
