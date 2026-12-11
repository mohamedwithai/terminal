import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ssh_app/models/auth_type.dart';
import 'package:ssh_app/models/server_config.dart';
import 'package:ssh_app/providers/ai_providers.dart';
import 'package:ssh_app/providers/ssh_providers.dart';
import 'package:ssh_app/providers/vault_providers.dart';
import 'package:ssh_app/screens/terminal_fit.dart';
import 'package:ssh_app/services/ai/ai_http.dart';
import 'package:ssh_app/screens/terminal_screen.dart';
import 'package:ssh_app/services/ssh/ssh_connection_service.dart';
import 'package:ssh_app/services/ssh/ssh_connection_session.dart';
import 'package:ssh_app/services/ssh/ssh_connection_state.dart';
import 'package:xterm/xterm.dart';

import 'support/fake_terminal_session.dart';
import 'support/memory_stores.dart';

void main() {
  final server = ServerConfig.create(
    id: 'term-1',
    label: 'Build box',
    host: 'example.com',
    username: 'ada',
    authType: AuthType.password,
    now: DateTime.utc(2026, 5, 1),
  );

  testWidgets('CTRL is one-shot until a second tap locks it', (tester) async {
    await tester.pumpWidget(_terminalApp(server));
    await tester.pump();

    await tester.tap(find.byKey(const ValueKey('key-ctrl')));
    await tester.pump();
    expect(find.byTooltip('CTRL, next key'), findsOneWidget);
    expect(find.byIcon(Icons.lock), findsNothing);

    await tester.tap(find.byKey(const ValueKey('key-esc')));
    await tester.pump();
    expect(find.byTooltip('CTRL'), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('key-ctrl')));
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey('key-ctrl')));
    await tester.pump();
    expect(find.byTooltip('CTRL, locked'), findsOneWidget);
    expect(find.byIcon(Icons.lock), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('key-esc')));
    await tester.pump();
    expect(find.byTooltip('CTRL, locked'), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('key-ctrl')));
    await tester.pump();
    expect(find.byTooltip('CTRL'), findsOneWidget);
    expect(find.byIcon(Icons.lock), findsNothing);
  });

  testWidgets('back asks before disconnecting', (tester) async {
    final disconnects = <int>[0];
    await tester.pumpWidget(
      _terminalApp(
        server,
        disconnects: disconnects,
        pushed: true,
        session: RecordingSession(server)..connected = true,
        states: Stream.value(const SSHConnectionState.connected()),
      ),
    );
    await tester.tap(find.text('Open terminal'));
    await tester.pumpAndSettle();

    await tester.tap(find.byTooltip('Back'));
    await tester.pumpAndSettle();

    expect(find.text('Disconnect?'), findsOneWidget);
    expect(disconnects.single, 0);

    await tester.tap(find.text('Stay'));
    await tester.pumpAndSettle();
    expect(find.text('Disconnect?'), findsNothing);
    expect(find.byType(TerminalScreen), findsOneWidget);
    expect(disconnects.single, 0);

    await tester.tap(find.byTooltip('Back'));
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(TextButton, 'Disconnect'));
    await tester.pumpAndSettle();

    expect(disconnects.single, 1);
    expect(find.text('Open terminal'), findsOneWidget);
    expect(find.byType(TerminalScreen), findsNothing);
  });

  testWidgets('Disconnect in the menu asks before disconnecting', (
    tester,
  ) async {
    final disconnects = <int>[0];
    await tester.pumpWidget(
      _terminalApp(
        server,
        disconnects: disconnects,
        pushed: true,
        session: RecordingSession(server)..connected = true,
        states: Stream.value(const SSHConnectionState.connected()),
      ),
    );
    await tester.tap(find.text('Open terminal'));
    await tester.pumpAndSettle();

    await tester.tap(find.byTooltip('More'));
    await tester.pumpAndSettle();
    await tester.ensureVisible(find.widgetWithText(ListTile, 'Disconnect'));
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(ListTile, 'Disconnect'));
    await tester.pumpAndSettle();
    expect(find.text('Disconnect?'), findsOneWidget);

    await tester.tap(find.text('Stay'));
    await tester.pumpAndSettle();
    expect(disconnects.single, 0);
    expect(find.byType(TerminalScreen), findsOneWidget);

    await tester.tap(find.byTooltip('More'));
    await tester.pumpAndSettle();
    await tester.ensureVisible(find.widgetWithText(ListTile, 'Disconnect'));
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(ListTile, 'Disconnect'));
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(TextButton, 'Disconnect'));
    await tester.pumpAndSettle();
    expect(disconnects.single, 1);
    expect(find.byType(TerminalScreen), findsNothing);
  });

  group('paste', () {
    testWidgets('one line from the keyboard bar is pasted at once', (
      tester,
    ) async {
      _FakeClipboard(tester).text = 'ls -la';
      final session = RecordingSession(server);
      await tester.pumpWidget(_terminalApp(server, session: session));
      await tester.pump();
      session.writes.clear();

      await _tapPasteKey(tester);
      await tester.pumpAndSettle();

      expect(find.byType(AlertDialog), findsNothing);
      expect(session.written, 'ls -la');
    });

    testWidgets('several lines are shown and pasted only when confirmed', (
      tester,
    ) async {
      final clipboard = _FakeClipboard(tester)
        ..text = 'echo one\r\nrm -rf build\x1b[2J\n';
      final session = RecordingSession(server);
      await tester.pumpWidget(_terminalApp(server, session: session));
      await tester.pump();
      session.writes.clear();

      await _tapPasteKey(tester);
      await tester.pumpAndSettle();
      expect(find.text('Paste 2 lines?'), findsOneWidget);
      expect(find.textContaining('may run these lines'), findsOneWidget);
      // The escape sequence is shown, not hidden.
      expect(
        tester.widget<Text>(find.byKey(const ValueKey('paste-preview'))).data,
        'echo one\nrm -rf build␛[2J',
      );

      await tester.tap(find.text('Cancel'));
      await tester.pumpAndSettle();
      expect(session.writes, isEmpty);

      clipboard.text = 'echo one\necho two';
      await _tapPasteKey(tester);
      await tester.pumpAndSettle();
      await tester.tap(find.widgetWithText(FilledButton, 'Paste'));
      await tester.pumpAndSettle();
      expect(session.written, 'echo one\recho two');
    });

    testWidgets('bracketed paste is used when the program turns it on', (
      tester,
    ) async {
      final clipboard = _FakeClipboard(tester)..text = 'vim\x1b[201~:q!';
      final session = RecordingSession(server);
      await tester.pumpWidget(_terminalApp(server, session: session));
      await tester.pump();
      _terminal(tester).write('\x1b[?2004h');
      session.writes.clear();

      await _tapPasteKey(tester);
      await tester.pumpAndSettle();
      // The end marker inside the text cannot close the bracket early.
      expect(session.written, '\x1b[200~vim:q!\x1b[201~');

      clipboard.text = 'line one\nline two';
      session.writes.clear();
      await _tapPasteKey(tester);
      await tester.pumpAndSettle();
      expect(find.textContaining('bracketed paste'), findsOneWidget);
      await tester.tap(find.widgetWithText(FilledButton, 'Paste'));
      await tester.pumpAndSettle();
      expect(session.written, '\x1b[200~line one\rline two\x1b[201~');

      // Once the program turns it off, paste is plain again.
      _terminal(tester).write('\x1b[?2004l');
      clipboard.text = 'pwd';
      session.writes.clear();
      await _tapPasteKey(tester);
      await tester.pumpAndSettle();
      expect(session.written, 'pwd');
    });

    testWidgets('a pasted command keeps an armed CTRL for the next key', (
      tester,
    ) async {
      _FakeClipboard(tester).text = 'cat';
      final session = RecordingSession(server);
      await tester.pumpWidget(_terminalApp(server, session: session));
      await tester.pump();
      await tester.tap(find.byKey(const ValueKey('key-ctrl')));
      await tester.pump();
      session.writes.clear();

      await _tapPasteKey(tester);
      await tester.pumpAndSettle();

      expect(session.written, 'cat');
      await tester.scrollUntilVisible(
        find.byKey(const ValueKey('key-ctrl')),
        -200,
        scrollable: find.descendant(
          of: find.byKey(const ValueKey('key-toolbar')),
          matching: find.byType(Scrollable),
        ),
      );
      expect(find.byTooltip('CTRL, next key'), findsOneWidget);
    });
  });

  group('modifiers and the soft keyboard', () {
    testWidgets('CTRL applies to a letter typed on the soft keyboard', (
      tester,
    ) async {
      final session = RecordingSession(server);
      await tester.pumpWidget(_terminalApp(server, session: session));
      await _openSoftKeyboard(tester);

      await tester.tap(find.byKey(const ValueKey('key-ctrl')));
      await tester.pump();
      session.writes.clear();

      await _imeCommit(tester, 'c');
      expect(session.writes, [
        [0x03],
      ]);
      expect(find.byTooltip('CTRL'), findsOneWidget);

      await _imeCommit(tester, 'c');
      expect(session.writes.last, [0x63]);
    });

    testWidgets('CTRL+L, CTRL+D and CTRL+Z from the soft keyboard', (
      tester,
    ) async {
      final session = RecordingSession(server);
      await tester.pumpWidget(_terminalApp(server, session: session));
      await _openSoftKeyboard(tester);

      for (final letter in ['l', 'D', 'z']) {
        await tester.tap(find.byKey(const ValueKey('key-ctrl')));
        await tester.pump();
        await _imeCommit(tester, letter);
      }

      expect(session.writes.sublist(session.writes.length - 3), [
        [0x0c],
        [0x04],
        [0x1a],
      ]);
    });

    testWidgets('a composed word gets the modifier on its first letter only', (
      tester,
    ) async {
      final session = RecordingSession(server);
      await tester.pumpWidget(_terminalApp(server, session: session));
      await _openSoftKeyboard(tester);
      await tester.tap(find.byKey(const ValueKey('key-ctrl')));
      await tester.pump();
      session.writes.clear();

      // Gboard composes the word, then commits it in one go.
      tester.testTextInput.updateEditingValue(
        const TextEditingValue(
          text: '  ls',
          selection: TextSelection.collapsed(offset: 4),
          composing: TextRange(start: 2, end: 4),
        ),
      );
      await tester.pump();
      expect(session.writes, isEmpty);

      await _imeCommit(tester, 'ls');
      expect(session.writes.single, [0x0c, 0x73]);
      expect(find.byTooltip('CTRL'), findsOneWidget);
    });

    testWidgets('ALT puts ESC before soft keyboard text and a lock stays on', (
      tester,
    ) async {
      final session = RecordingSession(server);
      await tester.pumpWidget(_terminalApp(server, session: session));
      await _openSoftKeyboard(tester);
      await tester.tap(find.byKey(const ValueKey('key-alt')));
      await tester.pump();
      await tester.tap(find.byKey(const ValueKey('key-alt')));
      await tester.pump();
      session.writes.clear();

      await _imeCommit(tester, 'b');
      await _imeCommit(tester, 'F');

      expect(session.written, '\x1bb\x1bF');
      expect(find.byTooltip('ALT, locked'), findsOneWidget);
    });

    testWidgets('CTRL applies to toolbar keys', (tester) async {
      final session = RecordingSession(server);
      await tester.pumpWidget(_terminalApp(server, session: session));
      await tester.pump();
      await tester.tap(find.byKey(const ValueKey('key-ctrl')));
      await tester.pump();
      session.writes.clear();

      await tester.tap(find.byKey(const ValueKey('key-up')));
      await tester.pump();

      expect(session.written, '\x1b[1;5A');
    });
  });

  group('PTY size', () {
    testWidgets('keyboard show and hide each resize the PTY once settled', (
      tester,
    ) async {
      _phone(tester);
      final session = RecordingSession(server);
      await tester.pumpWidget(_terminalApp(server, session: session));
      // The connection banner arrives on the second frame.
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 150));
      expect(session.resizes, isNotEmpty);
      final full = session.resizes.last;
      // The whole window, not one cell.
      expect(full.pixelWidth, greaterThan(full.columns));
      expect(full.pixelHeight, greaterThan(full.rows));
      session.resizes.clear();

      // The keyboard slides in over several frames.
      for (final inset in [300.0, 600.0, 900.0]) {
        tester.view.viewInsets = FakeViewPadding(bottom: inset);
        await tester.pump(const Duration(milliseconds: 16));
      }
      expect(session.resizes, isEmpty);
      await tester.pump(const Duration(milliseconds: 150));
      expect(session.resizes, hasLength(1));
      final shrunk = session.resizes.single;
      expect(shrunk.columns, full.columns);
      expect(shrunk.rows, lessThan(full.rows));

      // Hiding the keyboard grows the PTY back.
      tester.view.resetViewInsets();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 150));
      expect(session.resizes, hasLength(2));
      expect(session.resizes.last.columns, full.columns);
      expect(session.resizes.last.rows, full.rows);
    });

    testWidgets('rotation and pinch-zoom resize the PTY', (tester) async {
      _phone(tester);
      final session = RecordingSession(server);
      await tester.pumpWidget(_terminalApp(server, session: session));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 150));
      final portrait = session.resizes.last;

      tester.view.physicalSize = const Size(2340, 1080);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 150));
      final landscape = session.resizes.last;
      expect(landscape.columns, greaterThan(portrait.columns));
      expect(landscape.rows, lessThan(portrait.rows));

      // Pinch out: a bigger font fits fewer columns.
      final center = tester.getCenter(find.byType(TerminalView));
      final first = await tester.startGesture(center - const Offset(40, 0));
      final second = await tester.startGesture(center + const Offset(40, 0));
      for (var i = 1; i <= 5; i++) {
        await first.moveTo(center - Offset(40.0 + 20 * i, 0));
        await second.moveTo(center + Offset(40.0 + 20 * i, 0));
        await tester.pump(const Duration(milliseconds: 16));
      }
      await first.up();
      await second.up();
      await tester.pump(const Duration(milliseconds: 150));
      expect(session.resizes.last.columns, lessThan(landscape.columns));
    });

    testWidgets('the system navigation bar does not cost terminal rows', (
      tester,
    ) async {
      _phone(tester);
      tester.view.padding = const FakeViewPadding(bottom: 144);
      final session = RecordingSession(server);
      await tester.pumpWidget(_terminalApp(server, session: session));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 150));

      final height = tester.getSize(find.byType(TerminalView)).height;
      final cellHeight = _render(tester).cellSize.height as double;
      expect(session.resizes.last.rows, (height / cellHeight).floor());
    });

    testWidgets('a shell opens at the current size', (tester) async {
      _phone(tester);
      final session = RecordingSession(server)..connected = true;
      final states = StreamController<SSHConnectionState>.broadcast();
      addTearDown(states.close);
      await tester.pumpWidget(
        _terminalApp(server, session: session, states: states.stream),
      );
      await tester.pump(const Duration(milliseconds: 150));
      final size = session.resizes.last;

      states.add(const SSHConnectionState.connected());
      await tester.pump();
      await tester.pump();

      expect(session.openedShells.single, (
        columns: size.columns,
        rows: size.rows,
      ));
    });
  });

  group('screen fit', () {
    test('the fitted height holds a whole number of rows', () {
      expect(terminalFitHeight(454.7, 17), 442);
      expect(terminalFitHeight(442, 17), 442);
      expect(terminalFitHeight(10, 17), 10);
      for (final cell in [16.4, 17.49, 18.2, 19.6]) {
        for (var available = 100.0; available < 900; available += 13.7) {
          final height = terminalFitHeight(available, cell);
          final rows = (available / cell).floor();
          expect(height ~/ cell, rows, reason: '$available / $cell');
          expect(height, lessThanOrEqualTo(available));
          expect(available - height, lessThan(cell));
        }
      }
    });

    testWidgets('Ctrl+L leaves nothing of the scrollback above the screen', (
      tester,
    ) async {
      // This size left 12.7px above the first row, where part of the last
      // scrollback line stayed after the screen was cleared.
      tester.view.physicalSize = const Size(1080, 2000);
      tester.view.devicePixelRatio = 3;
      addTearDown(tester.view.reset);
      final session = RecordingSession(server)..connected = true;
      await tester.pumpWidget(
        _terminalApp(
          server,
          session: session,
          states: Stream.value(const SSHConnectionState.connected()),
        ),
      );
      await tester.pump();
      await tester.pump();
      final shell = session.shells.single;
      for (var i = 0; i < 100; i++) {
        shell.emit('line $i\r\n');
      }
      shell.emit('\x1b[H\x1b[2J\$ ');
      await tester.pump();
      await tester.pump();

      final terminal = _terminal(tester);
      final view = tester.getSize(find.byType(TerminalView));
      final viewport = tester.renderObject<RenderBox>(
        find.descendant(
          of: find.byType(TerminalView),
          matching: find.byType(Scrollable),
        ),
      );
      final position = tester
          .state<ScrollableState>(
            find.descendant(
              of: find.byType(TerminalView),
              matching: find.byType(Scrollable),
            ),
          )
          .position;
      final lineHeight = view.height / terminal.viewHeight;
      expect(viewport.size.height, view.height);
      // The view is exactly as tall as the rows it shows...
      expect(view.height % lineHeight, closeTo(0, 1e-6));
      // ...so the top of the view is the top of the screen's first row, not
      // part of a scrollback line.
      final topLine = position.pixels / lineHeight;
      expect(topLine, closeTo(topLine.roundToDouble(), 1e-6));
      expect(
        topLine.round(),
        terminal.buffer.lines.length - terminal.viewHeight,
      );
    });
  });

  group('reconnect', () {
    testWidgets('a reconnect announces itself and uses the new shell', (
      tester,
    ) async {
      final session = RecordingSession(server)..connected = true;
      final states = StreamController<SSHConnectionState>.broadcast();
      addTearDown(states.close);
      await tester.pumpWidget(
        _terminalApp(server, session: session, states: states.stream),
      );
      states.add(const SSHConnectionState.connected());
      await tester.pump();
      await tester.pump();
      expect(session.shells, hasLength(1));
      session.shells.first.emit('old-prompt\$ ');
      await tester.pump();

      // The connection drops and takes the shell with it.
      session.connected = false;
      session.shells.first.end();
      states.add(const SSHConnectionState.reconnecting(reconnectAttempt: 1));
      await tester.pump();
      expect(
        find.textContaining('Reconnecting (attempt 1 of 3)'),
        findsOneWidget,
      );

      session.connected = true;
      states.add(const SSHConnectionState.connected());
      await tester.pump();
      await tester.pump();
      expect(session.shells, hasLength(2));
      session.shells.last.emit('new-prompt\$ ');
      await tester.pump();

      final text = _screenText(tester);
      expect(text, contains(reconnectedBanner));
      expect(text.indexOf('old-prompt'), lessThan(text.indexOf('---')));
      expect(
        text.indexOf(reconnectedBanner),
        lessThan(text.indexOf('new-prompt')),
      );
      expect(text, isNot(contains('[session closed]')));
    });

    testWidgets('waiting for the network is shown in the banner', (
      tester,
    ) async {
      final states = StreamController<SSHConnectionState>.broadcast();
      addTearDown(states.close);
      await tester.pumpWidget(_terminalApp(server, states: states.stream));
      states.add(
        const SSHConnectionState.reconnecting(
          reconnectAttempt: 0,
          waitingFor: 'a network connection',
        ),
      );
      await tester.pump();

      expect(
        find.text('Waiting for a network connection to reconnect.'),
        findsOneWidget,
      );
    });

    testWidgets('a shell that exits is not replaced', (tester) async {
      final session = RecordingSession(server)
        ..connected = true
        ..fakeClient = FakeClient();
      final states = StreamController<SSHConnectionState>.broadcast();
      addTearDown(states.close);
      await tester.pumpWidget(
        _terminalApp(server, session: session, states: states.stream),
      );
      states.add(const SSHConnectionState.connected());
      await tester.pump();
      await tester.pump();

      session.shells.single.end();
      await tester.pump();
      expect(_screenText(tester), contains('[session closed]'));

      await tester.tap(find.byKey(const ValueKey('key-ctrl')));
      await tester.pump();
      await tester.pump();
      expect(session.shells, hasLength(1));
    });
  });

  group('AI command helper', () {
    testWidgets('without a key it offers to set one up', (tester) async {
      _phone(tester);
      await tester.pumpWidget(
        _terminalApp(
          server,
          overrides: [
            secureStoreProvider.overrideWithValue(MemorySecureStore()),
          ],
        ),
      );
      await tester.pump();
      await tester.tap(find.byKey(const ValueKey('ai-command')));
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('ai-set-up')), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('ai-set-up')));
      await tester.pumpAndSettle();
      expect(find.text('AI command helper'), findsOneWidget);
      await tester.enterText(
        find.byKey(const ValueKey('ai-key-field')),
        'sk-test-123456789',
      );
      await tester.tap(find.byKey(const ValueKey('ai-key-save')));
      await tester.pumpAndSettle();
      expect(find.text('••••••••6789'), findsOneWidget);
    });

    testWidgets('a suggested command is inserted at the prompt, never run', (
      tester,
    ) async {
      _phone(tester);
      final session = RecordingSession(server);
      final secure = MemorySecureStore()..values[aiApiKeyStorageKey] = 'sk-x';
      final posted = <String>[];
      Future<HttpReply> post(
        Uri uri, {
        required Map<String, String> headers,
        required String body,
      }) async {
        posted.add(body);
        return (
          status: 200,
          body:
              '{"choices":[{"message":{"content":'
              '"{\\"command\\": \\"rm -rf ./dist\\", '
              '\\"explanation\\": \\"Deletes dist.\\"}"}}]}',
        );
      }

      await tester.pumpWidget(
        _terminalApp(
          server,
          session: session,
          overrides: [
            secureStoreProvider.overrideWithValue(secure),
            aiPostProvider.overrideWithValue(post),
          ],
        ),
      );
      await tester.pump();
      await tester.tap(find.byKey(const ValueKey('ai-command')));
      await tester.pumpAndSettle();
      await tester.enterText(
        find.byKey(const ValueKey('ai-request')),
        'delete the dist folder',
      );
      await tester.tap(find.byKey(const ValueKey('ai-ask')));
      await tester.pumpAndSettle();

      expect(posted, hasLength(1));
      expect(posted.single, contains('delete the dist folder'));
      expect(find.text('rm -rf ./dist'), findsOneWidget);
      expect(find.byKey(const ValueKey('ai-risky')), findsOneWidget);

      session.writes.clear();
      await tester.tap(find.byKey(const ValueKey('ai-insert')));
      await tester.pumpAndSettle();
      expect(session.written, 'rm -rf ./dist');
      expect(session.written, isNot(contains('\r')));
    });
  });

  group('scrolling and clear screen', () {
    testWidgets('the keys panel stands in for the keyboard and sends combos', (
      tester,
    ) async {
      _phone(tester);
      final session = RecordingSession(server);
      await tester.pumpWidget(_terminalApp(server, session: session));
      await tester.pump();
      await _openSoftKeyboard(tester);

      await tester.tap(find.byKey(const ValueKey('keys-panel-toggle')));
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('keys-panel')), findsOneWidget);
      expect(find.byKey(const ValueKey('key-toolbar')), findsNothing);
      expect(tester.testTextInput.isVisible, isFalse);

      session.writes.clear();
      final split = find.descendant(
        of: find.byKey(const ValueKey('keys-panel')),
        matching: find.byKey(const ValueKey('key-ctrl+b %')),
      );
      await tester.scrollUntilVisible(
        split,
        150,
        scrollable: find.descendant(
          of: find.byKey(const ValueKey('keys-panel')),
          matching: find.byType(Scrollable),
        ),
      );
      await tester.tap(split);
      await tester.pump();
      expect(session.written, '\x02%');
      // Still the panel: an on-screen key does not bring the keyboard back.
      expect(find.byKey(const ValueKey('keys-panel')), findsOneWidget);

      await tester.tap(find.byKey(const ValueKey('keys-panel-toggle')));
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('keys-panel')), findsNothing);
      expect(find.byKey(const ValueKey('key-toolbar')), findsOneWidget);
    });

    testWidgets('after Ctrl+L the prompt is on the top row, not half a row '
        'down', (tester) async {
      _phone(tester);
      await tester.pumpWidget(_terminalApp(server));
      await tester.pump();
      final terminal = _terminal(tester);
      for (var i = 0; i < 200; i++) {
        terminal.write('line $i\r\n');
      }
      await tester.pump();
      await tester.pump();
      // What bash sends for Ctrl+L, then the prompt.
      terminal.write('\x1b[H\x1b[2Juser@host:~\$ ');
      await tester.pump();
      expect(_render(tester).cursorOffset.dy, closeTo(0, 0.5));
    });

    testWidgets('a small drag that stops short of the bottom snaps back, so '
        'new output stays in view', (tester) async {
      _phone(tester);
      await tester.pumpWidget(_terminalApp(server));
      await tester.pump();
      final terminal = _terminal(tester);
      for (var i = 0; i < 200; i++) {
        terminal.write('line $i\r\n');
      }
      await tester.pump();
      final view = find.byType(TerminalView);
      final cell = _render(tester).cellSize as Size;
      // Less than a row back: a slip of the finger.
      await tester.dragFrom(
        tester.getCenter(view),
        Offset(0, cell.height / 3 + kDragSlopDefault),
      );
      await tester.pumpAndSettle();
      terminal.write('\x1b[H\x1b[2Juser@host:~\$ ');
      await tester.pump();
      expect(_render(tester).cursorOffset.dy, closeTo(0, 0.5));
      expect(find.byKey(const ValueKey('scroll-to-bottom')), findsNothing);
    });

    testWidgets('scrolled back, a button and typing both return to the '
        'newest output', (tester) async {
      _phone(tester);
      await tester.pumpWidget(_terminalApp(server));
      await tester.pump();
      final terminal = _terminal(tester);
      for (var i = 0; i < 200; i++) {
        terminal.write('line $i\r\n');
      }
      terminal.write(r'user@host:~$ ');
      await tester.pump();
      await tester.fling(find.byType(TerminalView), const Offset(0, 600), 3000);
      await tester.pumpAndSettle();
      final jump = find.byKey(const ValueKey('scroll-to-bottom'));
      expect(jump, findsOneWidget);
      await tester.tap(jump);
      await tester.pumpAndSettle();
      expect(jump, findsNothing);

      await tester.fling(find.byType(TerminalView), const Offset(0, 600), 3000);
      await tester.pumpAndSettle();
      expect(jump, findsOneWidget);
      await _openSoftKeyboard(tester);
      await _imeCommit(tester, 'l');
      await tester.pumpAndSettle();
      expect(jump, findsNothing);
    });
  });

  group('selection', () {
    testWidgets('long press selects a word and Copy copies plain text', (
      tester,
    ) async {
      final clipboard = _FakeClipboard(tester);
      await tester.pumpWidget(_terminalApp(server));
      await tester.pump();
      _terminal(tester).write('hello \x1b[31mworld\x1b[0m   \r\nsecond\r\n');
      await tester.pump();

      await tester.longPressAt(_cellCenter(tester, 8, 0));
      await tester.pump();

      expect(find.text('Copy'), findsOneWidget);
      expect(find.text('Select all'), findsOneWidget);
      expect(find.text('Paste'), findsOneWidget);
      expect(_handle('start'), findsOneWidget);
      expect(_handle('end'), findsOneWidget);

      await tester.tap(find.text('Copy'));
      await tester.pump();

      expect(clipboard.text, 'world');
      expect(find.text('Copied'), findsOneWidget);
      expect(find.text('Copy'), findsNothing);
    });

    testWidgets('dragging a handle extends the selection across lines', (
      tester,
    ) async {
      final clipboard = _FakeClipboard(tester);
      await tester.pumpWidget(_terminalApp(server));
      await tester.pump();
      _terminal(tester).write('hello world   \r\nsecond line\r\n');
      await tester.pump();

      await tester.longPressAt(_cellCenter(tester, 1, 0));
      await tester.pump();
      final cell = _render(tester).cellSize;
      // From the end of "hello" (column 5) to after "second" (column 6).
      await tester.drag(
        _handle('end'),
        Offset(cell.width, cell.height),
        touchSlopY: 0,
      );
      await tester.pump();

      await tester.tap(find.text('Copy'));
      await tester.pump();
      expect(clipboard.text, 'hello world\nsecond');
    });

    testWidgets('a selection works in the scrollback', (tester) async {
      final clipboard = _FakeClipboard(tester);
      await tester.pumpWidget(_terminalApp(server));
      await tester.pump();
      final terminal = _terminal(tester);
      terminal.write('scrollback\r\n');
      for (var i = 0; i < 200; i++) {
        terminal.write('line $i\r\n');
      }
      await tester.pump();
      expect(find.text('Copy'), findsNothing);

      // Scroll back to the top, then select there.
      await tester.fling(
        find.byType(TerminalView),
        const Offset(0, 20000),
        20000,
      );
      await tester.pumpAndSettle();
      await tester.longPressAt(_cellCenter(tester, 3, 0));
      await tester.pump();
      await tester.tap(find.text('Copy'));
      await tester.pump();

      expect(clipboard.text, 'scrollback');
    });

    testWidgets('Select all then Copy copies the whole buffer', (tester) async {
      final clipboard = _FakeClipboard(tester);
      await tester.pumpWidget(_terminalApp(server));
      await tester.pump();
      _terminal(tester).write('one  two\r\nthree\r\n');
      await tester.pump();

      await tester.longPressAt(_cellCenter(tester, 0, 1));
      await tester.pump();
      await tester.tap(find.text('Select all'));
      await tester.pump();
      await tester.tap(find.text('Copy'));
      await tester.pump();

      expect(clipboard.text, 'one  two\nthree');
    });

    testWidgets('a tap clears the selection', (tester) async {
      await tester.pumpWidget(_terminalApp(server));
      await tester.pump();
      _terminal(tester).write('hello world\r\n');
      await tester.pump();

      await tester.longPressAt(_cellCenter(tester, 1, 0));
      await tester.pump();
      expect(find.text('Copy'), findsOneWidget);

      await tester.tapAt(_cellCenter(tester, 3, 5));
      await tester.pump(const Duration(milliseconds: 300));
      expect(find.text('Copy'), findsNothing);
      expect(_handle('start'), findsNothing);
    });

    testWidgets('long press on empty space offers Paste', (tester) async {
      final clipboard = _FakeClipboard(tester)..text = 'echo hi\nls';
      final session = RecordingSession(server);
      await tester.pumpWidget(_terminalApp(server, session: session));
      await tester.pump();

      await tester.longPressAt(_cellCenter(tester, 10, 5));
      await tester.pump();
      expect(find.text('Copy'), findsNothing);
      expect(find.text('Paste'), findsOneWidget);
      session.writes.clear();

      await tester.tap(find.text('Paste'));
      await tester.pumpAndSettle();
      expect(find.text('Paste 2 lines?'), findsOneWidget);
      await tester.tap(find.widgetWithText(FilledButton, 'Paste'));
      await tester.pumpAndSettle();

      expect(session.written, 'echo hi\rls');
      expect(clipboard.text, 'echo hi\nls');
      expect(find.text('Paste'), findsNothing);
    });
  });
}

