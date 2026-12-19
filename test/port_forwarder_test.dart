import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:dartssh2/dartssh2.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ssh_app/models/auth_type.dart';
import 'package:ssh_app/models/forward_rule.dart';
import 'package:ssh_app/models/server_config.dart';
import 'package:ssh_app/models/server_credentials.dart';
import 'package:ssh_app/providers/forward_providers.dart';
import 'package:ssh_app/providers/preferences_providers.dart';
import 'package:ssh_app/providers/vault_providers.dart';
import 'package:ssh_app/services/forward/host_forwards.dart';
import 'package:ssh_app/services/forward/local_net_io.dart';
import 'package:ssh_app/services/forward/port_forwarder.dart';
import 'package:ssh_app/services/preferences_store.dart';
import 'package:ssh_app/services/vault_service.dart';

import 'support/memory_stores.dart';

/// Pretends to be the server: "the server's localhost" is this machine.
class LoopbackLink implements ForwardLink {
  final dialed = <String>[];
  ServerSocket? remoteServer;
  bool refuseRemote = false;

  @override
  Future<SSHSocket> dial(String host, int port) {
    dialed.add('$host:$port');
    return const PlatformLocalNet().connect(host, port);
  }

  @override
  Future<SSHForwardChannel> dialSocks(String host, int port) =>
      throw UnimplementedError();

  @override
  Future<RemoteListen?> listenRemote(int port) async {
    if (refuseRemote) return null;
    final server = await ServerSocket.bind(InternetAddress.loopbackIPv4, port);
    remoteServer = server;
    return _Listen(server);
  }
}

class _Listen implements RemoteListen {
  _Listen(this.server);

  final ServerSocket server;
  final _sub = StreamController<SSHSocket>();

  @override
  Stream<SSHSocket> get connections {
    server.listen((socket) => _sub.add(_Wrap(socket)));
    return _sub.stream;
  }

  @override
  void close() => unawaited(server.close());
}

class _Wrap implements SSHSocket {
  _Wrap(this.socket);

  final Socket socket;

  @override
  Stream<Uint8List> get stream => socket;

  @override
  StreamSink<List<int>> get sink => socket;

  @override
  Future<void> get done => socket.done;

  @override
  Future<void> close() => socket.close();

  @override
  void destroy() => socket.destroy();

  @override
  Future<void> flush() => socket.flush();
}

Future<ServerSocket> echoServer() async {
  final server = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
  server.listen((socket) => socket.listen(socket.add, onDone: socket.close));
  return server;
}

Future<int> freePort() async {
  final probe = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
  final port = probe.port;
  await probe.close();
  return port;
}

/// Sends [text] to [port] and returns what comes back first.
Future<String> roundTrip(int port, String text) async {
  final socket = await Socket.connect(InternetAddress.loopbackIPv4, port);
  socket.add(utf8.encode(text));
  final reply = await socket.first.timeout(const Duration(seconds: 5));
  socket.destroy();
  return utf8.decode(reply);
}

Future<void> settle() => Future<void>.delayed(const Duration(milliseconds: 50));

