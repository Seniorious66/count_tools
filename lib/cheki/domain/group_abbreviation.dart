/// Group abbreviation rules for cross-group multi-member record labels.
///
/// Manual [override] always wins. Otherwise generates a compact 3-character
/// abbreviation (e.g. `Sparkle` -> `SPK`, `Astoria` -> `AST`,
/// `YUMEUTSUTSU` -> `YMT`, `晨星` -> `晨星`).
String resolveGroupAbbreviation(String groupName, {String? override}) {
  final manual = override?.trim();
  if (manual != null && manual.isNotEmpty) return manual;
  return autoGroupAbbreviation(groupName);
}

String autoGroupAbbreviation(String raw) {
  final trimmed = raw.trim();
  if (trimmed.isEmpty) return '';

  final firstRune = trimmed.runes.first;
  // If name starts with CJK / non-ASCII characters (e.g. 晨星, 花与心事Affloret),
  // take up to the first 3 non-whitespace characters.
  if (firstRune > 0x7F) {
    final chars = trimmed.runes
        .where((r) => String.fromCharCode(r).trim().isNotEmpty)
        .take(3)
        .toList(growable: false);
    return String.fromCharCodes(chars);
  }

  // Split ASCII / Latin names into word/camelCase tokens (e.g. StarWinK -> [Star, Win, K]).
  final tokens = _latinTokens(trimmed);
  if (tokens.isEmpty) {
    final chars = trimmed.runes.take(3).toList(growable: false);
    return String.fromCharCodes(chars).toUpperCase();
  }

  if (tokens.length >= 3) {
    return tokens.take(3).map((t) => t[0]).join().toUpperCase();
  }
  if (tokens.length == 2) {
    final a = tokens[0];
    final b = tokens[1];
    if (a.length == 1) {
      final bPart = b.length >= 2 ? b.substring(0, 2) : b;
      return '$a$bPart'.toUpperCase();
    }
    if (b.length >= 2 && a.length >= 2) {
      // Pick first 2 of first token + first of second, unless first token has a
      // clear second consonant (e.g. AfterSchool -> AFS, StarLight -> STL).
      final a2 = _secondAnchor(a) ?? a[1];
      return '${a[0]}$a2${b[0]}'.toUpperCase();
    }
    return '${a.substring(0, a.length >= 2 ? 2 : 1)}${b[0]}'.toUpperCase();
  }

  // Single Latin word.
  final word = tokens.single;
  if (word.length <= 3) return word.toUpperCase();
  final lower = word.toLowerCase();

  // Vowel-initial word (e.g. Astoria -> AST, Arena -> ARE, ANNYX -> ANN).
  if (_isVowel(lower[0])) {
    return lower.substring(0, 3).toUpperCase();
  }

  // Initial consonant cluster (e.g. Sparkle -> SP + K = SPK, Star -> STR).
  if (!_isVowel(lower[1])) {
    final rest = lower.substring(2);
    final strong = _firstStrongConsonantAfterVowel(rest);
    if (strong != null) {
      return '${lower[0]}${lower[1]}$strong'.toUpperCase();
    }
    final anyCons = _firstConsonant(rest);
    if (anyCons != null) {
      return '${lower[0]}${lower[1]}$anyCons'.toUpperCase();
    }
    return lower.substring(0, 3).toUpperCase();
  }

  // Standard CVCV... word (e.g. YUMEUTSUTSU -> YMT, SORAYUME -> SRY,
  // YUMEDOLL -> YMD, Misology -> MSL, ReNus -> RNS).
  final picked = <String>[lower[0]];
  for (var i = 1; i < lower.length && picked.length < 3; i++) {
    final ch = lower[i];
    if (!_isVowel(ch) && _isVowel(lower[i - 1])) {
      picked.add(ch);
    }
  }
  // Fill remaining slots with any later consonants, then raw letters.
  for (var i = 1; i < lower.length && picked.length < 3; i++) {
    final ch = lower[i];
    if (!_isVowel(ch) && !picked.contains(ch)) {
      picked.add(ch);
    }
  }
  for (var i = 1; i < lower.length && picked.length < 3; i++) {
    picked.add(lower[i]);
  }
  return picked.take(3).join().toUpperCase();
}

List<String> _latinTokens(String text) {
  final rawWords = RegExp(r'[A-Za-z0-9]+')
      .allMatches(text)
      .map((m) => m.group(0)!)
      .toList();
  final result = <String>[];
  for (final w in rawWords) {
    // Only split mixed-case words (leave ALLCAPS like YUMEUTSUTSU intact).
    final hasLower = RegExp(r'[a-z]').hasMatch(w);
    final hasUpper = RegExp(r'[A-Z]').hasMatch(w);
    if (hasLower && hasUpper) {
      final parts = RegExp(r'[A-Z]+(?=[A-Z][a-z]|$)|[A-Z]?[a-z]+|[0-9]+')
          .allMatches(w)
          .map((m) => m.group(0)!)
          .toList();
      result.addAll(parts);
    } else {
      result.add(w);
    }
  }
  return result;
}

bool _isVowel(String ch) => 'aeiou'.contains(ch);

const _strongStops = 'kgtdpbcqfvzxmnsj';

String? _firstStrongConsonantAfterVowel(String rest) {
  var seenVowel = false;
  for (var i = 0; i < rest.length; i++) {
    final ch = rest[i];
    if (_isVowel(ch)) {
      seenVowel = true;
      continue;
    }
    if (seenVowel && _strongStops.contains(ch)) return ch;
  }
  return null;
}

String? _firstConsonant(String rest) {
  for (var i = 0; i < rest.length; i++) {
    if (!_isVowel(rest[i])) return rest[i];
  }
  return null;
}

String? _secondAnchor(String token) {
  final lower = token.toLowerCase();
  if (lower.length < 2) return null;
  if (!_isVowel(lower[1])) return lower[1];
  for (var i = 2; i < lower.length; i++) {
    if (!_isVowel(lower[i])) return lower[i];
  }
  return lower[1];
}
