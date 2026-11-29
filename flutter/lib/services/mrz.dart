/// Machine-readable zone (ICAO 9303) of ID cards (TD1: 3 × 30) and passports
/// (TD3: 2 × 44), read from OCR text. Bangladesh smart NID cards carry a TD1
/// zone on the back:
///
///   I<BGD1234567890<7<<<<<<<<<<<<    (made-up example)
///   9001158M3501151BGD<<<<<<<<<<<4
///   RAHMAN<<KARIM<UDDIN<<<<<<<<<<<
library;

class MrzResult {
  MrzResult({
    required this.documentType,
    required this.country,
    required this.documentNumber,
    required this.surname,
    required this.givenNames,
    required this.birthDate,
    required this.sex,
    required this.expiryDate,
    required this.nationality,
    required this.checksOk,
    required this.lines,
  });

  final String documentType, country, documentNumber, surname, givenNames, sex, nationality;
  final DateTime? birthDate, expiryDate;

  /// All check digits that could be verified matched.
  final bool checksOk;
  final List<String> lines;

  String get fullName => [givenNames, surname].where((s) => s.isNotEmpty).join(' ');

  static String _d(DateTime? d) => d == null
      ? ''
      : '${d.day.toString().padLeft(2, '0')} ${const ['Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun', 'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec'][d.month - 1]} ${d.year}';

  String get birthText => _d(birthDate);
  String get expiryText => _d(expiryDate);
  String get sexText => sex == 'M' ? 'Male' : sex == 'F' ? 'Female' : '';
}

const _weights = [7, 3, 1];

int _value(String c) {
  final u = c.codeUnitAt(0);
  if (u >= 48 && u <= 57) return u - 48;
  if (u >= 65 && u <= 90) return u - 55;
  return 0; // '<'
}

int checkDigit(String s) {
  var sum = 0;
  for (var i = 0; i < s.length; i++) {
    sum += _value(s[i]) * _weights[i % 3];
  }
  return sum % 10;
}

const _toDigit = {'O': '0', 'Q': '0', 'D': '0', 'U': '0', 'I': '1', 'L': '1', 'T': '1', 'Z': '2', 'S': '5', 'B': '8', 'G': '6', 'A': '4', '<': '0'};
const _toLetter = {'0': 'O', '1': 'I', '2': 'Z', '5': 'S', '8': 'B', '6': 'G', '4': 'A'};

String _digits(String s) => s.split('').map((c) => _toDigit[c] ?? c).join();
String _letters(String s) => s.split('').map((c) => _toLetter[c] ?? c).join();

/// Normalises an OCR line: upper case, no spaces, filler look-alikes -> '<'.
String _clean(String line) {
  var s = line.toUpperCase().replaceAll(RegExp(r'\s+'), '');
  s = s.replaceAll(RegExp(r'[«‹(\[{]'), '<');
  // runs of K/C/X between fillers are misread fillers ("<<K<<", "KKKK")
  s = s.replaceAllMapped(RegExp(r'(?<=<)[KCX]+(?=<|$)|(?<=^|<)[KCX]{3,}'), (m) => '<' * m[0]!.length);
  s = s.replaceAll(RegExp(r'[^A-Z0-9<]'), '');
  return s;
}

String _fit(String s, int n) => s.length >= n ? s.substring(0, n) : s.padRight(n, '<');

DateTime? _date(String yymmdd, {required bool future}) {
  if (!RegExp(r'^\d{6}$').hasMatch(yymmdd)) return null;
  final yy = int.parse(yymmdd.substring(0, 2));
  final mm = int.parse(yymmdd.substring(2, 4));
  final dd = int.parse(yymmdd.substring(4, 6));
  if (mm < 1 || mm > 12 || dd < 1 || dd > 31) return null;
  final now = DateTime.now().year % 100;
  // birth dates are in the past; expiry dates up to ~30 years ahead
  final century = future ? (yy <= now + 30 ? 2000 : 1900) : (yy <= now ? 2000 : 1900);
  return DateTime(century + yy, mm, dd);
}

(String, String) _names(String field) {
  final parts = field.split('<<');
  final surname = parts.first.replaceAll('<', ' ').trim();
  final given = parts.length > 1 ? parts.sublist(1).join(' ').replaceAll('<', ' ').replaceAll(RegExp(r'\s+'), ' ').trim() : '';
  return (_letters(surname), _letters(given));
}

/// Finds and parses an MRZ in OCR text, or null.
MrzResult? parseMrz(String ocrText) {
  final lines = ocrText
      .split(RegExp(r'[\r\n]+'))
      .map(_clean)
      .where((l) => l.length >= 20 && ('<'.allMatches(l).length >= 2 || RegExp(r'^\d{6}').hasMatch(l)))
      .toList();
  // TD1: the line with the dates (YYMMDD + check + sex + YYMMDD + check)
  for (var i = 0; i < lines.length; i++) {
    final l2 = _fit(lines[i], 30);
    final probe = _digits(l2.substring(0, 7)) + l2[7] + _digits(l2.substring(8, 15));
    if (!RegExp(r'^\d{7}[MF<X]\d{7}$').hasMatch(probe)) continue;
    if (i == 0) continue;
    final l1 = _fit(lines[i - 1], 30);
    final l3 = i + 1 < lines.length ? _fit(lines[i + 1], 30) : _fit('', 30);
    return _td1(l1, l2, l3);
  }
  // TD3 (passport): 2 × 44
  for (var i = 0; i + 1 < lines.length; i++) {
    if (lines[i].startsWith('P') && lines[i + 1].length >= 40) {
      return _td3(_fit(lines[i], 44), _fit(lines[i + 1], 44));
    }
  }
  return null;
}

