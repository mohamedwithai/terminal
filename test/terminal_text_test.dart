import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:ssh_app/screens/terminal/terminal_text.dart';
import 'package:xterm/xterm.dart';

Terminal terminal(String text, {int width = 20, int height = 5}) {
  final t = Terminal(maxLines: 100)..resize(width, height);
  t.write(text);
  return t;
}

void main() {
  group('decodeOsc52', () {
    String b64(String s) => base64.encode(utf8.encode(s));

    test('decodes what tmux and vim send', () {
      expect(decodeOsc52('52', ['c', b64('hello')]), 'hello');
      expect(decodeOsc52('52', ['', b64('தமிழ் text')]), 'தமிழ் text');
      // Missing padding is accepted.
      expect(decodeOsc52('52', ['c', 'aGk']), 'hi');
    });

    test('refuses queries, other codes and bad data', () {
      expect(decodeOsc52('52', ['c', '?']), isNull);
      expect(decodeOsc52('7', ['c', b64('x')]), isNull);
      expect(decodeOsc52('52', ['c']), isNull);
      expect(decodeOsc52('52', ['c', '!!!']), isNull);
      expect(decodeOsc52('52', ['c', b64('x' * (osc52MaxLength + 1))]), isNull);
    });

    test('reaches the terminal as a private OSC', () {
      final t = Terminal();
      String? copied;
      t.onPrivateOSC = (code, args) => copied = decodeOsc52(code, args);
      t.write('\x1b]52;c;${b64('copied text')}\x07');
      expect(copied, 'copied text');
    });
  });

  group('findLinks', () {
    test('finds links and trims sentence punctuation', () {
      expect(
        findLinks('see https://example.com/a?b=1. ok').single.url,
        'https://example.com/a?b=1',
      );
      expect(findLinks('(http://x.org/path)').single.url, 'http://x.org/path');
      expect(
        findLinks('https://en.wikipedia.org/wiki/Foo_(bar)').single.url,
        'https://en.wikipedia.org/wiki/Foo_(bar)',
      );
      expect(
        findLinks('go to www.example.com').single.url,
        'https://www.example.com',
      );
      expect(findLinks('no link here, just http:'), isEmpty);
    });

    test('linkAt picks the link under a column', () {
      const text = 'a https://a.io b https://b.io';
      expect(linkAt(text, 4)?.url, 'https://a.io');
      expect(linkAt(text, 20)?.url, 'https://b.io');
      expect(linkAt(text, 15), isNull);
    });
  });

  group('buffer text', () {
    test('a wrapped link is found from either line', () {
      // 20 columns: the link wraps onto the second row.
      final t = terminal('open https://example.com/long/path now');
      final first = logicalLine(t.buffer, 0);
      final second = logicalLine(t.buffer, 1);
      expect(first.text, second.text);
      expect(second.offset, 20);
      expect(linkAt(first.text, 10)?.url, 'https://example.com/long/path');
      expect(
        linkAt(second.text, second.offset + 3)?.url,
        'https://example.com/long/path',
      );
    });

    test('findInBuffer finds every match, ignoring case, across wraps', () {
      final t = terminal('Error one\r\nok\r\nanother error that wraps ERROR');
      final matches = findInBuffer(t.buffer, 'error');
      expect(matches, hasLength(3));
      expect(matches[0].start, const CellOffset(0, 0));
      expect(matches[0].end, const CellOffset(5, 0));
      expect(matches[1].start.y, 2);
      // "another error that wraps ERROR": the last one is on the wrapped row.
      expect(matches[2].start.y, 3);
      expect(findInBuffer(t.buffer, '  '), isEmpty);
    });

    test('bufferText joins rows without trailing blanks', () {
      final t = terminal('one\r\ntwo  \r\n');
      expect(bufferText(t.buffer), 'one\ntwo');
    });
  });

  group('upload helpers', () {
    test('shellQuote quotes only when needed', () {
      expect(shellQuote('/home/me/a.png'), '/home/me/a.png');
      expect(shellQuote('/home/me/my file.png'), "'/home/me/my file.png'");
      expect(shellQuote("it's"), "'it'\\''s'");
    });

    test('uniqueRemoteName never reuses a taken name', () {
      expect(uniqueRemoteName('a.png', {}), 'a.png');
      expect(uniqueRemoteName('a.png', {'a.png'}), 'a-1.png');
      expect(uniqueRemoteName('a.png', {'a.png', 'a-1.png'}), 'a-2.png');
      expect(uniqueRemoteName('README', {'README'}), 'README-1');
      expect(uniqueRemoteName('.env', {'.env'}), '.env-1');
    });
  });
}
