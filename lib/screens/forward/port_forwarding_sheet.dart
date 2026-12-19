import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:ssh_app/models/forward_rule.dart';
import 'package:ssh_app/models/server_config.dart';
import 'package:ssh_app/providers/forward_providers.dart';
import 'package:ssh_app/providers/terminal_providers.dart';
import 'package:ssh_app/providers/vault_providers.dart';
import 'package:ssh_app/screens/forward/forward_rule_sheet.dart';
import 'package:ssh_app/services/forward/port_forwarder.dart';
import 'package:ssh_app/theme/tokens.dart';

/// The terminal menu's Port forwarding: [server]'s local forwards with a
/// switch each and their live status. They run over the terminal's
/// connection.
Future<void> showPortForwardingSheet(
  BuildContext context, {
  required ServerConfig server,
}) {
  return showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    showDragHandle: true,
    builder: (context) => DraggableScrollableSheet(
      expand: false,
      initialChildSize: 0.6,
      minChildSize: 0.3,
      maxChildSize: 0.92,
      builder: (context, scroll) =>
          PortForwardingPanel(server: server, scrollController: scroll),
    ),
  );
}

/// The sheet's content.
class PortForwardingPanel extends ConsumerWidget {
  const PortForwardingPanel({
    super.key,
    required this.server,
    this.scrollController,
  });

  final ServerConfig server;
  final ScrollController? scrollController;

  List<ForwardRule> _rules(WidgetRef ref) {
    final hosts = ref.watch(serverListProvider).asData?.value;
    for (final host in hosts ?? const <ServerConfig>[]) {
      if (host.id == server.id) return host.forwards;
    }
    return ref.read(portForwardsProvider.notifier).rulesOf(server);
  }

  Future<void> _save(
    BuildContext context,
    WidgetRef ref,
    List<ForwardRule> rules,
  ) async {
    final forwards = ref.read(portForwardsProvider.notifier);
    try {
      await forwards.saveRules(server, rules);
    } catch (error) {
      if (context.mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Could not save the rules: $error')),
        );
      }
    }
  }

  Future<void> _edit(
    BuildContext context,
    WidgetRef ref,
    List<ForwardRule> rules, [
    ForwardRule? rule,
  ]) async {
    final edit = await showForwardRuleSheet(
      context,
      initial: rule,
      others: rules,
    );
    if (edit == null || !context.mounted) return;
    final next = [
      for (final existing in rules)
        if (existing.id != edit.rule.id) existing,
    ];
    if (!edit.delete) {
      final index = rules.indexWhere((r) => r.id == edit.rule.id);
      next.insert(index < 0 ? next.length : index, edit.rule);
    }
    await _save(context, ref, next);
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final rules = _rules(ref);
    final view =
        ref.watch(portForwardsProvider)[server.id] ?? HostForwardsView.none;
    final (connection, connectionColor) = !view.hasSession
        ? ('Rules run while this terminal is connected.', AppColors.muted)
        : view.isLinked
        ? (
            'Over this terminal\'s connection to ${server.label}.',
            AppColors.muted,
          )
        : ('Reconnecting... ports stay open and resume.', AppColors.warn);
    return ListView(
      controller: scrollController,
      padding: const EdgeInsets.fromLTRB(16, 0, 16, 24),
      children: [
        Row(
          children: [
            const Expanded(
              child: Text(
                'Port forwarding',
                style: TextStyle(
                  fontSize: 18,
                  fontWeight: FontWeight.w600,
                  color: AppColors.text,
                ),
              ),
            ),
            FilledButton.tonalIcon(
              key: const ValueKey('forward-add'),
              onPressed: () => unawaited(_edit(context, ref, rules)),
              icon: const Icon(Icons.add, size: 18),
              label: const Text('Add rule'),
            ),
          ],
        ),
        const SizedBox(height: 4),
        Text(
          connection,
          key: const ValueKey('forward-connection'),
          style: TextStyle(fontSize: 13, color: connectionColor),
        ),
        const SizedBox(height: 12),
        if (rules.isEmpty)
          const _Explainer()
        else
          for (final rule in rules)
            _RuleTile(
              key: ValueKey('forward-rule-${rule.id}'),
              rule: rule,
              status: view.statusOf(rule.id),
              hasSession: view.hasSession,
              onToggle: (on) => unawaited(
                _save(context, ref, [
                  for (final r in rules)
                    r.id == rule.id ? r.copyWith(enabled: on) : r,
                ]),
              ),
              onEdit: () => unawaited(_edit(context, ref, rules, rule)),
              onOpen: () => unawaited(
                ref.read(openUrlProvider)(Uri.parse(rule.browserUrl!)),
              ),
            ),
      ],
    );
  }
}

