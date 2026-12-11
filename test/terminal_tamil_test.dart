import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ssh_app/theme/tokens.dart';
import 'package:xterm/xterm.dart';

import 'golden_test.dart' show loadFonts;

Terminal _write(String text, {int width = 20}) {
  final t = Terminal(maxLines: 100)..resize(width, 5);
  t.write(text);
  return t;
}

void main() {
  setUpAll(loadFonts);

  group('combining marks take no column', () {
    test('Tamil virama and ii join the letter before them', () {
      // glibc wcwidth: த ம ி ழ = 1 each, ் = 0, so தமிழ் is 4 columns.
      final t = _write('தமிழ்');
      expect(t.buffer.cursorX, 4);
      final line = t.buffer.lines[0];
      expect(line.getCodePoint(3), 'ழ'.runes.single);
      expect(line.getCombining(3), '்'.runes.single);
      expect(line.getText().trimRight(), 'தமிழ்');

      final t2 = _write('கீ x');
      expect(t2.buffer.cursorX, 3);
      expect(t2.buffer.lines[0].getText().trimRight(), 'கீ x');
    });

    test('text after Tamil stays in the column the shell expects', () {
      // "வணக்கம்" is 5 columns by wcwidth (வ ண க க ம; the two ் take none).
      final t = _write('வணக்கம்|');
      expect(t.buffer.lines[0].getCodePoint(5), '|'.codeUnitAt(0));
      expect(t.buffer.cursorX, 6);
    });

    test('a mark at the start of a wrapped row joins the row above', () {
      final t = _write('abcdக்', width: 5);
      // க fills the last column; ் arrives with the cursor past the end.
      expect(t.buffer.lines[0].getCombining(4), '்'.runes.single);
      expect(t.buffer.lines[1].getText().trim(), isEmpty);
    });

    test('Latin accents work the same way', () {
      final t = _write('é!');
      expect(t.buffer.cursorX, 2);
      expect(t.buffer.lines[0].getText().trimRight(), 'e\u0301!');
    });

    test('wide characters keep their width', () {
      final t = _write('漢字a');
      expect(t.buffer.cursorX, 5);
      expect(t.buffer.lines[0].getWidth(0), 2);
    });
  });

  testWidgets('Tamil is drawn shaped inside its cells', (tester) async {
    tester.view.physicalSize = const Size(900, 300);
    tester.view.devicePixelRatio = 1.5;
    addTearDown(tester.view.reset);
    final terminal = Terminal(maxLines: 100);
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: TerminalView(
            terminal,
            textStyle: const TerminalStyle(
              fontSize: 16,
              fontFamily: AppFonts.mono,
              fontFamilyFallback: [...AppFonts.terminalFallback, 'monospace'],
            ),
          ),
        ),
      ),
    );
    terminal.write(
      'தமிழ் வணக்கம் | ok\r\n'
      'கொ கோ கை கீ க் ஸ்ரீ |\r\n'
      '\x1b[32mநன்றி\x1b[0m done\r\n',
    );
    await tester.pump();
    await expectLater(
      find.byType(TerminalView),
      matchesGoldenFile('goldens/terminal_tamil.png'),
    );
  });
}
