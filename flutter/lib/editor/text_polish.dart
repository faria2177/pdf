/// Offline text clean-up for Edit Text's "AI Proofread" and "AI Polish".
///
/// Works without internet: fixes spacing, punctuation, repeated words,
/// capitalisation and common typos (Proofread); Polish also turns chat-style
/// short forms into proper words.
library;

const _typos = {
  'teh': 'the',
  'adn': 'and',
  'recieve': 'receive',
  'recieved': 'received',
  'seperate': 'separate',
  'definately': 'definitely',
  'occured': 'occurred',
  'untill': 'until',
  'wich': 'which',
  'becuase': 'because',
  'beleive': 'believe',
  'accomodate': 'accommodate',
  'adress': 'address',
  'goverment': 'government',
  'enviroment': 'environment',
  'tommorow': 'tomorrow',
  'thier': 'their',
  'alot': 'a lot',
  'dont': "don't",
  'doesnt': "doesn't",
  'didnt': "didn't",
  'cant': "can't",
  'wont': "won't",
  'isnt': "isn't",
  'im': "I'm",
  'ive': "I've",
  'i': 'I',
};

const _informal = {
  'u': 'you',
  'ur': 'your',
  'pls': 'please',
  'plz': 'please',
  'thx': 'thanks',
  'thnx': 'thanks',
  'gonna': 'going to',
  'wanna': 'want to',
  'gotta': 'have to',
  'msg': 'message',
  'info': 'information',
  'asap': 'as soon as possible',
  'b4': 'before',
  'coz': 'because',
  'cuz': 'because',
  'r': 'are',
  'n': 'and',
  'ok': 'OK',
};

String _matchCase(String original, String repl) {
  if (original.isEmpty || repl == 'I' || repl.startsWith("I'")) return repl;
  if (original == original.toUpperCase() && original.length > 1) return repl.toUpperCase();
  if (original[0] == original[0].toUpperCase() && original[0] != original[0].toLowerCase()) {
    return repl[0].toUpperCase() + repl.substring(1);
  }
  return repl;
}

String _replaceWords(String s, Map<String, String> table) => s.replaceAllMapped(
      RegExp(r"[A-Za-z0-9']+"),
      (m) {
        final w = m[0]!;
        final r = table[w.toLowerCase()];
        return r == null ? w : _matchCase(w, r);
      },
    );

/// Spelling, spacing and punctuation fixes.
String proofread(String input) {
  var s = input.replaceAll(RegExp(r'[ \t]+'), ' ').trim();
  if (s.isEmpty) return s;
  s = _replaceWords(s, _typos);
  // repeated words: "the the" -> "the"
  s = s.replaceAllMapped(RegExp(r'\b(\w+)( \1\b)+', caseSensitive: false), (m) => m[1]!);
  // no space before , . ; : ! ?
  s = s.replaceAllMapped(RegExp(r' +([,.;:!?])'), (m) => m[1]!);
  // one space after , ; : and sentence ends (not inside numbers like 1,000 or 3.5)
  s = s.replaceAllMapped(RegExp(r'([,;:!?])(?=[A-Za-z])'), (m) => '${m[1]} ');
  s = s.replaceAllMapped(RegExp(r'(?<=[a-z])\.(?=[A-Z])'), (_) => '. ');
  // doubled punctuation
  s = s.replaceAll(RegExp(r',{2,}'), ',').replaceAll(RegExp(r'(?<!\.)\.\.(?!\.)'), '.');
  // capital letter at the start of each sentence
  s = s.replaceAllMapped(RegExp(r'(^|[.!?] +)([a-z])'), (m) => '${m[1]}${m[2]!.toUpperCase()}');
  return s;
}

/// Proofread plus plainer, more formal wording.
String polish(String input) {
  var s = _replaceWords(input, _informal);
  s = proofread(s);
  s = s.replaceAll(RegExp(r'!{2,}'), '!').replaceAll(RegExp(r'\?{2,}'), '?');
  return s;
}
