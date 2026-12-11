import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ssh_app/models/auth_type.dart';
import 'package:ssh_app/models/server_config.dart';
import 'package:ssh_app/models/server_credentials.dart';
import 'package:ssh_app/providers/session_tabs_providers.dart';
import 'package:ssh_app/providers/ssh_providers.dart';
import 'package:ssh_app/providers/vault_providers.dart';
import 'package:ssh_app/screens/connections_screen.dart';
import 'package:ssh_app/services/vault_service.dart';
import 'package:ssh_app/theme/app_theme.dart';

import 'support/memory_stores.dart';

void main() {
  final base = ServerConfig(
    id: '1',
    label: 'Alpha',
    host: 'alpha.example.com',
    port: 22,
    username: 'deploy',
    authType: AuthType.password,
    createdAt: DateTime.utc(2026),
    updatedAt: DateTime.utc(2026),
  );

  Future<(ProviderContainer, VaultService)> pump(WidgetTester tester) async {
    final vault = VaultService(
      secureStore: MemorySecureStore(),
      metadataStore: MemoryMetadataStore(),
    );
    await vault.saveServer(base, const ServerCredentials(password: 'p'));
    await vault.saveServer(
      base.copyWith(id: '2', label: 'Bravo', host: 'bravo.example.com'),
      const ServerCredentials(password: 'p'),
    );
    await vault.saveServer(
      base.copyWith(id: '3', label: 'Charlie'),
      const ServerCredentials(password: 'p'),
    );
    await vault.recordConnected('1', DateTime.utc(2026, 6, 10, 9));
    await vault.recordConnected('2', DateTime.utc(2026, 6, 10, 11));
    final container = ProviderContainer(
      overrides: [
        vaultServiceProvider.overrideWithValue(vault),
        clockProvider.overrideWithValue(() => DateTime.utc(2026, 6, 10, 12)),
      ],
    );
    addTearDown(container.dispose);
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp(
          theme: AppTheme.dark(),
          home: const ConnectionsScreen(),
        ),
      ),
    );
    await tester.pumpAndSettle();
    return (container, vault);
  }

  testWidgets('recent hosts newest first; never-used hosts left out', (
    tester,
  ) async {
    await pump(tester);
    expect(
      find.text('No open sessions. Tap a host to connect.'),
      findsOneWidget,
    );
    expect(find.text('RECENT'), findsOneWidget);
    final bravo = tester.getTopLeft(find.byKey(const ValueKey('recent-2')));
    final alpha = tester.getTopLeft(find.byKey(const ValueKey('recent-1')));
    expect(bravo.dy, lessThan(alpha.dy));
    expect(find.textContaining('1h ago'), findsOneWidget);
    expect(find.textContaining('3h ago'), findsOneWidget);
    expect(find.text('Charlie'), findsNothing);
  });

  testWidgets('open sessions show, tap returns to one, recent opens one', (
    tester,
  ) async {
    final (container, _) = await pump(tester);
    final notifier = container.read(sessionTabsProvider.notifier);
    final tab = notifier.open(base);
    notifier.setStatus(tab.id, TabStatus.connected);
    notifier.hide();
    await tester.pumpAndSettle();

    expect(find.text('OPEN NOW · 1'), findsOneWidget);
    expect(find.text('Connected · deploy@alpha.example.com'), findsOneWidget);
    await tester.tap(find.byKey(ValueKey('connection-${tab.id}')));
    await tester.pump();
    expect(container.read(sessionTabsProvider).visible, isTrue);
    expect(container.read(sessionTabsProvider).activeId, tab.id);

    notifier.hide();
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('recent-2')));
    await tester.pump();
    final state = container.read(sessionTabsProvider);
    expect(state.count, 2);
    expect(state.active!.server.id, '2');
  });

  testWidgets('nothing yet: an empty state', (tester) async {
    final container = ProviderContainer(
      overrides: [
        vaultServiceProvider.overrideWithValue(
          VaultService(
            secureStore: MemorySecureStore(),
            metadataStore: MemoryMetadataStore(),
          ),
        ),
      ],
    );
    addTearDown(container.dispose);
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: const MaterialApp(home: ConnectionsScreen()),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('No connections yet'), findsOneWidget);
  });
}
