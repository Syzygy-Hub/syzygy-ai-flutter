[![Flutter](https://img.shields.io/badge/Flutter-Dart-7F77DD?style=flat)](https://flutter.dev/) [![Dart](https://img.shields.io/badge/Dart-3.9-1D9E75?logo=dart&logoColor=white&style=flat)](https://dart.dev) [![CI](https://img.shields.io/github/actions/workflow/status/Syzygy-Hub/syzygy-ai-flutter/ci.yml?label=ci&style=flat)](https://github.com/Syzygy-Hub/syzygy-ai-flutter/actions/workflows/ci.yml) [![Version](https://img.shields.io/badge/version-3.5.7-D85A30?style=flat)](https://github.com/Syzygy-Hub/syzygy-ai-flutter/releases) [![License](https://img.shields.io/badge/License-MIT-green?style=flat)](LICENSE)

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="https://raw.githubusercontent.com/Syzygy-Hub/.github/main/brand/assets/banners/syzygy-banner-dark-1200.png">
  <img src="https://raw.githubusercontent.com/Syzygy-Hub/.github/main/brand/assets/banners/syzygy-banner-light-1200.png" alt="Syzygy" width="600">
</picture>

# syzygy-ai-flutter

The AI layer of the Syzygy ecosystem for Flutter: LLM providers, a tool-calling agent, in-memory memory and search, and the AI contracts.

## About

syzygy-ai-flutter connects a Flutter app to a language model through one `LLMProvider` interface, with OpenAI-compatible, Claude, custom and fake providers, and builds tool calling, memory and search on top. It depends on Foundation only and has no third-party dependencies or provider SDKs.

### Ecosystem

Part of the Syzygy cross-platform mobile ecosystem. See the [ecosystem architecture](https://github.com/Syzygy-Hub/.github/blob/main/engineering/architecture/syzygy-ecosystem.md).

## Platforms

| Platform | Min Version | Package Manager | Status |
|---|---|---|---|
| Flutter | Dart SDK 3.9+ | pub.dev | ✅ Supported |

## Requirements

- Dart SDK `>=3.9.0 <4.0.0` (no Flutter SDK dependency)

### Dependencies

`syzygy-foundation-flutter` 3.5.0 or later.

## Installation

```yaml
dependencies:
  syzygy_ai_flutter: ^3.5.7
```

```dart
import 'package:syzygy_ai_flutter/syzygy_ai_flutter.dart';
```

## Architecture

**Module structure:**

- `syzygy_ai_flutter.dart` — the single library: contracts, providers, agent, memory and RAG

**Depends on:** syzygy-foundation-flutter

**Used by:** apps, such as syzygy-base-flutter

## Modules

| Type | Description |
|---|---|
| `LLMProvider` | `complete` and `stream` over an LLM backend |
| `OpenAICompatibleProvider` | `LLMProvider` for any OpenAI chat completions server |
| `ClaudeProvider` | `LLMProvider` for the Claude Messages API |
| `CustomLLMProvider` | `LLMProvider` for any other server, from your own request and response mapping |
| `FakeLLMProvider` | Deterministic replies with no key or network, for demos and tests |
| `Agent` / `AgentProtocol` | Tool-calling loop |
| `InMemoryMemoryManager` | `NamespacedMemoryManager` kept in memory |
| `InMemoryRAGProvider` | `RAGProvider` that searches documents kept in memory |
| `MemoryManager` / `NamespacedMemoryManager` | Conversation memory (contract) |
| `RAGProvider` | Retrieval (contract); cap results with `RAGOptions.maxResults` (default 10) |
| `EmbeddingProvider` | Text embeddings (contract only; no implementation here) |

### Connection rules

- Plain `http` is accepted only for `localhost`, `127.0.0.1` and `[::1]` unless `allowInsecureHttp` (default off) is set on the OpenAI-style, Claude or custom connector.
- The OpenAI-style base URL includes `/v1`. A base URL with `user@host` is refused, and its trailing slashes are ignored.
- Requests are never retried and nothing is logged. Redirects are not followed, so the key cannot leak to another host (see Platform Notes where the platform differs).
- The timeout (default 60 s) limits a whole `complete` call, including the key function and building the request; for `stream` it limits each wait for data.

### Errors

Providers and agents throw `AIError`, with a `code`, and where known `status`, `retryAfterMs` (from `retry-after` on any error status) and `cause`. The codes are the same strings on every Syzygy platform: `authentication`, `permission_denied`, `rate_limited`, `network`, `timeout`, `invalid_request`, `not_found`, `context_length_exceeded`, `provider`, `invalid_response`, `stream_interrupted`, `cancelled`.

Error messages never contain the key, or a header value of yours of 4 characters or more, with or without its scheme (`Bearer`): it reads `[redacted]`. An `AIError` thrown by your key function passes through unchanged. `toSyzygyError()` gives the Foundation `SyzygyError` view, so error screens can take it and `isRetryable` works.

## Usage

### API keys

**Never put a provider key inside an app.** Anyone can extract it and spend your money. In production, point the base URL at your own server, which holds the key and checks the app user's login: send that login token in `headers` and give no `apiKey`. A key in the app is acceptable only for local testing, or when each user enters their own (keep it in secure storage).

```dart
import 'package:syzygy_ai_flutter/syzygy_ai_flutter.dart';

LLMProvider providerFor(String userToken) => OpenAICompatibleProvider(
      baseUrl: 'https://api.your-app.example/v1',
      headers: {'Authorization': 'Bearer $userToken'},
    );
```

### Quick start

```dart
import 'dart:io';

import 'package:syzygy_ai_flutter/syzygy_ai_flutter.dart';

Future<void> main() async {
  final provider = OpenAICompatibleProvider(
    baseUrl: 'https://api.openai.com/v1',
    // Local testing only. See "API keys" below.
    apiKey: () async => Platform.environment['OPENAI_API_KEY'],
  );

  final response = await provider.complete(LLMRequest(
    model: 'your-model',
    messages: [LLMMessage.fromText(MessageRole.user, 'Say hello')],
  ));
  print(response.content);
}
```

### Streaming

```dart
import 'dart:io';

import 'package:syzygy_ai_flutter/syzygy_ai_flutter.dart';

Future<void> printStream(LLMProvider provider) async {
  final events = provider.stream(LLMRequest(
    model: 'your-model',
    messages: [LLMMessage.fromText(MessageRole.user, 'Tell me a story')],
  ));
  await for (final event in events) {
    switch (event) {
      case TextDelta(:final text):
        stdout.write(text);
      case StreamDone(:final response):
        print('Finished: ${response.finishReason}');
      case ThinkingDelta() ||
            ToolCallStart() ||
            ToolCallDelta() ||
            ToolCallEnd() ||
            UsageEvent():
        break;
    }
  }
}
```

A successful stream ends with exactly one done event carrying the full response. A failure throws, with no done event. Cancelling aborts the request.

### Tools and agent

```dart
import 'package:syzygy_ai_flutter/syzygy_ai_flutter.dart';

class AddTool extends AgentTool {
  @override
  ToolDefinition get definition => ToolDefinition(
        name: 'add',
        description: 'Adds two numbers',
        inputSchema: JsonObject.from({
          'type': 'object',
          'properties': {
            'a': {'type': 'number'},
            'b': {'type': 'number'},
          },
          'required': ['a', 'b'],
        }).value,
      );

  @override
  Future<ToolResult> execute(JsonMap arguments) async {
    final a = arguments['a']?.numberValue;
    final b = arguments['b']?.numberValue;
    if (a == null || b == null) {
      return const ToolResult(output: 'a and b are required', isError: true);
    }
    return ToolResult(output: JsonNumber(a + b).stringify());
  }
}

Future<void> runAgent(LLMProvider provider) async {
  final agent = Agent(
    provider: provider,
    model: 'your-model',
    systemPrompt: 'Use the tools for arithmetic.',
    // Asked for tools whose `requiresApproval` is true.
    approve: (call) async => false,
  );
  final result = await agent.run(AgentRequest(
    input: 'What is 2 + 3?',
    tools: [AddTool()],
    maxSteps: 5,
  ));
  print('${result.stopReason}: ${result.finalAnswer}');
}
```

- `maxSteps` (default 10) is the maximum number of model calls. Tools requested by the last allowed response are not run, and the stop reason is max steps. `maxTotalTokens` works the same way, and `timeoutMs` limits a whole run.
- A tool that requires approval runs only if the `approve` callback returns true; no callback means denied.
- An unknown tool, bad arguments, a denial, a tool timeout (`timeoutMs`, default 30 s) or a thrown error is reported to the model and the loop goes on. Exception text is never sent to the model.
- `result.messages` is the transcript without the system prompt; pass it as `history` to continue.

### Handling errors

```dart
import 'package:syzygy_ai_flutter/syzygy_ai_flutter.dart';

Future<String> ask(LLMProvider provider, AICancellationToken token) async {
  try {
    final response = await provider.complete(LLMRequest(
      model: 'your-model',
      messages: [LLMMessage.fromText(MessageRole.user, 'Hi')],
      timeoutMs: 20000,
      cancellationToken: token, // token.cancel() aborts the request
    ));
    return response.content;
  } on AIError catch (e) {
    if (e.code == AIErrorCode.rateLimited) {
      return 'Try again in ${e.retryAfterMs ?? 1000} ms';
    }
    rethrow;
  }
}
```

### Claude

```dart
import 'dart:io';

import 'package:syzygy_ai_flutter/syzygy_ai_flutter.dart';

LLMProvider claude() => ClaudeProvider(
      // Local testing only. See "API keys" below.
      apiKey: () async => Platform.environment['ANTHROPIC_API_KEY'],
    );
```

It posts to `{baseUrl}/v1/messages` (default `https://api.anthropic.com`) with `anthropic-version: 2026-10-21`. The model comes from the request; without a `maxTokens`, 16000 is sent.

- `temperature` and `topP` are never sent: this API version rejects them.
- The JSON schema response format works. The plain JSON-object format and file parts are `invalid_request` errors.
- Thinking parts are returned but never sent back.
- The library's `anthropic-version` and `content-type` win over your headers, an `x-api-key` among them is ignored, and an empty system message is not sent. A reply that names no model reports the requested one.
- Errors inside a 2xx reply or the stream map by type as the HTTP statuses do; "prompt is too long" is `context_length_exceeded`. A reply to `stream` that is not an event stream is `stream_interrupted`, and a tool call without a name is `invalid_response`.

### Any other server

You say how to build the request and read the reply; the library does transport, the HTTPS rule, timeouts, cancellation, HTTP errors (mapped as for the OpenAI-style connector) and the "stream ended early" error. `Content-Type: application/json` is added when your request has none. The stream reader gets blank lines too. Only a final `done` with no parts and no tool calls is filled from the earlier events (with thinking, text and tool calls, plus usage if it had none); otherwise it is kept as is.

```dart
import 'dart:convert';

import 'package:syzygy_ai_flutter/syzygy_ai_flutter.dart';

LLMProvider custom() => CustomLLMProvider(CustomLLMSpec(
      buildRequest: (request, {required stream}) => CustomHttpRequest(
        url: 'https://api.your-app.example/chat',
        body: jsonEncode({
          'prompt': request.messages.last.text,
          'stream': stream,
        }),
      ),
      readResponse: (body) => LLMResponse(parts: [
        TextPart((jsonDecode(body) as Map)['reply'] as String),
      ]),
      // One reader per stream. It ends the reply with `StreamDone`.
      newStreamReader: () {
        final text = StringBuffer();
        return (line) {
          if (line.isEmpty) return const [];
          if (line == 'end') {
            return [
              StreamDone(LLMResponse(parts: [TextPart('$text')])),
            ];
          }
          text.write(line);
          return [TextDelta(line)];
        };
      },
    ));
```

### Fake provider

`FakeLLMProvider` needs no key or network. It looks at the last message: "dark mode" or "light mode" from the user returns a `set_theme` tool call, a tool result returns "Done.", and anything else returns "This is a demo reply. No AI service is connected." `delayMs` (default 30) paces it (use 0 in tests), and `failWith` makes it fail with a chosen `AIError` code.

```dart
import 'package:syzygy_ai_flutter/syzygy_ai_flutter.dart';

LLMProvider demo() => FakeLLMProvider();
```

### Memory and search

Both keep everything in memory only and are safe to call from several threads. Words are runs of letters, combining marks and digits. `InMemoryMemoryManager` ranks entries by how many different query words they have, then by newest; `retrieveFromNamespace` without a limit returns all. Adding a RAG document again moves it to the end. The namespaced operations are `addToNamespace`, `retrieveFromNamespace`, `deleteEntry` and `clearNamespace` on all four platforms.

```dart
import 'package:syzygy_ai_flutter/syzygy_ai_flutter.dart';

Future<void> search() async {
  final documents = InMemoryRAGProvider()
    ..add('1', 'Refunds take five days', metadata: {'topic': 'billing'});
  final chunks = await documents.retrieve('refund days');
  print(chunks.map((c) => '${c.id}: ${c.score}'));
}
```

## Platform Notes

- Pure Dart, with no Flutter SDK dependency
- Messages can carry several parts (`TextPart`, `ImagePart`, `FilePart`), and `LLMRequest` also takes `toolChoice` and `responseFormat`
- `AIError` cannot implement `SyzygyError`, because its `code` is a `String`
- A `timeoutMs` of 0 or less means no limit
- Cancel with an `AICancellationToken` on the request, or cancel the stream subscription
- Dart cannot stop a running `Future`: a tool that timed out or was cancelled finishes in the background and its result is ignored
- Tools run one at a time

### Web

The built-in transport uses `dart:io`. The package compiles for web, but there you must pass your own `AITransport` as `transport:`. It must stream the response body, close the connection when `abort` completes, and not follow redirects. Browsers follow redirects on their own unless the request forbids it (`fetch` with `redirect: 'error'`).

## Contributing

Contributions are welcome. Please follow the [Syzygy engineering standards](https://github.com/Syzygy-Hub/.github/tree/main/engineering/standards) when submitting pull requests.

### Development Setup

After cloning this repository, install the pre-push hook to run `dart analyze` automatically before every push:

```bash
bash scripts/install-hooks.sh
```

This installs a `.git/hooks/pre-push` hook that blocks pushes when analysis fails. Use `git push --no-verify` to bypass in an emergency.

## Releases

Releases follow a tag-based flow:

1. Create a `release/X.X.X` branch
2. Bump the version in `syzygy.yml`, `pubspec.yaml`, `lib/src/version.dart` and the README badge, and update `CHANGELOG.md`
3. Open a PR to `main` and wait for CI to pass
4. Merge the PR
5. Push the tag: `git tag X.X.X` and `git push origin X.X.X`
6. CI validates the tag, publishes to pub.dev and creates the GitHub Release.

See the [Syzygy Release Standard](https://github.com/Syzygy-Hub/.github/blob/main/engineering/standards/release-standard.md).

### Upgrading

3.5.0 adds `OpenAICompatibleProvider`, streaming events and `Agent`, and has breaking changes; see the [CHANGELOG](CHANGELOG.md) for each one and how to migrate.

## License

MIT, [Ayush Kumar Sethi](https://github.com/aks5686). See [LICENSE](LICENSE).
