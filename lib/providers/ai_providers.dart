import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:ssh_app/providers/preferences_providers.dart';
import 'package:ssh_app/providers/vault_providers.dart';
import 'package:ssh_app/services/ai/ai_http.dart';
import 'package:ssh_app/services/ai/command_assistant.dart';

/// Secure-store key of the AI API key. Never in the preferences store.
const aiApiKeyStorageKey = 'ai_api_key';

/// How AI requests are posted. Tests replace it with a fake.
final aiPostProvider = Provider<PostJson>((ref) => postJson);

final aiApiKeyProvider = AsyncNotifierProvider<AiApiKeyNotifier, String?>(
  AiApiKeyNotifier.new,
);

/// The API key for the AI command helper, in secure storage.
class AiApiKeyNotifier extends AsyncNotifier<String?> {
  @override
  Future<String?> build() async {
    final store = ref.watch(secureStoreProvider);
    final String? key;
    try {
      key = await store.read(aiApiKeyStorageKey);
    } catch (_) {
      // No secure storage (some test setups, insecure web pages).
      return null;
    }
    return (key == null || key.trim().isEmpty) ? null : key;
  }

  Future<void> save(String key) async {
    final trimmed = key.trim();
    if (trimmed.isEmpty) return clear();
    await ref.read(secureStoreProvider).write(aiApiKeyStorageKey, trimmed);
    state = AsyncData(trimmed);
  }

  Future<void> clear() async {
    await ref.read(secureStoreProvider).delete(aiApiKeyStorageKey);
    state = const AsyncData(null);
  }
}

/// The assistant for the saved settings, or null without an API key.
final commandAssistantProvider = FutureProvider<CommandAssistant?>((ref) async {
  final key = await ref.watch(aiApiKeyProvider.future);
  if (key == null) return null;
  final settings = ref.watch(appSettingsProvider);
  return OpenAiCompatibleAssistant(
    baseUrl: settings.aiBaseUrl,
    model: settings.aiModel,
    apiKey: key,
    post: ref.watch(aiPostProvider),
  );
});

/// Hides all but the last four characters of [key].
String maskApiKey(String key) {
  if (key.length <= 8) return '•' * key.length;
  return '${'•' * 8}${key.substring(key.length - 4)}';
}
