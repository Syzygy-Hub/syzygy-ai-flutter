import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:syzygy_ai_flutter/syzygy_ai_flutter.dart';

/// A request the fake server received.
class Received {
  Received(this.method, this.path, this.headers, this.body);
  final String method;
  final String path;
  final HttpHeaders headers;
  final String body;

  Map<String, dynamic> get json => jsonDecode(body) as Map<String, dynamic>;
}

/// An HTTP server on 127.0.0.1.
class FakeServer {
  FakeServer._(this._server);

  final HttpServer _server;
  final List<Received> requests = [];

  String get baseUrl => 'http://127.0.0.1:${_server.port}/v1';

  static Future<FakeServer> start(
    FutureOr<void> Function(Received request, HttpResponse response) handler,
  ) async {
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    final fake = FakeServer._(server);
    server.listen((request) async {
      try {
        final received = Received(
          request.method,
          request.uri.path,
          request.headers,
          await utf8.decodeStream(request),
        );
        fake.requests.add(received);
        await handler(received, request.response);
        await request.response.close();
      } catch (_) {
        // The client may have gone away.
      }
    });
    return fake;
  }

  Future<void> close() => _server.close(force: true);
}

void reply(HttpResponse response, Object? body,
    {int status = 200, Map<String, String> headers = const {}}) {
  response.statusCode = status;
  headers.forEach(response.headers.set);
  response.write(body is String ? body : jsonEncode(body));
}

/// Sends [text] as SSE, cut into pieces of [size] bytes.
Future<void> sse(HttpResponse response, String text, {int size = 7}) async {
  response.headers.set('content-type', 'text/event-stream');
  response.bufferOutput = false;
  final bytes = utf8.encode(text);
  for (var i = 0; i < bytes.length; i += size) {
    response.add(
        bytes.sublist(i, i + size > bytes.length ? bytes.length : i + size));
    await response.flush();
    await Future<void>.delayed(const Duration(milliseconds: 1));
  }
}

String events(List<Object> chunks, {bool done = true}) => [
      for (final chunk in chunks) 'data: ${jsonEncode(chunk)}\n\n',
      if (done) 'data: [DONE]\n\n',
    ].join();

Map<String, Object?> delta(Map<String, Object?> value, [String? finish]) => {
      'choices': [
        {'index': 0, 'delta': value, 'finish_reason': finish},
      ],
    };

Map<String, Object?> chatCompletion({
  String? content = 'ok',
  List<Object>? toolCalls,
  String finish = 'stop',
  Object? usage,
  String? reasoning,
}) =>
    {
      'id': 'r1',
      'model': 'm1',
      'choices': [
        {
          'message': {
            'role': 'assistant',
            'content': content,
            if (toolCalls != null) 'tool_calls': toolCalls,
            if (reasoning != null) 'reasoning_content': reasoning,
          },
          'finish_reason': finish,
        },
      ],
      if (usage != null) 'usage': usage,
    };

Map<String, Object?> call(String id, String name, String arguments) => {
      'id': id,
      'type': 'function',
      'function': {'name': name, 'arguments': arguments},
    };

/// A tool built from a function, counting its runs.
class TestTool extends AgentTool {
  TestTool(
    this.name,
    this.run, {
    this.requiresApproval = false,
    this.timeoutMs = 30000,
  });

  final String name;
  final Future<ToolResult> Function(JsonMap arguments) run;
  int runs = 0;

  @override
  final bool requiresApproval;

  @override
  final int timeoutMs;

  @override
  ToolDefinition get definition => ToolDefinition(
        name: name,
        description: 'test tool',
        inputSchema: JsonObject.from({'type': 'object'}).value,
      );

  @override
  Future<ToolResult> execute(JsonMap arguments) {
    runs++;
    return run(arguments);
  }
}