void main() {
  group('ForwardRule', () {
    test('round-trips through JSON and reads as a sentence', () {
      final rule = ForwardRule.create(
        type: ForwardType.local,
        bindPort: 8080,
        targetPort: 3000,
        name: 'web',
      );
      expect(rule.targetHost, '127.0.0.1');
      expect(rule.enabled, isTrue);
      expect(ForwardRule.fromJson(rule.toJson()), rule);
      final off = rule.copyWith(enabled: false);
      expect(ForwardRule.fromJson(off.toJson()).enabled, isFalse);
      expect(rule.summary, '127.0.0.1:8080 → 127.0.0.1:3000');
      expect(rule.title, 'web');
      expect(rule.copyWith(name: ' ').title, rule.summary);
      expect(rule.browserUrl, 'http://127.0.0.1:8080');
      expect(rule.sameForward(off.copyWith(name: 'x')), isTrue);
      expect(rule.sameForward(rule.copyWith(targetPort: 3001)), isFalse);
    });

    test('validates ports, hosts and clashes with other rules', () {
      final low = ForwardRule.create(
        type: ForwardType.local,
        bindPort: 80,
        targetPort: 80,
      );
      expect(low.validate().keys, ['bindPort']);
      final noTarget = ForwardRule.create(
        type: ForwardType.local,
        bindPort: 8080,
        targetHost: ' ',
      );
      expect(
        noTarget.validate().keys,
        containsAll(['targetHost', 'targetPort']),
      );
      final a = ForwardRule.create(
        type: ForwardType.local,
        bindPort: 8080,
        targetPort: 3000,
      );
      final b = ForwardRule.create(
        type: ForwardType.local,
        bindPort: 8080,
        targetPort: 4000,
      );
      expect(b.validate(others: [a, b])['bindPort'], contains('Another rule'));
      // Itself does not count.
      expect(a.validate(others: [a]), isEmpty);
    });

    test('unreadable rules are skipped', () {
      final rules = forwardRulesFromJson([
        {'id': 'a', 'type': 'local', 'bindPort': 8080, 'targetPort': 1},
        {'id': 'b', 'type': 'teleport', 'bindPort': 1},
        'junk',
      ]);
      expect(rules.map((r) => r.id), ['a']);
    });

    test('are stored with the host', () {
      final rule = ForwardRule.create(
        type: ForwardType.local,
        bindPort: 8080,
        targetPort: 3000,
      );
      final server = ServerConfig.create(
        label: 'Box',
        host: 'box',
        username: 'ada',
        authType: AuthType.password,
      ).copyWith(forwards: [rule]);
      final back = ServerConfig.fromJson(server.toJson());
      expect(back.forwards, [rule]);
      expect(back, server);
      final plain = server.copyWith(forwards: const []);
      expect(plain.toJson().containsKey('forwards'), isFalse);
    });
  });

  group('describeChannelError', () {
    test('explains a refused channel', () {
      expect(
        describeChannelError(SSHChannelOpenError(2, 'Connection refused')),
        'Connection refused',
      );
      expect(
        describeChannelError(SSHChannelOpenError(1, '')),
        contains('AllowTcpForwarding'),
      );
      expect(
        describeChannelError(
          SSHChannelOpenError(1, 'administratively prohibited'),
        ),
        allOf(contains('prohibited'), contains('AllowTcpForwarding')),
      );
    });
  });

  group('PortForwarder', () {
    late ServerSocket echo;
    late PortForwarder forwarder;

    setUp(() async {
      echo = await echoServer();
      forwarder = PortForwarder(net: const PlatformLocalNet());
    });

    tearDown(() async {
      await forwarder.stop();
      await echo.close();
    });

    ForwardRule local(int port, {int? target}) => ForwardRule.create(
      type: ForwardType.local,
      bindPort: port,
      targetPort: target ?? echo.port,
    );

    test('local: waits for a connection, then carries traffic', () async {
      final port = await freePort();
      final rule = local(port);
      await forwarder.update([rule]);
      expect(forwarder.statuses[rule.id]!.state, ForwardState.waiting);
      expect(forwarder.openCount, 1);

      // No connection yet: the phone port is open but drops connections.
      final early = await Socket.connect(InternetAddress.loopbackIPv4, port);
      await expectLater(early.isEmpty, completion(isTrue));

      final link = LoopbackLink();
      await forwarder.attach(link);
      expect(forwarder.statuses[rule.id]!.state, ForwardState.active);
      expect(await roundTrip(port, 'hello'), 'hello');
      expect(link.dialed, ['127.0.0.1:${echo.port}']);
      await settle();
      expect(forwarder.statuses[rule.id]!.connections, 0);

      await forwarder.detach();
      expect(forwarder.statuses[rule.id]!.state, ForwardState.waiting);
    });

    test('a new link after a reconnect carries the next connections', () async {
      final port = await freePort();
      await forwarder.update([local(port)]);
      final first = LoopbackLink();
      await forwarder.attach(first);
      expect(await roundTrip(port, 'one'), 'one');
      await forwarder.detach();
      final second = LoopbackLink();
      await forwarder.attach(second);
      expect(await roundTrip(port, 'two'), 'two');
      expect(first.dialed, hasLength(1));
      expect(second.dialed, hasLength(1));
    });

    test('update closes removed rules and opens new ones', () async {
      final keepPort = await freePort();
      final dropPort = await freePort();
      final keep = local(keepPort);
      final drop = local(dropPort);
      await forwarder.update([keep, drop]);
      await forwarder.attach(LoopbackLink());
      expect(forwarder.openCount, 2);

      // Renaming keeps it running; dropping closes its port.
      await forwarder.update([keep.copyWith(name: 'renamed')]);
      expect(forwarder.openCount, 1);
      expect(forwarder.statuses.keys, [keep.id]);
      await expectLater(
        Socket.connect(InternetAddress.loopbackIPv4, dropPort),
        throwsA(isA<SocketException>()),
      );
      expect(await roundTrip(keepPort, 'still'), 'still');

      // A rule added while connected is attached at once.
      final added = local(dropPort);
      await forwarder.update([keep, added]);
      expect(forwarder.statuses[added.id]!.state, ForwardState.active);
      expect(await roundTrip(dropPort, 'back'), 'back');
    });

    test('a rule can move to a port another rule just freed', () async {
      final port = await freePort();
      final a = local(port);
      await forwarder.update([a]);
      final b = local(port);
      await forwarder.update([b]);
      expect(forwarder.statuses[b.id]!.state, ForwardState.waiting);
    });

    test('a phone port in use fails that rule only', () async {
      final busy = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(busy.close);
      final good = local(await freePort());
      final clash = local(busy.port);
      await forwarder.update([good, clash]);
      await forwarder.attach(LoopbackLink());
      expect(forwarder.statuses[good.id]!.state, ForwardState.active);
      final failed = forwarder.statuses[clash.id]!;
      expect(failed.state, ForwardState.failed);
      expect(failed.message, contains('already in use'));
      expect(forwarder.openCount, 1);
    });

    test('a target the server cannot reach is shown, then cleared', () async {
      final port = await freePort();
      final closed = await freePort();
      final rule = local(port, target: closed);
      await forwarder.update([rule]);
      await forwarder.attach(LoopbackLink());
      final socket = await Socket.connect(InternetAddress.loopbackIPv4, port);
      await expectLater(socket.isEmpty, completion(isTrue));
      await settle();
      final status = forwarder.statuses[rule.id]!;
      expect(status.state, ForwardState.active);
      expect(status.connections, 0);
      expect(
        status.lastError,
        startsWith('The server could not open 127.0.0.1:$closed'),
      );

      // Point it somewhere that works: the next connection clears it.
      final fixed = rule.copyWith(targetPort: echo.port);
      await forwarder.update([fixed]);
      expect(await roundTrip(port, 'ok'), 'ok');
      expect(forwarder.statuses[rule.id]!.lastError, isNull);
    });

    test('remote: the server port reaches a service on the phone', () async {
      final serverPort = await freePort();
      final rule = ForwardRule.create(
        type: ForwardType.remote,
        bindPort: serverPort,
        targetPort: echo.port,
      );
      await forwarder.update([rule]);
      expect(forwarder.statuses[rule.id]!.state, ForwardState.waiting);
      await forwarder.attach(LoopbackLink());
      expect(forwarder.statuses[rule.id]!.state, ForwardState.active);
      expect(await roundTrip(serverPort, 'from server'), 'from server');
    });

    test('stop closes the phone ports', () async {
      final port = await freePort();
      await forwarder.update([local(port)]);
      await forwarder.stop();
      await expectLater(
        Socket.connect(InternetAddress.loopbackIPv4, port),
        throwsA(isA<SocketException>()),
      );
      forwarder = PortForwarder(net: const PlatformLocalNet());
    });
  });

  group('HostForwards', () {
    late ServerSocket echo;
    late HostForwards forwards;

    setUp(() async {
      echo = await echoServer();
      forwards = HostForwards(net: const PlatformLocalNet());
    });

    tearDown(() async {
      await forwards.stop();
      await echo.close();
    });

    test('runs enabled rules only while a session is open', () async {
      final port = await freePort();
      final offPort = await freePort();
      final on = ForwardRule.create(
        type: ForwardType.local,
        bindPort: port,
        targetPort: echo.port,
      );
      final off = ForwardRule.create(
        type: ForwardType.local,
        bindPort: offPort,
        targetPort: echo.port,
        enabled: false,
      );
      await forwards.setRules([on, off]);
      expect(forwards.openCount, 0, reason: 'no terminal yet');

      final session = FakeForwardSession('tab-1')..link = LoopbackLink();
      await forwards.addSession(session);
      expect(forwards.openCount, 1);
      expect(forwards.isLinked, isTrue);
      expect(await roundTrip(port, 'hi'), 'hi');
      await expectLater(
        Socket.connect(InternetAddress.loopbackIPv4, offPort),
        throwsA(isA<SocketException>()),
      );

      // Switching a rule off closes it; on opens it.
      await forwards.setRules([on.copyWith(enabled: false), off]);
      expect(forwards.openCount, 0);
      await forwards.setRules([on, off.copyWith(enabled: true)]);
      expect(forwards.openCount, 2);
      expect(await roundTrip(offPort, 'on'), 'on');

      // The terminal closes: the ports close with it.
      session.isOpen = false;
      await forwards.sync();
      expect(forwards.openCount, 0);
      expect(forwards.hasSession, isFalse);
      await expectLater(
        Socket.connect(InternetAddress.loopbackIPv4, port),
        throwsA(isA<SocketException>()),
      );
    });

    test('re-attaches to the new client after a reconnect', () async {
      final port = await freePort();
      await forwards.setRules([
        ForwardRule.create(
          type: ForwardType.local,
          bindPort: port,
          targetPort: echo.port,
        ),
      ]);
      final old = LoopbackLink();
      final session = FakeForwardSession('tab-1')..link = old;
      await forwards.addSession(session);
      expect(await roundTrip(port, 'a'), 'a');

      // Reconnecting: still open, no client. The port stays open.
      session.link = null;
      await forwards.sync();
      expect(forwards.isLinked, isFalse);
      expect(forwards.openCount, 1);

      final fresh = LoopbackLink();
      session.link = fresh;
      await forwards.sync();
      expect(await roundTrip(port, 'b'), 'b');
      expect(old.dialed, hasLength(1));
      expect(fresh.dialed, hasLength(1), reason: 'the old client is dropped');
    });

    test('stays on one session and moves when it goes', () async {
      final port = await freePort();
      await forwards.setRules([
        ForwardRule.create(
          type: ForwardType.local,
          bindPort: port,
          targetPort: echo.port,
        ),
      ]);
      final first = FakeForwardSession('tab-1')..link = LoopbackLink();
      final second = FakeForwardSession('tab-2')..link = LoopbackLink();
      await forwards.addSession(first);
      await forwards.addSession(second);
      await roundTrip(port, 'x');
      expect((first.link! as LoopbackLink).dialed, hasLength(1));
      expect((second.link! as LoopbackLink).dialed, isEmpty);

      first.isOpen = false;
      await forwards.sync();
      expect(forwards.openCount, 1, reason: 'the port never closed');
      await roundTrip(port, 'y');
      expect((second.link! as LoopbackLink).dialed, hasLength(1));
    });
  });

  group('portForwardsProvider', () {
    final server = ServerConfig.create(
      id: 'srv',
      label: 'Box',
      host: 'box',
      username: 'ada',
      authType: AuthType.password,
    );

    test('saves rules with the host and runs them over the session', () async {
      final echo = await echoServer();
      addTearDown(echo.close);
      final metadata = MemoryMetadataStore();
      final vault = VaultService(
        secureStore: MemorySecureStore(),
        metadataStore: metadata,
      );
      await vault.saveServer(server, const ServerCredentials(password: 'p'));
      final session = FakeForwardSession('tab-1')..link = LoopbackLink();
      final container = ProviderContainer(
        overrides: [
          metadataStoreProvider.overrideWithValue(metadata),
          vaultServiceProvider.overrideWithValue(vault),
          preferencesStoreProvider.overrideWithValue(MemoryPreferencesStore()),
          forwardSessionProvider.overrideWithValue((_) => session),
        ],
      );
      addTearDown(container.dispose);
      await container.read(serverListProvider.future);
      final notifier = container.read(portForwardsProvider.notifier);

      await notifier.attachSession(server, 'tab-1');
      final port = await freePort();
      final rule = ForwardRule.create(
        type: ForwardType.local,
        bindPort: port,
        targetPort: echo.port,
      );
      await notifier.saveRules(server, [rule]);
      await settle();
      expect((await vault.getServer('srv'))!.forwards, [rule]);
      expect(container.read(serverListProvider).value!.single.forwards, [rule]);
      final view = container.read(portForwardsProvider)['srv']!;
      expect(view.statusOf(rule.id).state, ForwardState.active);
      expect(view.hasSession, isTrue);
      expect(container.read(openForwardCountProvider), 1);
      expect(await roundTrip(port, 'ping'), 'ping');

      // Editing the host keeps its rules.
      await vault.saveServer(
        server.copyWith(label: 'Renamed'),
        const ServerCredentials(password: 'p'),
      );
      expect((await vault.getServer('srv'))!.forwards, [rule]);

      await notifier.saveRules(server, [rule.copyWith(enabled: false)]);
      await settle();
      expect(container.read(openForwardCountProvider), 0);
    });
  });
}

class FakeForwardSession implements ForwardSession {
  FakeForwardSession(this.id);

  @override
  final String id;

  @override
  bool isOpen = true;

  @override
  ForwardLink? link;
}
