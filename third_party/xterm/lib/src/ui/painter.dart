import 'dart:ui';
import 'package:flutter/painting.dart';

import 'package:xterm/src/ui/palette_builder.dart';
import 'package:xterm/src/ui/paragraph_cache.dart';
import 'package:xterm/xterm.dart';

/// Encapsulates the logic for painting various terminal elements.
class TerminalPainter {
  TerminalPainter({
    required TerminalTheme theme,
    required TerminalStyle textStyle,
    required TextScaler textScaler,
  })  : _textStyle = textStyle,
        _theme = theme,
        _textScaler = textScaler;

  /// A lookup table from terminal colors to Flutter colors.
  late var _colorPalette = PaletteBuilder(_theme).build();

  /// Size of each character in the terminal.
  late var _cellSize = _measureCharSize();

  /// The cached for cells in the terminal. Should be cleared when the same
  /// cell no longer produces the same visual output. For example, when
  /// [_textStyle] is changed, or when the system font changes.
  final _paragraphCache = ParagraphCache(10240);

  TerminalStyle get textStyle => _textStyle;
  TerminalStyle _textStyle;
  set textStyle(TerminalStyle value) {
    if (value == _textStyle) return;
    _textStyle = value;
    _cellSize = _measureCharSize();
    _paragraphCache.clear();
  }

  TextScaler get textScaler => _textScaler;
  TextScaler _textScaler = TextScaler.linear(1.0);
  set textScaler(TextScaler value) {
    if (value == _textScaler) return;
    _textScaler = value;
    _cellSize = _measureCharSize();
    _paragraphCache.clear();
  }

  TerminalTheme get theme => _theme;
  TerminalTheme _theme;
  set theme(TerminalTheme value) {
    if (value == _theme) return;
    _theme = value;
    _colorPalette = PaletteBuilder(value).build();
    _paragraphCache.clear();
  }

  Size _measureCharSize() {
    const test = 'mmmmmmmmmm';

    final textStyle = _textStyle.toTextStyle();
    final builder = ParagraphBuilder(textStyle.getParagraphStyle());
    builder.pushStyle(
      textStyle.getTextStyle(textScaler: _textScaler),
    );
    builder.addText(test);

    final paragraph = builder.build();
    paragraph.layout(ParagraphConstraints(width: double.infinity));

    final result = Size(
      paragraph.maxIntrinsicWidth / test.length,
      paragraph.height,
    );

    paragraph.dispose();
    return result;
  }

  /// The size of each character in the terminal.
  Size get cellSize => _cellSize;

  /// When the set of font available to the system changes, call this method to
  /// clear cached state related to font rendering.
  void clearFontCache() {
    _cellSize = _measureCharSize();
    _paragraphCache.clear();
  }

  /// Paints the cursor based on the current cursor type.
  void paintCursor(
    Canvas canvas,
    Offset offset, {
    required TerminalCursorType cursorType,
    bool hasFocus = true,
  }) {
    final paint = Paint()
      ..color = _theme.cursor
      ..strokeWidth = 1;

    if (!hasFocus) {
      paint.style = PaintingStyle.stroke;
      canvas.drawRect(offset & _cellSize, paint);
      return;
    }

    switch (cursorType) {
      case TerminalCursorType.block:
        paint.style = PaintingStyle.fill;
        canvas.drawRect(offset & _cellSize, paint);
        return;
      case TerminalCursorType.underline:
        return canvas.drawLine(
          Offset(offset.dx, _cellSize.height - 1),
          Offset(offset.dx + _cellSize.width, _cellSize.height - 1),
          paint,
        );
      case TerminalCursorType.verticalBar:
        return canvas.drawLine(
          Offset(offset.dx, 0),
          Offset(offset.dx, _cellSize.height),
          paint,
        );
    }
  }

  @pragma('vm:prefer-inline')
  void paintHighlight(Canvas canvas, Offset offset, int length, Color color) {
    final endOffset =
        offset.translate(length * _cellSize.width, _cellSize.height);

    final paint = Paint()
      ..color = color
      ..strokeWidth = 1;

    canvas.drawRect(
      Rect.fromPoints(offset, endOffset),
      paint,
    );
  }

