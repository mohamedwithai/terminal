import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:ssh_app/models/keyboard_layout.dart';
import 'package:ssh_app/screens/terminal_keyboard_bar.dart';
import 'package:ssh_app/theme/tokens.dart';

/// Height of the key row above the keyboard.
const keyToolbarHeight = 42.0;

/// Height of the keys panel that takes the keyboard's place.
const keysPanelHeight = 288.0;

/// The single scrolling row of keys above the keyboard: every toolbar
/// group's keys, with a thin gap between groups.
class KeyToolbar extends StatelessWidget {
  const KeyToolbar({
    super.key,
    required this.groups,
    required this.ctrl,
    required this.alt,
    required this.onKey,
    this.haptics = true,
  });

  final List<KeyGroup> groups;
  final ModifierLatch ctrl;
  final ModifierLatch alt;
  final void Function(KeyDef key) onKey;
  final bool haptics;

  @override
  Widget build(BuildContext context) {
    final shown = [
      for (final g in groups)
        if (g.inToolbar && g.keys.isNotEmpty) g,
    ];
    return Container(
      key: const ValueKey('key-toolbar'),
      height: keyToolbarHeight,
      color: AppColors.bar,
      child: ListView(
        scrollDirection: Axis.horizontal,
        padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 5),
        children: [
          for (final (gi, group) in shown.indexed) ...[
            if (gi > 0)
              const Padding(
                padding: EdgeInsets.symmetric(horizontal: 5, vertical: 6),
                child: VerticalDivider(
                  width: 1,
                  thickness: 1,
                  color: AppColors.border,
                ),
              ),
            for (final key in group.keys)
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 2),
                child: TerminalKeyButton(
                  keyDef: key,
                  latch: _latchFor(key),
                  compact: true,
                  onPressed: () {
                    if (haptics) HapticFeedback.selectionClick();
                    onKey(key);
                  },
                  onHoldKey: (spec) => onKey(KeyDef(spec)),
                ),
              ),
          ],
        ],
      ),
    );
  }

  ModifierLatch? _latchFor(KeyDef key) => switch (key.action) {
    ModifierAction(ctrl: true) => ctrl,
    ModifierAction(ctrl: false) => alt,
    _ => null,
  };
}

/// Every group of keys, in place of the soft keyboard.
class KeysPanel extends StatelessWidget {
  const KeysPanel({
    super.key,
    required this.groups,
    required this.ctrl,
    required this.alt,
    required this.onKey,
    required this.onCustomize,
    required this.onKeyboard,
    this.haptics = true,
  });

  final List<KeyGroup> groups;
  final ModifierLatch ctrl;
  final ModifierLatch alt;
  final void Function(KeyDef key) onKey;
  final VoidCallback onCustomize;

  /// Back to the soft keyboard.
  final VoidCallback onKeyboard;
  final bool haptics;

