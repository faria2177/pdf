import 'dart:math' as math;
import 'dart:typed_data';

import 'layout_model.dart';

// ============================================================================
// Document model shared by the exact-layout Word and Excel writers
// ============================================================================

class Run {
  Run(this.text, {this.bold = false, this.italic = false, this.underline = false, required this.size, this.font = 'Arial', this.x0 = 0, this.x1 = 0});
  String text;
  final bool bold, italic;
  bool underline;
  final double size;
  final String font;
  double x0, x1;

  bool sameStyle(Run o) => bold == o.bold && italic == o.italic && underline == o.underline && (size - o.size).abs() < .3 && font == o.font;
}

String runsText(List<Run> runs) => runs.map((r) => r.text).join();

/// Trims leading/trailing spaces of a run list (in place copy).
List<Run> trimRuns(List<Run> runs) {
  final out = [for (final r in runs) Run(r.text, bold: r.bold, italic: r.italic, underline: r.underline, size: r.size, font: r.font, x0: r.x0, x1: r.x1)];
  while (out.isNotEmpty && out.first.text.trim().isEmpty) {
    out.removeAt(0);
  }
  while (out.isNotEmpty && out.last.text.trim().isEmpty) {
    out.removeLast();
  }
  if (out.isNotEmpty) {
    out.first.text = out.first.text.trimLeft();
    out.last.text = out.last.text.trimRight();
  }
  return out;
}

enum Align { left, center, right }

abstract class Block {
  Block(this.top, this.bottom);
  double top, bottom;
}

class ParaBlock extends Block {
  ParaBlock(super.top, super.bottom, this.runs, this.align, {this.indent = 0, this.size = 10, this.lineGap});
  final List<Run> runs;
  final Align align;
  double indent;
  final double size;

  /// Distance between baselines when the paragraph had several lines.
  double? lineGap;
  int? listNumber;
  int listId = 0;
  double numberIndent = 0; // where the number sat, from the content left
  double textIndent = 0; // where the item text started
}

class KvRow {
  KvRow(this.label, this.values, this.base);
  final List<Run> label; // empty for a continuation line
  final List<List<Run>> values; // segments on the line after the label
  final double base;
}

class KvBlock extends Block {
  KvBlock(super.top, super.bottom, this.rows, this.labelX, this.valueX, this.valueEnd, this.rowGap);
  final List<KvRow> rows;
  final double labelX, valueX;
  double valueEnd;
  final double rowGap;
  ImageBlock? side;
}

class CellLine {
  CellLine(this.runs, this.align);
  final List<Run> runs;
  final Align align;
}

class TableCell {
  TableCell(this.col, this.span);
  final int col;
  final int span;
  final List<CellLine> lines = [];
  String get text => lines.map((l) => runsText(l.runs)).join('\n');
}

class TableBlock extends Block {
  TableBlock(super.top, super.bottom, this.xs, this.ys, this.rows, this.lineWidth);
  final List<double> xs, ys;
  final List<List<TableCell>> rows;
  final double lineWidth;
  bool get header =>
      rows.isNotEmpty &&
      rows.first.every((c) => c.lines.isEmpty || c.lines.every((l) => l.runs.every((r) => r.bold || r.text.trim().isEmpty)));
}

class ImageBlock extends Block {
  ImageBlock(this.image, this.align, this.indent) : super(image.y, image.y1);
  final PImage image;
  final Align align;
  final double indent;
  Uint8List get bytes => image.bytes;
}

class PageModel {
  PageModel(this.w, this.h, this.left, this.right, this.blocks);
  final double w, h, left, right;
  final List<Block> blocks;
  double get contentWidth => right - left;
}

// ============================================================================
// Analysis
// ============================================================================

class _Seg {
  _Seg(this.runs, this.glyphs);
  final List<Run> runs;
  final List<(String, double)> glyphs; // text char and its x
  double get x0 => glyphs.first.$2;
  double get x1 => runs.last.x1;
  String get text => runsText(runs);
  bool get allBold => runs.every((r) => r.bold || r.text.trim().isEmpty);
}

