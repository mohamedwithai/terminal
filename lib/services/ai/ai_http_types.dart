/// Status code and body of an HTTP reply.
typedef HttpReply = ({int status, String body});

/// Posts [body] to [uri]. Tests pass a fake.
typedef PostJson = Future<HttpReply> Function(
  Uri uri, {
  required Map<String, String> headers,
  required String body,
});
