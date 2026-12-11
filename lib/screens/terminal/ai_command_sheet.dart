import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:ssh_app/providers/ai_providers.dart';
import 'package:ssh_app/providers/preferences_providers.dart';
import 'package:ssh_app/screens/settings/ai_settings_screen.dart';
import 'package:ssh_app/services/ai/command_assistant.dart';
import 'package:ssh_app/theme/tokens.dart';

/// Asks the AI helper for a command and returns it to insert at the prompt
/// (without Enter), or null.
Future<String?> showAiCommandSheet(BuildContext context) {
  return showModalBottomSheet<String>(
    context: context,
    isScrollControlled: true,
    useSafeArea: true,
    builder: (_) => const AiCommandSheet(),
  );
}

/// Describe what you want; get one command, an explanation and a warning
/// when it looks destructive. Nothing runs: Insert types it at the prompt.
class AiCommandSheet extends ConsumerStatefulWidget {
  const AiCommandSheet({super.key});

  @override
  ConsumerState<AiCommandSheet> createState() => _AiCommandSheetState();
}

class _AiCommandSheetState extends ConsumerState<AiCommandSheet> {
  final _request = TextEditingController();
  var _busy = false;
  CommandSuggestion? _result;
  String? _error;

  @override
  void dispose() {
    _request.dispose();
    super.dispose();
  }

  Future<void> _ask(CommandAssistant assistant) async {
    if (_request.text.trim().isEmpty || _busy) return;
    setState(() {
      _busy = true;
      _error = null;
      _result = null;
    });
    try {
      final result = await assistant.suggest(_request.text);
      if (!mounted) return;
      setState(() => _result = result);
    } on AiAssistantException catch (error) {
      if (!mounted) return;
      setState(() => _error = error.message);
    } catch (error) {
      if (!mounted) return;
      setState(() => _error = 'Something went wrong: $error');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final assistant = ref.watch(commandAssistantProvider);
    final settings = ref.watch(appSettingsProvider);
    final host = Uri.tryParse(settings.aiBaseUrl)?.host ?? settings.aiBaseUrl;
    return Padding(
      padding: EdgeInsets.only(bottom: MediaQuery.viewInsetsOf(context).bottom),
      child: SingleChildScrollView(
        padding: const EdgeInsets.fromLTRB(20, 4, 20, 20),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                const Icon(Icons.auto_awesome, color: AppColors.accent),
                const SizedBox(width: 10),
                Flexible(
                  child: Text(
                    'Ask for a command',
                    style: Theme.of(context).textTheme.titleLarge,
                  ),
                ),
              ],
            ),
            const SizedBox(height: 14),
            switch (assistant) {
              AsyncData(value: null) => _NoKey(
                onSetUp: () => Navigator.of(context).push(
                  MaterialPageRoute<void>(
                    builder: (_) => const AiSettingsScreen(),
                  ),
                ),
              ),
              AsyncData(:final value?) => _askForm(value, host),
              AsyncError(:final error) => Text('Could not load: $error'),
              _ => const Center(child: CircularProgressIndicator()),
            },
          ],
        ),
      ),
    );
  }

  Widget _askForm(CommandAssistant assistant, String host) {
    final result = _result;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        TextField(
          key: const ValueKey('ai-request'),
          controller: _request,
          autofocus: true,
          minLines: 1,
          maxLines: 4,
          textInputAction: TextInputAction.send,
          decoration: const InputDecoration(
            hintText: 'e.g. find files over 100 MB in this folder',
          ),
          onSubmitted: (_) => unawaited(_ask(assistant)),
        ),
        const SizedBox(height: 6),
        Text(
          'Only what you type here is sent, to $host. Nothing runs until '
          'you press Enter in the terminal.',
          style: Theme.of(context).textTheme.bodySmall
              ?.copyWith(color: AppColors.muted),
        ),
        const SizedBox(height: 12),
        SizedBox(
          width: double.infinity,
          child: FilledButton.icon(
            key: const ValueKey('ai-ask'),
            onPressed: _busy ? null : () => unawaited(_ask(assistant)),
            icon: _busy
                ? const SizedBox.square(
                    dimension: 16,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  )
                : const Icon(Icons.auto_awesome),
            label: Text(_busy ? 'Thinking…' : 'Get command'),
          ),
        ),
        if (_error != null) ...[
          const SizedBox(height: 12),
          Container(
            width: double.infinity,
            padding: const EdgeInsets.all(12),
            decoration: BoxDecoration(
              color: AppColors.errorSoft,
              borderRadius: BorderRadius.circular(AppRadii.button),
            ),
            child: Text(
              _error!,
              key: const ValueKey('ai-error'),
              style: const TextStyle(color: AppColors.error),
            ),
          ),
        ],
        if (result != null) ...[
          const SizedBox(height: 16),
          Container(
            key: const ValueKey('ai-result'),
            width: double.infinity,
            padding: const EdgeInsets.all(14),
            decoration: BoxDecoration(
              color: AppColors.terminalBackground,
              borderRadius: BorderRadius.circular(AppRadii.button),
              border: Border.all(
                color: result.risky ? AppColors.warn : AppColors.border,
              ),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                SelectableText(
                  result.command,
                  style: const TextStyle(
                    fontFamily: AppFonts.mono,
                    fontSize: 14,
                    color: AppColors.text,
                  ),
                ),
                if (result.explanation.isNotEmpty) ...[
                  const SizedBox(height: 8),
                  Text(
                    result.explanation,
                    style: const TextStyle(color: AppColors.muted),
                  ),
                ],
                if (result.risky) ...[
                  const SizedBox(height: 10),
                  const Row(
                    children: [
                      Icon(
                        Icons.warning_amber_rounded,
                        size: 18,
                        color: AppColors.warn,
                      ),
                      SizedBox(width: 8),
                      Expanded(
                        child: Text(
                          'This can delete or change things. Read it before '
                          'you press Enter.',
                          key: ValueKey('ai-risky'),
                          style: TextStyle(color: AppColors.warn),
                        ),
                      ),
                    ],
                  ),
                ],
              ],
            ),
          ),
          const SizedBox(height: 12),
          Row(
            children: [
              Expanded(
                child: OutlinedButton.icon(
                  onPressed: () {
                    unawaited(
                      Clipboard.setData(ClipboardData(text: result.command)),
                    );
                    ScaffoldMessenger.maybeOf(context)
                        ?.showSnackBar(const SnackBar(content: Text('Copied')));
                  },
                  icon: const Icon(Icons.copy, size: 18),
                  label: const Text('Copy'),
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: FilledButton.icon(
                  key: const ValueKey('ai-insert'),
                  onPressed: () => Navigator.of(context).pop(result.command),
                  icon: const Icon(Icons.keyboard_return, size: 18),
                  label: const Text('Insert'),
                ),
              ),
            ],
          ),
        ],
      ],
    );
  }
}

class _NoKey extends StatelessWidget {
  const _NoKey({required this.onSetUp});

  final VoidCallback onSetUp;

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const Text(
          'Describe what you want in plain words and get the command for it. '
          'This needs an API key from an OpenAI-compatible service (OpenAI, '
          'OpenRouter, Groq, or your own server).',
        ),
        const SizedBox(height: 14),
        SizedBox(
          width: double.infinity,
          child: FilledButton.icon(
            key: const ValueKey('ai-set-up'),
            onPressed: onSetUp,
            icon: const Icon(Icons.key),
            label: const Text('Add an API key'),
          ),
        ),
      ],
    );
  }
}
