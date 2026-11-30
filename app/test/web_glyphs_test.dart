// Every character the website can show must be in the bundled Roboto: the
// website loads no fonts from anywhere else (strict CSP, no Google Fonts), so a
// missing character is drawn as a box. This follows every file the website
// imports, takes each non-ASCII character outside comments, and looks it up in
// the character table (cmap) of each bundled weight.
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';

import 'web_imports_test.dart' show reachable;

/// The characters a TrueType font has a glyph for (cmap formats 4 and 12).
Set<int> fontCharacters(String path) {
  final b = ByteData.sublistView(File(path).readAsBytesSync());
  final tables = b.getUint16(4);
  var cmap = -1;
  for (var i = 0; i < tables; i++) {
    final rec = 12 + 16 * i;
    if (String.fromCharCodes([for (var j = 0; j < 4; j++) b.getUint8(rec + j)]) == 'cmap') {
      cmap = b.getUint32(rec + 8);
    }
  }
  if (cmap < 0) throw StateError('$path has no cmap table');
  final chars = <int>{};
  final subtables = b.getUint16(cmap + 2);
  for (var i = 0; i < subtables; i++) {
    final at = cmap + b.getUint32(cmap + 4 + 8 * i + 4);
    switch (b.getUint16(at)) {
      case 4:
        final segs = b.getUint16(at + 6) ~/ 2;
        final ends = at + 14, starts = ends + 2 * segs + 2, deltas = starts + 2 * segs, ranges = deltas + 2 * segs;
        for (var s = 0; s < segs; s++) {
          final start = b.getUint16(starts + 2 * s), end = b.getUint16(ends + 2 * s);
          final delta = b.getUint16(deltas + 2 * s), range = b.getUint16(ranges + 2 * s);
          for (var c = start; c <= end && c != 0xFFFF; c++) {
            final glyph = range == 0 ? (c + delta) & 0xFFFF : b.getUint16(ranges + 2 * s + range + 2 * (c - start));
            if (glyph != 0) chars.add(c);
          }
        }
      case 12:
        final groups = b.getUint32(at + 12);
        for (var g = 0; g < groups; g++) {
          final rec = at + 16 + 12 * g;
          for (var c = b.getUint32(rec); c <= b.getUint32(rec + 4); c++) {
            chars.add(c);
          }
        }
    }
  }
  return chars;
}

final _escape = RegExp(r'\\u\{([0-9a-fA-F]{1,6})\}|\\u([0-9a-fA-F]{4})');

/// Non-ASCII characters (typed, or written as \u escapes) in [source] outside // comments, with where they are.
Map<int, String> shownCharacters(String file, String source) {
  final found = <int, String>{};
  final lines = source.split('\n');
  for (var n = 0; n < lines.length; n++) {
    final line = lines[n].trimLeft();
    if (line.startsWith('//')) continue;
    final code = line.contains(' // ') ? line.substring(0, line.indexOf(' // ')) : line;
    for (final c in code.runes) {
      if (c > 0x7E) found.putIfAbsent(c, () => '$file:${n + 1}');
    }
    for (final m in _escape.allMatches(code)) {
      final c = int.parse(m.group(1) ?? m.group(2)!, radix: 16);
      if (c > 0x7E) found.putIfAbsent(c, () => '$file:${n + 1}');
    }
  }
  return found;
}

String _hex(int c) => 'U+${c.toRadixString(16).toUpperCase().padLeft(4, '0')} ${String.fromCharCode(c)}';

void main() {
  final files = reachable('lib/main_web.dart').map((p) => p.substring(p.indexOf('lib/'))).toList()..sort();
  final shown = <int, String>{};
  for (final f in files) {
    shown.addAll(shownCharacters(f, File(f).readAsStringSync())..removeWhere((c, _) => shown.containsKey(c)));
  }

  test('the check sees the website\'s own characters', () {
    expect(shown.keys, contains('·'.runes.single));
  });

  for (final weight in ['Regular', 'Medium', 'Bold']) {
    test('every character the website shows is in Roboto-$weight', () {
      final have = fontCharacters('fonts/Roboto-$weight.ttf');
      expect(have, containsAll('Motor Track 0123456789,.%'.runes.toSet()), reason: 'the cmap reader is broken');
      final missing = [
        for (final e in shown.entries)
          if (!have.contains(e.key)) '${_hex(e.key)} (${e.value})',
      ];
      expect(missing, isEmpty, reason: 'not in fonts/Roboto-$weight.ttf, so it shows as a box');
    });
  }

  test('a character missing from the font is caught', () {
    expect(fontCharacters('fonts/Roboto-Regular.ttf'), isNot(contains(0x1F6F5))); // a scooter emoji
    expect(shownCharacters('x.dart', "Text('a \u{1F6F5}') // ok ›\n// only ›"), {0x1F6F5: 'x.dart:1'});
  });
}
