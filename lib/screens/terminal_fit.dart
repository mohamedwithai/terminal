import 'dart:ui' as ui;

import 'package:flutter/widgets.dart';
import 'package:xterm/xterm.dart';

/// The size of one terminal cell, measured exactly as xterm's painter does
/// (`TerminalPainter._measureCharSize`), so the row count here matches the
/// one xterm computes.
Size measureTerminalCell(TerminalStyle style, TextScaler textScaler) {
  const sample = 'mmmmmmmmmm';
  final textStyle = style.toTextStyle();
  final builder = ui.ParagraphBuilder(textStyle.getParagraphStyle())
    ..pushStyle(textStyle.getTextStyle(textScaler: textScaler))
    ..addText(sample);
  final paragraph = builder.build()
    ..layout(const ui.ParagraphConstraints(width: double.infinity));
  final size = Size(
    paragraph.maxIntrinsicWidth / sample.length,
    paragraph.height,
  );
  paragraph.dispose();
  return size;
}

/// The tallest height up to [available] that holds a whole number of rows of
/// [cellHeight], or [available] itself when not even one row fits.
///
/// xterm keeps the last row at the bottom of its view. When the view is not a
/// whole number of rows tall, the leftover strip at the top shows part of the
/// scrollback line above the screen, and clearing the screen (Ctrl+L,
/// `clear`) cannot erase it, because it is not on the screen.
double terminalFitHeight(double available, double cellHeight) {
  if (!available.isFinite || cellHeight <= 0 || available < cellHeight) {
    return available;
  }
  final rows = (available / cellHeight + 1e-9).floor();
  var height = rows * cellHeight;
  // xterm counts rows as `height ~/ cellHeight`; make sure rounding in the
  // multiplication does not cost a row.
  for (var i = 0; i < 4 && height ~/ cellHeight < rows; i++) {
    height += 1e-9;
  }
  return height > available ? available : height;
}

/// Lays out a terminal view with a height that is a whole number of rows.
///
/// The few pixels left over go below the view, filled with [background];
/// tapping them calls [onTapBelow] (to bring up the keyboard as a tap on the
/// terminal does).
class TerminalGridFit extends StatelessWidget {
  const TerminalGridFit({
    super.key,
    required this.style,
    required this.background,
    required this.child,
    this.onTapBelow,
  });

  final TerminalStyle style;
  final Color background;
  final VoidCallback? onTapBelow;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final cell = measureTerminalCell(style, MediaQuery.textScalerOf(context));
    return LayoutBuilder(
      builder: (context, constraints) {
        final available = constraints.maxHeight;
        final height = terminalFitHeight(available, cell.height);
        final spare = available - height;
        return ColoredBox(
          color: background,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              SizedBox(
                height: height,
                child: ClipRect(child: child),
              ),
              if (spare > 0)
                Expanded(
                  child: GestureDetector(
                    behavior: HitTestBehavior.opaque,
                    onTap: onTapBelow,
                  ),
                ),
            ],
          ),
        );
      },
    );
  }
}
