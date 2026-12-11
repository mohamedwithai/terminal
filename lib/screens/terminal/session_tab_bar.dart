import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:ssh_app/models/server_config.dart';
import 'package:ssh_app/providers/session_tabs_providers.dart';
import 'package:ssh_app/providers/vault_providers.dart';
import 'package:ssh_app/screens/widgets/host_avatar.dart';
import 'package:ssh_app/services/ssh/ssh_connection_state.dart';
import 'package:ssh_app/theme/tokens.dart';

/// The color of a tab's status dot.
Color tabStatusColor(TabStatus status) => switch (status) {
  TabStatus.connected => AppColors.accent,
  TabStatus.busy => AppColors.warn,
  TabStatus.problem => AppColors.error,
  TabStatus.idle => AppColors.muted,
};

/// How a connection state shows on its tab.
TabStatus tabStatusFor(SSHConnectionState? state, {required bool attempted}) {
  return switch (state?.status) {
    SSHConnectionStatus.connected => TabStatus.connected,
    SSHConnectionStatus.connecting ||
    SSHConnectionStatus.awaitingHostKeyConfirmation ||
    SSHConnectionStatus.reconnecting => TabStatus.busy,
    SSHConnectionStatus.error ||
    SSHConnectionStatus.disconnected => TabStatus.problem,
    null => attempted ? TabStatus.busy : TabStatus.idle,
  };
}

/// Names for the tabs: the host's label, numbered when the same host is
/// open more than once ("Build box", "Build box 2").
List<String> tabLabels(List<SessionTab> tabs) {
  final seen = <String, int>{};
  final totals = <String, int>{};
  for (final tab in tabs) {
    totals.update(tab.server.id, (n) => n + 1, ifAbsent: () => 1);
  }
  return [
    for (final tab in tabs)
      () {
        final n = seen.update(tab.server.id, (n) => n + 1, ifAbsent: () => 1);
        return totals[tab.server.id] == 1
            ? tab.server.label
            : '${tab.server.label} $n';
      }(),
  ];
}

/// Closes [tab]'s session after asking, if it is connected. Only that
/// session ends. Returns whether it was closed.
Future<bool> closeSessionTab(
  BuildContext context,
  WidgetRef ref,
  SessionTab tab, {
  String? label,
}) async {
  if (tab.status == TabStatus.connected || tab.status == TabStatus.busy) {
    final close = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('Close this session?'),
        content: Text(
          'Disconnect from ${label ?? tab.server.label}? Your other sessions '
          'stay open.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(false),
            child: const Text('Stay'),
          ),
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(true),
            child: const Text('Close session'),
          ),
        ],
      ),
    );
    if (close != true) return false;
  }
  ref.read(sessionTabsProvider.notifier).close(tab.id);
  return true;
}

/// Picks a host for a new session. The same host can be picked again.
Future<ServerConfig?> pickHostForSession(
  BuildContext context,
  List<ServerConfig> hosts,
) {
  return showModalBottomSheet<ServerConfig>(
    context: context,
    isScrollControlled: true,
    useSafeArea: true,
    builder: (sheetContext) => SafeArea(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(20, 0, 20, 8),
            child: Text(
              'New session',
              style: Theme.of(sheetContext).textTheme.titleLarge,
            ),
          ),
          if (hosts.isEmpty)
            const Padding(
              padding: EdgeInsets.all(20),
              child: Text('Add a host first.'),
            ),
          Flexible(
            child: ListView(
              shrinkWrap: true,
              children: [
                for (final host in hosts)
                  ListTile(
                    key: ValueKey('new-session-${host.id}'),
                    leading: HostAvatar(server: host),
                    title: Text(host.label),
                    subtitle: Text('${host.username}@${host.host}'),
                    onTap: () => Navigator.of(sheetContext).pop(host),
                  ),
              ],
            ),
          ),
        ],
      ),
    ),
  );
}

