import 'package:flutter_test/flutter_test.dart';
import 'package:ssh_app/screens/terminal_clear.dart';
import 'package:xterm/xterm.dart';

/// The text of each row on screen, trailing spaces removed.
List<String> screen(Terminal t) {
  final b = t.buffer;
  return [
    for (var i = 0; i < t.viewHeight; i++)
      b.lines[b.scrollBack + i].getText().trimRight(),
  ];
}

/// A terminal with 40 lines of output (`line 0` .. `line 39`), 20 x 10.
ClearAwareTerminal withOutput() {
  final t = ClearAwareTerminal(maxLines: 1000);
  t.resize(20, 10);
  for (var i = 0; i < 40; i++) {
    t.write('line $i\r\n');
  }
  t.write(r'$ ');
  return t;
}

void main() {
  test('without a clear, growing shows older lines as xterm does', () {
    final t = withOutput();
    t.resize(20, 20);
    expect(screen(t).first, 'line 21');
    expect(screen(t).last, r'$');
    expect(t.buffer.cursorY, 19);
  });

  test('after Ctrl+L, growing keeps the prompt at the top', () {
    final t = withOutput();
    // What bash's Ctrl+L sends, then the prompt again.
    t.write('\x1b[H\x1b[2J');
    t.write(r'$ ');
    t.resize(20, 20);

    expect(screen(t).first, r'$');
    expect(screen(t).skip(1).every((l) => l.isEmpty), isTrue);
    expect(t.buffer.cursorY, 0);
    expect(t.buffer.cursorX, 2);
    // Lines above the screen stay in the scrollback; the screen was erased.
    expect(t.buffer.getText(), contains('line 30'));
  });

  test('the prompt stays at the top as the keyboard opens and closes', () {
    final t = withOutput();
    t.write('\x1b[H\x1b[2J');
    t.write(r'$ ');
    for (var i = 0; i < 3; i++) {
      t.resize(20, 20);
      expect(screen(t).first, r'$');
      t.resize(20, 10);
      expect(screen(t).first, r'$');
    }
    t.write('ls\r\nout\r\n');
    t.resize(20, 20);
    expect(screen(t).take(3), [r'$ ls', 'out', '']);
  });

  test('output after the clear can come back, older lines cannot', () {
    final t = withOutput();
    t.write('\x1b[H\x1b[2J');
    for (var i = 0; i < 14; i++) {
      t.write('new $i\r\n');
    }
    t.write(r'$ ');
    // 15 rows written since the clear on a 10-row screen: 5 went above it.
    t.resize(20, 20);
    expect(screen(t).first, 'new 0');
    expect(screen(t)[14], r'$');
    expect(t.buffer.cursorY, 14);
  });

  test('the alternate screen does not set a mark', () {
    final t = withOutput();
    t.write('\x1b[?1049h\x1b[H\x1b[2J');
    t.write('\x1b[?1049l');
    t.resize(20, 20);
    expect(screen(t).first, 'line 21');
  });
}
