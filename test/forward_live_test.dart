@Tags(['live'])
library;

import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:ssh_app/models/auth_type.dart';
import 'package:ssh_app/models/forward_rule.dart';
import 'package:ssh_app/models/known_host.dart';
import 'package:ssh_app/models/server_config.dart';
import 'package:ssh_app/models/server_credentials.dart';
import 'package:ssh_app/services/forward/host_forwards.dart';
import 'package:ssh_app/services/forward/local_net_io.dart';
import 'package:ssh_app/services/forward/port_forwarder.dart';
import 'package:ssh_app/services/ssh/host_key_verifier.dart';
import 'package:ssh_app/services/ssh/ssh_connection_service.dart';
import 'package:ssh_app/services/ssh/ssh_connection_state.dart';
import 'package:ssh_app/services/vault_service.dart';

import 'support/memory_stores.dart';

/// LIVE PORT FORWARDING TEST over a terminal-style session. Skipped unless
/// the target is given; there are no default hosts, users or passwords.
///
///   flutter test --tags live --run-skipped test/forward_live_test.dart
///
/// SSH_TEST_HOST, SSH_TEST_USER, SSH_TEST_PORT (default 22), either
/// SSH_TEST_PASSWORD or SSH_TEST_KEY_PATH (+ SSH_TEST_KEY_PASSPHRASE),
/// SSH_TEST_HOST_FINGERPRINT (+ SSH_TEST_HOST_KEY_TYPE), and
/// SSH_TEST_HTTP_PORT: a port where the server itself answers HTTP on
/// 127.0.0.1 (for example `python3 -m http.server`).
void main() {
  final env = Platform.environment;
  final host = env['SSH_TEST_HOST'];
  final user = env['SSH_TEST_USER'];
  final password = env['SSH_TEST_PASSWORD'];
  final keyPath = env['SSH_TEST_KEY_PATH'];
  final fingerprint = env['SSH_TEST_HOST_FINGERPRINT'];
  final httpPort = int.tryParse(env['SSH_TEST_HTTP_PORT'] ?? '');
  final ready =
      host != null &&
      user != null &&
      (password != null || keyPath != null) &&
      fingerprint != null &&
      httpPort != null;

  test('a local forward follows the session across a reconnect', () async {
    if (!ready) {
      markTestSkipped('SSH_TEST_* variables are not set');
      return;
    }
    final server = ServerConfig.create(
      label: 'live',
      host: host,
      port: int.tryParse(env['SSH_TEST_PORT'] ?? '') ?? 22,
      username: user,
      authType: password != null ? AuthType.password : AuthType.privateKey,
    );
    final vault = VaultService(
      secureStore: MemorySecureStore(),
      metadataStore: MemoryMetadataStore(),
    );
    await vault.saveServer(
      server,
      ServerCredentials(
        password: password,
        privateKey: keyPath == null ? null : File(keyPath).readAsStringSync(),
        passphrase: env['SSH_TEST_KEY_PASSPHRASE'],
      ),
    );
    final connections = SSHConnectionService(
      hostKeyVerifier: HostKeyVerifier(
        findKnownHost: (h, p) async => KnownHost(
          host: h,
          port: p,
          keyType: env['SSH_TEST_HOST_KEY_TYPE'] ?? 'ssh-ed25519',
          fingerprint: fingerprint,
          addedAt: DateTime.now(),
        ),
        saveKnownHost: (known) async {},
      ),
      reconnectDelays: const [Duration(milliseconds: 200)],
    );
    addTearDown(connections.dispose);

    final session = connections.getOrCreateSession('tab-1', server);
    await session.connectWith(() => vault.readCredentials(server.id));
    expect(session.state.status, SSHConnectionStatus.connected);

    final forwards = HostForwards(net: const PlatformLocalNet());
    addTearDown(forwards.stop);
    // What the app's provider does on every session change.
    final syncing = connections.changes.listen((_) => forwards.sync());
    addTearDown(syncing.cancel);

    final phonePort = await _freePort();
    final closedPort = await _freePort();
    final web = ForwardRule.create(
      type: ForwardType.local,
      bindPort: phonePort,
      targetPort: httpPort,
    );
    final nothing = ForwardRule.create(
      type: ForwardType.local,
      bindPort: await _freePort(),
      targetPort: closedPort,
    );
    await forwards.setRules([web, nothing]);
    await forwards.addSession(SshForwardSession(connections, 'tab-1'));
    expect(forwards.statuses[web.id]!.state, ForwardState.active);
    expect(await _httpGet(phonePort), startsWith('HTTP/1.'));

    // A target the server cannot reach is reported on the rule.
    final socket = await Socket.connect(
      InternetAddress.loopbackIPv4,
      nothing.bindPort,
    );
    await socket.drain<void>().timeout(const Duration(seconds: 5));
    final failed = forwards.statuses[nothing.id]!;
    expect(failed.state, ForwardState.active);
    expect(failed.lastError, contains('could not open'));
    // ignore: avoid_print
    print('channel open failure reads: ${failed.lastError}');

    // Drop the connection under the session: it reconnects on its own with
    // a new client, and the forward moves to it.
    final old = session.client!;
    old.close();
    await connections.changes
        .where((_) => session.isConnected && session.client != old)
        .first
        .timeout(const Duration(seconds: 20));
    await forwards.sync();
    expect(identical(session.client, old), isFalse);
    expect(forwards.isLinked, isTrue);
    expect(await _httpGet(phonePort), startsWith('HTTP/1.'));

    // The terminal closes: the phone port closes with it.
    connections.closeSession('tab-1');
    await forwards.sync();
    expect(forwards.openCount, 0);
    await expectLater(
      Socket.connect(InternetAddress.loopbackIPv4, phonePort),
      throwsA(isA<SocketException>()),
    );
  }, timeout: const Timeout(Duration(minutes: 2)));
}

Future<int> _freePort() async {
  final probe = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
  final port = probe.port;
  await probe.close();
  return port;
}

Future<String> _httpGet(int port) async {
  final socket = await Socket.connect(InternetAddress.loopbackIPv4, port);
  socket.write('GET / HTTP/1.0\r\nHost: 127.0.0.1\r\n\r\n');
  final bytes = await socket
      .fold<List<int>>([], (all, chunk) => all..addAll(chunk))
      .timeout(const Duration(seconds: 10));
  socket.destroy();
  return utf8.decode(bytes, allowMalformed: true);
}
