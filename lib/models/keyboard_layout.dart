import 'package:xterm/xterm.dart';

/// One press of a key, with the modifiers held for it.
///
/// [key] is set for keys that have their own sequence (arrows, ESC, F1);
/// otherwise [char] is the character typed.
class KeyStroke {
  const KeyStroke({
    this.key,
    this.char,
    this.ctrl = false,
    this.alt = false,
    this.shift = false,
  }) : assert((key == null) != (char == null));

  final TerminalKey? key;
  final String? char;
  final bool ctrl;
  final bool alt;
  final bool shift;

  @override
  bool operator ==(Object other) =>
      other is KeyStroke &&
      other.key == key &&
      other.char == char &&
      other.ctrl == ctrl &&
      other.alt == alt &&
      other.shift == shift;

  @override
  int get hashCode => Object.hash(key, char, ctrl, alt, shift);

  @override
  String toString() =>
      'KeyStroke(${key ?? char}, ctrl: $ctrl, alt: $alt, '
      'shift: $shift)';
}

/// What a key on the toolbar or in the keys panel does.
sealed class KeyAction {
  const KeyAction();
}

/// Sends one or more strokes in order, like `ctrl+b %` for tmux.
class StrokesAction extends KeyAction {
  const StrokesAction(this.strokes);

  final List<KeyStroke> strokes;
}

/// Types [text] as it is.
class TextAction extends KeyAction {
  const TextAction(this.text);

  final String text;
}

/// The latching CTRL or ALT key.
class ModifierAction extends KeyAction {
  const ModifierAction({required this.ctrl});

  /// CTRL when true, ALT when false.
  final bool ctrl;
}

/// Pastes the clipboard.
class PasteAction extends KeyAction {
  const PasteAction();
}

/// Opens the snippet picker.
class SnippetsAction extends KeyAction {
  const SnippetsAction();
}

/// Uploads files to the server and types their paths.
class UploadAction extends KeyAction {
  const UploadAction();
}

/// Opens this host's command history.
class HistoryAction extends KeyAction {
  const HistoryAction();
}

/// A spec that could not be read.
class KeySpecException implements Exception {
  KeySpecException(this.message);

  final String message;

  @override
  String toString() => message;
}

/// Named keys a spec can use, by their spec name.
const namedKeys = <String, TerminalKey>{
  'esc': TerminalKey.escape,
  'tab': TerminalKey.tab,
  'enter': TerminalKey.enter,
  'backspace': TerminalKey.backspace,
  'del': TerminalKey.delete,
  'ins': TerminalKey.insert,
  'home': TerminalKey.home,
  'end': TerminalKey.end,
  'pgup': TerminalKey.pageUp,
  'pgdn': TerminalKey.pageDown,
  'up': TerminalKey.arrowUp,
  'down': TerminalKey.arrowDown,
  'left': TerminalKey.arrowLeft,
  'right': TerminalKey.arrowRight,
  'f1': TerminalKey.f1,
  'f2': TerminalKey.f2,
  'f3': TerminalKey.f3,
  'f4': TerminalKey.f4,
  'f5': TerminalKey.f5,
  'f6': TerminalKey.f6,
  'f7': TerminalKey.f7,
  'f8': TerminalKey.f8,
  'f9': TerminalKey.f9,
  'f10': TerminalKey.f10,
  'f11': TerminalKey.f11,
  'f12': TerminalKey.f12,
};

/// Characters that have a spec name because they are awkward to write.
const _namedChars = <String, String>{'space': ' ', 'plus': '+'};

/// Reads a key spec.
///
/// - `ctrl` and `alt` alone are the latching modifier keys.
/// - `paste`, `snippets`, `upload` and `history` are the app's own keys.
/// - `text:<anything>` types the text after the colon, spaces included.
/// - Anything else is strokes separated by spaces. A stroke is optional
///   modifiers (`ctrl+`, `alt+`, `shift+`) and then a named key (`esc`,
///   `up`, `f5`, see [namedKeys]), `space`, `plus` or one character. So
///   `ctrl+c`, `shift+tab`, `alt+.` and `ctrl+b %` are all specs.
KeyAction parseKeySpec(String spec) {
  final trimmed = spec.trim();
  if (trimmed.isEmpty) {
    throw KeySpecException('Type a key, like esc, ctrl+c or ctrl+b %.');
  }
  if (spec.startsWith('text:')) {
    final text = spec.substring(5);
    if (text.isEmpty) {
      throw KeySpecException('Add the text to type after "text:".');
    }
    return TextAction(text);
  }
  switch (trimmed.toLowerCase()) {
    case 'ctrl':
      return const ModifierAction(ctrl: true);
    case 'alt':
      return const ModifierAction(ctrl: false);
    case 'paste':
      return const PasteAction();
    case 'snippets':
      return const SnippetsAction();
    case 'upload':
      return const UploadAction();
    case 'history':
      return const HistoryAction();
  }
  final strokes = [
    for (final part in trimmed.split(RegExp(r'\s+'))) _parseStroke(part),
  ];
  return StrokesAction(strokes);
}