/// The shown session as one pill in the terminal dock, with the number of
/// open sessions. Tapping it opens the session switcher: every session (tap
/// to switch, x to close) and New session.
class SessionTabBar extends ConsumerWidget {
  const SessionTabBar({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final state = ref.watch(sessionTabsProvider);
    final labels = tabLabels(state.tabs);
    final index = state.tabs.indexWhere((tab) => tab.id == state.activeId);
    if (index < 0) return const SizedBox.shrink();
    final active = state.tabs[index];
    return Align(
      alignment: Alignment.centerLeft,
      child: SessionPill(
        key: const ValueKey('session-switcher'),
        label: labels[index],
        status: active.status,
        selected: true,
        count: state.tabs.length,
        onTap: () => unawaited(showSessionSwitcher(context, ref)),
      ),
    );
  }
}

/// Every open session, to switch to or close, and New session.
Future<void> showSessionSwitcher(BuildContext context, WidgetRef ref) {
  return showModalBottomSheet<void>(
    context: context,
    useSafeArea: true,
    isScrollControlled: true,
    builder: (sheetContext) => Consumer(
      builder: (context, ref, _) {
        final state = ref.watch(sessionTabsProvider);
        final labels = tabLabels(state.tabs);
        return SafeArea(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(20, 0, 20, 8),
                child: Text(
                  'Sessions',
                  style: Theme.of(context).textTheme.titleLarge,
                ),
              ),
              Flexible(
                child: ListView(
                  shrinkWrap: true,
                  children: [
                    for (final (i, tab) in state.tabs.indexed)
                      ListTile(
                        key: ValueKey('tab-${tab.id}'),
                        selected: tab.id == state.activeId,
                        selectedTileColor: AppColors.accentSoft,
                        leading: HostAvatar(server: tab.server),
                        title: Row(
                          children: [
                            StatusDot(color: tabStatusColor(tab.status)),
                            const SizedBox(width: 8),
                            Flexible(
                              child: Text(
                                labels[i],
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                              ),
                            ),
                          ],
                        ),
                        subtitle: Text(
                          '${tab.server.username}@${tab.server.host}',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        ),
                        trailing: IconButton(
                          icon: Icon(
                            Icons.close,
                            semanticLabel: 'Close ${labels[i]}',
                          ),
                          onPressed: () async {
                            final closed = await closeSessionTab(
                              context,
                              ref,
                              tab,
                              label: labels[i],
                            );
                            if (closed &&
                                sheetContext.mounted &&
                                ref.read(sessionTabsProvider).tabs.isEmpty) {
                              Navigator.of(sheetContext).pop();
                            }
                          },
                        ),
                        onTap: () {
                          ref.read(sessionTabsProvider.notifier).focus(tab.id);
                          Navigator.of(sheetContext).pop();
                        },
                      ),
                  ],
                ),
              ),
              const Divider(height: 1),
              ListTile(
                key: const ValueKey('new-session'),
                leading: const Icon(Icons.add),
                title: const Text('New session'),
                onTap: () async {
                  final hosts = await ref.read(serverListProvider.future);
                  if (!sheetContext.mounted) return;
                  final host = await pickHostForSession(sheetContext, hosts);
                  if (host == null) return;
                  ref.read(sessionTabsProvider.notifier).open(host);
                  if (sheetContext.mounted) Navigator.of(sheetContext).pop();
                },
              ),
            ],
          ),
        );
      },
    ),
  );
}

/// One session in the dock: status dot and host name.
class SessionPill extends StatelessWidget {
  const SessionPill({
    super.key,
    required this.label,
    required this.status,
    required this.selected,
    this.onTap,
    this.onClose,
    this.count = 1,
  });

  final String label;
  final TabStatus status;
  final bool selected;
  final VoidCallback? onTap;
  final VoidCallback? onClose;

  /// Open sessions; shown next to the name when more than one.
  final int count;

  @override
  Widget build(BuildContext context) {
    final close = onClose;
    return Padding(
      padding: const EdgeInsets.only(right: 6),
      child: Material(
        color: selected ? AppColors.surfaceRaised : Colors.transparent,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(20),
          side: BorderSide(
            color: selected ? AppColors.borderStrong : AppColors.border,
          ),
        ),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: onTap,
          onLongPress: close,
          child: Padding(
            padding: EdgeInsets.only(
              left: 12,
              right: selected && close != null ? 2 : 12,
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                StatusDot(color: tabStatusColor(status)),
                const SizedBox(width: 8),
                Flexible(
                  child: Text(
                    label,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 13,
                      color: selected ? AppColors.text : AppColors.muted,
                      fontWeight: selected ? FontWeight.w600 : FontWeight.w400,
                    ),
                  ),
                ),
                if (count > 1) ...[
                  const SizedBox(width: 8),
                  Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 6,
                      vertical: 1,
                    ),
                    decoration: BoxDecoration(
                      color: AppColors.accentSoft,
                      borderRadius: BorderRadius.circular(8),
                    ),
                    child: Text(
                      '$count',
                      key: const ValueKey('session-count'),
                      style: const TextStyle(
                        fontSize: 11,
                        fontWeight: FontWeight.w700,
                        color: AppColors.accent,
                      ),
                    ),
                  ),
                ],
                if (onTap != null && close == null) ...[
                  const SizedBox(width: 2),
                  const Icon(
                    Icons.expand_more,
                    size: 18,
                    color: AppColors.muted,
                  ),
                ],
                if (selected && close != null)
                  InkResponse(
                    onTap: close,
                    radius: 16,
                    child: Padding(
                      padding: const EdgeInsets.all(7),
                      child: Icon(
                        Icons.close,
                        size: 15,
                        color: AppColors.muted,
                        semanticLabel: 'Close $label',
                      ),
                    ),
                  ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
