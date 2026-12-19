import 'dart:async';

import 'package:dartssh2/dartssh2.dart';
import 'package:ssh_app/models/forward_rule.dart';
import 'package:ssh_app/services/forward/local_net.dart';
import 'package:ssh_app/services/forward/port_forwarder.dart';
import 'package:ssh_app/services/ssh/ssh_connection_service.dart';

/// A terminal session that a host's forwards can run over.
abstract interface class ForwardSession {
  String get id;

  /// Connected, or getting a lost connection back. A session that is not
  /// open any more is dropped.
  bool get isOpen;

  /// The connection right now, or null while there is none. A reconnect
  /// gives a new link.
  ForwardLink? get link;
}

/// [ForwardSession] over a session in [SSHConnectionService]: whatever
/// [SSHClient] it holds right now, so a reconnect is followed.
class SshForwardSession implements ForwardSession {
  SshForwardSession(this.connections, this.id);

  final SSHConnectionService connections;

  @override
  final String id;

  SSHClient? _client;
  SshForwardLink? _link;

  @override
  bool get isOpen => connections.getSession(id)?.isActive ?? false;

  @override
  ForwardLink? get link {
    final session = connections.getSession(id);
    final client = session == null || !session.isConnected
        ? null
        : session.client;
    if (client == null || client.isClosed) return null;
    if (!identical(client, _client)) {
      _client = client;
      _link = SshForwardLink(client);
    }
    return _link;
  }
}

/// One host's forwards. Enabled rules run while at least one of the host's
/// terminal sessions is open, over the connection of the one that is
/// connected (the same one as long as it stays connected). The phone ports
/// close when the last session closes. No Flutter imports.
class HostForwards {
  HostForwards({required LocalNet net, void Function(String line)? log})
    : _forwarder = PortForwarder(net: net, log: log);

  final PortForwarder _forwarder;
  final _sessions = <String, ForwardSession>{};
  List<ForwardRule> _rules = const [];
  String? _linkedSession;
  bool _stopped = false;

  /// Every rule's status by id, after each change.
  Stream<Map<String, ForwardStatus>> get changes => _forwarder.changes;

  Map<String, ForwardStatus> get statuses => _forwarder.statuses;

  /// Rules running right now (their phone port is open).
  int get openCount => _forwarder.openCount;

  /// Whether a terminal session is open for the rules to run over.
  bool get hasSession => _sessions.values.any((session) => session.isOpen);

  /// Whether the forwards have a connection right now.
  bool get isLinked => _forwarder.link != null;

  List<ForwardRule> get rules => _rules;

  /// Adds a terminal session (again, after it reconnected by hand).
  Future<void> addSession(ForwardSession session) {
    _sessions[session.id] = session;
    return sync();
  }

  /// The host's saved rules; only enabled ones run.
  Future<void> setRules(List<ForwardRule> rules) {
    _rules = List.unmodifiable(rules);
    return sync();
  }

  /// Follows the sessions: drops closed ones, opens or closes ports, and
  /// moves to another connection when the current one is gone. Call it
  /// whenever a session changes.
  Future<void> sync() async {
    if (_stopped) return;
    _sessions.removeWhere((_, session) => !session.isOpen);
    final running = _sessions.isEmpty
        ? const <ForwardRule>[]
        : [
            for (final rule in _rules)
              if (rule.enabled) rule,
          ];
    final link = _pickLink();
    final updated = _forwarder.update(running);
    final linked = link == null ? _forwarder.detach() : _forwarder.attach(link);
    await Future.wait([updated, linked]);
  }

  ForwardLink? _pickLink() {
    final current = _sessions[_linkedSession]?.link;
    if (current != null) return current;
    for (final session in _sessions.values) {
      final link = session.link;
      if (link != null) {
        _linkedSession = session.id;
        return link;
      }
    }
    _linkedSession = null;
    return null;
  }

  Future<void> stop() async {
    _stopped = true;
    _sessions.clear();
    await _forwarder.stop();
  }
}
