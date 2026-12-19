import 'dart:async';
import 'dart:convert';

import 'package:dartssh2/dartssh2.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:ssh_app/models/app_settings.dart';
import 'package:ssh_app/models/keyboard_layout.dart';
import 'package:ssh_app/models/server_config.dart';
import 'package:ssh_app/providers/app_lock_providers.dart';
import 'package:ssh_app/providers/autocomplete_providers.dart';
import 'package:ssh_app/providers/forward_providers.dart';
import 'package:ssh_app/providers/keyboard_providers.dart';
import 'package:ssh_app/providers/preferences_providers.dart';
import 'package:ssh_app/providers/session_tabs_providers.dart';
import 'package:ssh_app/providers/snippet_providers.dart';
import 'package:ssh_app/providers/sftp_providers.dart';
import 'package:ssh_app/providers/ssh_providers.dart';
import 'package:ssh_app/providers/terminal_providers.dart';
import 'package:ssh_app/providers/vault_providers.dart';
import 'package:ssh_app/screens/pty_resize.dart';
import 'package:ssh_app/screens/terminal_fit.dart';
import 'package:ssh_app/models/snippet.dart';
import 'package:ssh_app/screens/forward/port_forwarding_sheet.dart';
import 'package:ssh_app/screens/files/sftp_browser_screen.dart';
import 'package:ssh_app/screens/server_form_screen.dart';
import 'package:ssh_app/screens/snippets/run_sheet.dart';
import 'package:ssh_app/screens/snippets/snippet_picker_sheet.dart';
import 'package:ssh_app/services/autocomplete/completion_engine.dart';
import 'package:ssh_app/services/autocomplete/directory_lister.dart';
import 'package:ssh_app/services/autocomplete/shell_integration.dart';
import 'package:ssh_app/services/snippets/snippet_runner.dart';
import 'package:ssh_app/screens/settings_screen.dart';
import 'package:ssh_app/screens/terminal/ai_command_sheet.dart';
import 'package:ssh_app/screens/terminal/autocomplete_controller.dart';
import 'package:ssh_app/screens/terminal/connection_card.dart';
import 'package:ssh_app/screens/terminal/connection_log_view.dart';
import 'package:ssh_app/screens/terminal/host_key_sheet.dart';
import 'package:ssh_app/screens/terminal/session_tab_bar.dart';
import 'package:ssh_app/screens/terminal/suggestion_panel.dart';
import 'package:ssh_app/screens/terminal/suggestion_popup.dart';
import 'package:ssh_app/screens/terminal_input.dart';
import 'package:ssh_app/screens/keyboard/customize_keyboard_screen.dart';
import 'package:ssh_app/screens/terminal/find_bar.dart';
import 'package:ssh_app/screens/terminal/history_sheet.dart';
import 'package:ssh_app/screens/terminal/terminal_keys.dart';
import 'package:ssh_app/screens/terminal/terminal_text.dart';
import 'package:ssh_app/screens/terminal_paste.dart';
import 'package:ssh_app/screens/terminal_selection.dart';
import 'package:ssh_app/services/sftp/local_temp_file.dart';
import 'package:ssh_app/services/sftp/remote_file_system.dart';
import 'package:ssh_app/services/sftp/sftp_opener.dart';
import 'package:ssh_app/services/ssh/ssh_connection_session.dart';
import 'package:ssh_app/services/ssh/ssh_connection_state.dart';
import 'package:ssh_app/services/ssh/ssh_errors.dart';
import 'package:ssh_app/theme/tokens.dart';
import 'package:uuid/uuid.dart';
import 'package:xterm/xterm.dart';

/// Written before the first output of the shell that replaces a lost one.
const reconnectedBanner = '--- reconnected, new shell ---';

/// Turns off what the lost shell's program may have switched on: the
/// alternate screen, a hidden cursor, mouse reporting, bracketed paste,
/// application cursor and keypad keys, and colors.
const _resetModes =
    '\x1b[?1049l\x1b[?25h\x1b[?1000l\x1b[?1002l\x1b[?1003l\x1b[?1006l'
    '\x1b[?2004l\x1b[?1l\x1b>\x1b[0m';

/// Connects to [server] and runs its shell.
///
/// While connecting, a card over the terminal shows the steps; an unknown
/// host key is confirmed in a bottom sheet first.
class TerminalScreen extends ConsumerStatefulWidget {
  const TerminalScreen({
    super.key,
    required this.server,
    this.sessionId,
    this.autoConnect = true,
    this.tabId,
    this.active = true,
    this.tabsBar,
    this.onBack,
    this.onClose,
  });

  final ServerConfig server;

  /// The tab this pane belongs to, which it reports its status to.
  final String? tabId;

  /// Whether this pane is the one on screen. The others stay mounted, so
  /// they keep their buffers, but do not take the keyboard.
  final bool active;

  /// The row of session tabs, shown under the bar.
  final Widget? tabsBar;

  /// Back goes here (to the host list) and leaves the session open. Without
  /// it, Back asks to disconnect and closes the screen.
  final VoidCallback? onBack;

  /// Called when the session has been closed, to remove its tab. Without
  /// it the screen is popped.
  final VoidCallback? onClose;

  /// Fixed session ID for tests. A new one is generated when null.
  final String? sessionId;

  /// Starts connecting when the screen opens. Tests that drive the
  /// connection state themselves turn it off.
  final bool autoConnect;

  @override
  ConsumerState<TerminalScreen> createState() => _TerminalScreenState();
}

class _TerminalScreenState extends ConsumerState<TerminalScreen> {
  final _modifiers = TerminalModifiers();
  late final ModifierTerminal _terminal = ModifierTerminal(
    modifiers: _modifiers,
    maxLines: 10000,
  );
  final _terminalController = TerminalController();
  final _scrollController = ScrollController();
  final _terminalViewKey = GlobalKey<TerminalViewState>();
  late final _ptySize = PtyResizeDebouncer(send: _sendPtySize);
  final FocusNode _focusNode = FocusNode();

  /// Runs snippets in this terminal's shell and hides their exit-code
  /// markers from what the terminal shows.
  late final _runner = SnippetRunner(
    write: (text) => _session?.writeShell(utf8.encode(text)),
  );

  late final AutocompleteController _auto;

  /// The snippet running now, for the banner above the key bar.
  ({String name, int step, int total})? _running;

  /// Columns and rows, shown for a moment after the size changes.
  final _gridSize = ValueNotifier<(int, int)>((80, 24));
  var _showGridSize = false;
  Timer? _gridSizeTimer;

  /// The keys panel is shown in place of the soft keyboard.
  var _keysPanel = false;

  /// The search bar is open, with its matches and the selected one.
  var _findOpen = false;
  var _findQuery = '';
  List<FindMatch> _findMatches = const [];
  var _findIndex = -1;
  final List<TerminalHighlight> _findHighlights = [];

  /// The server's sign-in banner was printed (once per screen).
  var _bannerShown = false;

  /// An upload from "Upload file" is running.
  var _uploading = false;

  /// The view is scrolled back from the newest output.
  var _scrolledBack = false;

  late ServerConfig _server = widget.server;
  late String _sessionId = widget.sessionId ?? const Uuid().v4();

  SSHSession? _shell;
  StreamSubscription<String>? _outputSub;

  /// Font size while a pinch is in progress; otherwise the saved size.
  double? _pinchFontSize;
  var _pinchBase = 14.0;
  var _pinchStart = 0.0;
  final Map<int, Offset> _pointers = {};
  var _opening = false;
  var _confirmingLeave = false;

  /// A connection attempt was started from this screen.
  var _attempted = false;

  /// The session reached "connected" at least once.
  var _wasConnected = false;

  /// Failure that did not come through the state stream.
  String? _startError;

  /// The shell did not open after sign-in.
  String? _shellError;
  HostKeyChallenge? _shownChallenge;

  /// The connection dropped; the next shell is announced as a new one.
  var _connectionLost = false;

  /// The shell ended on its own (the user typed `exit`), so no new one is
  /// opened.
  var _shellExited = false;

  ({String sessionId, ServerConfig server}) get _args =>
      (sessionId: _sessionId, server: _server);

