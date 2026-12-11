import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:ssh_app/models/server_config.dart';
import 'package:ssh_app/providers/session_tabs_providers.dart';
import 'package:ssh_app/providers/ssh_providers.dart';
import 'package:ssh_app/providers/vault_providers.dart';
import 'package:ssh_app/screens/format.dart';
import 'package:ssh_app/screens/terminal/session_tab_bar.dart';
import 'package:ssh_app/screens/widgets/host_avatar.dart';
import 'package:ssh_app/theme/tokens.dart';

/// Open sessions (tap to return, close one) and recently used hosts.
class ConnectionsScreen extends ConsumerWidget {
  const ConnectionsScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final sessions = ref.watch(sessionTabsProvider);
    final servers = ref.watch(serverListProvider).asData?.value ?? const [];
    final labels = tabLabels(sessions.tabs);
    final recent = [
      for (final s in servers)
        if (s.lastConnectedAt != null) s,
    ]..sort((a, b) => b.lastConnectedAt!.compareTo(a.lastConnectedAt!));
    final clock = ref.watch(clockProvider);
    return Scaffold(
      appBar: AppBar(title: const Text('Connections')),
      body: sessions.tabs.isEmpty && recent.isEmpty
          ? const _Empty()
          : ListView(
              padding: const EdgeInsets.fromLTRB(16, 4, 16, 24),
              children: [
                _SectionTitle(
                  sessions.tabs.isEmpty
                      ? 'Open now'
                      : 'Open now · ${sessions.tabs.length}',
                ),
                if (sessions.tabs.isEmpty)
                  const Padding(
                    padding: EdgeInsets.symmetric(vertical: 8),
                    child: Text(
                      'No open sessions. Tap a host to connect.',
                      style: TextStyle(color: AppColors.muted),
                    ),
                  ),
                for (final (i, tab) in sessions.tabs.indexed)
                  _SessionRow(
                    key: ValueKey('connection-${tab.id}'),
                    tab: tab,
                    label: labels[i],
                    onOpen: () =>
                        ref.read(sessionTabsProvider.notifier).focus(tab.id),
                    onClose: () => unawaited(
                      closeSessionTab(context, ref, tab, label: labels[i]),
                    ),
                  ),
                if (recent.isNotEmpty) ...[
                  const SizedBox(height: 16),
                  const _SectionTitle('Recent'),
                  for (final server in recent.take(10))
                    _RecentRow(
                      key: ValueKey('recent-${server.id}'),
                      server: server,
                      when: formatRelativeTime(
                        server.lastConnectedAt!,
                        clock(),
                      ),
                      onOpen: () => ref
                          .read(sessionTabsProvider.notifier)
                          .openOrFocus(server),
                    ),
                ],
              ],
            ),
    );
  }
}

class _SectionTitle extends StatelessWidget {
  const _SectionTitle(this.text);

  final String text;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(4, 12, 4, 8),
      child: Text(
        text.toUpperCase(),
        style: const TextStyle(
          fontSize: 12,
          letterSpacing: 0.8,
          fontWeight: FontWeight.w600,
          color: AppColors.muted,
        ),
      ),
    );
  }
}

class _SessionRow extends StatelessWidget {
  const _SessionRow({
    super.key,
    required this.tab,
    required this.label,
    required this.onOpen,
    required this.onClose,
  });

  final SessionTab tab;
  final String label;
  final VoidCallback onOpen;
  final VoidCallback onClose;

  @override
  Widget build(BuildContext context) {
    final status = switch (tab.status) {
      TabStatus.connected => 'Connected',
      TabStatus.busy => 'Connecting…',
      TabStatus.problem => 'Disconnected',
      TabStatus.idle => 'Idle',
    };
    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: Material(
        color: AppColors.surface,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(AppRadii.card),
          side: const BorderSide(color: AppColors.border),
        ),
        clipBehavior: Clip.antiAlias,
        child: ListTile(
          contentPadding: const EdgeInsets.fromLTRB(12, 4, 4, 4),
          leading: Stack(
            clipBehavior: Clip.none,
            children: [
              HostAvatar(server: tab.server),
              Positioned(
                right: -2,
                bottom: -2,
                child: Container(
                  padding: const EdgeInsets.all(2),
                  decoration: const BoxDecoration(
                    color: AppColors.surface,
                    shape: BoxShape.circle,
                  ),
                  child: StatusDot(color: tabStatusColor(tab.status)),
                ),
              ),
            ],
          ),
          title: Text(label, maxLines: 1, overflow: TextOverflow.ellipsis),
          subtitle: Text(
            '$status · ${tab.server.username}@${tab.server.host}',
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
          ),
          trailing: IconButton(
            tooltip: 'Close $label',
            icon: const Icon(Icons.close),
            onPressed: onClose,
          ),
          onTap: onOpen,
        ),
      ),
    );
  }
}

class _RecentRow extends StatelessWidget {
  const _RecentRow({
    super.key,
    required this.server,
    required this.when,
    required this.onOpen,
  });

  final ServerConfig server;
  final String when;
  final VoidCallback onOpen;

  @override
  Widget build(BuildContext context) {
    return ListTile(
      contentPadding: const EdgeInsets.symmetric(horizontal: 4),
      leading: HostAvatar(server: server),
      title: Text(server.label, maxLines: 1, overflow: TextOverflow.ellipsis),
      subtitle: Text(
        '${server.username}@${server.host} · $when',
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
      ),
      trailing: const Icon(Icons.chevron_right),
      onTap: onOpen,
    );
  }
}

class _Empty extends StatelessWidget {
  const _Empty();

  @override
  Widget build(BuildContext context) {
    return const Center(
      child: Padding(
        padding: EdgeInsets.all(32),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(Icons.lan_outlined, size: 48, color: AppColors.muted),
            SizedBox(height: 12),
            Text(
              'No connections yet',
              style: TextStyle(fontSize: 17, fontWeight: FontWeight.w600),
            ),
            SizedBox(height: 6),
            Text(
              'Sessions you open show here, and the hosts you used last.',
              textAlign: TextAlign.center,
              style: TextStyle(color: AppColors.muted),
            ),
          ],
        ),
      ),
    );
  }
}
