import 'dart:math';

import 'package:xterm/xterm.dart';

/// A [Terminal] that keeps a cleared screen clear when the view grows.
///
/// When xterm's view gets taller (the soft keyboard closes), it brings lines
/// back from the scrollback above the screen and moves the cursor down. After
/// Ctrl+L or `clear`, those lines are the ones the user just cleared, so the
/// old output reappeared above the prompt every time the keyboard closed.
///
/// This remembers the top line of the screen at the last full erase (ED 2)
/// and lets a resize bring back only the lines written since. Any further
/// rows are added as empty lines below, so the prompt stays at the top. When
/// there was no clear, resizing works as before.
class ClearAwareTerminal extends Terminal {
  ClearAwareTerminal({super.maxLines});

  /// The line that was at the top of the main screen at the last clear.
  CellAnchor? _clearMark;

  @override
  void eraseDisplay() {
    super.eraseDisplay();
    if (isUsingAltBuffer) {
      return;
    }
    final main = mainBuffer;
    _clearMark?.dispose();
    _clearMark = main.createAnchor(0, main.scrollBack);
  }

  @override
  void resize(
    int newWidth,
    int newHeight, [
    int? pixelWidth,
    int? pixelHeight,
  ]) {
    final main = mainBuffer;
    final mark = _clearMark;
    final oldWidth = viewWidth;
    final oldHeight = viewHeight;
    final oldScrollBack = main.scrollBack;
    // Lines above the screen that were written after the clear.
    final allowed =
        mark != null && mark.attached ? max(0, oldScrollBack - mark.y) : null;

    super.resize(newWidth, newHeight, pixelWidth, pixelHeight);

    if (allowed == null) {
      _clearMark = null;
      return;
    }
    final grow = viewHeight - oldHeight;
    // A width change reflows every line; leave that to xterm.
    if (viewWidth != oldWidth || grow <= 0) {
      return;
    }
    // xterm's Buffer.resize moved the cursor down once per row it took from
    // the scrollback, up to the rows the view grew by.
    final pulled = min(grow, oldScrollBack);
    final excess = pulled - allowed;
    if (excess <= 0) {
      return;
    }
    // Push the excess back above the screen: new empty lines at the bottom
    // move the view down, and the cursor stays on its line.
    for (var i = 0; i < excess; i++) {
      main.lines.push(BufferLine(viewWidth));
    }
    main.setCursorY(main.cursorY - excess);
  }
}
