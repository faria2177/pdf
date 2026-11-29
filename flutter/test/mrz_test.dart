import 'package:flutter_test/flutter_test.dart';
import 'package:pdf_studio/services/mrz.dart';

// All data below is made up.
void main() {
  const clean = 'I<BGD1234567890<7<<<<<<<<<<<<<\n9001158M3501151BGD<<<<<<<<<<<4\nRAHMAN<<KARIM<UDDIN<<<<<<<<<<<';

  test('Bangladesh NID back', () {
    final r = parseMrz(clean)!;
    expect(r.country, 'BGD');
    expect(r.documentNumber, '1234567890');
    expect(r.fullName, 'KARIM UDDIN RAHMAN');
    expect(r.birthText, '15 Jan 1990');
    expect(r.sexText, 'Male');
    expect(r.expiryText, '15 Jan 2035');
    expect(r.nationality, 'BGD');
    expect(r.checksOk, isTrue);
  });

  test('typical OCR noise', () {
    const noisy = 'some header text\nI<BGD123456789O <7<<<<<<\u00ab<<<<<<\n9OO1I58M35OII5IBGD<<<<KK<<<<<4\nRAHMAN<<KARIM<UDDIN<<<<<<<<<<<\n';
    final r = parseMrz(noisy)!;
    expect(r.documentNumber, '1234567890');
    expect(r.birthText, '15 Jan 1990');
    expect(r.expiryText, '15 Jan 2035');
    expect(r.surname, 'RAHMAN');
    expect(r.checksOk, isTrue);
  });

  test('front side fallbacks', () {
    final f = parseNidFront('Name: KARIM UDDIN RAHMAN\nDate of Birth 15 Jan 1990\nNID No 123 456 7890');
    expect(f.nid, '1234567890');
    expect(f.birth, '15 Jan 1990');
    expect(f.nameEn, 'KARIM UDDIN RAHMAN');
  });

  test('no MRZ', () {
    expect(parseMrz('just some words\nand more'), isNull);
  });
}