  SSHConnectionSession? get _session =>
      ref.read(sshConnectionServiceProvider).getSession(_sessionId);

  @override
  void initState() {
    super.initState();
    final lister = RemoteDirectoryLister(
      exec: (command) async {
        final session = _session;
        if (session == null || !session.isConnected) {
          throw StateError('Not connected.');
        }
        return session.execute(command);
      },
    );
    final history = ref.read(commandHistoryProvider);
    _auto = AutocompleteController(
      terminal: _terminal,
      hostId: widget.server.id,
      history: history,
      engine: CompletionEngine(
        history: () => history.entries(widget.server.id),
        snippets: () => ref.read(snippetListProvider).asData?.value ?? const [],
        listDirectory: lister.list,
      ),
      sources: () {
        final settings = ref.read(appSettingsProvider);
        return CompletionSources(
          paths: settings.completePaths,
          history: settings.completeHistory,
          snippets: settings.completeSnippets,
          common: settings.completeCommon,
        );
      },
      enabled: () => ref.read(appSettingsProvider).autocomplete,
      send: (text) => _terminal.onOutput?.call(text),
    );
    _terminal.onOutput = (data) {
      _auto.onInput(data);
      _sendToShell(data);
      // Typing always brings the newest output back into view.
      _jumpToBottom();
    };
    _terminal.onPrivateOSC = _onOsc;
    _terminal.addListener(_auto.onTerminalChanged);
    _terminal.onResize = _onTerminalResize;
    _modifiers.addListener(_onModifiersChanged);
    _scrollController.addListener(_onScroll);
    _focusNode.addListener(_onFocusChanged);
    HardwareKeyboard.instance.addHandler(_onHardwareKey);
    if (widget.autoConnect && !kIsWeb) {
      WidgetsBinding.instance.addPostFrameCallback((_) => _connect());
    }
  }

  @override
  void dispose() {
    HardwareKeyboard.instance.removeHandler(_onHardwareKey);
    // A snippet still running is abandoned with the screen.
    _runner.cancel();
    _terminal.removeListener(_auto.onTerminalChanged);
    _auto.dispose();
    _ptySize.dispose();
    _gridSize.dispose();
    _gridSizeTimer?.cancel();
    _scrollController.removeListener(_onScroll);
    _focusNode.removeListener(_onFocusChanged);
    _modifiers.removeListener(_onModifiersChanged);
    _modifiers.dispose();
    _outputSub?.cancel();
    _shell?.close();
    _clearFindHighlights();
    _terminalController.dispose();
    _scrollController.dispose();
    _focusNode.dispose();
    super.dispose();
  }

  void _onModifiersChanged() {
    if (mounted) {
      setState(() {});
    }
  }

  Future<void> _connect() async {
    if (!mounted) {
      return;
    }
    setState(() {
      _attempted = true;
      _startError = null;
      _shellError = null;
      _shellExited = false;
      _shownChallenge = null;
    });
    try {
      await ref.read(sshSessionControllerProvider(_args)).connect();
    } on SSHConnectionException {
      // Shown through the state stream and the connection log.
    } catch (error) {
      if (mounted) {
        setState(() => _startError = '$error');
      }
    }
  }

  void _sendToShell(String data) {
    _session?.writeShell(utf8.encode(data));
  }

  double get _cellHeight {
    final view = _terminalViewKey.currentState;
    if (view == null || !view.mounted || !view.renderTerminal.hasSize) {
      return 16;
    }
    return view.renderTerminal.cellSize.height;
  }

  /// Scrolls to the newest output.
  ///
  /// xterm follows new output only while the view is exactly at the bottom,
  /// so a tiny accidental drag used to leave it a few pixels short: new
  /// output (and the prompt after Ctrl+L) then landed below the old lines
  /// instead of at the top.
  void _jumpToBottom() {
    if (!_scrollController.hasClients) return;
    final position = _scrollController.position;
    if (position.pixels != position.maxScrollExtent) {
      position.jumpTo(position.maxScrollExtent);
    }
  }

  void _onScroll() {
    if (!_scrollController.hasClients) return;
    final position = _scrollController.position;
    final back = position.maxScrollExtent - position.pixels > _cellHeight;
    if (back != _scrolledBack && mounted) {
      setState(() => _scrolledBack = back);
    }
  }

  /// A scroll that stops less than a row from the bottom snaps to it, so the
  /// view keeps following new output.
  bool _onScrollEnd(ScrollEndNotification notification) {
    if (!_scrollController.hasClients) return false;
    final position = _scrollController.position;
    final gap = position.maxScrollExtent - position.pixels;
    if (gap > 0 && gap < _cellHeight) {
      SchedulerBinding.instance.addPostFrameCallback((_) {
        if (mounted) _jumpToBottom();
      });
    }
    return false;
  }

  void _onFocusChanged() {
    // Tapping the terminal brings the keyboard back in place of the panel.
    if (_focusNode.hasFocus && _keysPanel && mounted) {
      setState(() => _keysPanel = false);
    }
  }

  void _toggleKeysPanel() {
    if (_keysPanel) {
      setState(() => _keysPanel = false);
      _focusNode.requestFocus();
      return;
    }
    _focusNode.unfocus();
    setState(() => _keysPanel = true);
  }

  /// Gives the keyboard focus back after an on-screen key, unless the keys
  /// panel is standing in for the keyboard.
  void _refocus() {
    if (!_keysPanel) {
      _focusNode.requestFocus();
    }
  }

  /// Runs a key from the toolbar or the keys panel.
  void _onKeyDef(KeyDef key) {
    final KeyAction action;
    try {
      action = key.action;
    } on KeySpecException {
      return;
    }
    switch (action) {
      case ModifierAction(ctrl: true):
        _modifiers.toggleCtrl();
      case ModifierAction(ctrl: false):
        _modifiers.toggleAlt();
      case PasteAction():
        unawaited(_pasteClipboard());
      case SnippetsAction():
        unawaited(_openSnippets());
      case UploadAction():
        unawaited(_uploadAndPaste());
      case HistoryAction():
        unawaited(_showHistory());
      case TextAction(:final text):
        _terminal.textInput(text);
        _refocus();
      case StrokesAction(:final strokes):
        for (final stroke in strokes) {
          _sendStroke(stroke);
        }
        _refocus();
    }
  }

  void _sendStroke(KeyStroke stroke) {
    final key = stroke.key;
    if (key != null) {
      if (key == TerminalKey.arrowRight &&
          !stroke.ctrl &&
          !stroke.alt &&
          !stroke.shift &&
          _auto.acceptGhost()) {
        return;
      }
      _terminal.keyInput(
        key,
        ctrl: stroke.ctrl,
        alt: stroke.alt,
        shift: stroke.shift,
      );
      return;
    }
    var char = stroke.char!;
    if (stroke.shift) char = char.toUpperCase();
    _terminal.textInput(
      applyModifiers(char, ctrl: stroke.ctrl, alt: stroke.alt),
    );
  }

  /// Asks the AI helper for a command and types it at the prompt, without
  /// Enter: the user reads it and runs it.
  Future<void> _askAi() async {
    final command = await showAiCommandSheet(context);
    if (!mounted || command == null || command.isEmpty) return;
    // As a paste: an armed CTRL does not change it, and a program that
    // asked for bracketed paste gets it marked as such.
    _terminal.paste(command);
    _refocus();
  }

  Future<void> _customizeKeys() async {
    await Navigator.of(context).push(
      MaterialPageRoute<void>(builder: (_) => const CustomizeKeyboardScreen()),
    );
  }

