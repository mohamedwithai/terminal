import 'dart:convert';

import 'package:ssh_app/services/ai/ai_http.dart';

/// A command proposed for a request in plain words.
class CommandSuggestion {
  const CommandSuggestion({
    required this.command,
    required this.explanation,
    required this.risky,
  });

  final String command;
  final String explanation;

  /// The command deletes, overwrites, reboots or changes permissions widely,
  /// as far as a simple check can tell. The UI warns before inserting it.
  final bool risky;
}

class AiAssistantException implements Exception {
  AiAssistantException(this.message);

  final String message;

  @override
  String toString() => message;
}

/// Turns a request ("find files over 100 MB") into one shell command.
abstract interface class CommandAssistant {
  Future<CommandSuggestion> suggest(String request, {String? context});
}

/// The instructions sent with every request.
const commandSystemPrompt =
    'You turn a request into ONE shell command for a Linux server reached '
    'over SSH (bash unless told otherwise). Reply with JSON only: '
    '{"command": "...", "explanation": "..."}. The command must be a single '
    'line that can be typed at a prompt; join steps with && or pipes. The '
    'explanation is one short sentence in plain words. Prefer safe, '
    'read-only commands when the request allows it. Never add sudo unless '
    'the request needs it. You cannot see the terminal, so a question '
    'about the server or the session ("what is my username", "how much '
    'disk is free", "which folder am I in") is a request for the command '
    'that answers it (whoami, df -h, pwd). Requests may be in any language, '
    'Tamil included; write the explanation in the language of the request. '
    'Only if no command could help, set command to "" and say why in the '
    'explanation.';

/// [CommandAssistant] for any OpenAI-compatible chat completions endpoint
/// (OpenAI, OpenRouter, Groq, a local Ollama with its OpenAI API, ...).
///
/// Only the request text (and the optional short [context] hint) is sent;
/// never terminal output, host names or credentials.
class OpenAiCompatibleAssistant implements CommandAssistant {
  OpenAiCompatibleAssistant({
    required this.baseUrl,
    required this.model,
    required this.apiKey,
    PostJson? post,
    this.timeout = const Duration(seconds: 30),
  }) : _post = post ?? postJson;

  final String baseUrl;
  final String model;
  final String apiKey;
  final Duration timeout;
  final PostJson _post;

  Uri get endpoint {
    final trimmed = baseUrl.trim().replaceAll(RegExp(r'/+$'), '');
    return Uri.parse('$trimmed/chat/completions');
  }

  @override
  Future<CommandSuggestion> suggest(String request, {String? context}) async {
    final text = request.trim();
    if (text.isEmpty) {
      throw AiAssistantException('Describe what you want the command to do.');
    }
    final Uri uri;
    try {
      uri = endpoint;
      if (!uri.hasScheme || uri.host.isEmpty) throw const FormatException();
    } on FormatException {
      throw AiAssistantException(
        'The API address in Settings is not a valid URL.',
      );
    }
    final body = jsonEncode({
      'model': model,
      'temperature': 0,
      'messages': [
        {'role': 'system', 'content': commandSystemPrompt},
        {
          'role': 'user',
          'content': context == null || context.isEmpty
              ? text
              : '$text\n\n(Context: $context)',
        },
      ],
    });
    final HttpReply reply;
    try {
      reply = await _post(
        uri,
        headers: {
          'Content-Type': 'application/json',
          'Authorization': 'Bearer $apiKey',
        },
        body: body,
      ).timeout(timeout);
    } on AiAssistantException {
      rethrow;
    } catch (error) {
      throw AiAssistantException(
        'Could not reach ${uri.host}. Check your connection and the API '
        'address in Settings.',
      );
    }
    if (reply.status == 401 || reply.status == 403) {
      throw AiAssistantException(
        'The API key was refused (${reply.status}). Check it in Settings.',
      );
    }
    if (reply.status == 429) {
      throw AiAssistantException(
        'Too many requests or no credit left (429). Try again later.',
      );
    }
    if (reply.status < 200 || reply.status >= 300) {
      throw AiAssistantException(
        'The AI service answered ${reply.status}. Check the model name and '
        'API address in Settings.',
      );
    }
    final content = _messageContent(reply.body);
    return parseCommandReply(content);
  }

  static String _messageContent(String body) {
    try {
      final json = jsonDecode(body);
      final content = json['choices'][0]['message']['content'];
      if (content is String) return content;
    } catch (_) {
      // Falls through to the error below.
    }
    throw AiAssistantException(
      'The AI service sent an answer I could not read.',
    );
  }
}

/// Reads the model's answer: the JSON asked for, or failing that a code
/// block or the first line.
CommandSuggestion parseCommandReply(String content) {
  var text = content.trim();
  // Some models wrap JSON in a ```json block.
  final fenced = RegExp(r'```(?:json|bash|sh|shell)?\s*([\s\S]*?)```');
  String? command;
  String explanation = '';
  final jsonMatch = RegExp(r'\{[\s\S]*\}').firstMatch(text);
  if (jsonMatch != null) {
    try {
      final json = jsonDecode(jsonMatch.group(0)!);
      if (json is Map) {
        final c = json['command'];
        final e = json['explanation'];
        if (c is String) command = c;
        if (e is String) explanation = e;
      }
    } on FormatException {
      // Not JSON after all.
    }
  }
  if (command == null) {
    final block = fenced.firstMatch(text);
    if (block != null) text = block.group(1)!.trim();
    command = text.split('\n').first.trim();
  }
  command = command.trim().replaceAll(RegExp(r'^\$\s+'), '');
  if (command.contains('\n')) {
    command = command.split('\n').first.trim();
  }
  if (command.isEmpty) {
    throw AiAssistantException(
      explanation.isEmpty
          ? 'No command came back. Try rewording.'
          : explanation,
    );
  }
  return CommandSuggestion(
    command: command,
    explanation: explanation,
    risky: isRiskyCommand(command),
  );
}

final _riskyPatterns = <RegExp>[
  RegExp(r'\brm\s+(-[a-zA-Z]*[rf][a-zA-Z]*\s+)+'),
  RegExp(r'\bmkfs(\.\w+)?\b'),
  RegExp(r'\bdd\s+.*\bof='),
  RegExp(r'\b(shutdown|reboot|poweroff|halt)\b'),
  RegExp(r'\bchmod\s+(-R\s+)?[0-7]*777\b'),
  RegExp(r'\bchown\s+-R\b'),
  RegExp(r'>\s*/dev/sd'),
  RegExp(r':\(\)\s*\{'),
  RegExp(r'\b(systemctl|service)\s+\S*\s*(stop|disable|mask)\b'),
  RegExp(r'\bkill(all)?\s+-9\b'),
  RegExp(
    r'\b(drop\s+(table|database)|truncate\s+table)\b',
    caseSensitive: false,
  ),
  RegExp(r'\bgit\s+(push\s+.*--force|reset\s+--hard|clean\s+-[a-z]*f)'),
  RegExp(r'\bcurl\b.*\|\s*(sudo\s+)?(ba)?sh\b'),
];

/// Whether [command] looks destructive enough to warn about.
bool isRiskyCommand(String command) =>
    _riskyPatterns.any((pattern) => pattern.hasMatch(command));
