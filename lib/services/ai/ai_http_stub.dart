import 'package:ssh_app/services/ai/ai_http_types.dart';

/// The web build (UI testing only) has no AI requests.
Future<HttpReply> postJson(
  Uri uri, {
  required Map<String, String> headers,
  required String body,
}) async {
  throw UnsupportedError('AI requests are not available on the web.');
}