class _RuleTile extends StatelessWidget {
  const _RuleTile({
    super.key,
    required this.rule,
    required this.status,
    required this.hasSession,
    required this.onToggle,
    required this.onEdit,
    required this.onOpen,
  });

  final ForwardRule rule;
  final ForwardStatus status;
  final bool hasSession;
  final ValueChanged<bool> onToggle;
  final VoidCallback onEdit;
  final VoidCallback onOpen;

  (String, Color) get _state {
    if (!rule.enabled) return ('Off', AppColors.muted);
    return switch (status.state) {
      ForwardState.failed => (status.message ?? 'Failed', AppColors.error),
      ForwardState.active when status.connections > 0 => (
        status.connections == 1
            ? '1 connection'
            : '${status.connections} connections',
        AppColors.accent,
      ),
      ForwardState.active => (
        'Listening on ${rule.phoneAddress}',
        AppColors.accent,
      ),
      ForwardState.waiting => (
        hasSession
            ? 'Port open, waiting for the connection...'
            : 'Starts when the terminal connects',
        AppColors.warn,
      ),
      ForwardState.stopped => (
        hasSession ? 'Starting...' : 'Starts when the terminal connects',
        AppColors.muted,
      ),
    };
  }

  @override
  Widget build(BuildContext context) {
    final (stateText, stateColor) = _state;
    final running = rule.enabled && status.state == ForwardState.active;
    final lastError = rule.enabled ? status.lastError : null;
    final address = rule.phoneAddress!;
    return Card(
      margin: const EdgeInsets.only(bottom: 10),
      child: InkWell(
        borderRadius: BorderRadius.circular(AppRadii.card),
        onTap: onEdit,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(14, 10, 8, 8),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          rule.title,
                          style: const TextStyle(
                            fontSize: 15,
                            fontWeight: FontWeight.w600,
                            color: AppColors.text,
                          ),
                        ),
                        if (rule.name.trim().isNotEmpty)
                          Text(
                            rule.summary,
                            style: const TextStyle(
                              fontFamily: AppFonts.mono,
                              fontSize: 12,
                              color: AppColors.muted,
                            ),
                          ),
                      ],
                    ),
                  ),
                  Switch(
                    key: ValueKey('forward-switch-${rule.id}'),
                    value: rule.enabled,
                    onChanged: onToggle,
                  ),
                ],
              ),
              const SizedBox(height: 4),
              Text(
                stateText,
                key: ValueKey('forward-status-${rule.id}'),
                style: TextStyle(fontSize: 13, color: stateColor),
              ),
              if (lastError != null) ...[
                const SizedBox(height: 2),
                Text(
                  lastError,
                  key: ValueKey('forward-error-${rule.id}'),
                  style: const TextStyle(fontSize: 12, color: AppColors.error),
                ),
              ],
              if (running)
                Row(
                  children: [
                    TextButton.icon(
                      key: ValueKey('forward-open-${rule.id}'),
                      onPressed: onOpen,
                      icon: const Icon(Icons.open_in_browser, size: 18),
                      label: const Text('Open in browser'),
                    ),
                    IconButton(
                      tooltip: 'Copy $address',
                      onPressed: () async {
                        await Clipboard.setData(ClipboardData(text: address));
                        if (context.mounted) {
                          ScaffoldMessenger.of(context).showSnackBar(
                            SnackBar(content: Text('Copied $address')),
                          );
                        }
                      },
                      icon: const Icon(Icons.copy, size: 18),
                    ),
                  ],
                ),
            ],
          ),
        ),
      ),
    );
  }
}

class _Explainer extends StatelessWidget {
  const _Explainer();

  @override
  Widget build(BuildContext context) {
    return const Padding(
      padding: EdgeInsets.symmetric(vertical: 16),
      child: Text(
        'No rules yet.\n\n'
        'A local forward makes a port on the server reachable from this '
        'phone. For example, if a web app listens on port 3000 on the '
        'server, add local port 8080 → 127.0.0.1:3000, then open '
        'http://127.0.0.1:8080 in the phone\'s browser.',
        style: TextStyle(fontSize: 14, color: AppColors.muted, height: 1.4),
      ),
    );
  }
}
