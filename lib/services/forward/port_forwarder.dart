import 'dart:async';

import 'package:dartssh2/dartssh2.dart';
import 'package:ssh_app/models/forward_rule.dart';
import 'package:ssh_app/services/forward/local_net.dart';

/// What the forwarder needs from an SSH connection. [SshForwardLink] is the
/// real one; tests fake it.
abstract interface class ForwardLink {
  /// Opens a channel to [host]:[port] as seen from the server (`-L`).
  Future<SSHSocket> dial(String host, int port);

  /// The same, typed as dartssh2's SOCKS forwarder wants it (`-D`).
  Future<SSHForwardChannel> dialSocks(String host, int port);

  /// Asks the server to listen on [port] (`-R`); null if it refuses.
  Future<RemoteListen?> listenRemote(int port);
}

/// A port the server listens on for us.
abstract interface class RemoteListen {
  Stream<SSHSocket> get connections;
  void close();
}

/// [ForwardLink] over a connected [SSHClient].
class SshForwardLink implements ForwardLink {
  SshForwardLink(this.client);

  final SSHClient client;

  @override
  Future<SSHSocket> dial(String host, int port) =>
      client.forwardLocal(host, port);

  @override
  Future<SSHForwardChannel> dialSocks(String host, int port) =>
      client.forwardLocal(host, port);

  @override
  Future<RemoteListen?> listenRemote(int port) async {
    final forward = await client.forwardRemote(port: port);
    return forward == null ? null : _SshRemoteListen(client, forward);
  }
}

class _SshRemoteListen implements RemoteListen {
  _SshRemoteListen(this.client, this.forward);

  final SSHClient client;
  final SSHRemoteForward forward;

  @override
  Stream<SSHSocket> get connections => forward.connections;

  @override
  void close() {
    // Not forward.close(): it leaves the cancel request's future unhandled,
    // which fails when the connection is closing at the same time.
    if (client.isClosed) return;
    client
        .cancelForwardRemote(forward)
        .then(
          (_) {},
          onError: (Object _) {
            // The connection went away first; the server dropped the port.
          },
        );
  }
}

enum ForwardState {
  /// Not started.
  stopped,

  /// Set up on our side, waiting for the SSH connection.
  waiting,

  /// Working.
  active,

  /// Could not be set up; see [ForwardStatus.message].
  failed,
}

/// How one rule is doing.
class ForwardStatus {
  const ForwardStatus(
    this.state, {
    this.message,
    this.connections = 0,
    this.lastError,
  });

  static const stopped = ForwardStatus(ForwardState.stopped);

  final ForwardState state;

  /// Why it [ForwardState.failed].
  final String? message;

  /// Connections being carried right now.
  final int connections;

  /// Why the last connection could not be carried (for example the server
  /// could not reach the target); cleared by the next one that works.
  final String? lastError;

  @override
  bool operator ==(Object other) =>
      other is ForwardStatus &&
      other.state == state &&
      other.message == message &&
      other.connections == connections &&
      other.lastError == lastError;

  @override
  int get hashCode => Object.hash(state, message, connections, lastError);

  @override
  String toString() =>
      'ForwardStatus(${state.name}, $message, $connections open, '
      'last error: $lastError)';
}

/// Runs a host's forwarding rules over whichever SSH connection is current.
///
/// Phone ports are opened by [update] and stay open across reconnects;
/// [attach] and [detach] follow the connection. A connection that comes in
/// while there is none is closed at once. Remote (`-R`) rules are asked of
/// the server again on every [attach]. Calls are run one at a time, in
/// order. No Flutter imports.
class PortForwarder {
  PortForwarder({required this.net, void Function(String line)? log})
    : _log = log ?? ((_) {});

  final LocalNet net;
  final void Function(String line) _log;

  final _statusController =
      StreamController<Map<String, ForwardStatus>>.broadcast();
  final _runners = <String, _RuleRunner>{};
  ForwardLink? _link;
  bool _stopped = false;
  Future<void> _tail = Future.value();

  /// Every rule's status by rule id, after each change.
  Stream<Map<String, ForwardStatus>> get changes => _statusController.stream;

  Map<String, ForwardStatus> get statuses => {
    for (final entry in _runners.entries) entry.key: entry.value.status,
  };

  ForwardLink? get link => _link;

  /// Rules whose phone port is open (or, for `-R`, whose server port is).
  int get openCount => _runners.values.where((runner) => runner.isOpen).length;

  Future<void> _serial(Future<void> Function() action) {
    final result = _tail.then((_) => action());
    _tail = result.then((_) {}, onError: (_) {});
    return result;
  }

