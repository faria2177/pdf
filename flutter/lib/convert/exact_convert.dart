import 'dart:typed_data';

import 'exact_docx.dart';
import 'exact_xlsx.dart';
import 'layout_analyzer.dart';
import 'layout_model.dart';

/// PDF pages (from PdfBoxService.layout) -> Word / Excel that keep the layout.
class ExactConvert {
  const ExactConvert._();

  static List<PageModel> analyze(List<PPage> pages) => [for (final p in pages) LayoutAnalyzer(p).analyze()];

  /// True when the pages carry real text (not a scan).
  static bool hasText(List<PPage> pages) => pages.any((p) => p.chars.where((c) => c.text.trim().isNotEmpty).length > 10);

  static Uint8List docx(List<PPage> pages, {String title = ''}) {
    final w = ExactDocxWriter();
    for (final m in analyze(pages)) {
      w.addPage(m);
    }
    return w.build(title: title);
  }

  static Uint8List xlsx(List<PPage> pages, {String sheetName = 'Sheet1'}) {
    final w = ExactXlsxWriter(sheetName: sheetName);
    for (final m in analyze(pages)) {
      w.addPage(m);
    }
    return w.build();
  }
}
