import 'package:flutter_test/flutter_test.dart';
import 'package:pdf_studio/services/auto_title.dart';

void main() {
  test('form heading wins over the bank name', () {
    expect(titleFromText('PUBALI BANK PLC\nAPPLICATION FORM FOR CREDIT CARD\nDate 29/11/2026\nGENERAL INSTRUCTIONS'),
        'Application Form For Credit Card');
  });
  test('first real line when there is no heading keyword', () {
    expect(titleFromText('12/11\nMeeting notes with the team\nsecond line'), 'Meeting notes with the team');
  });
  test('nothing usable', () {
    expect(titleFromText('123 456\n--\nA'), isNull);
  });
  test('auto names', () {
    expect(isAutoScanName('Scan 2026-11-29 12.15.pdf'), isTrue);
    expect(isAutoScanName('Admit card.pdf'), isFalse);
  });
}
