import 'package:xterm/src/utils/hash_values.dart';

class CellData {
  CellData({
    required this.foreground,
    required this.background,
    required this.flags,
    required this.content,
  });

  factory CellData.empty() {
    return CellData(
      foreground: 0,
      background: 0,
      flags: 0,
      content: 0,
    );
  }

  int foreground;

  int background;

  int flags;

  int content;

  int getHash() {
    return hashValues(foreground, background, flags, content);
  }

  @override
  String toString() {
    return 'CellData{foreground: $foreground, background: $background, flags: $flags, content: $content}';
  }
}

abstract class CellAttr {
  static const bold = 1 << 0;
  static const faint = 1 << 1;
  static const italic = 1 << 2;
  static const underline = 1 << 3;
  static const blink = 1 << 4;
  static const inverse = 1 << 5;
  static const invisible = 1 << 6;
  static const strikethrough = 1 << 7;
}

abstract class CellColor {
  static const valueMask = 0xFFFFFF;

  static const typeShift = 25;
  static const typeMask = 3 << typeShift;

  static const normal = 0 << typeShift;
  static const named = 1 << typeShift;
  static const palette = 2 << typeShift;
  static const rgb = 3 << typeShift;
}

abstract class CellContent {
  static const codepointMask = 0x1fffff;

  static const widthShift = 22;
  static const widthMask = 3;

  /// ssh_app patch: bits 24-31 hold a combining mark drawn with the cell's
  /// character, as an index into [CellCombining].
  static const combiningShift = 24;

  /// The cell's width (0, 1 or 2) from its content word.
  static int widthOf(int content) => (content >> widthShift) & widthMask;

  /// The combining mark stored in [content], or 0.
  static int combiningOf(int content) =>
      CellCombining.codeAt(content >> combiningShift & 0xff);
}

/// ssh_app patch: zero-width combining marks (Tamil ் and ீ, Devanagari ्,
/// accents) seen so far, so a cell can hold one in 8 bits. Index 0 means
/// none. After 255 different marks, new ones are dropped.
abstract class CellCombining {
  static final _codes = <int>[0];
  static final _indexes = <int, int>{};

  /// The index for [codePoint], or 0 when the table is full.
  static int indexOf(int codePoint) {
    final known = _indexes[codePoint];
    if (known != null) return known;
    if (_codes.length > 0xff) return 0;
    _codes.add(codePoint);
    return _indexes[codePoint] = _codes.length - 1;
  }

  static int codeAt(int index) =>
      index > 0 && index < _codes.length ? _codes[index] : 0;
}