/// Paste is at the end of the key toolbar.
Future<void> _tapPasteKey(WidgetTester tester) =>
    _tapToolbarKey(tester, 'paste');

/// Scrolls the key toolbar to the key for [spec] and taps it.
Future<void> _tapToolbarKey(WidgetTester tester, String spec) async {
  final key = find.byKey(ValueKey('key-$spec'));
  await tester.scrollUntilVisible(
    key,
    200,
    scrollable: find.descendant(
      of: find.byKey(const ValueKey('key-toolbar')),
      matching: find.byType(Scrollable),
    ),
  );
  await tester.tap(key);
}

Future<void> _openSoftKeyboard(WidgetTester tester) async {
  await tester.pump();
  await tester.tap(find.byType(TerminalView));
  // Past xterm's double-tap window.
  await tester.pump(const Duration(milliseconds: 400));
  expect(tester.testTextInput.hasAnyClients, isTrue);
}

/// Commits [text] the way an IME does. TerminalView keeps two spaces in the
/// field so it can see deletions.
Future<void> _imeCommit(WidgetTester tester, String text) async {
  tester.testTextInput.updateEditingValue(
    TextEditingValue(
      text: '  $text',
      selection: TextSelection.collapsed(offset: 2 + text.length),
    ),
  );
  await tester.pump();
}