class _Line {
  _Line(this.base, this.size, this.segs);
  final double base, size;
  final List<_Seg> segs;
  bool used = false;
  double get x0 => segs.first.x0;
  double get x1 => segs.last.x1;
  double get top => base - size * .8;
  double get bottom => base + size * .25;
  double get center => (x0 + x1) / 2;
  String get text => segs.map((s) => s.text).join(' ');
  List<Run> get runs {
    final out = <Run>[];
    for (var i = 0; i < segs.length; i++) {
      if (i > 0) out.add(Run('    ', size: segs[i].runs.first.size, font: segs[i].runs.first.font));
      out.addAll(segs[i].runs);
    }
    return out;
  }
}

final _number = RegExp(r'^\(?(\d{1,3})[.)]\s+\S');

class LayoutAnalyzer {
  LayoutAnalyzer(this.page);
  final PPage page;

  PageModel analyze() {
    final lines = _lines();
    final segs = page.segs;
    final frameSegs = <PSeg>{};
    final tables = _tables(lines, segs, frameSegs);
    _underlines(lines, segs.where((s) => s.horizontal && !frameSegs.contains(s)).toList());

    final free = lines.where((l) => !l.used).toList();
    var left = double.infinity, right = 0.0;
    for (final l in free) {
      left = math.min(left, l.x0);
      right = math.max(right, l.x1);
    }
    for (final t in tables) {
      left = math.min(left, t.xs.first);
      right = math.max(right, t.xs.last);
    }
    for (final i in page.images) {
      left = math.min(left, i.x);
      right = math.max(right, i.x1);
    }
    if (left == double.infinity) {
      left = 36;
      right = page.w - 36;
    }

    final blocks = <Block>[...tables];
    final images = [...page.images];
    var listId = 0;
    int? lastNumber;
    ParaBlock? lastList;

    for (var i = 0; i < free.length; i++) {
      final l = free[i];
      if (l.used) continue;

      // ---- key / value block ("Name:   John Smith")
      if (_isKvStart(l)) {
        final rows = <KvRow>[];
        final valueX = l.segs[1].x0;
        var j = i;
        var prevBase = l.base;
        while (j < free.length) {
          final m = free[j];
          if (m.used) {
            j++;
            continue;
          }
          final gapOk = rows.isEmpty || m.base - prevBase <= m.size * 2.4;
          if (!gapOk) break;
          if (_isKvStart(m) && (m.segs[1].x0 - valueX).abs() < 8) {
            rows.add(KvRow(trimRuns(m.segs[0].runs), [for (final s in m.segs.skip(1)) trimRuns(s.runs)], m.base));
          } else if (rows.isNotEmpty && (m.x0 - valueX).abs() < 8) {
            rows.add(KvRow(const [], [for (final s in m.segs) trimRuns(s.runs)], m.base));
          } else {
            break;
          }
          m.used = true;
          prevBase = m.base;
          j++;
        }
        if (rows.length >= 2) {
          final used = free.sublist(i, j).where((x) => x.used).toList();
          var valueEnd = 0.0;
          for (final u in used) {
            valueEnd = math.max(valueEnd, u.x1);
          }
          final gaps = [for (var k = 1; k < rows.length; k++) rows[k].base - rows[k - 1].base]..sort();
          final kv = KvBlock(used.first.top, used.last.bottom, rows, l.x0, valueX, valueEnd, gaps.isEmpty ? l.size * 1.7 : gaps[gaps.length ~/ 2]);
          // A photo standing beside the block goes into its own column.
          for (final im in images) {
            final overlap = math.min(im.y1, kv.bottom + 6) - math.max(im.y, kv.top - 6);
            if (im.x >= valueEnd - 4 && overlap > math.min(im.h, kv.bottom - kv.top) * .5) {
              kv.side = ImageBlock(im, Align.center, 0);
              images.remove(im);
              kv.top = math.min(kv.top, im.y);
              kv.bottom = math.max(kv.bottom, im.y1);
              break;
            }
          }
          blocks.add(kv);
          lastList = null;
          continue;
        }
        for (final u in free.sublist(i, j)) {
          u.used = false;
        }
      }

      // ---- numbered list item, with its wrapped lines
      final first = l.segs.first;
      final m = _number.firstMatch(first.text);
      if (m != null) {
        final n = int.parse(m[1]!);
        final textStart = _textStartAfterNumber(first);
        final runs = _stripNumber(first.runs);
        for (final s in l.segs.skip(1)) {
          runs.add(Run(' ', size: s.runs.first.size, font: s.runs.first.font));
          runs.addAll(s.runs);
        }
        l.used = true;
        var prev = l;
        var bottom = l.bottom;
        var gaps = <double>[];
        for (var j = i + 1; j < free.length; j++) {
          final c = free[j];
          if (c.used) continue;
          if (c.base - prev.base > c.size * 2.2) break;
          if ((c.x0 - textStart).abs() > 4) break;
          if (_number.hasMatch(c.segs.first.text)) break;
          _appendWrapped(runs, c.runs);
          gaps.add(c.base - prev.base);
          c.used = true;
          prev = c;
          bottom = c.bottom;
        }
        final continuing = lastList != null && lastNumber != null && n == lastNumber + 1;
        if (!continuing) listId++;
        final p = ParaBlock(l.top, bottom, trimRuns(runs), Align.left, size: l.size, lineGap: gaps.isEmpty ? null : gaps.reduce(math.max))
          ..listNumber = n
          ..listId = listId
          ..numberIndent = first.x0 - left
          ..textIndent = textStart - left;
        blocks.add(p);
        lastList = p;
        lastNumber = n;
        continue;
      }
      lastList = null;

      // ---- ordinary paragraph (wrapped lines merged)
      final align = _alignOf(l.x0, l.x1, left, right);
      final runs = l.runs;
      l.used = true;
      var prev = l;
      var bottom = l.bottom;
      final gaps = <double>[];
      if (align == Align.left) {
        for (var j = i + 1; j < free.length; j++) {
          final c = free[j];
          if (c.used) continue;
          final wrapped = prev.x1 > left + (right - left) * .7;
          if (!wrapped || c.base - prev.base > c.size * 1.9 || (c.x0 - l.x0).abs() > 3 || (c.size - l.size).abs() > .5) break;
          if (_alignOf(c.x0, c.x1, left, right) != Align.left || _isKvStart(c) || _number.hasMatch(c.segs.first.text)) break;
          _appendWrapped(runs, c.runs);
          gaps.add(c.base - prev.base);
          c.used = true;
          prev = c;
          bottom = c.bottom;
        }
      }
      blocks.add(ParaBlock(l.top, bottom, trimRuns(runs), align,
          indent: align == Align.left ? math.max(0, l.x0 - left) : 0, size: l.size, lineGap: gaps.isEmpty ? null : gaps.reduce(math.max)));
    }

    for (final im in images) {
      final align = _alignOf(im.x, im.x1, left, right);
      blocks.add(ImageBlock(im, align, align == Align.left ? math.max(0, im.x - left) : 0));
    }
    blocks.sort((a, b) => a.top.compareTo(b.top));
    return PageModel(page.w, page.h, left, right, blocks);
  }

