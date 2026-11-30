/// A document title from its first lines of text (after OCR):
/// "PUBALI BANK PLC / APPLICATION FORM FOR CREDIT CARD" -> "Application Form For Credit Card".
library;

const _keywords = [
  'form', 'application', 'certificate', 'card', 'letter', 'report', 'invoice', 'receipt', 'statement',
  'agreement', 'contract', 'notice', 'admit', 'declaration', 'information', 'details', 'proposal',
  'bill', 'memo', 'order', 'request', 'kyc', 'policy', 'result', 'transcript', 'license', 'licence',
];

String? titleFromText(String text) {
  final lines = text.split(RegExp(r'[\r\n]+'));
  String? best;
  var bestScore = 0.0;
  var seen = 0;
  for (final raw in lines) {
    if (seen >= 10) break;
    final line = raw
        .replaceAll(RegExp(r'[^\p{L}\p{M}\p{N} &/,.\-()]', unicode: true), ' ')
        .replaceAll(RegExp(r'\s+'), ' ')
        .trim();
    if (line.isEmpty) continue;
    seen++;
    final letters = RegExp(r'\p{L}', unicode: true).allMatches(line).length;
    final digits = RegExp(r'\d').allMatches(line).length;
    final words = line.split(' ').where((w) => RegExp(r'\p{L}{2,}', unicode: true).hasMatch(w)).length;
    if (letters < 8 || words < 2 || line.length > 70 || digits > letters / 2) continue;
    final lower = line.toLowerCase();
    var score = (words.clamp(2, 6)) / 3.0;
    if (_keywords.any((k) => RegExp('\\b$k\\b').hasMatch(lower))) score += 3;
    if (line == line.toUpperCase()) score += 1;
    score -= seen * .15; // earlier lines first
    if (score > bestScore) {
      bestScore = score;
      best = line;
    }
  }
  if (best == null) return null;
  var t = best.replaceAll(RegExp(r'^[\s\-.,/&]+|[\s\-.,/&]+$'), '');
  if (t == t.toUpperCase() && RegExp(r'[A-Z]').hasMatch(t)) {
    t = t.split(' ').map((w) => w.length <= 1 ? w : w[0] + w.substring(1).toLowerCase()).join(' ');
  }
  return t.isEmpty ? null : t;
}

/// Names the app gives new scans ("Scan 2026-11-29 12.15").
bool isAutoScanName(String name) => RegExp(r'^Scan \d{4}-\d{2}-\d{2}').hasMatch(name);