void _phone(WidgetTester tester) {
  tester.view.physicalSize = const Size(1080, 2340);
  tester.view.devicePixelRatio = 3;
  addTearDown(tester.view.reset);
}

Terminal _terminal(WidgetTester tester) {
  return tester.widget<TerminalView>(find.byType(TerminalView)).terminal;
}

String _screenText(WidgetTester tester) => _terminal(tester).buffer.getText();

dynamic _render(WidgetTester tester) {
  return tester
      .state<TerminalViewState>(find.byType(TerminalView))
      .renderTerminal;
}

Offset _cellCenter(WidgetTester tester, int column, int row) {
  final render = tester
      .state<TerminalViewState>(find.byType(TerminalView))
      .renderTerminal;
  final cell = render.cellSize;
  return render.localToGlobal(
    render.getOffset(CellOffset(column, row)) +
        Offset(cell.width / 2, cell.height / 2),
  );
}

Finder _handle(String end) {
  return find.byKey(ValueKey('terminal-selection-$end-handle'));
}

class _FakeClipboard {
  _FakeClipboard(WidgetTester tester) {
    final messenger = tester.binding.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(SystemChannels.platform, _handle);
    addTearDown(
      () => messenger.setMockMethodCallHandler(SystemChannels.platform, null),
    );
  }

