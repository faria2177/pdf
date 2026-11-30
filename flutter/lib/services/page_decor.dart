import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/painting.dart';

enum NumberFormatStyle {
  plain('1'),
  page('Page 1'),
  ofTotal('1 / 12'),
  pageOf('Page 1 of 12'),
  dashes('- 1 -'),
  bangla('পৃষ্ঠা ১');

  const NumberFormatStyle(this.example);
  final String example;
}

enum DecorPosition { topLeft, topCenter, topRight, bottomLeft, bottomCenter, bottomRight }

const _bnDigits = ['০', '১', '২', '৩', '৪', '৫', '৬', '৭', '৮', '৯'];
String banglaDigits(int n) => n.toString().split('').map((c) => _bnDigits[int.parse(c)]).join();

/// The label for page [n] of [total] (numbers as shown, after the start offset).
String pageLabel(NumberFormatStyle f, int n, int total) => switch (f) {
      NumberFormatStyle.plain => '$n',
      NumberFormatStyle.page => 'Page $n',
      NumberFormatStyle.ofTotal => '$n / $total',
      NumberFormatStyle.pageOf => 'Page $n of $total',
      NumberFormatStyle.dashes => '- $n -',
      NumberFormatStyle.bangla => 'পৃষ্ঠা ${banglaDigits(n)}',
    };

class PageDecor {
  const PageDecor({
    this.numbers = true,
    this.format = NumberFormatStyle.plain,
    this.position = DecorPosition.bottomCenter,
    this.start = 1,
    this.skipFirst = false,
    this.numberSize = 1,
    this.numberColor = const Color(0xFF222222),
    this.watermark = false,
    this.watermarkText = 'CONFIDENTIAL',
    this.watermarkColor = const Color(0xFFD32F2F),
    this.watermarkOpacity = .18,
    this.watermarkSize = 1,
    this.diagonal = true,
  });

  final bool numbers;
  final NumberFormatStyle format;
  final DecorPosition position;
  final int start;
  final bool skipFirst;
  final double numberSize; // 0.75 small, 1 medium, 1.35 large
  final Color numberColor;

  final bool watermark;
  final String watermarkText;
  final Color watermarkColor;
  final double watermarkOpacity;
  final double watermarkSize;
  final bool diagonal;

  bool get isEmpty => !numbers && !(watermark && watermarkText.trim().isNotEmpty);

  PageDecor copyWith({
    bool? numbers,
    NumberFormatStyle? format,
    DecorPosition? position,
    int? start,
    bool? skipFirst,
    double? numberSize,
    Color? numberColor,
    bool? watermark,
    String? watermarkText,
    Color? watermarkColor,
    double? watermarkOpacity,
    double? watermarkSize,
    bool? diagonal,
  }) =>
      PageDecor(
        numbers: numbers ?? this.numbers,
        format: format ?? this.format,
        position: position ?? this.position,
        start: start ?? this.start,
        skipFirst: skipFirst ?? this.skipFirst,
        numberSize: numberSize ?? this.numberSize,
        numberColor: numberColor ?? this.numberColor,
        watermark: watermark ?? this.watermark,
        watermarkText: watermarkText ?? this.watermarkText,
        watermarkColor: watermarkColor ?? this.watermarkColor,
        watermarkOpacity: watermarkOpacity ?? this.watermarkOpacity,
        watermarkSize: watermarkSize ?? this.watermarkSize,
        diagonal: diagonal ?? this.diagonal,
      );

  /// Label shown on page [index] (0-based) of [count], or null for none.
  /// With "skip first page" the cover has no number and counting starts on page 2.
  String? labelFor(int index, int count) {
    if (!numbers) return null;
    if (skipFirst && index == 0) return null;
    final n = start + index - (skipFirst ? 1 : 0);
    final total = start + count - 1 - (skipFirst ? 1 : 0);
    return pageLabel(format, n, total);
  }

  /// Paints onto a page of [size] (any scale; sizes are relative to the page).
  void paint(Canvas canvas, Size size, int index, int count) {
    final short = math.min(size.width, size.height);
    if (watermark && watermarkText.trim().isNotEmpty) {
      final tp = TextPainter(
        text: TextSpan(
          text: watermarkText.trim(),
          style: TextStyle(
            color: watermarkColor.withValues(alpha: watermarkOpacity),
            fontSize: short * .12 * watermarkSize,
            fontWeight: FontWeight.w800,
            letterSpacing: short * .006,
          ),
        ),
        textDirection: TextDirection.ltr,
        maxLines: 1,
      )..layout();
      final angle = diagonal ? -math.atan2(size.height, size.width) : 0.0;
      final room = diagonal ? math.sqrt(size.width * size.width + size.height * size.height) * .85 : size.width * .9;
      final scale = tp.width > room ? room / tp.width : 1.0;
      canvas.save();
      canvas.translate(size.width / 2, size.height / 2);
      canvas.rotate(angle);
      canvas.scale(scale);
      tp.paint(canvas, Offset(-tp.width / 2, -tp.height / 2));
      canvas.restore();
    }
    final label = labelFor(index, count);
    if (label != null) {
      final tp = TextPainter(
        text: TextSpan(text: label, style: TextStyle(color: numberColor, fontSize: short * .022 * numberSize)),
        textDirection: TextDirection.ltr,
      )..layout();
      final m = short * .045;
      final x = switch (position) {
        DecorPosition.topLeft || DecorPosition.bottomLeft => m,
        DecorPosition.topCenter || DecorPosition.bottomCenter => (size.width - tp.width) / 2,
        _ => size.width - m - tp.width,
      };
      final top = position.index < 3;
      final y = top ? m * .8 : size.height - m * .8 - tp.height;
      tp.paint(canvas, Offset(x, y));
    }
  }

  /// Transparent PNG overlay for one page whose displayed size is [pageW]x[pageH] points.
  Future<Uint8List> render(double pageW, double pageH, int index, int count, {double longSide = 1600}) async {
    final k = longSide / math.max(pageW, pageH);
    final size = Size((pageW * k).roundToDouble(), (pageH * k).roundToDouble());
    final rec = ui.PictureRecorder();
    paint(Canvas(rec), size, index, count);
    final img = await rec.endRecording().toImage(size.width.toInt(), size.height.toInt());
    final png = await img.toByteData(format: ui.ImageByteFormat.png);
    img.dispose();
    return png!.buffer.asUint8List();
  }
}
