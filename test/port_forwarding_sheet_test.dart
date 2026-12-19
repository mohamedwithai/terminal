import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ssh_app/models/auth_type.dart';
import 'package:ssh_app/models/forward_rule.dart';
import 'package:ssh_app/models/server_config.dart';
import 'package:ssh_app/models/server_credentials.dart';
import 'package:ssh_app/providers/forward_providers.dart';
import 'package:ssh_app/providers/preferences_providers.dart';
import 'package:ssh_app/providers/terminal_providers.dart';
import 'package:ssh_app/providers/vault_providers.dart';
import 'package:ssh_app/screens/forward/port_forwarding_sheet.dart';
import 'package:ssh_app/services/forward/port_forwarder.dart';
import 'package:ssh_app/services/preferences_store.dart';
import 'package:ssh_app/services/vault_service.dart';
import 'package:ssh_app/theme/app_theme.dart';

import 'support/memory_stores.dart';

/// Shows fixed statuses and records saves; saving also updates the host
/// list, as the real one does.
class FakeForwards extends PortForwardsNotifier {
  FakeForwards(this.initial);

  final Map<String, HostForwardsView> initial;
  final saved = <List<ForwardRule>>[];

  @override
  Map<String, HostForwardsView> build() => initial;

  @override
  Future<void> saveRules(ServerConfig server, List<ForwardRule> rules) async {
    saved.add(rules);
    await ref.read(serverListProvider.notifier).saveForwards(server.id, rules);
  }
}