  /// Runs exactly [rules]: rules that are gone or changed are closed (with
  /// their connections), new ones opened and attached. A rule whose name is
  /// all that changed keeps running. Rules that fail are reported in their
  /// status; the others still run.
  Future<void> update(List<ForwardRule> rules) => _serial(() async {
    if (_stopped) return;
    final wanted = {for (final rule in rules) rule.id: rule};
    final closing = <Future<void>>[];
    for (final MapEntry(key: id, value: runner) in _runners.entries.toList()) {
      final rule = wanted[id];
      if (rule == null || !rule.sameForward(runner.rule)) {
        _runners.remove(id);
        closing.add(runner.close());
      }
    }
    // Free the ports first: a rule may have moved to one of them.
    await Future.wait(closing);
    final opening = <_RuleRunner>[];
    for (final rule in rules) {
      final running = _runners[rule.id];
      if (running != null) {
        running.rule = rule;
        continue;
      }
      final runner = _RuleRunner(rule, this);
      _runners[rule.id] = runner;
      opening.add(runner);
    }
    _changed();
    await Future.wait([for (final runner in opening) runner.open()]);
    final link = _link;
    if (link != null) {
      await Future.wait([for (final runner in opening) runner.attach(link)]);
    }
    _changed();
  });

  /// A connection is up. Attaching the current link again does nothing.
  Future<void> attach(ForwardLink link) => _serial(() async {
    if (_stopped || identical(link, _link)) return;
    _link = link;
    await Future.wait([
      for (final runner in _runners.values) runner.attach(link),
    ]);
  });

  /// The connection is gone (reconnecting). Phone ports stay open.
  Future<void> detach() => _serial(() async {
    if (_link == null) return;
    _link = null;
    for (final runner in _runners.values) {
      runner.detach();
    }
  });

  /// Closes every port and connection.
  Future<void> stop() => _serial(() async {
    if (_stopped) return;
    _stopped = true;
    _link = null;
    final runners = _runners.values.toList();
    _runners.clear();
    await Future.wait([for (final runner in runners) runner.close()]);
    _changed();
    await _statusController.close();
  });

  void _changed() {
    if (!_statusController.isClosed) _statusController.add(statuses);
  }
}

class _RuleRunner {
  _RuleRunner(this.rule, this.owner);

  /// Replaced in place when only its name or switch changed.
  ForwardRule rule;
  final PortForwarder owner;

  ForwardStatus status = const ForwardStatus(ForwardState.waiting);
  LocalListener? _listener;
  StreamSubscription<SSHSocket>? _accepting;
  SSHDynamicForward? _socks;
  RemoteListen? _remote;
  StreamSubscription<SSHSocket>? _remoteAccepting;
  final _open = <SSHSocket>{};
  bool _closed = false;
  String? _failure;
  String? _lastError;

  bool get isOpen =>
      !_closed && (_listener != null || _socks != null || _remote != null);

  String get _name => '${rule.type.flag} ${rule.bindPort}';

  void _set(ForwardState state, {String? message}) {
    status = ForwardStatus(
      state,
      message: message,
      connections: _open.length,
      lastError: state == ForwardState.failed ? null : _lastError,
    );
    owner._changed();
  }

  void _refresh() {
    if (_closed) return;
    if (_failure != null) {
      _set(ForwardState.failed, message: _failure);
      return;
    }
    final linked = owner._link != null;
    final ready = switch (rule.type) {
      ForwardType.local => _listener != null && linked,
      ForwardType.dynamic => _socks != null && linked,
      ForwardType.remote => _remote != null,
    };
    _set(ready ? ForwardState.active : ForwardState.waiting);
  }

  Future<void> open() async {
    final problems = rule.validate();
    if (problems.isNotEmpty) {
      _failure = problems.values.first;
      _refresh();
      return;
    }
    try {
      switch (rule.type) {
        case ForwardType.local:
          final listener = await owner.net.listen(rule.bindPort);
          if (_closed) {
            await listener.close();
            return;
          }
          _listener = listener;
          _accepting = listener.connections.listen(_acceptLocal);
        case ForwardType.dynamic:
          final socks = await startDynamicForward(
            bindHost: '127.0.0.1',
            bindPort: rule.bindPort,
            options: const SSHDynamicForwardOptions(),
            dial: (host, port) {
              final link = owner._link;
              if (link == null) {
                throw StateError('Not connected.');
              }
              owner._log('$_name: SOCKS to $host:$port');
              return link.dialSocks(host, port);
            },
          );
          if (_closed) {
            await socks.close();
            return;
          }
          _socks = socks;
        case ForwardType.remote:
          break;
      }
    } on LocalPortException catch (error) {
      _failure = error.message;
    } catch (error) {
      _failure = 'Could not open port ${rule.bindPort}: $error';
    }
    if (_failure != null) owner._log('$_name: $_failure');
    _refresh();
  }

