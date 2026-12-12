import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ssh_app/models/keyboard_layout.dart';
import 'package:ssh_app/screens/terminal/terminal_keys.dart';
import 'package:ssh_app/screens/terminal_keyboard_bar.dart';

void main() {
  test('upload and history are app keys', () {
    expect(parseKeySpec('upload'), isA<UploadAction>());
    expect(parseKeySpec('history'), isA<HistoryAction>());
    expect(keyLabelFor('upload'), 'upload');
    final tools = defaultKeyGroups.firstWhere((g) => g.id == 'tools');
    expect(tools.keys.map((k) => k.spec), containsAll(['upload', 'history']));
  });

  Future<List<String>> pumpToolbar(WidgetTester tester) async {
    final sent = <String>[];
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Center(
            child: KeyToolbar(
              groups: [
                KeyGroup(
                  id: 'arrows',
                  name: 'Arrows',
                  keys: const [KeyDef('left'), KeyDef('up'), KeyDef('esc')],
                ),
              ],
              ctrl: ModifierLatch.off,
              alt: ModifierLatch.off,
              haptics: false,
              onKey: (key) => sent.add(key.spec),
            ),
          ),
        ),
      ),
    );
    return sent;
  }

  testWidgets('a tap on an arrow sends it once', (tester) async {
    final sent = await pumpToolbar(tester);
    await tester.tap(find.byKey(const ValueKey('key-up')));
    await tester.pump(const Duration(seconds: 1));
    expect(sent, ['up']);
  });

  testWidgets('holding an arrow repeats it, dragging steers', (tester) async {
    final sent = await pumpToolbar(tester);
    final gesture = await tester.startGesture(
      tester.getCenter(find.byKey(const ValueKey('key-up'))),
    );
    await tester.pump(const Duration(milliseconds: 600));
    expect(sent, ['up']);
    await tester.pump(const Duration(milliseconds: 350));
    expect(sent.length, greaterThanOrEqualTo(3));
    expect(sent.toSet(), {'up'});

    sent.clear();
    await gesture.moveBy(const Offset(-60, 0));
    await tester.pump(const Duration(milliseconds: 400));
    expect(sent, isNotEmpty);
    expect(sent.last, 'left');

    await gesture.up();
    sent.clear();
    await tester.pump(const Duration(seconds: 1));
    expect(sent, isEmpty);
  });

  testWidgets('other keys do not repeat', (tester) async {
    final sent = await pumpToolbar(tester);
    final gesture = await tester.startGesture(
      tester.getCenter(find.byKey(const ValueKey('key-esc'))),
    );
    await tester.pump(const Duration(seconds: 1));
    await gesture.up();
    await tester.pump(const Duration(seconds: 2));
    expect(sent, isEmpty);
  });
}
