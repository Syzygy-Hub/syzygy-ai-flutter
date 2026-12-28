[![Flutter](https://img.shields.io/badge/Flutter-Dart-7F77DD?style=flat)](https://flutter.dev/) [![Dart](https://img.shields.io/badge/Dart-3.0-1D9E75?logo=dart&logoColor=white&style=flat)](https://dart.dev) [![CI](https://img.shields.io/github/actions/workflow/status/Syzygy-Hub/syzygy-ai-flutter/ci.yml?label=ci&style=flat)](https://github.com/Syzygy-Hub/syzygy-ai-flutter/actions/workflows/ci.yml) [![Version](https://img.shields.io/badge/version-3.5.7-D85A30?style=flat)](https://github.com/Syzygy-Hub/syzygy-ai-flutter/releases) [![License](https://img.shields.io/badge/License-MIT-green?style=flat)](LICENSE)

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="https://raw.githubusercontent.com/Syzygy-Hub/.github/main/brand/assets/banners/syzygy-banner-dark-1200.png">
  <img src="https://raw.githubusercontent.com/Syzygy-Hub/.github/main/brand/assets/banners/syzygy-banner-light-1200.png" alt="Syzygy" width="600">
</picture>

# syzygy-ai-flutter

The AI layer of the Syzygy Flutter ecosystem: LLM, agent, embedding, RAG and memory contracts, OpenAI-style, Claude, custom and fake providers, in-memory memory and search, and a tool-calling agent. Pure Dart.

## About

Depend on the contracts to stay independent of any AI provider, or use the built-in providers and `Agent` directly.

## Role in the Syzygy Ecosystem

`syzygy-ai-flutter` is the AI peer layer. It depends on `syzygy-foundation-flutter` and nothing else. Concrete AI backend integrations extend these contracts without this package needing to change.

Full ecosystem architecture: [ecosystem-fragment.md](https://github.com/Syzygy-Hub/.github/blob/main/docs/ecosystem-fragment.md)

> **v3.5.0** adds `OpenAICompatibleProvider`, streaming events and `Agent`, and has breaking changes. See the [CHANGELOG](CHANGELOG.md) for each one and how to migrate.

## Quick start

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

Messages can carry several parts (`TextPart`, `ImagePart`, `FilePart`). `LLMRequest` also takes `toolChoice` and `responseFormat`.

## Claude

```dart
import 'dart:io';

import 'package:syzygy_ai_flutter/syzygy_ai_flutter.dart';

LLMProvider claude() => ClaudeProvider(
      // Local testing only. See "API keys" below.
      apiKey: () async => Platform.environment['ANTHROPIC_API_KEY'],
    );
```

It calls `POST {baseUrl}/v1/messages` with `anthropic-version: 2026-10-21`.

- `temperature` and `topP` are never sent: this API version rejects them.
- `maxTokens` defaults to 16000.
- A JSON schema response format works; the plain JSON-object format is an `invalid_request` error.
- Images are sent; files are an `invalid_request` error. Thinking parts are not sent back.
- The https and redirect rules are the same as for `OpenAICompatibleProvider`.

## Any other server

`CustomLLMProvider` does the transport, https rule, timeouts, cancellation and HTTP errors. You say how to build a request and read a reply.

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

## Fake provider

`FakeLLMProvider()` needs no key or network. It answers "dark mode" and "light mode" with a `set_theme` tool call, a tool result with "Done.", and anything else with a demo reply. `delayMs` (default 30) paces it, and `failWith: AIErrorCode.rateLimited` makes it fail.

## Memory and search

```dart
import 'package:syzygy_ai_flutter/syzygy_ai_flutter.dart';

Future<void> search() async {
  final documents = InMemoryRAGProvider()
    ..add('1', 'Refunds take five days', metadata: {'topic': 'billing'});
  final chunks = await documents.retrieve('refund days');
  print(chunks.map((c) => '${c.id}: ${c.score}'));
}
```

`InMemoryMemoryManager` is the in-memory `NamespacedMemoryManager`. Both match whole words and keep nothing after the app closes.

## API keys

**Never put a provider key inside an app.** Anyone can extract it and spend your money. In production, point `baseUrl` at your own server, which holds the key and checks the app user's login:

```dart
import 'package:syzygy_ai_flutter/syzygy_ai_flutter.dart';

LLMProvider providerFor(String userToken) => OpenAICompatibleProvider(
      baseUrl: 'https://api.your-app.example/v1',
      headers: {'Authorization': 'Bearer $userToken'},
    );
```

A key in the app is only for local testing, or when each user enters their own.

`baseUrl` must use https, except for `localhost`, `127.0.0.1` and `[::1]` (or with `allowInsecureHttp`). Redirects are never followed. The provider logs nothing and does not retry.

## Streaming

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

A successful stream has exactly one `StreamDone`, which is last. A failed one ends with an `AIError`. Cancelling the subscription aborts the request.

## Tools and agent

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

- `maxSteps` (default 10) is the maximum number of model calls. Tool calls in the last allowed response are not run, and the run ends with `maxSteps`. `maxTotalTokens` works the same way with `tokenLimit`.
- Tools run one at a time. An unknown tool, bad arguments, a denied or missing approval, a timeout (`AgentTool.timeoutMs`, default 30 s) or a thrown error is sent back to the model as an error result. The text of a thrown error is never sent.
- Dart cannot stop a running `Future`: a tool that timed out or was cancelled finishes in the background and its result is ignored.
- Pass `result.messages` as `AgentRequest.history` to continue the conversation.

## Errors and cancellation

Providers and agents throw `AIError`, with a `code` from `AIErrorCode`: `authentication`, `permission_denied`, `rate_limited`, `network`, `timeout`, `invalid_request`, `not_found`, `context_length_exceeded`, `provider`, `invalid_response`, `stream_interrupted`, `cancelled`. It also has `message`, `status`, `retryAfterMs` and `cause`.

`error.toSyzygyError()` gives the Foundation `SyzygyError` view, for code that handles any Syzygy error. `AIError` cannot implement `SyzygyError` itself, because its `code` is a `String`.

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

The timeout (default 60 s) limits the whole of `complete`; for `stream` it limits each wait for data.

## Web

The built-in transport uses `dart:io`. The package compiles for web, but there you must pass your own `AITransport` as `transport:`. It must stream the response body, close the connection when `abort` completes, and not follow redirects. Browsers follow redirects on their own unless the request forbids it (`fetch` with `redirect: 'error'`).

## Contracts

| Contract | Description |
|---|---|
| `LLMProvider` | `complete` and `stream` against an LLM |
| `AgentProtocol` | Runs a tool-calling loop (`Agent` implements it) |
| `RAGProvider` | Retrieval-augmented generation |
| `MemoryManager` | Conversation context management |
| `NamespacedMemoryManager` | Namespaced memory operations extending `MemoryManager` |
| `EmbeddingProvider` | Text embeddings |

`RAGProvider.retrieve(String query, {RAGOptions? options})` bounds results with `RAGOptions.maxResults` (default 10, values below 1 clamped to 1).

### NamespacedMemoryManager — Platform Note

Flutter's `NamespacedMemoryManager` uses distinct method names (`addToNamespace`, `retrieveFromNamespace`, `deleteEntry`, `clearNamespace`) because Dart does not support method overloading. On other platforms (iOS, Android, React Native) the same operations are expressed as overloads of the base `MemoryManager` verbs with an additional `namespace` parameter. Implementations targeting multiple platforms should map these names accordingly.

## Release Process

Releases follow the Syzygy tag-push release flow:

1. Create a `release/X.X.X` branch
2. Bump the version in `syzygy.yml`, `pubspec.yaml`, `lib/src/version.dart`, the README badge, and `CHANGELOG.md`
3. Open a PR to `main` and wait for CI to pass
4. Merge the PR
5. Push the tag: `git tag X.X.X` and `git push origin X.X.X`
6. The tag push triggers the org-level release workflow which validates `syzygy.yml` matches the tag, extracts the CHANGELOG entry, publishes to pub.dev, and creates the GitHub Release

For the full release standard see the [Syzygy-Hub/.github release standard](https://github.com/Syzygy-Hub/.github/blob/main/engineering/standards/release-standard.md).

## Platforms

| Platform | Min Version | Package Manager | Status |
|---|---|---|---|
| Flutter / Dart | Dart SDK 3.0+ | pub.dev | ✅ Supported |

## Requirements

- Dart SDK `>=3.0.0 <4.0.0` (no Flutter SDK dependency)
- syzygy_foundation_flutter ^3.5.0

## Installation

```yaml
dependencies:
  syzygy_ai_flutter: ^3.5.7
```

```dart
import 'package:syzygy_ai_flutter/syzygy_ai_flutter.dart';
```

## Architecture

**Depends on:** syzygy-foundation-flutter ^3.5.0

**Used by:** AI feature libraries and application layers that require LLM, agent, or RAG integration

For the full ecosystem architecture see [syzygy-ecosystem.md](https://github.com/Syzygy-Hub/.github/blob/main/engineering/architecture/syzygy-ecosystem.md).

## Development Setup

After cloning this repository, install the pre-push hook to run `dart analyze` automatically before every push:

```bash
bash scripts/install-hooks.sh
```

This installs a `.git/hooks/pre-push` hook that blocks pushes when analysis fails. Use `git push --no-verify` to bypass in an emergency.

## Contributing

Contributions are welcome. Please follow the [Syzygy engineering standards](https://github.com/Syzygy-Hub/.github/tree/main/engineering/standards) when submitting pull requests.

## License

MIT. Copyright (c) 2026 [Ayush Kumar Sethi](https://github.com/aks5686). See [LICENSE](LICENSE).