  @override
  Widget build(BuildContext context) {
    final shown = [
      for (final g in groups)
        if (g.keys.isNotEmpty) g,
    ];
    return Container(
      key: const ValueKey('keys-panel'),
      height: keysPanelHeight,
      decoration: const BoxDecoration(
        color: AppColors.bar,
        border: Border(top: BorderSide(color: AppColors.border)),
      ),
      child: Column(
        children: [
          SizedBox(
            height: 44,
            child: Row(
              children: [
                const SizedBox(width: 16),
                const Text(
                  'Keys',
                  style: TextStyle(
                    fontSize: 15,
                    fontWeight: FontWeight.w600,
                    color: AppColors.text,
                  ),
                ),
                const Spacer(),
                TextButton.icon(
                  key: const ValueKey('customize-keys'),
                  onPressed: onCustomize,
                  icon: const Icon(Icons.tune, size: 18),
                  label: const Text('Customize'),
                ),
                IconButton(
                  tooltip: 'Show keyboard',
                  icon: const Icon(Icons.keyboard_outlined),
                  onPressed: onKeyboard,
                ),
                const SizedBox(width: 4),
              ],
            ),
          ),
          Expanded(
            child: ListView(
              padding: const EdgeInsets.fromLTRB(12, 0, 12, 12),
              children: [
                for (final group in shown) ...[
                  Padding(
                    padding: const EdgeInsets.fromLTRB(4, 8, 4, 6),
                    child: Text(
                      group.name.toUpperCase(),
                      style: const TextStyle(
                        fontSize: 11,
                        letterSpacing: 0.8,
                        fontWeight: FontWeight.w600,
                        color: AppColors.muted,
                      ),
                    ),
                  ),
                  LayoutBuilder(
                    builder: (context, constraints) {
                      const gap = 6.0;
                      final columns = (constraints.maxWidth / 74).floor().clamp(
                        4,
                        8,
                      );
                      final width =
                          (constraints.maxWidth - gap * (columns - 1)) /
                          columns;
                      return Wrap(
                        spacing: gap,
                        runSpacing: gap,
                        children: [
                          for (final key in group.keys)
                            SizedBox(
                              width: width,
                              child: TerminalKeyButton(
                                keyDef: key,
                                latch: switch (key.action) {
                                  ModifierAction(ctrl: true) => ctrl,
                                  ModifierAction(ctrl: false) => alt,
                                  _ => null,
                                },
                                onPressed: () {
                                  if (haptics) {
                                    HapticFeedback.selectionClick();
                                  }
                                  onKey(key);
                                },
                                onHoldKey: (spec) => onKey(KeyDef(spec)),
                              ),
                            ),
                        ],
                      );
                    },
                  ),
                ],
              ],
            ),
          ),
        ],
      ),
    );
  }
}

/// One key face. Modifier keys pass their [latch] to show armed or locked.
class TerminalKeyButton extends StatelessWidget {
  const TerminalKeyButton({
    super.key,
    required this.keyDef,
    required this.onPressed,
    this.latch,
    this.compact = false,
    this.onHoldKey,
  });

  final KeyDef keyDef;
  final VoidCallback onPressed;

  /// For arrow keys: called with an arrow spec (`up`, `left`...) while the
  /// key is held, repeating; dragging while holding picks the direction,
  /// like a joystick. Null turns holding off.
  final void Function(String spec)? onHoldKey;
  final ModifierLatch? latch;

  /// The toolbar's smaller keys, sized to their label.
  final bool compact;

  @override
  Widget build(BuildContext context) {
    final latch = this.latch ?? ModifierLatch.off;
    final (background, border, foreground) = switch (latch) {
      ModifierLatch.off => (
        AppColors.surface,
        AppColors.border,
        AppColors.text,
      ),
      ModifierLatch.once => (
        AppColors.accentSoft,
        AppColors.accent,
        AppColors.accent,
      ),
      ModifierLatch.locked => (
        AppColors.accent,
        AppColors.accent,
        AppColors.onAccent,
      ),
    };
    final label = keyDef.shownLabel;
    final icon = switch (keyDef.action) {
      PasteAction() => Icons.content_paste,
      SnippetsAction() => Icons.code,
      UploadAction() => Icons.attach_file,
      HistoryAction() => Icons.history,
      _ => null,
    };
    final tooltip = switch (keyDef.action) {
      PasteAction() => 'Paste',
      SnippetsAction() => 'Snippets',
      UploadAction() => 'Upload file and paste path',
      HistoryAction() => 'Command history',
      ModifierAction() => latch.tooltip(label.toUpperCase()),
      _ => label,
    };
    final content = Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        if (icon != null)
          Icon(icon, size: 17, color: foreground)
        else
          Text(
            label,
            maxLines: 1,
            style: TextStyle(
              fontFamily: AppFonts.mono,
              fontSize: label.runes.length == 1 ? 16 : 13,
              fontWeight: keyDef.action is ModifierAction
                  ? FontWeight.w700
                  : FontWeight.w500,
              color: foreground,
            ),
          ),
        if (latch == ModifierLatch.locked) ...[
          const SizedBox(width: 3),
          Icon(
            Icons.lock,
            size: 11,
            color: foreground,
            semanticLabel: 'locked',
          ),
        ],
      ],
    );
    final hold = onHoldKey;
    final arrow = arrowSpecOf(keyDef);
    final button = Semantics(
      button: true,
      label: tooltip,
      excludeSemantics: true,
      child: ConstrainedBox(
        constraints: BoxConstraints(
          minWidth: compact ? 40 : 0,
          minHeight: compact ? 32 : AppSizes.key,
        ),
        child: Material(
          key: ValueKey('key-${keyDef.spec}'),
          color: background,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(compact ? 8 : AppRadii.key),
            side: BorderSide(color: border),
          ),
          clipBehavior: Clip.antiAlias,
          child: InkWell(
            onTap: onPressed,
            child: Padding(
              padding: EdgeInsets.symmetric(horizontal: compact ? 10 : 6),
              child: Center(
                widthFactor: 1,
                child: FittedBox(fit: BoxFit.scaleDown, child: content),
              ),
            ),
          ),
        ),
      ),
    );
    if (hold == null || arrow == null) {
      return Tooltip(message: tooltip, child: button);
    }
    // No tooltip here: its long press would fight the hold.
    return ArrowHold(spec: arrow, onKey: hold, child: button);
  }
}

