import 'package:flutter/material.dart';
import 'package:ssh_app/screens/terminal/suggestion_panel.dart';
import 'package:ssh_app/services/autocomplete/completion_engine.dart';
import 'package:ssh_app/theme/tokens.dart';
import 'package:xterm/xterm.dart';

/// Height of one row in the popup.
const suggestionPopupRowHeight = 40.0;

/// Where the popup goes for a cursor at [cursor] (its top left) with lines
/// [lineHeight] tall, in an area of [area]: under the cursor's line when it
/// fits, otherwise above it, and kept inside the area sideways.
Rect suggestionPopupRect({
  required Offset cursor,
  required double lineHeight,
  required Size area,
  required int rows,
  double maxWidth = 320,
}) {
  const margin = 8.0;
  final width = (area.width - 2 * margin).clamp(0.0, maxWidth).toDouble();
  final height = rows * suggestionPopupRowHeight + 2;
  final left = (cursor.dx - 16)
      .clamp(margin, (area.width - width - margin).clamp(margin, area.width))
      .toDouble();
  final below = cursor.dy + lineHeight + 4;
  final top = below + height <= area.height - margin
      ? below
      : (cursor.dy - height - 4).clamp(margin, area.height).toDouble();
  return Rect.fromLTWH(left, top, width, height);
}

/// Completions in a small card right under the cursor. Tap fills the line;
/// a long press fills it and presses Enter.
class SuggestionPopup extends StatelessWidget {
  const SuggestionPopup({
    super.key,
    required this.suggestions,
    required this.typed,
    required this.viewKey,
    required this.onFill,
    required this.onFillAndRun,
  });

  final List<Suggestion> suggestions;
  final String typed;
  final GlobalKey<TerminalViewState> viewKey;
  final ValueChanged<Suggestion> onFill;
  final ValueChanged<Suggestion> onFillAndRun;

  @override
  Widget build(BuildContext context) {
    final view = viewKey.currentState;
    if (suggestions.isEmpty || view == null || !view.mounted) {
      return const SizedBox.shrink();
    }
    final render = view.renderTerminal;
    if (!render.hasSize) return const SizedBox.shrink();
    final shown = suggestions.take(suggestionRows).toList();
    final cursor = render.cursorOffset;
    // Not while the cursor is scrolled out of view.
    if (cursor.dy < 0 || cursor.dy > render.size.height) {
      return const SizedBox.shrink();
    }
    return Positioned.fill(
      child: LayoutBuilder(
        builder: (context, constraints) {
          final rect = suggestionPopupRect(
            cursor: cursor,
            lineHeight: render.cellSize.height,
            area: constraints.biggest,
            rows: shown.length,
          );
          return Stack(
            children: [
              Positioned.fromRect(
                rect: rect,
                child: TweenAnimationBuilder<double>(
                  tween: Tween(begin: 0, end: 1),
                  duration: const Duration(milliseconds: 140),
                  curve: Curves.easeOut,
                  builder: (context, t, child) => Opacity(
                    opacity: t,
                    child: Transform.translate(
                      offset: Offset(0, (1 - t) * -6),
                      child: child,
                    ),
                  ),
                  child: Material(
                    key: const ValueKey('suggestion-popup'),
                    color: AppColors.surfaceRaised,
                    elevation: 8,
                    shadowColor: Colors.black,
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(12),
                      side: const BorderSide(color: AppColors.borderStrong),
                    ),
                    clipBehavior: Clip.antiAlias,
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        for (final (i, s) in shown.indexed)
                          SuggestionRow(
                            key: ValueKey('suggestion-$i'),
                            suggestion: s,
                            typed: typed,
                            highlighted: i == 0,
                            height: suggestionPopupRowHeight,
                            onTap: () => onFill(s),
                            onLongPress: () => onFillAndRun(s),
                          ),
                      ],
                    ),
                  ),
                ),
              ),
            ],
          );
        },
      ),
    );
  }
}