KeyStroke _parseStroke(String part) {
  var ctrl = false;
  var alt = false;
  var shift = false;
  var rest = part;
  while (true) {
    final lower = rest.toLowerCase();
    if (lower.startsWith('ctrl+') && rest.length > 5) {
      ctrl = true;
      rest = rest.substring(5);
    } else if (lower.startsWith('alt+') && rest.length > 4) {
      alt = true;
      rest = rest.substring(4);
    } else if (lower.startsWith('shift+') && rest.length > 6) {
      shift = true;
      rest = rest.substring(6);
    } else {
      break;
    }
  }
  final lower = rest.toLowerCase();
  final named = namedKeys[lower];
  if (named != null) {
    return KeyStroke(key: named, ctrl: ctrl, alt: alt, shift: shift);
  }
  final char = _namedChars[lower] ?? rest;
  if (char.runes.length != 1) {
    throw KeySpecException(
      '"$part" is not a key. Use one character or a name like esc, tab, '
      'up, f5, space or plus.',
    );
  }
  return KeyStroke(char: char, ctrl: ctrl, alt: alt, shift: shift);
}

/// Whether [spec] can be read.
bool isValidKeySpec(String spec) {
  try {
    parseKeySpec(spec);
    return true;
  } on KeySpecException {
    return false;
  }
}

const _keySymbols = <String, String>{
  'up': '↑',
  'down': '↓',
  'left': '←',
  'right': '→',
  'esc': 'esc',
  'tab': 'tab',
  'enter': '⏎',
  'backspace': '⌫',
  'pgup': 'pgup',
  'pgdn': 'pgdn',
};

/// The text shown on the key for [spec]: `esc`, `↑`, `ctrl+c`, `ctrl+b %`.
String keyLabelFor(String spec) {
  final trimmed = spec.trim();
  if (spec.startsWith('text:')) {
    return spec.substring(5).trim();
  }
  switch (trimmed.toLowerCase()) {
    case 'ctrl':
      return 'ctrl';
    case 'alt':
      return 'alt';
    case 'paste':
      return 'paste';
    case 'snippets':
      return 'snippets';
    case 'upload':
      return 'upload';
    case 'history':
      return 'history';
  }
  return trimmed
      .split(RegExp(r'\s+'))
      .map((stroke) {
        final parts = stroke.split('+');
        // "ctrl++" leaves an empty last part: the key is "+".
        final base = parts.last.isEmpty ? '+' : parts.last;
        final mods = parts.sublist(0, parts.length - 1)
          ..removeWhere((m) => m.isEmpty);
        final shown =
            _keySymbols[base.toLowerCase()] ??
            (namedKeys.containsKey(base.toLowerCase())
                ? base.toLowerCase()
                : (_namedChars[base.toLowerCase()] == ' ' ? 'space' : base));
        return [...mods.map((m) => m.toLowerCase()), shown].join('+');
      })
      .join(' ');
}

/// One key: a spec and an optional label of the user's own.
class KeyDef {
  const KeyDef(this.spec, {this.label});

  final String spec;
  final String? label;

  String get shownLabel =>
      (label == null || label!.trim().isEmpty) ? keyLabelFor(spec) : label!;

  KeyAction get action => parseKeySpec(spec);

  Map<String, dynamic> toJson() => {
    'spec': spec,
    if (label != null && label!.trim().isNotEmpty) 'label': label,
  };

  static KeyDef? fromJson(Object? json) {
    if (json is String && isValidKeySpec(json)) return KeyDef(json);
    if (json is! Map) return null;
    final spec = json['spec'];
    final label = json['label'];
    if (spec is! String || !isValidKeySpec(spec)) return null;
    return KeyDef(spec, label: label is String ? label : null);
  }

  @override
  bool operator ==(Object other) =>
      other is KeyDef && other.spec == spec && other.label == label;

  @override
  int get hashCode => Object.hash(spec, label);
}

/// A named set of keys. Groups with [inToolbar] are strung together in the
/// row above the keyboard; every group shows in the keys panel.
class KeyGroup {
  const KeyGroup({
    required this.id,
    required this.name,
    required this.keys,
    this.inToolbar = true,
  });

  final String id;
  final String name;
  final List<KeyDef> keys;
  final bool inToolbar;