  /// Called by xterm during layout whenever the view's size in cells changes:
  /// the soft keyboard showing or hiding, rotation, or a pinch-zoom.
  void _onTerminalResize(int columns, int rows, int cellWidth, int cellHeight) {
    // xterm reports the size of one cell; the PTY wants the whole window's.
    _ptySize.resize((
      columns: columns,
      rows: rows,
      pixelWidth: columns * cellWidth,
      pixelHeight: rows * cellHeight,
    ));
    // Widgets cannot change during layout; the size shows after the frame.
    SchedulerBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      final changed = _gridSize.value != (columns, rows);
      _gridSize.value = (columns, rows);
      if (changed && _shell != null) {
        _gridSizeTimer?.cancel();
        setState(() => _showGridSize = true);
        _gridSizeTimer = Timer(const Duration(milliseconds: 1200), () {
          if (mounted) setState(() => _showGridSize = false);
        });
      }
    });
  }

  void _sendPtySize(PtySize size) {
    _session?.resizeShell(
      size.columns,
      size.rows,
      size.pixelWidth,
      size.pixelHeight,
    );
  }

  void _reportStatus(SSHConnectionState? state) {
    final id = widget.tabId;
    if (id == null) return;
    ref
        .read(sessionTabsProvider.notifier)
        .setStatus(id, tabStatusFor(state, attempted: _attempted));
  }

  @override
  void didUpdateWidget(TerminalScreen oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.active != widget.active) {
      if (widget.active) {
        _focusNode.requestFocus();
      } else {
        _focusNode.unfocus();
      }
    }
  }

  void _onConnectionState(SSHConnectionState? state) {
    _reportStatus(state);
    switch (state?.status) {
      case SSHConnectionStatus.awaitingHostKeyConfirmation:
        final challenge = state?.challenge;
        if (challenge != null) {
          _showHostKey(challenge);
        }
      case SSHConnectionStatus.connected:
        _wasConnected = true;
        _recordConnected();
        _ensureShell();
        // The host's enabled forwards run over this session; after a
        // reconnect they move to its new client.
        unawaited(
          ref
              .read(portForwardsProvider.notifier)
              .attachSession(_server, _sessionId),
        );
      case SSHConnectionStatus.reconnecting when !_connectionLost:
        _connectionLost = true;
        // The old shell went with the connection.
        _outputSub?.cancel();
        _outputSub = null;
        _shell = null;
      default:
        break;
    }
  }

  void _showHostKey(HostKeyChallenge challenge) {
    if (identical(_shownChallenge, challenge) || challenge.isCompleted) {
      return;
    }
    _shownChallenge = challenge;
    unawaited(showHostKeySheet(context, challenge));
  }

  void _recordConnected() {
    final at = ref.read(clockProvider)();
    unawaited(() async {
      try {
        await ref
            .read(serverListProvider.notifier)
            .recordConnected(_server.id, at);
      } catch (error) {
        debugPrint('Could not record the connection time: $error');
      }
    }());
  }

  Future<void> _ensureShell() async {
    if (_opening || _shell != null || _shellExited || _shellError != null) {
      return;
    }
    final session = _session;
    if (session == null || !session.isConnected) {
      return;
    }
    setState(() => _opening = true);
    try {
      final columns = _terminal.viewWidth > 0 ? _terminal.viewWidth : 80;
      final rows = _terminal.viewHeight > 0 ? _terminal.viewHeight : 24;
      final shell = await session.openShell(columns: columns, rows: rows);
      if (!mounted) {
        shell.close();
        return;
      }
      await _outputSub?.cancel();
      _shell = shell;
      _auto.reset();
      // The view may have changed size while the shell was opening.
      _ptySize.opened(columns, rows);
      if (_connectionLost) {
        _connectionLost = false;
        _terminal.write('$_resetModes\r\n$reconnectedBanner\r\n');
      }
      final banner = session.banner;
      if (!_bannerShown && banner != null) {
        _bannerShown = true;
        // Dim, so it reads as the server's notice rather than output.
        final lines = banner.replaceAll('\r\n', '\n').replaceAll('\n', '\r\n');
        _terminal.write('\x1b[2m$lines\x1b[0m\r\n');
      }
      _outputSub = shell.stdout
          .map<List<int>>((chunk) => chunk)
          .transform(const Utf8Decoder(allowMalformed: true))
          .listen((text) => _terminal.write(_runner.feed(text)));
      unawaited(shell.done.then((_) => _onShellDone(shell)));
      unawaited(_runOnConnectSnippets());
    } catch (error) {
      if (mounted) {
        _shellError = '$error';
      }
    } finally {
      if (mounted) {
        setState(() => _opening = false);
      }
    }
  }

  void _onShellDone(SSHSession shell) {
    if (!mounted || !identical(_shell, shell)) {
      return;
    }
    _shell = null;
    final client = _session?.client;
    if (client == null || client.isClosed) {
      // The connection dropped; a reconnect brings a new shell.
      return;
    }
    setState(() => _shellExited = true);
    _terminal.write('\r\n[session closed]\r\n');
  }

  Future<void> _retry() async {
    final state = ref.read(sshSessionStateProvider(_args)).asData?.value;
    if (state?.isConnected == true && _shellError != null) {
      setState(() => _shellError = null);
      await _ensureShell();
      return;
    }
    await _refreshServer();
    await _connect();
  }

  /// Picks up edits to the host. A changed address needs a new session,
  /// since a session keeps the server it was made for.
  Future<void> _refreshServer() async {
    ServerConfig? latest;
    try {
      latest = await ref.read(vaultServiceProvider).getServer(_server.id);
    } catch (error) {
      debugPrint('Could not reload the host: $error');
    }
    if (!mounted || latest == null || latest == _server) {
      return;
    }
    final updated = latest;
    setState(() {
      _server = updated;
      _sessionId = const Uuid().v4();
    });
  }

  Future<void> _editHost() async {
    await Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => ServerFormScreen(server: _server),
      ),
    );
    await _refreshServer();
  }

  void _showDetails() {
    unawaited(
      showConnectionLogSheet(
        context,
        (_) => Consumer(
          builder: (context, ref, _) => ConnectionLogView(
            entries:
                ref.watch(sshSessionLogProvider(_args)).asData?.value ??
                const [],
          ),
        ),
      ),
    );
  }

  /// Offers to add the shell integration script to the server's rc file.
  Future<void> _installShellIntegration() async {
    if (_shell == null || _terminal.isUsingAltBuffer) {
      _snackbar('Open a shell prompt first.');
      return;
    }
    final install = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('Install shell integration?'),
        content: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                _auto.marks.active
                    ? 'It is already working on this server.'
                    : 'This adds a few lines to ~/.bashrc or ~/.zshrc on the '
                          'server so the app knows where you type and which '
                          'folder you are in. Suggestions work without it, '
                          'but better with it. It runs in the shell below, '
                          'where you can see it.',
              ),
              const SizedBox(height: 12),
              Container(
                padding: const EdgeInsets.all(10),
                decoration: BoxDecoration(
                  color: AppColors.terminalBackground,
                  borderRadius: BorderRadius.circular(AppRadii.key),
                ),
                child: Text(
                  shellIntegrationScript.trim(),
                  style: const TextStyle(
                    fontFamily: AppFonts.mono,
                    fontSize: 10.5,
                  ),
                ),
              ),
            ],
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(dialogContext).pop(true),
            child: Text(_auto.marks.active ? 'Add again' : 'Install'),
          ),
        ],
      ),
    );
    if (install == true && mounted && _shell != null) {
      _terminal.onOutput?.call('${shellIntegrationInstallCommand()}\r');
    }
  }

  /// Opens the snippet list and runs the one picked in this terminal.
  Future<void> _openSnippets() async {
    final snippet = await showSnippetPicker(context);
    if (snippet != null && mounted) {
      await _runSnippet(snippet);
    }
  }

  /// Runs [snippet] in this terminal. Asks for its variables and shows the
  /// commands first when it has variables or asks first.
  ///
  /// With [automatic] (a snippet set to run on connect) nobody is there to
  /// type values, so a snippet with variables is not run; the user is told.
  Future<void> _runSnippet(Snippet snippet, {bool automatic = false}) async {
    if (_running != null) {
      _snackbar('A snippet is already running. Stop it first.');
      return;
    }
    if (_shell == null) {
      _snackbar('Connect first, then run the snippet.');
      return;
    }
    var values = <String, String>{};
    if (snippet.allVariables.isNotEmpty) {
      if (automatic) {
        _snackbar('"${snippet.name}" needs values. Run it from Snippets.');
        return;
      }
    }
    if (snippet.allVariables.isNotEmpty || snippet.askFirst) {
      final request = await showRunSheet(context, snippet: snippet);
      if (request == null || !mounted) {
        return;
      }
      values = request.values;
    }
    final List<({String command, WaitRule wait, int timeoutSeconds})> resolved;
    try {
      resolved = snippet.resolvedSteps(values);
    } on FormatException catch (error) {
      _snackbar(error.message);
      return;
    }
    final steps = [
      for (final step in resolved)
        RunStep(
          command: step.command,
          wait: step.wait,
          timeout: Duration(seconds: step.timeoutSeconds),
        ),
    ];
    setState(
      () => _running = (name: snippet.name, step: 1, total: steps.length),
    );
    final result = await _runner.run(
      steps,
      stopOnFailure: snippet.stopOnFailure,
      onStep: (index, status) {
        if (mounted && status == StepStatus.running) {
          setState(
            () => _running = (
              name: snippet.name,
              step: index + 1,
              total: steps.length,
            ),
          );
        }
      },
    );
    if (!mounted) {
      return;
    }
    setState(() => _running = null);
    if (result.status == RunStatus.failed) {
      final failedAt = result.steps.indexWhere(
        (s) => s == StepStatus.failed || s == StepStatus.timedOut,
      );
      _snackbar(
        '"${snippet.name}" failed at step ${failedAt + 1}'
        '${result.steps[failedAt] == StepStatus.timedOut ? ' (timed out)' : ''}.',
      );
    }
  }

  /// Runs the snippets set to run on connect for this host, one after the
  /// other, each time a shell opens.
  Future<void> _runOnConnectSnippets() async {
    try {
      final snippets = await ref.read(snippetListProvider.future);
      for (final snippet in snippets) {
        if (!mounted || _shell == null) return;
        if (snippet.runOnConnect.contains(_server.id)) {
          await _runSnippet(snippet, automatic: true);
        }
      }
    } catch (error) {
      debugPrint('Could not run the on-connect snippets: $error');
    }
  }

  /// OSC 52 puts text on this phone's clipboard (tmux, vim over SSH); every
  /// other private OSC goes to autocomplete (prompt marks, cwd).
  void _onOsc(String code, List<String> args) {
    final copied = decodeOsc52(code, args);
    if (copied != null) {
      unawaited(Clipboard.setData(ClipboardData(text: copied)));
      _snackbar('The server copied ${copied.length} characters');
      return;
    }
    _auto.handleOsc(code, args);
  }

  /// Where the one finger on the terminal went down, to tell a tap from a
  /// drag or a long press. xterm 4.0.0 never calls TerminalView.onTapUp.
  Offset? _tapDownAt;
  DateTime? _tapDownTime;

  void _onTapPointerDown(PointerDownEvent event) {
    _tapDownAt = _pointers.length == 1 ? event.position : null;
    _tapDownTime = DateTime.now();
  }

  void _onTapPointerUp(PointerUpEvent event) {
    final start = _tapDownAt;
    final time = _tapDownTime;
    _tapDownAt = null;
    if (start == null ||
        time == null ||
        (event.position - start).distance > 12 ||
        DateTime.now().difference(time) > const Duration(milliseconds: 400) ||
        _terminalController.selection != null) {
      return;
    }
    final view = _terminalViewKey.currentState;
    if (view == null || !view.mounted) {
      return;
    }
    final render = view.renderTerminal;
    _onTerminalTap(render.getCellOffset(render.globalToLocal(event.position)));
  }

  /// A tap on a link offers to open or copy it.
  void _onTerminalTap(CellOffset offset) {
    final buffer = _terminal.buffer;
    if (offset.y < 0 || offset.y >= buffer.lines.length) {
      return;
    }
    final line = logicalLine(buffer, offset.y);
    final link = linkAt(line.text, line.offset + offset.x);
    if (link != null) {
      unawaited(_showLink(link.url));
    }
  }

  Future<void> _showLink(String url) async {
    final choice = await showModalBottomSheet<String>(
      context: context,
      useSafeArea: true,
      builder: (context) => Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(20, 16, 20, 8),
            child: Text(
              url,
              key: const ValueKey('link-url'),
              style: const TextStyle(fontFamily: AppFonts.mono),
            ),
          ),
          ListTile(
            key: const ValueKey('link-open'),
            leading: const Icon(Icons.open_in_new),
            title: const Text('Open link'),
            onTap: () => Navigator.of(context).pop('open'),
          ),
          ListTile(
            key: const ValueKey('link-copy'),
            leading: const Icon(Icons.copy),
            title: const Text('Copy link'),
            onTap: () => Navigator.of(context).pop('copy'),
          ),
          const SizedBox(height: 8),
        ],
      ),
    );
    if (!mounted || choice == null) {
      return;
    }
    if (choice == 'copy') {
      await Clipboard.setData(ClipboardData(text: url));
      _snackbar('Link copied');
      return;
    }
    final uri = Uri.tryParse(url);
    final opened = uri != null && await ref.read(openUrlProvider)(uri);
    if (!opened) {
      _snackbar('Could not open the link');
    }
  }

  void _openFind() {
    setState(() => _findOpen = true);
  }

  void _closeFind() {
    _clearFindHighlights();
    setState(() {
      _findOpen = false;
      _findQuery = '';
      _findMatches = const [];
      _findIndex = -1;
    });
    _refocus();
  }

  void _clearFindHighlights() {
    for (final highlight in _findHighlights) {
      highlight.dispose();
    }
    _findHighlights.clear();
  }

  /// Most matches highlighted at once; counting goes on past it.
  static const _maxFindHighlights = 300;

  void _runFind(String query) {
    final matches = findInBuffer(_terminal.buffer, query);
    setState(() {
      _findQuery = query;
      _findMatches = matches;
      // Start from the newest match, nearest the prompt.
      _findIndex = matches.isEmpty ? -1 : matches.length - 1;
    });
    _paintFind();
  }

  void _stepFind(int delta) {
    if (_findMatches.isEmpty) {
      return;
    }
    // The output may have changed since the search ran.
    final matches = findInBuffer(_terminal.buffer, _findQuery);
    setState(() {
      _findMatches = matches;
      if (matches.isEmpty) {
        _findIndex = -1;
      } else {
        _findIndex = (_findIndex + delta) % matches.length;
        if (_findIndex < 0) _findIndex += matches.length;
      }
    });
    _paintFind();
  }

  void _paintFind() {
    _clearFindHighlights();
    final buffer = _terminal.buffer;
    final count = _findMatches.length;
    final first = count > _maxFindHighlights ? count - _maxFindHighlights : 0;
    for (var i = first; i < count; i++) {
      final match = _findMatches[i];
      final current = i == _findIndex;
      _findHighlights.add(
        _terminalController.highlight(
          p1: buffer.createAnchorFromOffset(match.start),
          p2: buffer.createAnchorFromOffset(_clampOffset(buffer, match.end)),
          color: current
              ? AppColors.warn.withValues(alpha: 0.75)
              : AppColors.accent.withValues(alpha: 0.30),
        ),
      );
    }
    if (_findIndex >= 0) {
      _scrollToLine(_findMatches[_findIndex].start.y);
    }
  }

  CellOffset _clampOffset(Buffer buffer, CellOffset offset) {
    if (offset.y < buffer.lines.length) {
      return offset;
    }
    return CellOffset(buffer.viewWidth, buffer.lines.length - 1);
  }

  /// Scrolls so buffer line [line] is in the middle of the view.
  void _scrollToLine(int line) {
    final view = _terminalViewKey.currentState;
    if (view == null || !_scrollController.hasClients) {
      return;
    }
    final cell = view.renderTerminal.cellSize.height;
    final position = _scrollController.position;
    final target = (line * cell - position.viewportDimension / 2 + cell).clamp(
      0.0,
      position.maxScrollExtent,
    );
    _scrollController.jumpTo(target);
  }

  Future<void> _copyAll() async {
    final text = bufferText(_terminal.buffer);
    await Clipboard.setData(ClipboardData(text: text));
    _snackbar('Copied ${'\n'.allMatches(text).length + 1} lines');
  }

  /// Writes the whole output to a text file and hands it to "save as".
  Future<void> _saveOutput() async {
    final save = ref.read(fileSaverProvider);
    final stamp = DateTime.now()
        .toIso8601String()
        .substring(0, 19)
        .replaceAll(':', '-');
    final name = '${_safeName(_server.label)}-$stamp.txt';
    final file = await LocalTempFile.create(name);
    try {
      await file.add(utf8.encode('${bufferText(_terminal.buffer)}\n'));
      await file.close();
      final saved = await save(file, name);
      if (saved) _snackbar('Output saved');
    } catch (error) {
      _snackbar('Could not save the output: $error');
    } finally {
      await file.delete();
    }
  }

  static String _safeName(String text) {
    final cleaned = text.replaceAll(RegExp(r'[^A-Za-z0-9._-]+'), '-');
    return cleaned.isEmpty ? 'session' : cleaned;
  }

  /// Uploads files from the phone to the shell's folder (or home) over this
  /// session, then pastes their paths at the prompt, as Termius does for
  /// files and images handed to CLI tools.
  Future<void> _uploadAndPaste() async {
    if (_uploading) {
      return;
    }
    final pick = ref.read(uploadPickerProvider);
    final open = ref.read(sftpOpenerProvider);
    final server = _server;
    final session = _session;
    final cwd = _auto.cwd;
    final files = await pick();
    if (!mounted || files.isEmpty) {
      return;
    }
    setState(() => _uploading = true);
    _snackbar(
      files.length == 1
          ? 'Uploading ${files.single.name}...'
          : 'Uploading ${files.length} files...',
    );
    SftpHandle? handle;
    try {
      handle = await open(server, reuse: session);
      final remote = handle.files;
      var folder = cwd ?? await remote.home();
      String? deniedFolder;
      List<String> paths;
      try {
        paths = await _uploadInto(remote, folder, files);
      } on RemoteFileException catch (error) {
        // The shell may be another user than the login (`su - other`), so
        // the cwd it reports can be closed to the login user. /tmp is
        // writable by everyone and readable by the other user.
        if (!error.message.startsWith('Permission denied') ||
            folder == fallbackUploadFolder) {
          rethrow;
        }
        deniedFolder = folder;
        folder = fallbackUploadFolder;
        paths = await _uploadInto(remote, folder, files);
      }
      if (!mounted) return;
      _terminal.paste('${paths.map(shellQuote).join(' ')} ');
      _jumpToBottom();
      _refocus();
      final where = paths.length == 1
          ? 'Uploaded to ${paths.single}'
          : 'Uploaded ${paths.length} files to $folder';
      _snackbar(
        deniedFolder == null
            ? where
            : '${server.username} cannot write to $deniedFolder. $where',
      );
    } catch (error) {
      _snackbar('Upload failed: $error');
    } finally {
      await handle?.release();
      if (mounted) setState(() => _uploading = false);
    }
  }

  Future<List<String>> _uploadInto(
    RemoteFileSystem remote,
    String folder,
    List<UploadFile> files,
  ) async {
    final taken = {for (final entry in await remote.list(folder)) entry.name};
    final paths = <String>[];
    for (final file in files) {
      final name = uniqueRemoteName(file.name, taken);
      taken.add(name);
      final path = joinRemote(folder, name);
      await remote.upload(path, file.open(), total: file.length);
      paths.add(path);
    }
    return paths;
  }

  Future<void> _showHistory() async {
    final entries = ref.read(commandHistoryProvider).entries(_server.id);
    final command = await showHistorySheet(context, entries);
    if (!mounted || command == null) {
      return;
    }
    _terminal.paste(command);
    _jumpToBottom();
    _refocus();
  }

  void _snackbar(String text) {
    if (mounted) {
      ScaffoldMessenger.of(context)
        ..hideCurrentSnackBar()
        ..showSnackBar(SnackBar(content: Text(text)));
    }
  }

  void _trackPointer(PointerEvent event) {
    _pointers[event.pointer] = event.position;
  }

  void _endPointer(PointerEvent event) {
    _pointers.remove(event.pointer);
    if (_pointers.length < 2) {
      _pinchStart = 0;
      final size = _pinchFontSize;
      if (size != null) {
        _pinchFontSize = null;
        unawaited(
          ref
              .read(appSettingsProvider.notifier)
              .setHostFontSize(_server.id, size),
        );
      }
    }
  }

  double? get _pointerSpan {
    if (_pointers.length < 2) {
      return null;
    }
    final points = _pointers.values.toList();
    return (points[0] - points[1]).distance;
  }

  void _onPointerDown(PointerDownEvent event) {
    _trackPointer(event);
    _onTapPointerDown(event);
    final span = _pointerSpan;
    if (span != null && span > 0) {
      _pinchBase =
          _pinchFontSize ??
          ref.read(appSettingsProvider).fontSizeFor(_server.id);
      _pinchStart = span;
    }
  }

  void _onPointerMove(PointerMoveEvent event) {
    _trackPointer(event);
    final span = _pointerSpan;
    if (span == null || _pinchStart <= 0) {
      return;
    }
    setState(() {
      _pinchFontSize = (_pinchBase * span / _pinchStart).clamp(8, 32);
    });
  }

  /// Pastes the clipboard, from the keyboard bar or the selection toolbar.
  ///
  /// Text with a line break is shown first and only pasted once confirmed,
  /// since each line break can run a command. [Terminal.paste] wraps the text
  /// in bracketed paste markers when the program turned that mode on.
  Future<void> _pasteClipboard() async {
    final data = await Clipboard.getData(Clipboard.kTextPlain);
    final text = data?.text;
    if (!mounted || text == null || text.isEmpty) {
      return;
    }
    if (pasteNeedsConfirmation(text)) {
      final confirmed = await confirmPaste(
        context,
        text,
        bracketed: _terminal.bracketedPasteMode,
      );
      if (!mounted || !confirmed) {
        return;
      }
    }
    _terminal.paste(preparePaste(text));
    _jumpToBottom();
    _refocus();
  }

  /// Shortcuts on a hardware keyboard. Ctrl+Shift keeps them clear of what
  /// shells and editors use Ctrl for; Ctrl+Tab and Ctrl +/-/0 are not sent
  /// to programs by other terminals either.
  bool _onShortcut(LogicalKeyboardKey key) {
    final keyboard = HardwareKeyboard.instance;
    if (!keyboard.isControlPressed || keyboard.isAltPressed) {
      return false;
    }
    final shift = keyboard.isShiftPressed;
    if (shift && key == LogicalKeyboardKey.keyC) {
      final selection = _terminalController.selection;
      if (selection != null) {
        final text = terminalSelectionText(_terminal.buffer, selection);
        unawaited(Clipboard.setData(ClipboardData(text: text)));
        _terminalController.clearSelection();
      }
      return true;
    }
    if (shift && key == LogicalKeyboardKey.keyV) {
      unawaited(_pasteClipboard());
      return true;
    }
    if (shift && key == LogicalKeyboardKey.keyF) {
      _openFind();
      return true;
    }
    if (key == LogicalKeyboardKey.equal ||
        key == LogicalKeyboardKey.add ||
        key == LogicalKeyboardKey.numpadAdd) {
      _changeFontSize(1);
      return true;
    }
    if (key == LogicalKeyboardKey.minus ||
        key == LogicalKeyboardKey.numpadSubtract) {
      _changeFontSize(-1);
      return true;
    }
    if (key == LogicalKeyboardKey.digit0) {
      _changeFontSize(0);
      return true;
    }
    // Tabs exist only in the workspace (which passes onBack).
    if (widget.onBack == null) {
      return false;
    }
    final tabs = ref.read(sessionTabsProvider.notifier);
    if (key == LogicalKeyboardKey.tab) {
      final state = ref.read(sessionTabsProvider);
      final list = state.tabs;
      final index = list.indexWhere((tab) => tab.id == state.activeId);
      if (list.length > 1 && index >= 0) {
        final next = (index + (shift ? -1 : 1)) % list.length;
        tabs.focus(list[next < 0 ? next + list.length : next].id);
      }
      return true;
    }
    if (shift && key == LogicalKeyboardKey.keyT) {
      tabs.open(_server);
      return true;
    }
    return false;
  }

  /// Ctrl +/-: one point bigger or smaller for this host; Ctrl 0: back to
  /// the size in Settings.
  void _changeFontSize(int delta) {
    final settings = ref.read(appSettingsProvider);
    final size = delta == 0
        ? settings.fontSize
        : (settings.fontSizeFor(_server.id) + delta).clamp(8.0, 32.0);
    unawaited(
      ref.read(appSettingsProvider.notifier).setHostFontSize(_server.id, size),
    );
  }

  /// Applies an armed on-screen modifier to a character typed on a hardware
  /// keyboard, before TerminalView turns the key into a [TerminalKey].
  KeyEventResult _onKeyEvent(FocusNode node, KeyEvent event) {
    if (event is KeyDownEvent && _onShortcut(event.logicalKey)) {
      return KeyEventResult.handled;
    }
    if (event is KeyDownEvent &&
        event.logicalKey == LogicalKeyboardKey.arrowRight &&
        !_modifiers.isArmed &&
        !HardwareKeyboard.instance.isControlPressed &&
        !HardwareKeyboard.instance.isAltPressed &&
        _auto.acceptGhost()) {
      return KeyEventResult.handled;
    }
    if (event is KeyUpEvent || !_modifiers.isArmed) {
      return KeyEventResult.ignored;
    }
    final keyboard = HardwareKeyboard.instance;
    if (keyboard.isControlPressed ||
        keyboard.isAltPressed ||
        keyboard.isMetaPressed) {
      // TerminalView combines the held keys with the armed ones.
      return KeyEventResult.ignored;
    }
    final character = event.character;
    if (character == null ||
        character.isEmpty ||
        character.codeUnitAt(0) < 0x20 ||
        character == '\x7f') {
      return KeyEventResult.ignored;
    }
    _terminal.textInput(character);
    return KeyEventResult.handled;
  }

  /// With "Volume keys" on: volume down arms CTRL, volume up sends ↑.
  bool _onHardwareKey(KeyEvent event) {
    if (!mounted ||
        !widget.active ||
        !ref.read(appSettingsProvider).volumeKeys ||
        ref.read(appLockProvider).locked) {
      return false;
    }
    final route = ModalRoute.of(context);
    if (route != null && !route.isCurrent) {
      return false;
    }
    final key = event.logicalKey;
    final down = key == LogicalKeyboardKey.audioVolumeDown;
    if (!down && key != LogicalKeyboardKey.audioVolumeUp) {
      return false;
    }
    if (event is KeyDownEvent) {
      if (down) {
        _modifiers.toggleCtrl();
      } else {
        _terminal.keyInput(TerminalKey.arrowUp);
      }
    } else if (event is KeyRepeatEvent && !down) {
      _terminal.keyInput(TerminalKey.arrowUp);
    }
    return true;
  }

  bool get _isLive {
    final state = ref.read(sshSessionStateProvider(_args)).asData?.value;
    return state != null &&
        (state.isConnected || state.status == SSHConnectionStatus.reconnecting);
  }

  /// Back and Disconnect. A live session asks first; anything else just
  /// stops and leaves.
  Future<void> _leave() async {
    if (_isLive) {
      await _confirmLeave();
      return;
    }
    await ref.read(sshSessionControllerProvider(_args)).disconnect();
    _finish();
  }

  /// The session is over: remove its tab, or pop the screen.
  void _finish() {
    if (!mounted) return;
    final onClose = widget.onClose;
    if (onClose != null) {
      onClose();
    } else {
      Navigator.of(context).pop();
    }
  }

  /// The Back button: to the host list with the session still open, or,
  /// for a pane that is not in the workspace, the old ask-and-close.
  void _back() {
    final onBack = widget.onBack;
    if (onBack != null) {
      onBack();
    } else {
      unawaited(_leave());
    }
  }

  Future<void> _cancel() async {
    await ref.read(sshSessionControllerProvider(_args)).disconnect();
    if (mounted && !_wasConnected) {
      _finish();
    }
  }

  Future<void> _confirmLeave() async {
    if (_confirmingLeave || !mounted) {
      return;
    }
    _confirmingLeave = true;
    final leave = await showDialog<bool>(
      context: context,
      builder: (dialogContext) {
        return AlertDialog(
          title: const Text('Disconnect?'),
          content: Text(
            widget.onClose == null
                ? 'Disconnect from ${_server.label} and close this terminal?'
                : 'Disconnect from ${_server.label}? Your other sessions '
                      'stay open.',
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(dialogContext).pop(false),
              child: const Text('Stay'),
            ),
            TextButton(
              onPressed: () => Navigator.of(dialogContext).pop(true),
              child: const Text('Disconnect'),
            ),
          ],
        );
      },
    );
    if (!mounted) {
      return;
    }
    if (leave != true) {
      _confirmingLeave = false;
      return;
    }
    await ref.read(sshSessionControllerProvider(_args)).disconnect();
    _finish();
  }

  ConnectionCardModel? _cardModel(SSHConnectionState? state) {
    final startError = _startError;
    if (startError != null) {
      return ConnectionCardModel.from(
        state: SSHConnectionState.error(startError),
        server: _server,
      );
    }
    if (state == null) {
      return _attempted
          ? ConnectionCardModel.from(
              state: const SSHConnectionState.connecting(
                SSHConnectionStage.loadingCredentials,
              ),
              server: _server,
            )
          : null;
    }
    switch (state.status) {
      case SSHConnectionStatus.connected:
        if (_shell != null || _shellExited) {
          return null;
        }
        return ConnectionCardModel.from(
          state: state,
          server: _server,
          shellError: _shellError,
          openingShell: _opening,
        );
      case SSHConnectionStatus.disconnected:
        if (!_attempted && !_wasConnected) {
          return null;
        }
        return ConnectionCardModel.from(state: state, server: _server);
      default:
        return ConnectionCardModel.from(
          state: state,
          server: _server,
          wasConnected: _wasConnected,
        );
    }
  }

  @override
  Widget build(BuildContext context) {
    final connection = ref.watch(sshSessionStateProvider(_args));
    final settings = ref.watch(appSettingsProvider);
    final state = connection.asData?.value;

    ref.listen(sshSessionStateProvider(_args), (previous, next) {
      _onConnectionState(next.asData?.value);
    });

    final connected = state?.isConnected ?? false;
    if (connected &&
        _shell == null &&
        !_opening &&
        !_shellExited &&
        _shellError == null) {
      WidgetsBinding.instance.addPostFrameCallback((_) => _ensureShell());
    }

    final terminalTheme = settings.terminalTheme.theme;
    final fontSize = _pinchFontSize ?? settings.fontSizeFor(_server.id);
    final textStyle = TerminalStyle(
      fontSize: fontSize,
      fontFamily: settings.font.fontFamily,
      fontFamilyFallback: const [...AppFonts.terminalFallback, 'monospace'],
    );
    final card = _cardModel(state);

    final keyGroups = ref.watch(keyGroupsProvider);
    final scaffold = Scaffold(
      backgroundColor: terminalTheme.background,
      resizeToAvoidBottomInset: true,
      body: SafeArea(
        bottom: false,
        child: Column(
          children: [
            if (_findOpen)
              FindBar(
                current: _findIndex + 1,
                total: _findMatches.length,
                onChanged: _runFind,
                onNext: () => _stepFind(1),
                onPrevious: () => _stepFind(-1),
                onClose: _closeFind,
              ),
            Expanded(
              child: Stack(
                fit: StackFit.expand,
                children: [
                  Positioned.fill(
                    child: Listener(
                      behavior: HitTestBehavior.translucent,
                      onPointerDown: _onPointerDown,
                      onPointerMove: _onPointerMove,
                      onPointerUp: (event) {
                        _onTapPointerUp(event);
                        _endPointer(event);
                      },
                      onPointerCancel: _endPointer,
                      child: TerminalSelectionOverlay(
                        terminal: _terminal,
                        controller: _terminalController,
                        scrollController: _scrollController,
                        terminalViewKey: _terminalViewKey,
                        onPaste: _pasteClipboard,
                        // TerminalView pads itself by MediaQuery.padding;
                        // the bars around it already keep clear of the
                        // system bars, so the terminal can use every row.
                        child: MediaQuery.removePadding(
                          context: context,
                          removeTop: true,
                          removeBottom: true,
                          child: Padding(
                            // A little air at the screen edges; xterm counts
                            // columns from the width it gets.
                            padding: const EdgeInsets.symmetric(horizontal: 4),
                            // A whole number of rows, so nothing of the
                            // scrollback peeks in above the screen (Ctrl+L
                            // left part of a line at the top).
                            child: TerminalGridFit(
                              style: textStyle,
                              background: terminalTheme.background,
                              onTapBelow: () {
                                _focusNode.requestFocus();
                                _terminalViewKey.currentState
                                    ?.requestKeyboard();
                              },
                              child:
                                  NotificationListener<ScrollEndNotification>(
                                    onNotification: _onScrollEnd,
                                    child: TerminalView(
                                      _terminal,
                                      key: _terminalViewKey,
                                      controller: _terminalController,
                                      scrollController: _scrollController,
                                      focusNode: _focusNode,
                                      autofocus: widget.active,
                                      deleteDetection: true,
                                      theme: terminalTheme,
                                      cursorType: settings.cursor.type,
                                      textStyle: textStyle,
                                      keyboardType: TextInputType.text,
                                      onKeyEvent: _onKeyEvent,
                                    ),
                                  ),
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),
                  Positioned.fill(
                    child: IgnorePointer(
                      child: ListenableBuilder(
                        listenable: _auto,
                        builder: (context, _) => _GhostText(
                          controller: _auto,
                          viewKey: _terminalViewKey,
                          fontSize: fontSize,
                          fontFamily: settings.font.fontFamily,
                        ),
                      ),
                    ),
                  ),
                  if (_showGridSize)
                    Positioned(
                      top: 12,
                      left: 0,
                      right: 0,
                      child: IgnorePointer(
                        child: Center(
                          child: ValueListenableBuilder<(int, int)>(
                            valueListenable: _gridSize,
                            builder: (context, size, _) =>
                                _GridSizeChip(columns: size.$1, rows: size.$2),
                          ),
                        ),
                      ),
                    ),
                  if (_scrolledBack)
                    Positioned(
                      right: 12,
                      bottom: 12,
                      child: FloatingActionButton.small(
                        key: const ValueKey('scroll-to-bottom'),
                        heroTag: null,
                        tooltip: 'Jump to the newest output',
                        backgroundColor: AppColors.surfaceRaised,
                        foregroundColor: AppColors.text,
                        onPressed: _jumpToBottom,
                        child: const Icon(Icons.keyboard_double_arrow_down),
                      ),
                    ),
                  if (settings.suggestionStyle == SuggestionStyle.nearCursor)
                    ListenableBuilder(
                      listenable: _auto,
                      builder: (context, _) => SuggestionPopup(
                        suggestions: _auto.suggestions,
                        typed: _auto.line ?? '',
                        viewKey: _terminalViewKey,
                        onFill: (suggestion) {
                          _auto.accept(suggestion);
                          _refocus();
                        },
                        onFillAndRun: (suggestion) {
                          _auto.accept(suggestion, enter: true);
                          _refocus();
                        },
                      ),
                    ),
                  if (card != null)
                    Positioned(
                      top: 12,
                      left: 12,
                      right: 12,
                      child: Center(
                        child: ConstrainedBox(
                          constraints: const BoxConstraints(maxWidth: 440),
                          child: ConnectionCard(
                            model: card,
                            onCancel: () => unawaited(_cancel()),
                            onDetails: _showDetails,
                            onRetry: () => unawaited(_retry()),
                            onEditHost: () => unawaited(_editHost()),
                          ),
                        ),
                      ),
                    ),
                ],
              ),
            ),
            if (settings.suggestionStyle == SuggestionStyle.aboveKeys)
              ListenableBuilder(
                listenable: _auto,
                builder: (context, _) => SuggestionPanel(
                  suggestions: _auto.suggestions,
                  typed: _auto.line ?? '',
                  onFill: (suggestion) {
                    _auto.accept(suggestion);
                    _refocus();
                  },
                  onFillAndRun: (suggestion) {
                    _auto.accept(suggestion, enter: true);
                    _refocus();
                  },
                ),
              ),
            if (_running != null)
              _SnippetBanner(
                name: _running!.name,
                step: _running!.step,
                total: _running!.total,
                onStop: _runner.cancel,
              ),
            _TerminalDock(
              sessions:
                  widget.tabsBar ??
                  SessionPill(
                    label: _server.label,
                    status: tabStatusFor(state, attempted: _attempted),
                    selected: true,
                  ),
              keysPanelOpen: _keysPanel,
              onBack: _back,
              onKeysPanel: _toggleKeysPanel,
              onAi: () => unawaited(_askAi()),
              onSnippets: () => unawaited(_openSnippets()),
              onSettings: () => Navigator.of(context).push(
                MaterialPageRoute<void>(builder: (_) => const SettingsScreen()),
              ),
              onLog: _showDetails,
              onIntegration: () => unawaited(_installShellIntegration()),
              onFiles: () => Navigator.of(context).push(
                MaterialPageRoute<void>(
                  builder: (_) =>
                      SftpBrowserScreen(server: _server, reuse: _session),
                ),
              ),
              onForwarding: () =>
                  unawaited(showPortForwardingSheet(context, server: _server)),
              onCustomizeKeys: () => unawaited(_customizeKeys()),
              onFind: _openFind,
              onCopyAll: () => unawaited(_copyAll()),
              onSaveOutput: () => unawaited(_saveOutput()),
              onUpload: () => unawaited(_uploadAndPaste()),
              onHistory: () => unawaited(_showHistory()),
              onDisconnect: () => unawaited(_leave()),
            ),
            if (_keysPanel)
              KeysPanel(
                groups: keyGroups,
                ctrl: _modifiers.ctrl,
                alt: _modifiers.alt,
                haptics: settings.haptics,
                onKey: _onKeyDef,
                onCustomize: () => unawaited(_customizeKeys()),
                onKeyboard: _toggleKeysPanel,
              )
            else
              KeyToolbar(
                groups: keyGroups,
                ctrl: _modifiers.ctrl,
                alt: _modifiers.alt,
                haptics: settings.haptics,
                onKey: _onKeyDef,
              ),
            // Clear of the system navigation bar when the keyboard is down.
            ColoredBox(
              color: AppColors.bar,
              child: SizedBox(
                height: MediaQuery.viewInsetsOf(context).bottom > 0
                    ? 0
                    : MediaQuery.paddingOf(context).bottom,
                width: double.infinity,
              ),
            ),
          ],
        ),
      ),
    );

    // In the workspace Back is handled there (it leaves the sessions open
    // and goes to the host list), so a hidden pane must not block it.
    if (widget.onBack != null) {
      return scaffold;
    }
    return PopScope(
      canPop: false,
      onPopInvokedWithResult: (didPop, result) {
        if (didPop) {
          return;
        }
        if (_keysPanel) {
          setState(() => _keysPanel = false);
          return;
        }
        unawaited(_leave());
      },
      child: scaffold,
    );
  }
}

/// The bar under the terminal: back to the hosts, the sessions, the keys
/// panel and a menu with the rest.
class _TerminalDock extends StatelessWidget {
  const _TerminalDock({
    required this.sessions,
    required this.keysPanelOpen,
    required this.onBack,
    required this.onKeysPanel,
    required this.onAi,
    required this.onSnippets,
    required this.onSettings,
    required this.onLog,
    required this.onIntegration,
    required this.onFiles,
    required this.onForwarding,
    required this.onCustomizeKeys,
    required this.onFind,
    required this.onCopyAll,
    required this.onSaveOutput,
    required this.onUpload,
    required this.onHistory,
    required this.onDisconnect,
  });

  final Widget sessions;
  final bool keysPanelOpen;
  final VoidCallback onBack;
  final VoidCallback onKeysPanel;
  final VoidCallback onAi;
  final VoidCallback onSnippets;
  final VoidCallback onSettings;
  final VoidCallback onLog;
  final VoidCallback onIntegration;
  final VoidCallback onFiles;
  final VoidCallback onForwarding;
  final VoidCallback onCustomizeKeys;
  final VoidCallback onFind;
  final VoidCallback onCopyAll;
  final VoidCallback onSaveOutput;
  final VoidCallback onUpload;
  final VoidCallback onHistory;
  final VoidCallback onDisconnect;

  @override
  Widget build(BuildContext context) {
    return Container(
      key: const ValueKey('terminal-dock'),
      height: 46,
      decoration: const BoxDecoration(
        color: AppColors.bar,
        border: Border(top: BorderSide(color: AppColors.border)),
      ),
      child: Row(
        children: [
          IconButton(
            tooltip: 'Back',
            icon: const Icon(Icons.chevron_left),
            onPressed: onBack,
          ),
          Expanded(child: sessions),
          IconButton(
            key: const ValueKey('ai-command'),
            tooltip: 'Ask AI for a command',
            icon: const Icon(Icons.auto_awesome_outlined),
            onPressed: onAi,
          ),
          IconButton(
            key: const ValueKey('keys-panel-toggle'),
            tooltip: keysPanelOpen ? 'Show keyboard' : 'All keys',
            isSelected: keysPanelOpen,
            color: keysPanelOpen ? AppColors.accent : null,
            icon: Icon(
              keysPanelOpen ? Icons.keyboard_outlined : Icons.apps_rounded,
            ),
            onPressed: onKeysPanel,
          ),
          PopupMenuButton<String>(
            tooltip: 'More',
            icon: const Icon(Icons.more_vert),
            onSelected: (value) => switch (value) {
              'snippets' => onSnippets(),
              'settings' => onSettings(),
              'log' => onLog(),
              'integration' => onIntegration(),
              'files' => onFiles(),
              'forward' => onForwarding(),
              'keys' => onCustomizeKeys(),
              'find' => onFind(),
              'copy-all' => onCopyAll(),
              'save-output' => onSaveOutput(),
              'upload' => onUpload(),
              'history' => onHistory(),
              _ => onDisconnect(),
            },
            itemBuilder: (context) => const [
              PopupMenuItem(
                value: 'find',
                child: ListTile(
                  leading: Icon(Icons.search),
                  title: Text('Find in output'),
                  contentPadding: EdgeInsets.zero,
                ),
              ),
              PopupMenuItem(
                value: 'history',
                child: ListTile(
                  leading: Icon(Icons.history),
                  title: Text('Command history'),
                  contentPadding: EdgeInsets.zero,
                ),
              ),
              PopupMenuItem(
                value: 'upload',
                child: ListTile(
                  leading: Icon(Icons.attach_file),
                  title: Text('Upload file and paste path'),
                  contentPadding: EdgeInsets.zero,
                ),
              ),
              PopupMenuItem(
                value: 'copy-all',
                child: ListTile(
                  leading: Icon(Icons.copy_all),
                  title: Text('Copy all output'),
                  contentPadding: EdgeInsets.zero,
                ),
              ),
              PopupMenuItem(
                value: 'save-output',
                child: ListTile(
                  leading: Icon(Icons.save_alt),
                  title: Text('Save output to a file'),
                  contentPadding: EdgeInsets.zero,
                ),
              ),
              PopupMenuItem(
                value: 'snippets',
                child: ListTile(
                  leading: Icon(Icons.code),
                  title: Text('Snippets'),
                  contentPadding: EdgeInsets.zero,
                ),
              ),
              PopupMenuItem(
                value: 'files',
                child: ListTile(
                  leading: Icon(Icons.folder_outlined),
                  title: Text('Browse files'),
                  contentPadding: EdgeInsets.zero,
                ),
              ),
              PopupMenuItem(
                value: 'forward',
                child: ListTile(
                  leading: Icon(Icons.swap_horiz),
                  title: Text('Port forwarding'),
                  contentPadding: EdgeInsets.zero,
                ),
              ),
              PopupMenuItem(
                value: 'keys',
                child: ListTile(
                  leading: Icon(Icons.keyboard_alt_outlined),
                  title: Text('Customize keys'),
                  contentPadding: EdgeInsets.zero,
                ),
              ),
              PopupMenuItem(
                value: 'integration',
                child: ListTile(
                  leading: Icon(Icons.auto_fix_high),
                  title: Text('Shell integration'),
                  contentPadding: EdgeInsets.zero,
                ),
              ),
              PopupMenuItem(
                value: 'log',
                child: ListTile(
                  leading: Icon(Icons.receipt_long),
                  title: Text('Connection log'),
                  contentPadding: EdgeInsets.zero,
                ),
              ),
              PopupMenuItem(
                value: 'settings',
                child: ListTile(
                  leading: Icon(Icons.tune),
                  title: Text('Settings'),
                  contentPadding: EdgeInsets.zero,
                ),
              ),
              PopupMenuItem(
                value: 'disconnect',
                child: ListTile(
                  leading: Icon(
                    Icons.power_settings_new,
                    color: AppColors.error,
                  ),
                  title: Text(
                    'Disconnect',
                    style: TextStyle(color: AppColors.error),
                  ),
                  contentPadding: EdgeInsets.zero,
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

/// The terminal's size in cells, shown for a moment after it changes.
class _GridSizeChip extends StatelessWidget {
  const _GridSizeChip({required this.columns, required this.rows});

  final int columns;
  final int rows;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
      decoration: BoxDecoration(
        color: AppColors.surfaceRaised.withValues(alpha: 0.92),
        borderRadius: BorderRadius.circular(20),
        border: Border.all(color: AppColors.border),
      ),
      child: Text(
        '$columns × $rows',
        key: const ValueKey('terminal-grid-size'),
        style: const TextStyle(
          fontFamily: AppFonts.mono,
          fontSize: 13,
          color: AppColors.text,
        ),
      ),
    );
  }
}

/// Shows the snippet that is running, above the key bar.
class _SnippetBanner extends StatelessWidget {
  const _SnippetBanner({
    required this.name,
    required this.step,
    required this.total,
    required this.onStop,
  });

  final String name;
  final int step;
  final int total;
  final VoidCallback onStop;

  @override
  Widget build(BuildContext context) {
    return Material(
      color: AppColors.accentSoft,
      child: Padding(
        padding: const EdgeInsets.only(left: 14),
        child: Row(
          children: [
            const SizedBox.square(
              dimension: 14,
              child: CircularProgressIndicator(strokeWidth: 2),
            ),
            const SizedBox(width: 10),
            Expanded(
              child: Text(
                '$name · step $step of $total',
                key: const ValueKey('snippet-banner'),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
            ),
            TextButton(onPressed: onStop, child: const Text('Stop')),
          ],
        ),
      ),
    );
  }
}

/// The first suggestion, in grey, right after the cursor.
class _GhostText extends StatelessWidget {
  const _GhostText({
    required this.controller,
    required this.viewKey,
    required this.fontSize,
    required this.fontFamily,
  });

  final AutocompleteController controller;
  final GlobalKey<TerminalViewState> viewKey;
  final double fontSize;
  final String fontFamily;

  @override
  Widget build(BuildContext context) {
    final suffix = controller.ghost?.insert.split('\n').first;
    final view = viewKey.currentState;
    if (suffix == null || suffix.isEmpty || view == null || !view.mounted) {
      return const SizedBox.shrink();
    }
    final render = view.renderTerminal;
    if (!render.hasSize) {
      return const SizedBox.shrink();
    }
    final offset = render.cursorOffset;
    final cell = render.cellSize;
    // Off screen when scrolled back.
    if (offset.dy < 0 || offset.dy + cell.height > render.size.height + 1) {
      return const SizedBox.shrink();
    }
    return Stack(
      clipBehavior: Clip.hardEdge,
      children: [
        Positioned(
          left: offset.dx,
          top: offset.dy,
          right: 0,
          height: cell.height,
          child: Text(
            suffix,
            key: const ValueKey('ghost-text'),
            maxLines: 1,
            softWrap: false,
            overflow: TextOverflow.clip,
            style: TextStyle(
              fontFamily: fontFamily,
              fontFamilyFallback: const [...AppFonts.fallback, 'monospace'],
              fontSize: fontSize,
              height: 1.2,
              color: AppColors.muted.withValues(alpha: 0.7),
            ),
          ),
        ),
      ],
    );
  }
}