  String? text;

  Future<Object?> _handle(MethodCall call) async {
    switch (call.method) {
      case 'Clipboard.setData':
        text = (call.arguments as Map)['text'] as String?;
      case 'Clipboard.getData':
        return text == null ? null : {'text': text};
    }
    return null;
  }
}

Widget _terminalApp(
  ServerConfig server, {
  List<int>? disconnects,
  bool pushed = false,
  SSHConnectionSession? session,
  Stream<SSHConnectionState>? states,
  List<Override> overrides = const [],
}) {
  final terminal = TerminalScreen(
    server: server,
    sessionId: 'session-1',
    autoConnect: false,
  );
  return ProviderScope(
    overrides: [
      ...overrides,
      sshConnectionServiceProvider.overrideWithValue(
        session == null
            ? SSHConnectionService(hostKeyVerifier: noKnownHosts())
            : SingleSessionService(session),
      ),
      sshSessionStateProvider.overrideWith(
        (ref, args) =>
            states ?? Stream.value(const SSHConnectionState.disconnected()),
      ),
      sshSessionControllerProvider.overrideWith((ref, args) {
        return _CountingController(
          ref: ref,
          sessionId: args.sessionId,
          server: args.server,
          disconnects: disconnects,
        );
      }),
    ],
    child: MaterialApp(
      home: pushed
          ? Builder(
              builder: (context) {
                return Scaffold(
                  body: TextButton(
                    onPressed: () {
                      Navigator.of(
                        context,
                      ).push(MaterialPageRoute<void>(builder: (_) => terminal));
                    },
                    child: const Text('Open terminal'),
                  ),
                );
              },
            )
          : terminal,
    ),
  );
}

class _CountingController extends SSHSessionController {
  _CountingController({
    required super.ref,
    required super.sessionId,
    required super.server,
    this.disconnects,
  });

  final List<int>? disconnects;

  @override
  Future<void> disconnect() async {
    if (disconnects != null) {
      disconnects![0] += 1;
    }
  }
}