  /// Paints [line] to [canvas] at [offset]. The x offset of [offset] is usually
  /// 0, and the y offset is the top of the line.
  ///
  /// ssh_app patch: backgrounds first, then text. A run of cells in a script
  /// that needs shaping (Indic: Tamil, Devanagari, ...) or carrying a
  /// combining mark is drawn as one paragraph across those cells, so vowel
  /// signs join their consonants instead of being drawn alone.
  void paintLine(
    Canvas canvas,
    Offset offset,
    BufferLine line,
  ) {
    final cellData = CellData.empty();
    final cellWidth = _cellSize.width;

    for (var i = 0; i < line.length; i++) {
      line.getCellData(i, cellData);
      paintCellBackground(canvas, offset.translate(i * cellWidth, 0), cellData);
      if (CellContent.widthOf(cellData.content) == 2) {
        i++;
      }
    }

    for (var i = 0; i < line.length; i++) {
      line.getCellData(i, cellData);
      final cellOffset = offset.translate(i * cellWidth, 0);

      if (_needsShaping(line, i)) {
        final end = _shapedRunEnd(line, i);
        _paintShapedRun(canvas, cellOffset, line, i, end, cellData);
        i = end - 1;
        continue;
      }

      paintCellForeground(canvas, cellOffset, cellData);

      if (CellContent.widthOf(cellData.content) == 2) {
        i++;
      }
    }
  }

  /// ssh_app patch: the `wdth` axis value used for shaped runs (62.5 is the
  /// narrowest Noto Sans Tamil offers; 100 is normal).
  static double shapedRunWidth = 62.5;

  /// Scripts whose letters change shape with their neighbours.
  static bool _isComplexScript(int codePoint) =>
      codePoint >= 0x0900 && codePoint <= 0x0DFF;

  bool _needsShaping(BufferLine line, int index) {
    final code = line.getCodePoint(index);
    return code != 0 &&
        (_isComplexScript(code) || line.getCombining(index) != 0);
  }

  /// The end (exclusive) of the run starting at [start]: cells that need
  /// shaping and share its colours and style.
  int _shapedRunEnd(BufferLine line, int start) {
    final foreground = line.getForeground(start);
    final background = line.getBackground(start);
    final attributes = line.getAttributes(start);
    var end = start + 1;
    while (end < line.length &&
        _needsShaping(line, end) &&
        line.getForeground(end) == foreground &&
        line.getBackground(end) == background &&
        line.getAttributes(end) == attributes) {
      end++;
    }
    return end;
  }

  void _paintShapedRun(
    Canvas canvas,
    Offset offset,
    BufferLine line,
    int start,
    int end,
    CellData cellData,
  ) {
    final text = StringBuffer();
    for (var i = start; i < end; i++) {
      text.writeCharCode(line.getCodePoint(i));
      final mark = line.getCombining(i);
      if (mark != 0) text.writeCharCode(mark);
    }
    final string = text.toString();
    final cellFlags = cellData.flags;
    final key = Object.hash(
      string,
      cellData.foreground,
      cellData.background,
      cellFlags,
      _textScaler,
    );
    var paragraph = _paragraphCache.getLayoutFromCache(key);
    if (paragraph == null) {
      var color = cellFlags & CellFlags.inverse == 0
          ? resolveForegroundColor(cellData.foreground)
          : resolveBackgroundColor(cellData.background);
      if (cellFlags & CellFlags.faint != 0) {
        color = color.withOpacity(0.5);
      }
      final bold = cellFlags & CellFlags.bold != 0;
      final style = _textStyle
          .toTextStyle(
            color: color,
            bold: bold,
            italic: cellFlags & CellFlags.italic != 0,
            underline: cellFlags & CellFlags.underline != 0,
          )
          // A variable font in the fallbacks (ssh_app bundles Noto Sans
          // Tamil with a width axis) draws condensed, so less of the run
          // has to be squeezed. Fonts without these axes ignore them.
          .copyWith(
            fontVariations: [
              FontVariation('wdth', shapedRunWidth),
              FontVariation('wght', bold ? 700 : 400),
            ],
          );
      paragraph = _paragraphCache.performAndCacheLayout(
        string,
        style,
        _textScaler,
        key,
      );
    }
    // Keep the run inside its cells: squeeze it if the shaped text is wider,
    // so the columns after it stay where the shell expects them.
    final available = (end - start) * _cellSize.width;
    final width = paragraph.maxIntrinsicWidth;
    if (width <= available || width <= 0) {
      canvas.drawParagraph(paragraph, offset);
      return;
    }
    canvas.save();
    canvas.translate(offset.dx, offset.dy);
    canvas.scale(available / width, 1);
    canvas.drawParagraph(paragraph, Offset.zero);
    canvas.restore();
  }