  Align _alignOf(double x0, double x1, double left, double right) {
    final c = (x0 + x1) / 2;
    final mid = page.w / 2;
    if ((c - mid).abs() < math.max(6, page.w * .03) && x0 > left + 12) return Align.center;
    if (x0 > page.w * .45 && x1 > page.w * .6) return Align.right;
    return Align.left;
  }

  bool _isKvStart(_Line l) {
    if (l.segs.length < 2) return false;
    final s = l.segs.first;
    final t = s.text.trim();
    return s.allBold && t.endsWith(':') && t.length <= 32 && l.segs[1].x0 - s.x1 > 8;
  }

  static void _appendWrapped(List<Run> runs, List<Run> next) {
    if (runs.isNotEmpty && next.isNotEmpty) {
      final last = runs.last.text;
      if (!last.endsWith(' ') && !last.endsWith('-')) {
        runs.add(Run(' ', bold: runs.last.bold, size: runs.last.size, font: runs.last.font));
      }
    }
    runs.addAll(next);
  }

  /// x where the item's text begins after "12. ".
  static double _textStartAfterNumber(_Seg s) {
    var i = 0;
    while (i < s.glyphs.length && RegExp(r'[\d().]').hasMatch(s.glyphs[i].$1)) {
      i++;
    }
    while (i < s.glyphs.length && s.glyphs[i].$1.trim().isEmpty) {
      i++;
    }
    return i < s.glyphs.length ? s.glyphs[i].$2 : s.x0;
  }

