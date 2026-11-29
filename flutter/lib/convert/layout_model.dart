import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

/// Raw page content as extracted by PdfBoxChannel.layout() (on the phone)
/// or tool/make_layout_fixture.py (tests). Top-left coordinates, points.
class PChar {
  PChar(this.x, this.base, this.w, this.size, this.font, this.text, this.flags);
  final double x, base, w, size;
  final String font, text;
  final int flags;

  double get x1 => x + w;

  bool get bold {
    if (flags & 1 != 0) return true;
    final f = font.toLowerCase();
    return f.contains('bold') || f.contains('black') || f.contains('heavy') || f.contains('semibold') || f.contains('demi');
  }

  bool get italic {
    if (flags & 2 != 0) return true;
    final f = font.toLowerCase();
    return f.contains('italic') || f.contains('oblique');
  }

  /// Office font for the PDF font (subset prefix and style suffix removed).
  String get family => officeFont(font);
}

String officeFont(String pdfFont) {
  var f = pdfFont;
  final plus = f.indexOf('+');
  if (plus >= 0 && plus <= 7) f = f.substring(plus + 1);
  final lower = f.toLowerCase();
  if (lower.startsWith('helvetica') || lower.startsWith('arial') || lower.isEmpty) return 'Arial';
  if (lower.startsWith('times')) return 'Times New Roman';
  if (lower.startsWith('courier')) return 'Courier New';
  if (lower.startsWith('symbol')) return 'Symbol';
  // "Calibri-Bold", "Verdana,Italic", "Roboto-MediumItalic" -> family part
  final cut = f.indexOf(RegExp(r'[-,]'));
  var name = cut > 0 ? f.substring(0, cut) : f;
  name = name.replaceAll(RegExp(r'(MT|PS|PSMT)$'), '');
  // CamelCase -> spaced ("TimesNewRoman" -> "Times New Roman")
  name = name.replaceAllMapped(RegExp(r'([a-z])([A-Z])'), (m) => '${m[1]} ${m[2]}');
  return name.isEmpty ? 'Arial' : name;
}

class PSeg {
  PSeg(this.x0, this.y0, this.x1, this.y1);
  final double x0, y0, x1, y1;
  bool get horizontal => (y1 - y0).abs() < 1.6 && (x1 - x0).abs() > 2;
  bool get vertical => (x1 - x0).abs() < 1.6 && (y1 - y0).abs() > 2;
  double get y => (y0 + y1) / 2;
  double get x => (x0 + x1) / 2;
}

class PImage {
  PImage(this.x, this.y, this.w, this.h, this.pw, this.ph, this.ext, this.bytes);
  final double x, y, w, h;
  final int pw, ph;
  final String ext;
  final Uint8List bytes;
  double get x1 => x + w;
  double get y1 => y + h;
}

class PPage {
  PPage(this.w, this.h, this.chars, this.segs, this.images);
  final double w, h;
  final List<PChar> chars;
  final List<PSeg> segs;
  final List<PImage> images;

  /// From the channel map or decoded fixture JSON.
  static PPage fromMap(Map<dynamic, dynamic> m) {
    double d(Object? v) => (v as num).toDouble();
    final chars = <PChar>[];
    for (final c in (m['chars'] as List? ?? const [])) {
      final l = c as List;
      chars.add(PChar(d(l[0]), d(l[1]), d(l[2]), d(l[3]), l[4] as String? ?? '', l[5] as String? ?? '',
          l.length > 6 ? (l[6] as num).toInt() : 0));
    }
    final segs = <PSeg>[];
    for (final s in (m['segs'] as List? ?? const [])) {
      final l = s as List;
      final x0 = d(l[0]), y0 = d(l[1]), x1 = d(l[2]), y1 = d(l[3]);
      segs.add(PSeg(x0 < x1 ? x0 : x1, y0 < y1 ? y0 : y1, x0 < x1 ? x1 : x0, y0 < y1 ? y1 : y0));
    }
    final images = <PImage>[];
    for (final i in (m['images'] as List? ?? const [])) {
      final im = i as Map;
      Uint8List? bytes;
      if (im['data'] is String) {
        bytes = base64Decode(im['data'] as String);
      } else if (im['file'] is String) {
        final f = File(im['file'] as String);
        if (f.existsSync()) bytes = f.readAsBytesSync();
      }
      if (bytes == null) continue;
      images.add(PImage(d(im['x']), d(im['y']), d(im['w']), d(im['h']), (im['pw'] as num?)?.toInt() ?? 0,
          (im['ph'] as num?)?.toInt() ?? 0, im['ext'] as String? ?? 'jpg', bytes));
    }
    return PPage(d(m['w']), d(m['h']), chars, segs, images);
  }
}
