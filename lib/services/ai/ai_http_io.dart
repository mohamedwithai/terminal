import 'dart:convert';
import 'dart:io';

import 'package:ssh_app/services/ai/ai_http_types.dart';

/// [PostJson] over dart:io.
Future<HttpReply> postJson(
  Uri uri, {
  required Map<String, String> headers,
  required String body,
}) async {
  final client = HttpClient()..connectionTimeout = const Duration(seconds: 15);
  try {
    final request = await client.postUrl(uri);
    headers.forEach(request.headers.set);
    request.add(utf8.encode(body));
    final response = await request.close();
    final text = await response.transform(utf8.decoder).join();
    return (status: response.statusCode, body: text);
  } finally {
    client.close(force: true);
  }
}
