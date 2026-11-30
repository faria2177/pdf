import 'package:flutter_test/flutter_test.dart';
import 'package:pdf_studio/services/page_decor.dart';

void main() {
  test('formats', () {
    expect(pageLabel(NumberFormatStyle.pageOf, 3, 12), 'Page 3 of 12');
    expect(pageLabel(NumberFormatStyle.bangla, 12, 20), 'পৃষ্ঠা ১২');
    expect(pageLabel(NumberFormatStyle.dashes, 1, 1), '- 1 -');
  });
  test('skip first page and start offset', () {
    const d = PageDecor(skipFirst: true, format: NumberFormatStyle.ofTotal);
    expect(d.labelFor(0, 5), isNull);
    expect(d.labelFor(1, 5), '1 / 4');
    expect(d.labelFor(4, 5), '4 / 4');
    const s = PageDecor(start: 10);
    expect(s.labelFor(0, 3), '10');
    expect(s.labelFor(2, 3), '12');
  });
  test('empty settings', () {
    expect(const PageDecor(numbers: false).isEmpty, isTrue);
    expect(const PageDecor(numbers: false, watermark: true, watermarkText: ' ').isEmpty, isTrue);
    expect(const PageDecor(numbers: false, watermark: true).isEmpty, isFalse);
  });
}