/// The arrow spec (`up`, `down`, `left`, `right`) a plain arrow key sends,
/// or null for any other key.
String? arrowSpecOf(KeyDef key) {
  final spec = key.spec.trim().toLowerCase();
  return const {'up', 'down', 'left', 'right'}.contains(spec) ? spec : null;
}

/// Hold an arrow key to repeat it; drag while holding to steer, like a
/// joystick: the arrow repeats towards the finger, and faster further out.
class ArrowHold extends StatefulWidget {
  const ArrowHold({
    super.key,
    required this.spec,
    required this.onKey,
    required this.child,
  });

  final String spec;
  final void Function(String spec) onKey;
  final Widget child;

  @override
  State<ArrowHold> createState() => _ArrowHoldState();
}

class _ArrowHoldState extends State<ArrowHold> {
  /// Drag distance before the direction follows the finger.
  static const deadZone = 14.0;

  Timer? _timer;
  String? _direction;
  Duration _interval = const Duration(milliseconds: 110);

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  void _start(LongPressStartDetails details) {
    HapticFeedback.mediumImpact();
    _direction = widget.spec;
    _interval = const Duration(milliseconds: 110);
    widget.onKey(widget.spec);
    _schedule();
  }

  void _schedule() {
    _timer?.cancel();
    _timer = Timer(_interval, () {
      final direction = _direction;
      if (direction != null) {
        widget.onKey(direction);
        _schedule();
      }
    });
  }

  void _move(LongPressMoveUpdateDetails details) {
    final offset = details.offsetFromOrigin;
    final distance = offset.distance;
    if (distance < deadZone) {
      _direction = widget.spec;
      _interval = const Duration(milliseconds: 110);
      return;
    }
    final next = offset.dx.abs() >= offset.dy.abs()
        ? (offset.dx > 0 ? 'right' : 'left')
        : (offset.dy > 0 ? 'down' : 'up');
    if (next != _direction) HapticFeedback.selectionClick();
    _direction = next;
    // 110ms near the key down to 35ms about 100px out.
    final ms = (110 - (distance - deadZone) * 0.85).clamp(35, 110).round();
    _interval = Duration(milliseconds: ms);
  }

  void _stop() {
    _timer?.cancel();
    _timer = null;
    _direction = null;
  }

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      key: ValueKey('arrow-hold-${widget.spec}'),
      onLongPressStart: _start,
      onLongPressMoveUpdate: _move,
      onLongPressEnd: (_) => _stop(),
      onLongPressCancel: _stop,
      child: widget.child,
    );
  }
}