  static List<Run> _stripNumber(List<Run> runs) {
    final out = [for (final r in runs) Run(r.text, bold: r.bold, italic: r.italic, underline: r.underline, size: r.size, font: r.font, x0: r.x0, x1: r.x1)];
    final re = RegExp(r'^\s*\(?\d{1,3}[.)]\s*');
    while (out.isNotEmpty) {
      final m = re.firstMatch(out.first.text);
      if (m != null) {
        out.first.text = out.first.text.substring(m.end);
        if (out.first.text.isEmpty) out.removeAt(0);
        break;
      }
      if (out.first.text.trim().isEmpty) {
        out.removeAt(0);
        continue;
      }
      break;
    }
    return out;
  }

  // ---- characters -> lines -> segments -> runs
  List<_Line> _lines() {
    final chars = [...page.chars]..sort((a, b) {
        final c = a.base.compareTo(b.base);
        return c != 0 ? c : a.x.compareTo(b.x);
      });
    final groups = <List<PChar>>[];
    for (final c in chars) {
      if (groups.isNotEmpty) {
        final g = groups.last;
        final size = math.max(g.first.size, c.size);
        if ((c.base - g.first.base).abs() <= size * .45) {
          g.add(c);
          continue;
        }
      }
      groups.add([c]);
    }
    final out = <_Line>[];
    for (final g in groups) {
      g.sort((a, b) => a.x.compareTo(b.x));
      final segs = <_Seg>[];
      List<Run>? runs;
      List<(String, double)>? glyphs;
      PChar? prev;
      var pendingSpace = false;
      for (final c in g) {
        if (c.text.trim().isEmpty) {
          pendingSpace = true;
          continue;
        }
        final gap = prev == null ? 0.0 : c.x - prev.x1;
        if (prev == null || gap > math.max(c.size, prev.size) * 2.0) {
          if (runs != null && runs.isNotEmpty) segs.add(_Seg(runs, glyphs!));
          runs = [];
          glyphs = [];
          pendingSpace = false;
        } else if (pendingSpace || gap > c.size * .18) {
          // word gap
          final last = runs!.last;
          if (!last.text.endsWith(' ')) last.text += ' ';
        }
        pendingSpace = false;
        final run = Run(c.text, bold: c.bold, italic: c.italic, size: (c.size * 2).round() / 2, font: c.family, x0: c.x, x1: c.x1);
        if (runs!.isNotEmpty && runs.last.sameStyle(run)) {
          runs.last.text += c.text;
          runs.last.x1 = c.x1;
        } else {
          runs.add(run);
        }
        glyphs!.add((c.text, c.x));
        prev = c;
      }
      if (runs != null && runs.isNotEmpty) segs.add(_Seg(runs, glyphs!));
      if (segs.isEmpty) continue;
      var base = 0.0, size = 0.0;
      for (final c in g) {
        if (c.size > size) size = c.size;
      }
      base = g.map((c) => c.base).reduce(math.max);
      out.add(_Line(base, size, segs));
    }
    return out;
  }

  // ---- underlines drawn as separate lines just under the text
  void _underlines(List<_Line> lines, List<PSeg> hs) {
    for (final l in lines) {
      for (final s in l.segs) {
        for (final r in s.runs) {
          final w = r.x1 - r.x0;
          if (w <= 0 || r.text.trim().isEmpty) continue;
          for (final h in hs) {
            final dy = h.y - l.base;
            if (dy < -.5 || dy > r.size * .45 + 1) continue;
            final overlap = math.min(h.x1, r.x1) - math.max(h.x0, r.x0);
            if (overlap >= w * .6) {
              r.underline = true;
              break;
            }
          }
        }
      }
    }
  }