  @pragma('vm:prefer-inline')
  void paintCell(Canvas canvas, Offset offset, CellData cellData) {
    paintCellBackground(canvas, offset, cellData);
    paintCellForeground(canvas, offset, cellData);
  }

  /// Paints the character in the cell represented by [cellData] to [canvas] at
  /// [offset].
  @pragma('vm:prefer-inline')
  void paintCellForeground(Canvas canvas, Offset offset, CellData cellData) {
    final charCode = cellData.content & CellContent.codepointMask;
    if (charCode == 0) return;

    final cacheKey = cellData.getHash() ^ _textScaler.hashCode;
    var paragraph = _paragraphCache.getLayoutFromCache(cacheKey);

    if (paragraph == null) {
      final cellFlags = cellData.flags;

      var color = cellFlags & CellFlags.inverse == 0
          ? resolveForegroundColor(cellData.foreground)
          : resolveBackgroundColor(cellData.background);

      if (cellData.flags & CellFlags.faint != 0) {
        color = color.withOpacity(0.5);
      }

      final style = _textStyle.toTextStyle(
        color: color,
        bold: cellFlags & CellFlags.bold != 0,
        italic: cellFlags & CellFlags.italic != 0,
        underline: cellFlags & CellFlags.underline != 0,
      );

      // Flutter does not draw an underline below a space which is not between
      // other regular characters. As only single characters are drawn, this
      // will never produce an underline below a space in the terminal. As a
      // workaround the regular space CodePoint 0x20 is replaced with
      // the CodePoint 0xA0. This is a non breaking space and a underline can be
      // drawn below it.
      var char = String.fromCharCode(charCode);
      if (cellFlags & CellFlags.underline != 0 && charCode == 0x20) {
        char = String.fromCharCode(0xA0);
      }

      paragraph = _paragraphCache.performAndCacheLayout(
        char,
        style,
        _textScaler,
        cacheKey,
      );
    }

    canvas.drawParagraph(paragraph, offset);
  }

  /// Paints the background of a cell represented by [cellData] to [canvas] at
  /// [offset].
  @pragma('vm:prefer-inline')
  void paintCellBackground(Canvas canvas, Offset offset, CellData cellData) {
    late Color color;
    final colorType = cellData.background & CellColor.typeMask;

    if (cellData.flags & CellFlags.inverse != 0) {
      color = resolveForegroundColor(cellData.foreground);
    } else if (colorType == CellColor.normal) {
      return;
    } else {
      color = resolveBackgroundColor(cellData.background);
    }

    final paint = Paint()..color = color;
    final doubleWidth = CellContent.widthOf(cellData.content) == 2;
    final widthScale = doubleWidth ? 2 : 1;
    final size = Size(_cellSize.width * widthScale + 1, _cellSize.height);
    canvas.drawRect(offset & size, paint);
  }

  /// Get the effective foreground color for a cell from information encoded in
  /// [cellColor].
  @pragma('vm:prefer-inline')
  Color resolveForegroundColor(int cellColor) {
    final colorType = cellColor & CellColor.typeMask;
    final colorValue = cellColor & CellColor.valueMask;

    switch (colorType) {
      case CellColor.normal:
        return _theme.foreground;
      case CellColor.named:
      case CellColor.palette:
        return _colorPalette[colorValue];
      case CellColor.rgb:
      default:
        return Color(colorValue | 0xFF000000);
    }
  }

  /// Get the effective background color for a cell from information encoded in
  /// [cellColor].
  @pragma('vm:prefer-inline')
  Color resolveBackgroundColor(int cellColor) {
    final colorType = cellColor & CellColor.typeMask;
    final colorValue = cellColor & CellColor.valueMask;

    switch (colorType) {
      case CellColor.normal:
        return _theme.background;
      case CellColor.named:
      case CellColor.palette:
        return _colorPalette[colorValue];
      case CellColor.rgb:
      default:
        return Color(colorValue | 0xFF000000);
    }
  }
}
