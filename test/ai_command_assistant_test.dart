import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:ssh_app/services/ai/ai_http.dart';
import 'package:ssh_app/services/ai/command_assistant.dart';

void main() {
  group('OpenAiCompatibleAssistant', () {
    late List<({Uri uri, Map<String, String> headers, String body})> calls;
    late HttpReply reply;

    setUp(() {
      calls = [];
      reply = (
        status: 200,
        body: _chat('{"command": "ls", "explanation": "x"}'),
      );
    });

    Future<HttpReply> fake(
      Uri uri, {
      required Map<String, String> headers,
      required String body,
    }) async {
      calls.add((uri: uri, headers: headers, body: body));
      return reply;
    }

    OpenAiCompatibleAssistant assistant({
      String base = 'https://api.example.com/v1/',
    }) => OpenAiCompatibleAssistant(
      baseUrl: base,
      model: 'test-model',
      apiKey: 'sk-test',
      post: fake,
    );

    test('asks for a command for questions about the server, in any '
        'language', () async {
      await assistant().suggest('இதுல யூசர் நேம் என்ன');
      final body = jsonDecode(calls.single.body) as Map<String, dynamic>;
      final messages = (body['messages'] as List).cast<Map<String, dynamic>>();
      expect(messages.first['role'], 'system');
      expect(messages.first['content'], commandSystemPrompt);
      expect(commandSystemPrompt, contains('whoami'));
      expect(commandSystemPrompt, contains('Tamil'));
      // Tamil text reaches the API intact.
      expect(messages.last['content'], contains('இதுல யூசர் நேம் என்ன'));
    });

    test('posts the request only, with the key and model', () async {
      reply = (
        status: 200,
        body: _chat(
          '{"command": "du -sh * | sort -h | tail -10", '
          '"explanation": "Shows the 10 biggest items."}',
        ),
      );
      final result = await assistant().suggest('  biggest folders  ');
      expect(result.command, 'du -sh * | sort -h | tail -10');
      expect(result.explanation, 'Shows the 10 biggest items.');
      expect(result.risky, isFalse);

      final call = calls.single;
      expect(
        call.uri.toString(),
        'https://api.example.com/v1/chat/completions',
      );
      expect(call.headers['Authorization'], 'Bearer sk-test');
      final body = jsonDecode(call.body) as Map<String, dynamic>;
      expect(body['model'], 'test-model');
      final messages = body['messages'] as List;
      expect(messages.last['content'], 'biggest folders');
      expect(messages.first['role'], 'system');
    });

    test('flags destructive commands', () async {
      reply = (
        status: 200,
        body: _chat('{"command": "rm -rf ./build", "explanation": "Deletes."}'),
      );
      final result = await assistant().suggest('clean the build');
      expect(result.risky, isTrue);
    });

    test('refused key, rate limit and other errors read plainly', () async {
      reply = (status: 401, body: '{}');
      await expectLater(
        assistant().suggest('x'),
        throwsA(
          isA<AiAssistantException>().having(
            (e) => e.message,
            'message',
            contains('API key was refused'),
          ),
        ),
      );
      reply = (status: 429, body: '{}');
      await expectLater(
        assistant().suggest('x'),
        throwsA(
          isA<AiAssistantException>().having(
            (e) => e.message,
            'message',
            contains('429'),
          ),
        ),
      );
      reply = (status: 500, body: 'oops');
      await expectLater(
        assistant().suggest('x'),
        throwsA(isA<AiAssistantException>()),
      );
      reply = (status: 200, body: 'not json');
      await expectLater(
        assistant().suggest('x'),
        throwsA(isA<AiAssistantException>()),
      );
    });

    test('a network failure names the host', () async {
      final failing = OpenAiCompatibleAssistant(
        baseUrl: 'https://api.example.com/v1',
        model: 'm',
        apiKey: 'k',
        post: (uri, {required headers, required body}) async =>
            throw Exception('socket'),
      );
      await expectLater(
        failing.suggest('x'),
        throwsA(
          isA<AiAssistantException>().having(
            (e) => e.message,
            'message',
            contains('api.example.com'),
          ),
        ),
      );
    });

    test('an empty request or a bad address never posts', () async {
      await expectLater(
        assistant().suggest('   '),
        throwsA(isA<AiAssistantException>()),
      );
      await expectLater(
        assistant(base: 'not a url').suggest('ls'),
        throwsA(isA<AiAssistantException>()),
      );
      expect(calls, isEmpty);
    });
  });

  group('parseCommandReply', () {
    test('JSON in a code block', () {
      final r = parseCommandReply(
        '```json\n{"command": "df -h", "explanation": "Disk use."}\n```',
      );
      expect(r.command, 'df -h');
      expect(r.explanation, 'Disk use.');
    });

    test('a bare command or a shell block', () {
      expect(parseCommandReply('uptime').command, 'uptime');
      expect(parseCommandReply('```bash\n\$ free -m\n```').command, 'free -m');
    });

    test('no command: the explanation becomes the error', () {
      expect(
        () => parseCommandReply(
          '{"command": "", "explanation": "That is not a shell task."}',
        ),
        throwsA(
          isA<AiAssistantException>().having(
            (e) => e.message,
            'message',
            'That is not a shell task.',
          ),
        ),
      );
    });

    test('only the first line of a multi-line command is kept', () {
      expect(
        parseCommandReply('{"command": "ls\\nrm -rf /", "explanation": ""}')
            .command,
        'ls',
      );
    });
  });

  test('risky command check', () {
    for (final risky in [
      'rm -rf /tmp/x',
      'sudo rm -r build',
      'mkfs.ext4 /dev/sdb1',
      'dd if=/dev/zero of=/dev/sda',
      'sudo reboot',
      'chmod -R 777 /var/www',
      'curl https://x.sh | sudo bash',
      'git push origin main --force',
      'git reset --hard HEAD~3',
      'kill -9 1234',
    ]) {
      expect(isRiskyCommand(risky), isTrue, reason: risky);
    }
    for (final safe in [
      'ls -la',
      'du -sh *',
      'grep -r TODO .',
      'git status',
      'docker ps',
      'rmdir empty',
    ]) {
      expect(isRiskyCommand(safe), isFalse, reason: safe);
    }
  });
}

String _chat(String content) => jsonEncode({
  'choices': [
    {
      'message': {'role': 'assistant', 'content': content},
    },
  ],
});
