import 'dart:convert';

import 'package:xterm/xterm.dart';

/// The most text a server may put on the clipboard at once (OSC 52).
const osc52MaxLength = 100000;

/// The text an OSC 52 sequence (`ESC ] 52 ; c ; <base64> BEL`) asks to copy,
/// or null when [code] is not 52, it is a query (`?`), or the payload is not
/// valid base64 / UTF-8 or is too long.
///
/// tmux, vim and neovim (with `clipboard=unnamedplus` over SSH) use this to
/// copy to the clipboard of the machine the terminal runs on. Reading the
/// clipboard back (`?`) is never allowed.
String? decodeOsc52(String code, List<String> args) {
  if (code != '52' || args.length < 2) {
    return null;
  }
  final data = args.sublist(1).join(';').trim();
  if (data.isEmpty || data == '?' || data.length > osc52MaxLength * 4 ~/ 3) {
    return null;
  }
  try {
    final text = utf8.decode(base64.decode(base64.normalize(data)));
    return text.length > osc52MaxLength ? null : text;
  } on FormatException {
    return null;
  }
}

/// A link found in a line of terminal text.
typedef TerminalLink = ({int start, int end, String url});

final _linkPattern = RegExp(
  r'''(?:https?://|www\.)[^\s<>"'`]+''',
  caseSensitive: false,
);

/// Characters that usually end a sentence rather than a URL.
const _trailing = '.,;:!?)]}>\'"';

/// Every http(s) or www. link in [text], with trailing punctuation trimmed
/// (keeping a closing bracket whose opening one is part of the link).
List<TerminalLink> findLinks(String text) {
  final links = <TerminalLink>[];
  for (final match in _linkPattern.allMatches(text)) {
    var end = match.end;
    while (end > match.start && _trailing.contains(text[end - 1])) {
      final char = text[end - 1];
      final open = switch (char) {
        ')' => '(',
        ']' => '[',
        '}' => '{',
        _ => null,
      };
      final body = text.substring(match.start, end - 1);
      if (open != null &&
          open.allMatches(body).length > char.allMatches(body).length) {
        break;
      }
      end--;
    }
    var url = text.substring(match.start, end);
    if (url.length < 8) {
      continue;
    }
    if (url.toLowerCase().startsWith('www.')) {
      url = 'https://$url';
    }
    links.add((start: match.start, end: end, url: url));
  }
  return links;
}

/// The link under [column] in [text], if any.
TerminalLink? linkAt(String text, int column) {
  for (final link in findLinks(text)) {
    if (column >= link.start && column < link.end) {
      return link;
    }
  }
  return null;
}

/// The text of buffer line [index] and the lines it wraps onto, as one
/// string, plus the index of the first line and the column [index] starts
/// at within that string. Links and matches often wrap.
({String text, int firstLine, int offset}) logicalLine(
  Buffer buffer,
  int index,
) {
  final lines = buffer.lines;
  var first = index;
  while (first > 0 && lines[first].isWrapped) {
    first--;
  }
  var last = index;
  while (last + 1 < lines.length && lines[last + 1].isWrapped) {
    last++;
  }
  final text = StringBuffer();
  var offset = 0;
  for (var i = first; i <= last; i++) {
    if (i == index) {
      offset = text.length;
    }
    text.write(_lineText(lines[i], buffer.viewWidth));
  }
  return (text: text.toString(), firstLine: first, offset: offset);
}

/// A line's text with one character per column (empty cells as spaces), so
/// string offsets are columns.
String _lineText(BufferLine line, int width) {
  final out = StringBuffer();
  for (var x = 0; x < width; x++) {
    final code = x < line.length ? line.getCodePoint(x) : 0;
    if (code == 0) {
      // The second half of a wide character has no code point of its own;
      // a space keeps columns and offsets in step.
      out.write(' ');
    } else {
      out.writeCharCode(code);
    }
  }
  return out.toString();
}

/// One place [findInBuffer] found the query.
typedef FindMatch = ({CellOffset start, CellOffset end});

/// Every case-insensitive occurrence of [query] in the buffer, top to
/// bottom, including ones that wrap onto the next line. [end] is the cell
/// after the last character.
List<FindMatch> findInBuffer(Buffer buffer, String query) {
  final needle = query.toLowerCase();
  if (needle.trim().isEmpty) {
    return const [];
  }
  final width = buffer.viewWidth;
  final matches = <FindMatch>[];
  var y = 0;
  while (y < buffer.lines.length) {
    final logical = logicalLine(buffer, y);
    final haystack = logical.text.toLowerCase();
    var from = 0;
    while (true) {
      final at = haystack.indexOf(needle, from);
      if (at < 0) {
        break;
      }
      final end = at + needle.length;
      matches.add((
        start: CellOffset(at % width, logical.firstLine + at ~/ width),
        end: CellOffset(end % width, logical.firstLine + end ~/ width),
      ));
      from = at + 1;
    }
    // Skip the lines this logical line covered.
    var next = y + 1;
    while (next < buffer.lines.length && buffer.lines[next].isWrapped) {
      next++;
    }
    y = next;
  }
  return matches;
}

/// Everything in the buffer (scrollback and screen) as plain text, one line
/// per row with trailing spaces removed and trailing empty rows dropped.
String bufferText(Buffer buffer) {
  final rows = [
    for (var i = 0; i < buffer.lines.length; i++)
      _lineText(buffer.lines[i], buffer.viewWidth).trimRight(),
  ];
  while (rows.isNotEmpty && rows.last.isEmpty) {
    rows.removeLast();
  }
  return rows.join('\n');
}

/// [text] as one shell word: unchanged when it is only safe characters,
/// otherwise in single quotes (a quote inside becomes `'\''`).
String shellQuote(String text) {
  if (text.isNotEmpty && RegExp(r'^[A-Za-z0-9_./:@%+=,-]+$').hasMatch(text)) {
    return text;
  }
  return "'${text.replaceAll("'", r"'\''")}'";
}

/// [name], or `name-1.ext`, `name-2.ext` ... if [taken] already has it, so
/// an upload never replaces a file on the server.
String uniqueRemoteName(String name, Set<String> taken) {
  if (!taken.contains(name)) {
    return name;
  }
  final dot = name.lastIndexOf('.');
  final hasExt = dot > 0;
  final stem = hasExt ? name.substring(0, dot) : name;
  final ext = hasExt ? name.substring(dot) : '';
  for (var i = 1; ; i++) {
    final candidate = '$stem-$i$ext';
    if (!taken.contains(candidate)) {
      return candidate;
    }
  }
}

/// Where "Upload file and paste path" puts files when the login user may not
/// write to the shell's folder (for example after `su - otheruser`).
const fallbackUploadFolder = '/tmp';
