/// A translation/reading language.
final class Language {
  const Language(this.code, this.name);

  final String code;
  final String name;
}

abstract final class Languages {
  static const all = <Language>[
    Language('en', 'English'),
    Language('es', 'Spanish'),
    Language('fr', 'French'),
    Language('de', 'German'),
    Language('it', 'Italian'),
    Language('pt', 'Portuguese'),
    Language('nl', 'Dutch'),
    Language('ru', 'Russian'),
    Language('uk', 'Ukrainian'),
    Language('pl', 'Polish'),
    Language('tr', 'Turkish'),
    Language('ar', 'Arabic'),
    Language('hi', 'Hindi'),
    Language('bn', 'Bengali'),
    Language('ur', 'Urdu'),
    Language('id', 'Indonesian'),
    Language('vi', 'Vietnamese'),
    Language('th', 'Thai'),
    Language('zh', 'Chinese'),
    Language('ja', 'Japanese'),
    Language('ko', 'Korean'),
  ];

  /// Languages a document can be marked as being written in.
  static const sources = <Language>[
    Language('af', 'Afrikaans'), Language('sq', 'Albanian'), Language('ar', 'Arabic'),
    Language('be', 'Belarusian'), Language('bn', 'Bengali'), Language('bg', 'Bulgarian'),
    Language('ca', 'Catalan'), Language('zh', 'Chinese'), Language('hr', 'Croatian'),
    Language('cs', 'Czech'), Language('da', 'Danish'), Language('nl', 'Dutch'),
    Language('en', 'English'), Language('eo', 'Esperanto'), Language('et', 'Estonian'),
    Language('fi', 'Finnish'), Language('fr', 'French'), Language('gl', 'Galician'),
    Language('ka', 'Georgian'), Language('de', 'German'), Language('el', 'Greek'),
    Language('gu', 'Gujarati'), Language('ht', 'Haitian Creole'), Language('he', 'Hebrew'),
    Language('hi', 'Hindi'), Language('hu', 'Hungarian'), Language('is', 'Icelandic'),
    Language('id', 'Indonesian'), Language('ga', 'Irish'), Language('it', 'Italian'),
    Language('ja', 'Japanese'), Language('kn', 'Kannada'), Language('ko', 'Korean'),
    Language('lv', 'Latvian'), Language('lt', 'Lithuanian'), Language('mk', 'Macedonian'),
    Language('ms', 'Malay'), Language('mt', 'Maltese'), Language('mr', 'Marathi'),
    Language('no', 'Norwegian'), Language('fa', 'Persian'), Language('pl', 'Polish'),
    Language('pt', 'Portuguese'), Language('ro', 'Romanian'), Language('ru', 'Russian'),
    Language('sk', 'Slovak'), Language('sl', 'Slovenian'), Language('es', 'Spanish'),
    Language('sw', 'Swahili'), Language('sv', 'Swedish'), Language('tl', 'Tagalog'),
    Language('ta', 'Tamil'), Language('te', 'Telugu'), Language('th', 'Thai'),
    Language('tr', 'Turkish'), Language('uk', 'Ukrainian'), Language('ur', 'Urdu'),
    Language('vi', 'Vietnamese'), Language('cy', 'Welsh'),
  ];

  static const _aliases = {
    'iw': 'he', 'in': 'id', 'jw': 'jv', 'nb': 'no', 'nn': 'no', 'fil': 'tl', 'cmn': 'zh',
    // ISO 639-2, which some EPUBs use.
    'eng': 'en', 'fra': 'fr', 'fre': 'fr', 'deu': 'de', 'ger': 'de', 'spa': 'es', 'ita': 'it',
    'por': 'pt', 'nld': 'nl', 'dut': 'nl', 'rus': 'ru', 'ukr': 'uk', 'pol': 'pl', 'tur': 'tr',
    'ara': 'ar', 'hin': 'hi', 'ben': 'bn', 'urd': 'ur', 'ind': 'id', 'vie': 'vi', 'tha': 'th',
    'zho': 'zh', 'chi': 'zh', 'jpn': 'ja', 'kor': 'ko', 'swe': 'sv', 'dan': 'da', 'nor': 'no',
    'fin': 'fi', 'ell': 'el', 'gre': 'el', 'ces': 'cs', 'cze': 'cs', 'hun': 'hu', 'ron': 'ro',
    'rum': 'ro', 'heb': 'he', 'fas': 'fa', 'per': 'fa',
  };

  /// Languages whose Latin-letter transliteration is a different thing to read.
  static const _nonLatin = {'ar', 'bg', 'el', 'hi', 'ja', 'ru', 'zh'};

  /// The canonical base code of a language tag (`pt_BR` → `pt`, `iw` → `he`),
  /// or null when the tag names no usable language (`und`, `zh-Latn`, junk).
  static String? normalize(String? tag) {
    if (tag == null) return null;
    final parts = tag.trim().toLowerCase().split(RegExp('[-_]'));
    final base = _aliases[parts.first] ?? parts.first;
    if (!RegExp(r'^[a-z]{2,3}$').hasMatch(base)) return null;
    if (const {'und', 'mul', 'zxx', 'mis'}.contains(base)) return null;
    if (parts.skip(1).contains('latn') && _nonLatin.contains(base)) return null;
    return base;
  }

  /// True when [detect]'s answer is only the commonest language of a script
  /// that several share (Ukrainian also reads as `ru`, Persian as `ar`).
  static bool sharesScript(String code) => const {'ru', 'ar', 'hi'}.contains(code);

  static String nameOf(String code) {
    final base = normalize(code);
    for (final l in sources) {
      if (l.code == base) return l.name;
    }
    return code;
  }

  /// Rough script-based guess for unlabeled text, or `null` if unsure. Good
  /// enough to pick a voice; see [sharesScript] before translating with it.
  static String? detect(String text) {
    var latin = 0, cjk = 0, kana = 0, hangul = 0, cyr = 0, arab = 0, deva = 0, other = 0;
    for (final r in text.runes.take(600)) {
      if (r < 0x250) {
        if (String.fromCharCode(r).toLowerCase() != String.fromCharCode(r).toUpperCase()) latin++;
      } else if (r >= 0x4E00 && r <= 0x9FFF) {
        cjk++;
      } else if (r >= 0x3040 && r <= 0x30FF) {
        kana++;
      } else if (r >= 0xAC00 && r <= 0xD7AF) {
        hangul++;
      } else if (r >= 0x400 && r <= 0x4FF) {
        cyr++;
      } else if (r >= 0x600 && r <= 0x6FF) {
        arab++;
      } else if (r >= 0x900 && r <= 0x97F) {
        deva++;
      } else {
        other++;
      }
    }
    final total = latin + cjk + kana + hangul + cyr + arab + deva + other;
    if (total < 8) return null;
    final best = <String, int>{
      'latin': latin,
      'ja': kana,
      'zh': cjk,
      'ko': hangul,
      'ru': cyr,
      'ar': arab,
      'hi': deva,
    }.entries.reduce((a, b) => a.value >= b.value ? a : b);
    if (best.value / total < 0.5) return null;
    if (kana > 0 && cjk > 0) return 'ja';
    return best.key == 'latin' ? null : best.key;
  }
}