  Future<void> attach(ForwardLink link) async {
    if (_closed || _failure != null) return;
    if (rule.type == ForwardType.remote) {
      _dropRemote();
      try {
        final remote = await link.listenRemote(rule.bindPort);
        if (_closed || owner._link != link) {
          remote?.close();
          return;
        }
        if (remote == null) {
          _set(
            ForwardState.failed,
            message:
                'The server refused port ${rule.bindPort}: it may be in use '
                'or forwarding may be off (AllowTcpForwarding).',
          );
          return;
        }
        _remote = remote;
        _remoteAccepting = remote.connections.listen(_acceptRemote);
      } catch (error) {
        _set(ForwardState.failed, message: 'The server refused: $error');
        return;
      }
    }
    _refresh();
  }

  void detach() {
    _dropRemote();
    _refresh();
  }

  void _dropRemote() {
    unawaited(_remoteAccepting?.cancel());
    _remoteAccepting = null;
    try {
      _remote?.close();
    } catch (_) {
      // The connection that owned it is already gone.
    }
    _remote = null;
  }

  Future<void> _acceptLocal(SSHSocket local) async {
    final link = owner._link;
    if (link == null) {
      local.destroy();
      return;
    }
    _track(local);
    try {
      final remote = await link.dial(rule.targetHost, rule.targetPort);
      if (_closed) {
        remote.destroy();
        local.destroy();
        return;
      }
      _lastError = null;
      _pipe(local, remote);
    } catch (error) {
      _lastError =
          'The server could not open ${rule.targetHost}:${rule.targetPort}: '
          '${describeChannelError(error)}';
      owner._log('$_name: $_lastError');
      local.destroy();
      _open.remove(local);
      _refresh();
    }
  }

  Future<void> _acceptRemote(SSHSocket channel) async {
    _track(channel);
    try {
      final local = await owner.net.connect(rule.targetHost, rule.targetPort);
      if (_closed) {
        local.destroy();
        channel.destroy();
        return;
      }
      _pipe(channel, local);
    } catch (error) {
      owner._log(
        '$_name: the phone could not reach '
        '${rule.targetHost}:${rule.targetPort}: $error',
      );
      channel.destroy();
      _untrack(channel);
    }
  }

  void _track(SSHSocket socket) {
    _open.add(socket);
    _refresh();
  }

  void _untrack(SSHSocket socket) {
    if (_open.remove(socket)) _refresh();
  }

  /// Copies both ways until either side ends, then closes both. [first] is
  /// the tracked side.
  void _pipe(SSHSocket first, SSHSocket second) {
    var finished = false;
    void finish() {
      if (finished) return;
      finished = true;
      unawaited(_quietly(first.close));
      unawaited(_quietly(second.close));
      _untrack(first);
    }

    void Function(List<int>) into(SSHSocket target) => (data) {
      if (finished) return;
      try {
        target.sink.add(data);
      } catch (_) {
        finish();
      }
    };

    first.stream.listen(
      into(second),
      onDone: finish,
      onError: (_) => finish(),
      cancelOnError: true,
    );
    second.stream.listen(
      into(first),
      onDone: finish,
      onError: (_) => finish(),
      cancelOnError: true,
    );
  }

  Future<void> close() async {
    _closed = true;
    _dropRemote();
    await _accepting?.cancel();
    await _quietly(() async => _listener?.close());
    await _quietly(() async => _socks?.close());
    for (final socket in _open.toList()) {
      socket.destroy();
    }
    _open.clear();
    status = ForwardStatus.stopped;
  }
}

/// A short reason for a failed channel open, e.g. "Connection refused".
String describeChannelError(Object error) {
  if (error is SSHChannelOpenError) {
    final text = error.description.trim();
    final reason = text.isNotEmpty
        ? text
        : switch (error.code) {
            1 => 'not allowed by the server (AllowTcpForwarding)',
            2 => 'connect failed',
            3 => 'unknown channel type',
            4 => 'the server is out of resources',
            _ => 'error ${error.code}',
          };
    return error.code == 1 && text.isNotEmpty
        ? '$reason (forwarding may be off: AllowTcpForwarding)'
        : reason;
  }
  if (error is StateError) return error.message;
  return '$error';
}

Future<void> _quietly(Future<void> Function() action) async {
  try {
    await action();
  } catch (_) {
    // Closing something that is already closed.
  }
}