  // ---- ruled tables
  List<TableBlock> _tables(List<_Line> lines, List<PSeg> segs, Set<PSeg> frames) {
    final rules = segs.where((s) => s.horizontal || s.vertical).toList();
    // connected groups of touching lines
    final parent = List<int>.generate(rules.length, (i) => i);
    int find(int i) => parent[i] == i ? i : parent[i] = find(parent[i]);
    bool touch(PSeg a, PSeg b) => a.x0 - 3 <= b.x1 && b.x0 - 3 <= a.x1 && a.y0 - 3 <= b.y1 && b.y0 - 3 <= a.y1;
    for (var i = 0; i < rules.length; i++) {
      for (var j = i + 1; j < rules.length; j++) {
        if (touch(rules[i], rules[j])) parent[find(i)] = find(j);
      }
    }
    final groups = <int, List<PSeg>>{};
    for (var i = 0; i < rules.length; i++) {
      groups.putIfAbsent(find(i), () => []).add(rules[i]);
    }
    final out = <TableBlock>[];
    for (final g in groups.values) {
      final hs = g.where((s) => s.horizontal).toList();
      final vs = g.where((s) => s.vertical).toList();
      if (hs.length < 2 || vs.length < 2) continue;
      final ys = _cluster([for (final h in hs) h.y]);
      final xs = _cluster([for (final v in vs) v.x]);
      if (ys.length < 2 || xs.length < 2) continue;
      final bx0 = xs.first, bx1 = xs.last, by0 = ys.first, by1 = ys.last;
      // A box drawn around a picture is a frame, not a table.
      final framed = page.images.any((im) => im.x >= bx0 - 4 && im.x1 <= bx1 + 4 && im.y >= by0 - 4 && im.y1 <= by1 + 4);
      final inside = lines.where((l) => l.base > by0 && l.base < by1 + 1 && l.x0 >= bx0 - 2 && l.x1 <= bx1 + 2).toList();
      if (framed && inside.isEmpty) {
        frames.addAll(g);
        continue;
      }
      if ((ys.length - 1) * (xs.length - 1) < 2) continue;

      bool hasV(double x, double ya, double yb) {
        final mid = (ya + yb) / 2;
        return vs.any((v) => (v.x - x).abs() < 3 && v.y0 <= mid && v.y1 >= mid);
      }

      final rows = <List<TableCell>>[];
      for (var r = 0; r < ys.length - 1; r++) {
        final cells = <TableCell>[];
        var c = 0;
        while (c < xs.length - 1) {
          var span = 1;
          while (c + span < xs.length - 1 && !hasV(xs[c + span], ys[r], ys[r + 1])) {
            span++;
          }
          cells.add(TableCell(c, span));
          c += span;
        }
        rows.add(cells);
      }
      var filled = 0;
      for (final l in inside) {
        final y = l.base - l.size * .3;
        var r = 0;
        while (r < ys.length - 2 && y > ys[r + 1]) {
          r++;
        }
        final perCell = <TableCell, List<Run>>{};
        final extents = <TableCell, (double, double)>{};
        for (final s in l.segs) {
          final mx = (s.x0 + s.x1) / 2;
          var c = 0;
          while (c < xs.length - 2 && mx > xs[c + 1]) {
            c++;
          }
          final cell = rows[r].lastWhere((cell) => cell.col <= c, orElse: () => rows[r].first);
          final runs = perCell.putIfAbsent(cell, () => []);
          if (runs.isNotEmpty) runs.add(Run(' ', size: s.runs.first.size, font: s.runs.first.font));
          runs.addAll(s.runs);
          final e = extents[cell];
          extents[cell] = e == null ? (s.x0, s.x1) : (math.min(e.$1, s.x0), math.max(e.$2, s.x1));
        }
        for (final entry in perCell.entries) {
          final cell = entry.key;
          final cx0 = xs[cell.col], cx1 = xs[cell.col + cell.span];
          final (lx0, lx1) = extents[cell]!;
          var a = Align.left;
          if (((lx0 + lx1) / 2 - (cx0 + cx1) / 2).abs() < 4 && lx0 - cx0 > 6) {
            a = Align.center;
          } else if (cx1 - lx1 < 6 && lx0 - cx0 > 20) {
            a = Align.right;
          }
          if (cell.lines.isEmpty) filled++;
          cell.lines.add(CellLine(trimRuns(entry.value), a));
        }
        l.used = true;
      }
      if (filled < 2) {
        for (final l in inside) {
          l.used = false;
        }
        for (final row in rows) {
          for (final c in row) {
            c.lines.clear();
          }
        }
        continue;
      }
      frames.addAll(g); // table borders are not underlines
      out.add(TableBlock(by0, by1, xs, ys, rows, .75));
    }
    return out;
  }

  static List<double> _cluster(List<double> v, {double tol = 3}) {
    v.sort();
    final out = <double>[];
    final members = <List<double>>[];
    for (final x in v) {
      if (members.isNotEmpty && x - members.last.last <= tol) {
        members.last.add(x);
      } else {
        members.add([x]);
      }
    }
    for (final m in members) {
      out.add(m.reduce((a, b) => a + b) / m.length);
    }
    return out;
  }
}