void main() {
  final web = ForwardRule(
    id: 'web',
    type: ForwardType.local,
    bindPort: 8080,
    targetHost: '127.0.0.1',
    targetPort: 3000,
    name: 'Web app',
  );
  final api = ForwardRule(
    id: 'api',
    type: ForwardType.local,
    bindPort: 9090,
    targetHost: '127.0.0.1',
    targetPort: 4000,
  );
  final busy = ForwardRule(
    id: 'busy',
    type: ForwardType.local,
    bindPort: 5432,
    targetHost: 'db',
    targetPort: 5432,
  );
  final off = ForwardRule(
    id: 'off',
    type: ForwardType.local,
    bindPort: 7000,
    targetHost: '127.0.0.1',
    targetPort: 7000,
    enabled: false,
  );
  final server = ServerConfig.create(
    id: 'srv',
    label: 'Box',
    host: 'box',
    username: 'ada',
    authType: AuthType.password,
  ).copyWith(forwards: [web, api, busy, off]);

  Future<(FakeForwards, List<Uri>, VaultService)> pumpPanel(
    WidgetTester tester, {
    bool linked = true,
  }) async {
    final metadata = MemoryMetadataStore();
    final vault = VaultService(
      secureStore: MemorySecureStore(),
      metadataStore: metadata,
    );
    await vault.saveServer(server, const ServerCredentials(password: 'p'));
    await vault.saveForwards(server.id, server.forwards);
    final opened = <Uri>[];
    final forwards = FakeForwards({
      'srv': HostForwardsView(
        statuses: {
          'web': const ForwardStatus(ForwardState.active),
          'api': const ForwardStatus(
            ForwardState.active,
            connections: 2,
            lastError:
                'The server could not open 127.0.0.1:4000: Connection refused',
          ),
          'busy': const ForwardStatus(
            ForwardState.failed,
            message: 'Port 5432 on this phone is already in use. Pick another.',
          ),
        },
        openCount: 2,
        hasSession: true,
        isLinked: linked,
      ),
    });
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          metadataStoreProvider.overrideWithValue(metadata),
          vaultServiceProvider.overrideWithValue(vault),
          preferencesStoreProvider.overrideWithValue(MemoryPreferencesStore()),
          portForwardsProvider.overrideWith(() => forwards),
          openUrlProvider.overrideWithValue((uri) async {
            opened.add(uri);
            return true;
          }),
        ],
        child: MaterialApp(
          theme: AppTheme.dark(),
          home: Scaffold(body: PortForwardingPanel(server: server)),
        ),
      ),
    );
    await tester.pumpAndSettle();
    return (forwards, opened, vault);
  }

  String statusOf(WidgetTester tester, String id) =>
      tester.widget<Text>(find.byKey(ValueKey('forward-status-$id'))).data!;

  testWidgets('shows each rule with its live status', (tester) async {
    final (_, opened, _) = await pumpPanel(tester);

    expect(find.text('Web app'), findsOneWidget);
    expect(find.text('127.0.0.1:8080 → 127.0.0.1:3000'), findsOneWidget);
    expect(statusOf(tester, 'web'), 'Listening on 127.0.0.1:8080');
    expect(statusOf(tester, 'api'), '2 connections');
    expect(
      find.text('The server could not open 127.0.0.1:4000: Connection refused'),
      findsOneWidget,
    );
    expect(statusOf(tester, 'busy'), contains('already in use'));
    expect(statusOf(tester, 'off'), 'Off');
    expect(
      find.textContaining("Over this terminal's connection"),
      findsOneWidget,
    );

    // Only running rules offer the browser.
    expect(find.byKey(const ValueKey('forward-open-busy')), findsNothing);
    expect(find.byKey(const ValueKey('forward-open-off')), findsNothing);
    await tester.tap(find.byKey(const ValueKey('forward-open-web')));
    expect(opened, [Uri.parse('http://127.0.0.1:8080')]);
  });

  testWidgets('says when the connection is coming back', (tester) async {
    await pumpPanel(tester, linked: false);
    expect(find.textContaining('Reconnecting'), findsOneWidget);
  });

  testWidgets('the switch turns a rule off and saves it with the host', (
    tester,
  ) async {
    final (forwards, _, vault) = await pumpPanel(tester);
    await tester.tap(find.byKey(const ValueKey('forward-switch-web')));
    await tester.pumpAndSettle();
    expect(
      forwards.saved.single.firstWhere((r) => r.id == 'web').enabled,
      isFalse,
    );
    expect(statusOf(tester, 'web'), 'Off');
    final stored = (await tester.runAsync(() => vault.getServer('srv')))!;
    expect(stored.forwards.firstWhere((r) => r.id == 'web').enabled, isFalse);
  });

  testWidgets('adds a rule with 127.0.0.1 as the default remote host', (
    tester,
  ) async {
    final (forwards, _, _) = await pumpPanel(tester);
    await tester.tap(find.byKey(const ValueKey('forward-add')));
    await tester.pumpAndSettle();
    final host = tester.widget<TextField>(
      find.byKey(const ValueKey('forward-host')),
    );
    expect(host.controller!.text, '127.0.0.1');

    await tester.enterText(find.byKey(const ValueKey('forward-name')), 'Docs');
    // A port another rule uses is refused.
    await tester.enterText(find.byKey(const ValueKey('forward-bind')), '8080');
    await tester.enterText(
      find.byKey(const ValueKey('forward-target')),
      '8000',
    );
    await tester.tap(find.byKey(const ValueKey('forward-save')));
    await tester.pumpAndSettle();
    expect(find.text('Another rule already uses port 8080.'), findsOneWidget);
    expect(forwards.saved, isEmpty);

    await tester.enterText(find.byKey(const ValueKey('forward-bind')), '8081');
    await tester.tap(find.byKey(const ValueKey('forward-save')));
    await tester.pumpAndSettle();
    final added = forwards.saved.single.last;
    expect(added.name, 'Docs');
    expect(added.type, ForwardType.local);
    expect(added.bindPort, 8081);
    expect(added.targetHost, '127.0.0.1');
    expect(added.targetPort, 8000);
    expect(added.enabled, isTrue);
    expect(find.text('Docs'), findsOneWidget);
  });

  testWidgets('a rule is edited or deleted from its card', (tester) async {
    final (forwards, _, _) = await pumpPanel(tester);
    await tester.tap(find.text('Web app'));
    await tester.pumpAndSettle();
    await tester.enterText(
      find.byKey(const ValueKey('forward-target')),
      '3001',
    );
    await tester.tap(find.byKey(const ValueKey('forward-save')));
    await tester.pumpAndSettle();
    expect(forwards.saved.last.map((r) => r.id), ['web', 'api', 'busy', 'off']);
    expect(forwards.saved.last.first.targetPort, 3001);

    await tester.tap(find.text('Web app'));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('forward-delete')));
    await tester.pumpAndSettle();
    expect(forwards.saved.last.map((r) => r.id), ['api', 'busy', 'off']);
    expect(find.text('Web app'), findsNothing);
  });
}
