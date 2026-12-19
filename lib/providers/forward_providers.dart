import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:ssh_app/models/forward_rule.dart';
import 'package:ssh_app/models/server_config.dart';
import 'package:ssh_app/providers/ssh_providers.dart';
import 'package:ssh_app/providers/vault_providers.dart';
import 'package:ssh_app/services/forward/host_forwards.dart';
import 'package:ssh_app/services/forward/local_net.dart';
import 'package:ssh_app/services/forward/local_net_stub.dart'
    if (dart.library.io) 'package:ssh_app/services/forward/local_net_io.dart';
import 'package:ssh_app/services/forward/port_forwarder.dart';

/// Sockets on the phone. Tests replace it.
final localNetProvider = Provider<LocalNet>((ref) => const PlatformLocalNet());

/// Turns a terminal's session id into the session forwards run over.
/// Tests replace it.
final forwardSessionProvider = Provider<ForwardSession Function(String id)>((
  ref,
) {
  final connections = ref.watch(sshConnectionServiceProvider);
  return (id) => SshForwardSession(connections, id);
});

/// What the UI shows for one host's forwards.
@immutable
class HostForwardsView {
  const HostForwardsView({
    required this.statuses,
    required this.openCount,
    required this.hasSession,
    required this.isLinked,
  });

  static const none = HostForwardsView(
    statuses: {},
    openCount: 0,
    hasSession: false,
    isLinked: false,
  );

  final Map<String, ForwardStatus> statuses;

  /// Rules whose phone port is open.
  final int openCount;

  /// A terminal session to the host is open.
  final bool hasSession;

  /// That session is connected right now (not reconnecting).
  final bool isLinked;

  ForwardStatus statusOf(String ruleId) =>
      statuses[ruleId] ?? ForwardStatus.stopped;
}

/// Port forwards by host id. They run over the host's terminal sessions
/// (see [PortForwardsNotifier.attachSession]) and follow their reconnects.
final portForwardsProvider =
    NotifierProvider<PortForwardsNotifier, Map<String, HostForwardsView>>(
      PortForwardsNotifier.new,
    );

/// Rules running right now, over all hosts; the notification shows it.
final openForwardCountProvider = Provider<int>((ref) {
  return ref
      .watch(portForwardsProvider)
      .values
      .fold(0, (sum, view) => sum + view.openCount);
});

class PortForwardsNotifier extends Notifier<Map<String, HostForwardsView>> {
  final _hosts = <String, HostForwards>{};

  @override
  Map<String, HostForwardsView> build() {
    final connections = ref.watch(sshConnectionServiceProvider);
    final changes = connections.changes.listen((_) {
      for (final MapEntry(key: id, value: forwards) in _hosts.entries) {
        unawaited(forwards.sync().then((_) => _publish(id)));
      }
    });
    ref.onDispose(() {
      unawaited(changes.cancel());
      for (final forwards in _hosts.values) {
        unawaited(forwards.stop());
      }
      _hosts.clear();
    });
    return const {};
  }

  /// Lets [server]'s enabled rules run over the terminal session
  /// [sessionId]. Call it each time that session connects; calling again
  /// changes nothing.
  Future<void> attachSession(ServerConfig server, String sessionId) async {
    final session = ref.read(forwardSessionProvider)(sessionId);
    final forwards = _forwardsFor(server);
    await forwards.addSession(session);
    _publish(server.id);
  }

  /// Saves [server]'s rules and applies them at once: switched-off or
  /// deleted rules close, switched-on ones open if a session is open.
  Future<void> saveRules(ServerConfig server, List<ForwardRule> rules) async {
    final list = ref.read(serverListProvider.notifier);
    final forwards = _forwardsFor(server);
    await Future.wait([
      forwards.setRules(rules),
      list.saveForwards(server.id, rules),
    ]);
    _publish(server.id);
  }

  /// The host's saved rules: the host list's copy, which is the newest.
  List<ForwardRule> rulesOf(ServerConfig server) {
    final forwards = _hosts[server.id];
    if (forwards != null) return forwards.rules;
    try {
      final saved = ref.read(serverListProvider).asData?.value;
      for (final host in saved ?? const <ServerConfig>[]) {
        if (host.id == server.id) return host.forwards;
      }
    } catch (error) {
      // No host list (some tests); the given copy is the next best.
      debugPrint('Host list unavailable for forwards: $error');
    }
    return server.forwards;
  }

  /// Stops a deleted host's forwards.
  Future<void> forget(String serverId) async {
    final forwards = _hosts.remove(serverId);
    state = {...state}..remove(serverId);
    await forwards?.stop();
  }

  HostForwards _forwardsFor(ServerConfig server) {
    final existing = _hosts[server.id];
    if (existing != null) return existing;
    final rules = rulesOf(server);
    final forwards = HostForwards(
      net: ref.read(localNetProvider),
      log: (line) => debugPrint('forward ${server.label}: $line'),
    );
    _hosts[server.id] = forwards;
    forwards.changes.listen((_) => _publish(server.id));
    unawaited(forwards.setRules(rules));
    return forwards;
  }

  void _publish(String serverId) {
    final forwards = _hosts[serverId];
    if (forwards == null) return;
    state = {
      ...state,
      serverId: HostForwardsView(
        statuses: forwards.statuses,
        openCount: forwards.openCount,
        hasSession: forwards.hasSession,
        isLinked: forwards.isLinked,
      ),
    };
  }
}
