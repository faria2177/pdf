import 'package:flutter_test/flutter_test.dart';
import 'package:pdf_studio/services/expiry_service.dart';

void main() {
  test('finds expiry dates in English and Bengali', () {
    expect(findExpiry('Name: X\nDate of Expiry: 15/08/2031\nIssued 01/01/2021'), DateTime(2031, 8, 15));
    expect(findExpiry('DRIVING LICENCE valid until 12 Mar 2029'), DateTime(2029, 3, 12));
    expect(findExpiry('Expires Dec 5, 2027'), DateTime(2027, 12, 5));
    expect(findExpiry('মেয়াদ: ১০-০৫-২০৩০'), DateTime(2030, 5, 10));
    expect(findExpiry('Issue date 10/02/2020 only'), isNull);
  });

  test('days left', () {
    final r = ExpiryReminder('a', 'A.pdf', DateTime(2030, 1, 10));
    expect(r.daysLeft(DateTime(2030, 1, 1, 18)), 9);
  });
}