MrzResult _td1(String l1, String l2, String l3) {
  final type = l1.substring(0, 2).replaceAll('<', '');
  final country = _letters(l1.substring(2, 5));
  // Document number with its check digit; long numbers (e.g. 10-digit NID)
  // continue into the optional field.
  var number = l1.substring(5, 14);
  final numCheck = l1[14];
  final optional = l1.substring(15, 30);
  var checks = <bool>[];
  if (numCheck == '<') {
    // ICAO overflow: number continues in the optional field, check digit follows
    final m = RegExp(r'^([0-9A-Z]+)(\d)').firstMatch(optional);
    if (m != null) {
      number = number + m[1]!;
      checks.add(checkDigit(number) == int.parse(m[2]!));
    }
  } else {
    final digitsOnly = RegExp(r'^\d+$').hasMatch(_digits(number));
    if (digitsOnly) number = _digits(number);
    final ok = RegExp(r'^\d$').hasMatch(_digits(numCheck)) && checkDigit(number) == int.parse(_digits(numCheck));
    checks.add(ok);
    // Bangladesh NID: 10-digit number = 9 chars + the next digit
    if (country == 'BGD' && RegExp(r'^\d{9}$').hasMatch(number) && RegExp(r'^\d$').hasMatch(_digits(numCheck))) {
      number = number + _digits(numCheck);
      checks.removeLast();
    }
  }
  number = number.replaceAll('<', '');

  final birth = _digits(l2.substring(0, 6));
  final birthCheck = _digits(l2[6]);
  final sex = l2[7] == 'X' ? '<' : l2[7];
  final expiry = _digits(l2.substring(8, 14));
  final expiryCheck = _digits(l2[14]);
  final nationality = _letters(l2.substring(15, 18));
  checks.add(RegExp(r'^\d$').hasMatch(birthCheck) && checkDigit(birth) == int.parse(birthCheck));
  checks.add(RegExp(r'^\d$').hasMatch(expiryCheck) && checkDigit(expiry) == int.parse(expiryCheck));
  final (surname, given) = _names(l3);
  return MrzResult(
    documentType: type,
    country: country,
    documentNumber: number,
    surname: surname,
    givenNames: given,
    birthDate: _date(birth, future: false),
    sex: sex,
    expiryDate: _date(expiry, future: true),
    nationality: nationality,
    checksOk: checks.every((c) => c),
    lines: [l1, l2, l3],
  );
}

MrzResult _td3(String l1, String l2) {
  final (surname, given) = _names(l1.substring(5));
  final number = l2.substring(0, 9).replaceAll('<', '');
  final birth = _digits(l2.substring(13, 19));
  final expiry = _digits(l2.substring(21, 27));
  final checks = [
    checkDigit(l2.substring(0, 9)) == int.tryParse(_digits(l2[9])),
    checkDigit(birth) == int.tryParse(_digits(l2[19])),
    checkDigit(expiry) == int.tryParse(_digits(l2[27])),
  ];
  return MrzResult(
    documentType: 'P',
    country: _letters(l1.substring(2, 5)),
    documentNumber: number,
    surname: surname,
    givenNames: given,
    birthDate: _date(birth, future: false),
    sex: l2[20],
    expiryDate: _date(expiry, future: true),
    nationality: _letters(l2.substring(10, 13)),
    checksOk: checks.every((c) => c),
    lines: [l1, l2],
  );
}

/// Fallbacks from the card front: "NID No: 123 456 7890", "Date of Birth: 15 Jan 1990".
class FrontFields {
  FrontFields(this.nid, this.birth, this.nameEn);
  final String? nid, birth, nameEn;
}

FrontFields parseNidFront(String text) {
  final flat = text.replaceAll('\r', '');
  String? nid;
  final m = RegExp(r'(?:NID|ID)\s*(?:No|NO|N0)?\.?\s*[:：]?\s*([0-9][0-9 ]{8,20}[0-9])').firstMatch(flat);
  if (m != null) {
    final d = m[1]!.replaceAll(' ', '');
    if (d.length == 10 || d.length == 13 || d.length == 17) nid = d;
  }
  String? birth;
  final b = RegExp(r'Date\s*of\s*Birth\s*[:：]?\s*(\d{1,2}\s*[A-Za-z]{3}\s*\d{4})', caseSensitive: false).firstMatch(flat);
  if (b != null) birth = b[1]!.replaceAll(RegExp(r'\s+'), ' ');
  String? name;
  final n = RegExp(r'^\s*Name\s*[:：]?\s*([A-Z][A-Z .]{3,})\s*$', multiLine: true).firstMatch(flat);
  if (n != null) name = n[1]!.trim();
  return FrontFields(nid, birth, name);
}
