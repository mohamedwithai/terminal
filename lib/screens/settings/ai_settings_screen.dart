import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:ssh_app/models/app_settings.dart';
import 'package:ssh_app/providers/ai_providers.dart';
import 'package:ssh_app/providers/preferences_providers.dart';
import 'package:ssh_app/theme/tokens.dart';

/// The AI command helper: API key (secure storage), endpoint and model.
class AiSettingsScreen extends ConsumerStatefulWidget {
  const AiSettingsScreen({super.key});

  @override
  ConsumerState<AiSettingsScreen> createState() => _AiSettingsScreenState();
}

class _AiSettingsScreenState extends ConsumerState<AiSettingsScreen> {
  late final _baseUrl = TextEditingController(
    text: ref.read(appSettingsProvider).aiBaseUrl,
  );
  late final _model = TextEditingController(
    text: ref.read(appSettingsProvider).aiModel,
  );
  final _key = TextEditingController();
  var _showKey = false;

  @override
  void dispose() {
    _baseUrl.dispose();
    _model.dispose();
    _key.dispose();
    super.dispose();
  }

  Future<void> _saveEndpoint() async {
    final url = _baseUrl.text.trim();
    final model = _model.text.trim();
    await ref
        .read(appSettingsProvider.notifier)
        .update(
          (current) => current.copyWith(
            aiBaseUrl: url.isEmpty ? AppSettings.defaultAiBaseUrl : url,
            aiModel: model.isEmpty ? AppSettings.defaultAiModel : model,
          ),
        );
  }

  @override
  Widget build(BuildContext context) {
    final saved = ref.watch(aiApiKeyProvider);
    final savedKey = saved.asData?.value;
    return Scaffold(
      appBar: AppBar(title: const Text('AI command helper')),
      body: ListView(
        padding: const EdgeInsets.fromLTRB(16, 8, 16, 32),
        children: [
          const Text(
            'In a terminal, tap ✨ and describe what you want ("show the 10 '
            'biggest folders"). You get one command to check and insert. It '
            'never runs by itself.',
          ),
          const SizedBox(height: 20),
          Text('API key', style: Theme.of(context).textTheme.titleMedium),
          const SizedBox(height: 8),
          if (savedKey != null)
            Card(
              child: ListTile(
                leading: const Icon(Icons.key, color: AppColors.accent),
                title: Text(
                  maskApiKey(savedKey),
                  key: const ValueKey('ai-key-masked'),
                  style: const TextStyle(fontFamily: AppFonts.mono),
                ),
                subtitle: const Text('Saved in secure storage'),
                trailing: TextButton(
                  key: const ValueKey('ai-key-remove'),
                  onPressed: () =>
                      unawaited(ref.read(aiApiKeyProvider.notifier).clear()),
                  child: const Text('Remove'),
                ),
              ),
            )
          else ...[
            TextField(
              key: const ValueKey('ai-key-field'),
              controller: _key,
              obscureText: !_showKey,
              autocorrect: false,
              enableSuggestions: false,
              decoration: InputDecoration(
                labelText: 'Paste your API key',
                suffixIcon: IconButton(
                  tooltip: _showKey ? 'Hide' : 'Show',
                  icon: Icon(
                    _showKey ? Icons.visibility_off : Icons.visibility,
                  ),
                  onPressed: () => setState(() => _showKey = !_showKey),
                ),
              ),
            ),
            const SizedBox(height: 8),
            Align(
              alignment: Alignment.centerRight,
              child: FilledButton(
                key: const ValueKey('ai-key-save'),
                onPressed: () async {
                  await ref.read(aiApiKeyProvider.notifier).save(_key.text);
                  _key.clear();
                  if (!context.mounted) return;
                  ScaffoldMessenger.maybeOf(context)?.showSnackBar(
                    const SnackBar(content: Text('API key saved')),
                  );
                },
                child: const Text('Save key'),
              ),
            ),
          ],
          const SizedBox(height: 24),
          Text('Service', style: Theme.of(context).textTheme.titleMedium),
          const SizedBox(height: 8),
          TextField(
            key: const ValueKey('ai-base-url'),
            controller: _baseUrl,
            keyboardType: TextInputType.url,
            autocorrect: false,
            decoration: const InputDecoration(
              labelText: 'API address (OpenAI-compatible)',
              helperText: 'e.g. https://api.openai.com/v1 or https://openrouter.ai/api/v1',
            ),
            onSubmitted: (_) => unawaited(_saveEndpoint()),
            onEditingComplete: () => unawaited(_saveEndpoint()),
          ),
          const SizedBox(height: 12),
          TextField(
            key: const ValueKey('ai-model'),
            controller: _model,
            autocorrect: false,
            decoration: const InputDecoration(
              labelText: 'Model',
              helperText: 'e.g. gpt-4o-mini',
            ),
            onSubmitted: (_) => unawaited(_saveEndpoint()),
            onEditingComplete: () => unawaited(_saveEndpoint()),
          ),
          const SizedBox(height: 12),
          Align(
            alignment: Alignment.centerRight,
            child: OutlinedButton(
              key: const ValueKey('ai-endpoint-save'),
              onPressed: () async {
                await _saveEndpoint();
                if (!context.mounted) return;
                ScaffoldMessenger.maybeOf(context)
                    ?.showSnackBar(const SnackBar(content: Text('Saved')));
              },
              child: const Text('Save service'),
            ),
          ),
          const SizedBox(height: 24),
          const Text(
            'Privacy: only the words you type into the helper are sent to '
            'this address, never your terminal output, hosts or passwords.',
            style: TextStyle(color: AppColors.muted),
          ),
        ],
      ),
    );
  }
}