  KeyGroup copyWith({String? name, List<KeyDef>? keys, bool? inToolbar}) =>
      KeyGroup(
        id: id,
        name: name ?? this.name,
        keys: keys ?? this.keys,
        inToolbar: inToolbar ?? this.inToolbar,
      );

  Map<String, dynamic> toJson() => {
    'id': id,
    'name': name,
    'inToolbar': inToolbar,
    'keys': [for (final key in keys) key.toJson()],
  };

  static KeyGroup? fromJson(Object? json) {
    if (json is! Map) return null;
    final id = json['id'];
    final name = json['name'];
    final keys = json['keys'];
    if (id is! String || name is! String || keys is! List) return null;
    return KeyGroup(
      id: id,
      name: name,
      inToolbar: json['inToolbar'] != false,
      keys: [for (final key in keys) ?KeyDef.fromJson(key)],
    );
  }
}

List<KeyDef> _keys(List<String> specs) => [for (final s in specs) KeyDef(s)];

/// The layout a new install starts with.
final defaultKeyGroups = List<KeyGroup>.unmodifiable([
  KeyGroup(
    id: 'main',
    name: 'Main',
    keys: _keys(['esc', 'tab', 'ctrl', 'alt', 'shift+tab']),
  ),
  KeyGroup(
    id: 'arrows',
    name: 'Arrows',
    keys: _keys(['left', 'up', 'down', 'right']),
  ),
  KeyGroup(
    id: 'control',
    name: 'Control',
    keys: _keys([
      'ctrl+c',
      'ctrl+d',
      'ctrl+l',
      'ctrl+r',
      'ctrl+z',
      'ctrl+a',
      'ctrl+e',
      'ctrl+u',
      'ctrl+w',
    ]),
  ),
  KeyGroup(
    id: 'symbols',
    name: 'Symbols',
    keys: _keys([
      '|',
      '~',
      '/',
      '-',
      '_',
      r'\',
      '*',
      '&',
      ';',
      ':',
      '"',
      "'",
      '`',
      r'$',
      '<',
      '>',
      '{',
      '}',
      '[',
      ']',
      '(',
      ')',
      '=',
      '#',
      '!',
      '%',
      '^',
      '@',
    ]),
  ),
  KeyGroup(
    id: 'navigation',
    name: 'Navigation',
    keys: _keys(['home', 'end', 'pgup', 'pgdn', 'ins', 'del']),
  ),
  KeyGroup(
    id: 'tmux',
    name: 'tmux',
    inToolbar: false,
    keys: _keys([
      'ctrl+b c',
      'ctrl+b n',
      'ctrl+b p',
      'ctrl+b %',
      'ctrl+b "',
      'ctrl+b o',
      'ctrl+b d',
      'ctrl+b [',
    ]),
  ),
  KeyGroup(
    id: 'function',
    name: 'Function',
    inToolbar: false,
    keys: _keys([for (var i = 1; i <= 12; i++) 'f$i']),
  ),
  KeyGroup(
    id: 'tools',
    name: 'Tools',
    keys: _keys(['paste', 'upload', 'history', 'snippets']),
  ),
]);

/// Specs offered when adding a key, so nobody has to know the syntax.
const keySuggestions = <String>[
  'esc',
  'tab',
  'shift+tab',
  'enter',
  'ctrl',
  'alt',
  'up',
  'down',
  'left',
  'right',
  'home',
  'end',
  'pgup',
  'pgdn',
  'ins',
  'del',
  'ctrl+c',
  'ctrl+d',
  'ctrl+z',
  'ctrl+l',
  'ctrl+r',
  'ctrl+a',
  'ctrl+e',
  'ctrl+k',
  'ctrl+u',
  'ctrl+w',
  'ctrl+x',
  'ctrl+o',
  'alt+b',
  'alt+f',
  'alt+.',
  'ctrl+b c',
  'ctrl+b %',
  'ctrl+b "',
  'ctrl+b d',
  'ctrl+a d',
  'f1',
  'f2',
  'f3',
  'f4',
  'f5',
  'f6',
  'f7',
  'f8',
  'f9',
  'f10',
  'f11',
  'f12',
  'paste',
  'upload',
  'history',
  'snippets',
];

/// Encodes the groups for the preferences store.
List<Map<String, dynamic>> keyGroupsToJson(List<KeyGroup> groups) => [
  for (final group in groups) group.toJson(),
];

/// Reads groups saved by [keyGroupsToJson], or null when [json] is not a
/// list of groups.
List<KeyGroup>? keyGroupsFromJson(Object? json) {
  if (json is! List) return null;
  return [for (final group in json) ?KeyGroup.fromJson(group)];
}
