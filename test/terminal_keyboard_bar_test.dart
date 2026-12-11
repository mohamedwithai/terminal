import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ssh_app/models/keyboard_layout.dart';
import 'package:ssh_app/providers/keyboard_providers.dart';
import 'package:ssh_app/screens/terminal/terminal_keys.dart';
import 'package:ssh_app/screens/terminal_keyboard_bar.dart';
import 'package:xterm/xterm.dart';

void main() {
  test('escape and arrows produce the sequences xterm sends to a PTY', () {
    final terminal = Terminal();
    final output = StringBuffer();
    terminal.onOutput = output.write;

    terminal.keyInput(TerminalKey.escape);
    terminal.keyInput(TerminalKey.tab);
    terminal.keyInput(TerminalKey.arrowUp);
    terminal.keyInput(TerminalKey.arrowDown);
    terminal.keyInput(TerminalKey.arrowLeft);
    terminal.keyInput(TerminalKey.arrowRight);
    terminal.charInput('c'.codeUnitAt(0), ctrl: true);
    terminal.textInput('|~/');

    expect(output.toString(), '\x1b\t\x1b[A\x1b[B\x1b[D\x1b[C\x03|~/');
  });

  test('a second press locks a modifier and a sent key clears one-shot', () {
    expect(advanceModifierLatch(ModifierLatch.off), ModifierLatch.once);
    expect(advanceModifierLatch(ModifierLatch.once), ModifierLatch.locked);
    expect(advanceModifierLatch(ModifierLatch.locked), ModifierLatch.off);
    expect(releaseOneShotModifier(ModifierLatch.once), ModifierLatch.off);
    expect(releaseOneShotModifier(ModifierLatch.locked), ModifierLatch.locked);
    expect(releaseOneShotModifier(ModifierLatch.off), ModifierLatch.off);
  });

  group('key specs', () {
    test('named keys, characters and modifiers', () {
      final esc = parseKeySpec('esc') as StrokesAction;
      expect(esc.strokes, [const KeyStroke(key: TerminalKey.escape)]);

      final ctrlC = parseKeySpec('ctrl+c') as StrokesAction;
      expect(ctrlC.strokes, [const KeyStroke(char: 'c', ctrl: true)]);

      final backTab = parseKeySpec('Shift+Tab') as StrokesAction;
      expect(backTab.strokes, [
        const KeyStroke(key: TerminalKey.tab, shift: true),
      ]);

      final altDot = parseKeySpec('alt+.') as StrokesAction;
      expect(altDot.strokes, [const KeyStroke(char: '.', alt: true)]);
    });

    test('several strokes in a row, for tmux', () {
      final split = parseKeySpec('ctrl+b %') as StrokesAction;
      expect(split.strokes, [
        const KeyStroke(char: 'b', ctrl: true),
        const KeyStroke(char: '%'),
      ]);
      final quote = parseKeySpec('ctrl+b "') as StrokesAction;
      expect(quote.strokes.last, const KeyStroke(char: '"'));
    });

    test('space, plus, text and the app keys', () {
      expect(
        (parseKeySpec('ctrl+space') as StrokesAction).strokes.single,
        const KeyStroke(char: ' ', ctrl: true),
      );
      expect(
        (parseKeySpec('plus') as StrokesAction).strokes.single,
        const KeyStroke(char: '+'),
      );
      expect((parseKeySpec('text:ls -la ') as TextAction).text, 'ls -la ');
      expect(parseKeySpec('ctrl'), isA<ModifierAction>());
      expect((parseKeySpec('alt') as ModifierAction).ctrl, isFalse);
      expect(parseKeySpec('paste'), isA<PasteAction>());
      expect(parseKeySpec('snippets'), isA<SnippetsAction>());
    });

    test('bad specs explain themselves', () {
      expect(() => parseKeySpec(''), throwsA(isA<KeySpecException>()));
      expect(() => parseKeySpec('ctrl+bb'), throwsA(isA<KeySpecException>()));
      expect(() => parseKeySpec('text:'), throwsA(isA<KeySpecException>()));
      expect(isValidKeySpec('f13'), isFalse);
      expect(isValidKeySpec('f12'), isTrue);
    });

    test('labels', () {
      expect(keyLabelFor('up'), '↑');
      expect(keyLabelFor('esc'), 'esc');
      expect(keyLabelFor('ctrl+c'), 'ctrl+c');
      expect(keyLabelFor('ctrl+b %'), 'ctrl+b %');
      expect(keyLabelFor('shift+tab'), 'shift+tab');
      expect(keyLabelFor('text:git status'), 'git status');
      expect(
        const KeyDef('ctrl+b c', label: 'tmux new').shownLabel,
        'tmux new',
      );
    });

    test('every default and suggested spec is valid', () {
      for (final group in defaultKeyGroups) {
        for (final key in group.keys) {
          expect(isValidKeySpec(key.spec), isTrue, reason: key.spec);
        }
      }
      for (final spec in keySuggestions) {
        expect(isValidKeySpec(spec), isTrue, reason: spec);
      }
    });

    test('groups survive a JSON round trip; bad keys are dropped', () {
      final json = keyGroupsToJson(defaultKeyGroups);
      final back = keyGroupsFromJson(json)!;
      expect(back.length, defaultKeyGroups.length);
      for (var i = 0; i < back.length; i++) {
        expect(back[i].id, defaultKeyGroups[i].id);
        expect(back[i].inToolbar, defaultKeyGroups[i].inToolbar);
        expect(back[i].keys, defaultKeyGroups[i].keys);
      }
      final damaged = keyGroupsFromJson([
        {
          'id': 'g',
          'name': 'G',
          'keys': [
            'esc',
            'nonsense key',
            42,
            {'spec': 'ctrl+c', 'label': 'C'},
          ],
        },
        'not a group',
      ])!;
      expect(damaged.single.keys, [
        const KeyDef('esc'),
        const KeyDef('ctrl+c', label: 'C'),
      ]);
      expect(keyGroupsFromJson('nope'), isNull);
    });

    test('the toolbar strings together the toolbar groups only', () {
      final keys = toolbarKeys(defaultKeyGroups);
      expect(keys.first.spec, 'esc');
      expect(keys.any((k) => k.spec == 'f1'), isFalse);
      expect(keys.any((k) => k.spec == 'ctrl+b %'), isFalse);
      expect(keys.any((k) => k.spec == 'paste'), isTrue);
    });
  });

  testWidgets('toolbar forwards keys and shows the modifier state', (
    tester,
  ) async {
    final pressed = <String>[];
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: KeyToolbar(
            groups: defaultKeyGroups,
            ctrl: ModifierLatch.locked,
            alt: ModifierLatch.once,
            onKey: (key) => pressed.add(key.spec),
          ),
        ),
      ),
    );
    await tester.tap(find.text('esc'));
    await tester.tap(find.text('↑'));
    expect(pressed, ['esc', 'up']);
    expect(find.byTooltip('CTRL, locked'), findsOneWidget);
    expect(find.byIcon(Icons.lock), findsOneWidget);
    expect(find.byTooltip('ALT, next key'), findsOneWidget);
  });

  testWidgets('keys panel shows every group and offers Customize', (
    tester,
  ) async {
    final pressed = <String>[];
    var customize = 0;
    var keyboard = 0;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Align(
            alignment: Alignment.bottomCenter,
            child: KeysPanel(
              groups: defaultKeyGroups,
              ctrl: ModifierLatch.off,
              alt: ModifierLatch.off,
              onKey: (key) => pressed.add(key.spec),
              onCustomize: () => customize++,
              onKeyboard: () => keyboard++,
            ),
          ),
        ),
      ),
    );
    expect(find.text('MAIN'), findsOneWidget);
    await tester.scrollUntilVisible(find.text('TMUX'), 200);
    await tester.tap(find.text('ctrl+b %'));
    await tester.tap(find.byKey(const ValueKey('customize-keys')));
    await tester.tap(find.byTooltip('Show keyboard'));
    expect(pressed, ['ctrl+b %']);
    expect(customize, 1);
    expect(keyboard, 1);
  });
}
