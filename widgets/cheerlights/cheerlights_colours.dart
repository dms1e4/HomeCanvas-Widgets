import 'dart:ui' show Color;

import 'package:home_canvas/l10n/l10n.dart';

import 'cheerlights_words.dart';

/// One of the eleven colours CheerLights can be.
class CheerColour {
  const CheerColour(this.name, this.hex, this.colour, {required this.darkInk});

  /// Its name in the feeds, lower case: "oldlace".
  final String name;

  /// As the feed publishes it: "#fdf5e6".
  final String hex;
  final Color colour;

  /// Whether black reads on it, rather than white.
  final bool darkInk;

  Color get ink => darkInk ? const Color(0xFF000000) : const Color(0xFFFFFFFF);

  /// Its name for people, in the panel's language: "Old lace".
  String get label => switch (name) {
    'red' => tr('widget.cheerlights.colour.red', 'Red'),
    'green' => tr('widget.cheerlights.colour.green', 'Green'),
    'blue' => tr('widget.cheerlights.colour.blue', 'Blue'),
    'cyan' => tr('widget.cheerlights.colour.cyan', 'Cyan'),
    'white' => tr('widget.cheerlights.colour.white', 'White'),
    'oldlace' => tr('widget.cheerlights.colour.oldlace', 'Old lace'),
    'purple' => tr('widget.cheerlights.colour.purple', 'Purple'),
    'magenta' => tr('widget.cheerlights.colour.magenta', 'Magenta'),
    'yellow' => tr('widget.cheerlights.colour.yellow', 'Yellow'),
    'orange' => tr('widget.cheerlights.colour.orange', 'Orange'),
    'pink' => tr('widget.cheerlights.colour.pink', 'Pink'),
    _ => name,
  };

  @override
  String toString() => name;
}

/// The palette, in the spec's order (its colors.json), with the HEX the feed
/// publishes — its green is #008000, not #00ff00 — and the ink it gives for
/// each.
const cheerPalette = <CheerColour>[
  CheerColour('red', '#ff0000', Color(0xFFFF0000), darkInk: true),
  CheerColour('green', '#008000', Color(0xFF008000), darkInk: false),
  CheerColour('blue', '#0000ff', Color(0xFF0000FF), darkInk: false),
  CheerColour('cyan', '#00ffff', Color(0xFF00FFFF), darkInk: true),
  CheerColour('white', '#ffffff', Color(0xFFFFFFFF), darkInk: true),
  CheerColour('oldlace', '#fdf5e6', Color(0xFFFDF5E6), darkInk: true),
  CheerColour('purple', '#800080', Color(0xFF800080), darkInk: false),
  CheerColour('magenta', '#ff00ff', Color(0xFFFF00FF), darkInk: true),
  CheerColour('yellow', '#ffff00', Color(0xFFFFFF00), darkInk: true),
  CheerColour('orange', '#ffa500', Color(0xFFFFA500), darkInk: true),
  CheerColour('pink', '#ffc0cb', Color(0xFFFFC0CB), darkInk: true),
];

/// The colour a feed names, however it is written: "Old Lace", "old-lace"
/// and "oldlace" are one, and so is "warmwhite", oldlace's first name, which
/// older history still uses. A HEX value is read too. Null for anything else,
/// which changes nothing.
CheerColour? cheerColourNamed(String? said) {
  final s = (said ?? '').trim().toLowerCase();
  if (s.startsWith('#')) {
    for (final c in cheerPalette) {
      if (c.hex == s) return c;
    }
    return null;
  }
  final word = s.replaceAll(RegExp(r'[\s_-]+'), '');
  if (word == 'warmwhite') return cheerPalette[5];
  for (final c in cheerPalette) {
    if (c.name == word) return c;
  }
  return null;
}

/// The colours [text] names, by the CheerLights sentence rule: palette names
/// as whole words in any case, in the order they first appear, each once.
///
/// "green with envy" names green, "evergreen trees" none, "#red" and
/// "red-orange" red (and orange). "old lace" may have spaces or hyphens
/// between its words, or none, and "warm white" is oldlace too. What counts
/// as a letter is Python's `\w`, from the spec's own table, so this agrees
/// with the Bluesky bridge, the app and the Rust crate on every sentence.
List<CheerColour> cheerColoursIn(String text) {
  final cs = text.runes.toList();
  final found = <CheerColour>[];
  var i = 0;
  while (i < cs.length) {
    if (i > 0 && _isWord(cs[i - 1])) {
      i++;
      continue;
    }
    final hit = _matchAt(cs, i);
    if (hit == null) {
      i++;
      continue;
    }
    if (!found.contains(hit.$1)) found.add(hit.$1);
    i = hit.$2;
  }
  return found;
}

/// The palette colour named at [i], and where its name ends.
(CheerColour, int)? _matchAt(List<int> cs, int i) {
  for (final c in cheerPalette) {
    final end = c.name == 'oldlace'
        ? (_spaced(cs, i, 'old', 'lace') ?? _spaced(cs, i, 'warm', 'white'))
        : _word(cs, i, c.name);
    if (end != null && (end == cs.length || !_isWord(cs[end]))) {
      return (c, end);
    }
  }
  return null;
}

/// Where [word] ends if it is spelled at [i], case aside.
int? _word(List<int> cs, int i, String word) {
  if (i + word.length > cs.length) return null;
  for (var k = 0; k < word.length; k++) {
    if (_fold(cs[i + k]) != word.codeUnitAt(k)) return null;
  }
  return i + word.length;
}

/// [first], any run of spaces and hyphens, then [second].
int? _spaced(List<int> cs, int i, String first, String second) {
  var at = _word(cs, i, first);
  if (at == null) return null;
  while (at! < cs.length && (cs[at] == 0x2D || _isSpace(cs[at]))) {
    at++;
  }
  return _word(cs, at, second);
}

/// Python's case-insensitive matching, as far as the palette's letters go:
/// the ASCII capitals, the Turkish dotted capital I and dotless small i as
/// "i", and the Kelvin sign as "k".
int _fold(int c) {
  if (c >= 0x41 && c <= 0x5A) return c + 32;
  if (c == 0x130 || c == 0x131) return 0x69;
  if (c == 0x212A) return 0x6B;
  return c;
}

bool _isWord(int c) => _within(cheerWordRanges, c);
bool _isSpace(int c) => _within(cheerSpaceRanges, c);

/// Whether [c] falls in one of [ranges]: inclusive pairs, sorted.
bool _within(List<int> ranges, int c) {
  var lo = 0, hi = ranges.length ~/ 2 - 1;
  while (lo <= hi) {
    final mid = (lo + hi) >> 1;
    if (c < ranges[mid * 2]) {
      hi = mid - 1;
    } else if (c > ranges[mid * 2 + 1]) {
      lo = mid + 1;
    } else {
      return true;
    }
  }
  return false;
}
