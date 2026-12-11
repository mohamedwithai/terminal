import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ssh_app/models/keyboard_layout.dart';
import 'package:ssh_app/providers/keyboard_providers.dart';
import 'package:ssh_app/providers/preferences_providers.dart';
import 'package:ssh_app/screens/keyboard/customize_keyboard_screen.dart';
import 'package:ssh_app/screens/terminal/suggestion_popup.dart';
import 'package:ssh_app/services/preferences_store.dart';
import 'package:ssh_app/theme/app_theme.dart';

void main() {
  late MemoryPreferencesStore prefs;

  setUp(() => prefs = MemoryPreferencesStore());

  Future<ProviderContainer> pumpScreen(WidgetTester tester) async {
    tester.view.physicalSize = const Size(1080, 2340);
    tester.view.devicePixelRatio = 3;
    addTearDown(tester.view.reset);
    final container = ProviderContainer(
      overrides: [preferencesStoreProvider.overrideWithValue(prefs)],
    );
    addTearDown(container.dispose);
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp(
          theme: AppTheme.dark(),
          home: const CustomizeKeyboardScreen(),
        ),
      ),
    );
    await tester.pumpAndSettle();
    return container;
  }

  test('the layout is saved and read back', () async {
    final container = ProviderContainer(
      overrides: [preferencesStoreProvider.overrideWithValue(prefs)],
    );
    addTearDown(container.dispose);
    final notifier = container.read(keyGroupsProvider.notifier);
    expect(container.read(keyGroupsProvider), defaultKeyGroups);

    await notifier.move(0, 2);
    final moved = container.read(keyGroupsProvider);
    expect(moved[2].id, 'main');
    await notifier.addGroup(
      const KeyGroup(id: 'mine', name: 'Mine', keys: [KeyDef('ctrl+b c')]),
    );
    expect(prefs.getString(KeyGroupsNotifier.storageKey), isNotNull);

    final again = ProviderContainer(
      overrides: [preferencesStoreProvider.overrideWithValue(prefs)],
    );
    addTearDown(again.dispose);
    final read = again.read(keyGroupsProvider);
    expect(read.map((g) => g.id).toList(), [...moved.map((g) => g.id), 'mine']);
    expect(read.last.keys.single.spec, 'ctrl+b c');

    await again.read(keyGroupsProvider.notifier).reset();
    expect(again.read(keyGroupsProvider), defaultKeyGroups);
  });

  test('an unreadable saved layout falls back to the defaults', () {
    prefs.values[KeyGroupsNotifier.storageKey] = '{not json';
    final container = ProviderContainer(
      overrides: [preferencesStoreProvider.overrideWithValue(prefs)],
    );
    addTearDown(container.dispose);
    expect(container.read(keyGroupsProvider), defaultKeyGroups);
  });

  testWidgets('a group can leave the toolbar', (tester) async {
    final container = await pumpScreen(tester);
    expect(find.text('Main'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('toolbar-main')));
    await tester.pumpAndSettle();
    final main = container
        .read(keyGroupsProvider)
        .firstWhere((g) => g.id == 'main');
    expect(main.inToolbar, isFalse);
    final saved = jsonDecode(prefs.getString(KeyGroupsNotifier.storageKey)!);
    expect((saved as List).first['inToolbar'], isFalse);
  });

  testWidgets('add a tmux key to a group, with a live preview', (tester) async {
    final container = await pumpScreen(tester);
    await tester.tap(find.text('Main'));
    await tester.pumpAndSettle();
    expect(find.text('shift+tab'), findsWidgets);

    await tester.tap(find.byKey(const ValueKey('add-key')));
    await tester.pumpAndSettle();
    final confirm = find.byKey(const ValueKey('add-key-confirm'));
    expect(tester.widget<FilledButton>(confirm).onPressed, isNull);

    await tester.enterText(
      find.byKey(const ValueKey('key-spec-field')),
      'ctrl+bb',
    );
    await tester.pump();
    expect(find.textContaining('is not a key'), findsOneWidget);
    expect(tester.widget<FilledButton>(confirm).onPressed, isNull);

    await tester.enterText(
      find.byKey(const ValueKey('key-spec-field')),
      'ctrl+b %',
    );
    await tester.enterText(
      find.byKey(const ValueKey('key-label-field')),
      'split',
    );
    await tester.pump();
    expect(find.text('Sends 2 keys in a row: ctrl+b %'), findsOneWidget);
    await tester.ensureVisible(confirm);
    await tester.tap(confirm);
    await tester.pumpAndSettle();

    final main = container
        .read(keyGroupsProvider)
        .firstWhere((g) => g.id == 'main');
    expect(main.keys.last, const KeyDef('ctrl+b %', label: 'split'));
  });

  testWidgets('a suggestion chip fills the key field', (tester) async {
    await pumpScreen(tester);
    await tester.tap(find.text('Main'));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('add-key')));
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(ActionChip, 'ctrl+z'));
    await tester.pump();
    expect(
      tester
          .widget<TextField>(find.byKey(const ValueKey('key-spec-field')))
          .controller!
          .text,
      'ctrl+z',
    );
  });

  testWidgets('remove a key and delete a group', (tester) async {
    final container = await pumpScreen(tester);
    await tester.tap(find.text('Arrows'));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('Remove ←'));
    await tester.pumpAndSettle();
    var arrows = container
        .read(keyGroupsProvider)
        .firstWhere((g) => g.id == 'arrows');
    expect(arrows.keys.map((k) => k.spec), ['up', 'down', 'right']);

    await tester.tap(find.byTooltip('Delete group'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Delete'));
    await tester.pumpAndSettle();
    expect(
      container.read(keyGroupsProvider).any((g) => g.id == 'arrows'),
      isFalse,
    );
    expect(find.byType(CustomizeKeyboardScreen), findsOneWidget);
  });

  test('describes keys in words', () {
    expect(describeKeySpec('ctrl'), contains('CTRL'));
    expect(describeKeySpec('text:ls -la'), 'Types "ls -la"');
    expect(describeKeySpec('ctrl+c'), 'Sends ctrl+c');
    expect(describeKeySpec('paste'), 'Pastes the clipboard');
  });

  group('suggestion popup placement', () {
    const area = Size(360, 600);

    test('goes under the cursor line when there is room', () {
      final rect = suggestionPopupRect(
        cursor: const Offset(100, 50),
        lineHeight: 18,
        area: const Size(800, 600),
        rows: 3,
      );
      expect(rect.top, 50 + 18 + 4);
      expect(rect.left, 100 - 16);
    });

    test('goes above the cursor near the bottom', () {
      final rect = suggestionPopupRect(
        cursor: const Offset(100, 560),
        lineHeight: 18,
        area: area,
        rows: 4,
      );
      expect(rect.bottom, lessThanOrEqualTo(560));
    });

    test('stays inside the area sideways', () {
      final rect = suggestionPopupRect(
        cursor: const Offset(340, 50),
        lineHeight: 18,
        area: area,
        rows: 2,
      );
      expect(rect.left, greaterThanOrEqualTo(8));
      expect(rect.right, lessThanOrEqualTo(area.width - 8));
    });
  });
}
