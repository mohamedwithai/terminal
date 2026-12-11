import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ssh_app/models/auth_type.dart';
import 'package:ssh_app/models/server_config.dart';
import 'package:ssh_app/providers/autocomplete_providers.dart';
import 'package:ssh_app/providers/sftp_providers.dart';
import 'package:ssh_app/providers/ssh_providers.dart';
import 'package:ssh_app/providers/terminal_providers.dart';
import 'package:ssh_app/screens/terminal_screen.dart';
import 'package:ssh_app/services/autocomplete/history.dart';
import 'package:ssh_app/services/ssh/ssh_connection_state.dart';
import 'package:xterm/xterm.dart';

import 'support/fake_remote_files.dart';
import 'support/fake_terminal_session.dart';

void main() {
  final server = ServerConfig.create(
    id: 'term-1',
    label: 'Build box',
    host: 'example.com',
    username: 'ada',
    authType: AuthType.password,
    now: DateTime.utc(2026, 5, 1),
  );

  late String? clipboard;

  /// A connected terminal with one open shell.
  Future<FakeShell> pumpTerminal(
    WidgetTester tester,
    RecordingSession session, {
    List<Override> overrides = const [],
  }) async {
    clipboard = null;
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      SystemChannels.platform,
      (call) async {
        if (call.method == 'Clipboard.setData') {
          clipboard = (call.arguments as Map)['text'] as String?;
        }
        if (call.method == 'Clipboard.getData') {
          return {'text': clipboard};
        }
        return null;
      },
    );
    addTearDown(
      () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        SystemChannels.platform,
        null,
      ),
    );
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          ...overrides,
          sshConnectionServiceProvider.overrideWithValue(
            SingleSessionService(session),
          ),
          sshSessionStateProvider.overrideWith(
            (ref, args) => Stream.value(const SSHConnectionState.connected()),
          ),
        ],
        child: MaterialApp(
          home: TerminalScreen(
            server: server,
            sessionId: 'session-1',
            autoConnect: false,
          ),
        ),
      ),
    );
    await tester.pump();
    await tester.pump();
    return session.shells.single;
  }

  Terminal terminalOf(WidgetTester tester) =>
      tester.widget<TerminalView>(find.byType(TerminalView)).terminal;

  Future<void> openMenu(WidgetTester tester, String item) async {
    await tester.tap(find.byTooltip('More'));
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(ListTile, item));
    await tester.pumpAndSettle();
  }

  testWidgets('OSC 52 from the server copies to the clipboard', (tester) async {
    final session = RecordingSession(server)..connected = true;
    final shell = await pumpTerminal(tester, session);
    shell.emit('\x1b]52;c;${base64.encode(utf8.encode('from vim'))}\x07');
    await tester.pump();
    await tester.pump();
    expect(clipboard, 'from vim');
    expect(find.text('The server copied 8 characters'), findsOneWidget);
  });

  testWidgets('tapping a link offers to open or copy it', (tester) async {
    final opened = <Uri>[];
    final session = RecordingSession(server)..connected = true;
    final shell = await pumpTerminal(
      tester,
      session,
      overrides: [
        openUrlProvider.overrideWithValue((uri) async {
          opened.add(uri);
          return true;
        }),
      ],
    );
    shell.emit('see https://example.com/docs now\r\n');
    await tester.pump();

    final view = tester.state<TerminalViewState>(find.byType(TerminalView));
    final cell = view.renderTerminal.cellSize;
    final origin = tester.getTopLeft(find.byType(TerminalView));
    // Column 8 of the first row is inside the link.
    await tester.tapAt(origin + Offset(cell.width * 8.5, cell.height * 0.5));
    await tester.pumpAndSettle();
    expect(find.text('https://example.com/docs'), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('link-open')));
    await tester.pumpAndSettle();
    expect(opened, [Uri.parse('https://example.com/docs')]);

    await tester.tapAt(origin + Offset(cell.width * 8.5, cell.height * 0.5));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('link-copy')));
    await tester.pumpAndSettle();
    expect(clipboard, 'https://example.com/docs');

    // Plain text is not a link.
    await tester.tapAt(origin + Offset(cell.width * 1.5, cell.height * 0.5));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('link-open')), findsNothing);
    // Let the snackbar and the double-tap timer run out.
    await tester.pump(const Duration(seconds: 5));
  });

  testWidgets('find counts matches and steps through them', (tester) async {
    final session = RecordingSession(server)..connected = true;
    final shell = await pumpTerminal(tester, session);
    shell.emit('Error: one\r\nfine\r\nanother error\r\n\$ ');
    await tester.pump();

    await openMenu(tester, 'Find in output');
    expect(find.byKey(const ValueKey('find-bar')), findsOneWidget);
    await tester.enterText(find.byKey(const ValueKey('find-field')), 'error');
    await tester.pump();
    // The newest match is selected first.
    expect(find.text('2 of 2'), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('find-previous')));
    await tester.pump();
    expect(find.text('1 of 2'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('find-previous')));
    await tester.pump();
    expect(find.text('2 of 2'), findsOneWidget);

    await tester.enterText(find.byKey(const ValueKey('find-field')), 'zzz');
    await tester.pump();
    expect(find.text('No matches'), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('find-close')));
    await tester.pump();
    expect(find.byKey(const ValueKey('find-bar')), findsNothing);
    // Nothing typed in the search reached the shell.
    expect(session.written, isNot(contains('error')));
  });

  testWidgets('Ctrl+Shift+F opens find from a hardware keyboard', (
    tester,
  ) async {
    final session = RecordingSession(server)..connected = true;
    await pumpTerminal(tester, session);
    await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
    await tester.sendKeyEvent(LogicalKeyboardKey.keyF);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    await tester.pump();
    expect(find.byKey(const ValueKey('find-bar')), findsOneWidget);
  });

  testWidgets('Copy all output puts the whole buffer on the clipboard', (
    tester,
  ) async {
    final session = RecordingSession(server)..connected = true;
    final shell = await pumpTerminal(tester, session);
    shell.emit('line one\r\nline two\r\n\$ ');
    await tester.pump();
    await openMenu(tester, 'Copy all output');
    expect(clipboard, 'line one\nline two\n\$');
  });

  testWidgets('Upload file pastes the uploaded paths, never replacing a file', (
    tester,
  ) async {
    final files = FakeRemoteFiles()
      ..addFile('/home/ada/my photo.png', [1, 2, 3]);
    final opener = FakeSftpOpener(files);
    final session = RecordingSession(server)..connected = true;
    await pumpTerminal(
      tester,
      session,
      overrides: [
        sftpOpenerProvider.overrideWithValue(opener.call),
        uploadPickerProvider.overrideWithValue(
          () async => [
            UploadFile(
              name: 'my photo.png',
              length: 4,
              open: () => Stream.value(Uint8List.fromList([9, 9, 9, 9])),
            ),
          ],
        ),
      ],
    );

    await openMenu(tester, 'Upload file and paste path');
    await tester.pumpAndSettle();
    expect(opener.opened.single.reused, isTrue);
    expect(files.calls, contains('upload /home/ada/my photo-1.png'));
    expect(opener.released, 1);
    expect(session.written, contains("'/home/ada/my photo-1.png' "));
  });

  testWidgets('Upload falls back to /tmp when the folder is not writable', (
    tester,
  ) async {
    final files = FakeRemoteFiles()
      ..addFolder('/home/ada')
      ..addFolder('/tmp')
      ..failures['/home/ada'] = 'Permission denied.';
    final opener = FakeSftpOpener(files);
    final session = RecordingSession(server)..connected = true;
    await pumpTerminal(
      tester,
      session,
      overrides: [
        sftpOpenerProvider.overrideWithValue(opener.call),
        uploadPickerProvider.overrideWithValue(
          () async => [
            UploadFile(
              name: 'a.txt',
              length: 1,
              open: () => Stream.value(Uint8List.fromList([1])),
            ),
          ],
        ),
      ],
    );

    await openMenu(tester, 'Upload file and paste path');
    await tester.pumpAndSettle();
    expect(files.calls, contains('upload /tmp/a.txt'));
    expect(session.written, contains('/tmp/a.txt '));
    expect(find.textContaining('cannot write to /home/ada'), findsOneWidget);
  });

  testWidgets('Command history puts a command at the prompt without Enter', (
    tester,
  ) async {
    final history = CommandHistory(MemoryHistoryStore());
    await history.record(server.id, 'ls -la');
    await history.record(server.id, 'df -h');
    final session = RecordingSession(server)..connected = true;
    await pumpTerminal(
      tester,
      session,
      overrides: [commandHistoryProvider.overrideWithValue(history)],
    );
    await openMenu(tester, 'Command history');
    expect(find.text('ls -la'), findsOneWidget);
    await tester.tap(find.text('df -h'));
    await tester.pumpAndSettle();
    expect(session.written, contains('df -h'));
    expect(session.written, isNot(contains('df -h\r')));
  });

  testWidgets('the server sign-in banner is printed once', (tester) async {
    final session = RecordingSession(server)
      ..connected = true
      ..banner = 'Authorized use only';
    await pumpTerminal(tester, session);
    expect(
      terminalOf(tester).buffer.getText(),
      contains('Authorized use only'),
    );
  });
}
