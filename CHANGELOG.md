# Changelog

All notable changes to this project will be documented in this file.
The format is based on [Keep a Changelog](https://keepachangelog.com/en/1.0.0/).

## [Unreleased]

## [3.5.7] - 2026-12-31

### Added
- `FakeLLMProvider`, which needs no key or network
- `ClaudeProvider` for the Claude Messages API (version `2026-10-21`). It does not send `temperature` or `topP`, which that version rejects
- `CustomLLMProvider`, `CustomLLMSpec` and `CustomHttpRequest` for any other server
- `AIError.toSyzygyError()` and `AISyzygyError`, the Foundation `SyzygyError` view of an AI error
- `InMemoryMemoryManager` and `InMemoryRAGProvider`
- `allowInsecureHttp` (default false) on `ClaudeProvider` and `CustomLLMProvider`

### Changed
- Requires Foundation 3.5.7.
- Minimum Dart raised from 3.0 to 3.9.
- Secrets in error messages are replaced by `[redacted]` (was `***`)
- A URL with `user@host` is rejected, and all trailing slashes are trimmed from a base URL
- Words for memory and search include combining marks

### Fixed
- `ClaudeProvider`: its `content-type` and `anthropic-version` win over app headers, an empty system message sends no `system`, a reply with no model reports the requested one, a `tool_use` without a name is `invalid_response`, and "prompt is too long" inside a 2xx reply or a stream is `context_length_exceeded`
- `CustomLLMProvider`: blank lines reach the stream reader, and an empty final `done` is filled from the earlier events

## [3.5.0] - 2026-12-26

### Breaking Changes
- **BREAKING:** Requires `syzygy_foundation_flutter` `^3.5.0`. *Migration:* update the Foundation constraint.
- **BREAKING:** `LLMMessage.content` (`String`) is replaced by `parts` (`List<ContentPart>`). *Migration:* use `LLMMessage.fromText(role, text)` and read `message.text`.
- **BREAKING:** `LLMMessage.toolCalls` is a non-null list (default empty). *Migration:* replace null checks with `isEmpty`.
- **BREAKING:** `MessageRole` values are reordered to `system`, `user`, `assistant`, `tool`. *Migration:* use names, never `index`.
- **BREAKING:** `LLMRequest.tools` is `List<ToolDefinition>` (default empty), not `List<AgentTool>?`. *Migration:* pass `tool.definition`.
- **BREAKING:** `LLMResponse(content:)` is replaced by `parts`; `content` is now read from the text parts; `toolCalls` is never null. *Migration:* construct with `parts: [TextPart(text)]` and check `toolCalls.isEmpty`.
- **BREAKING:** `FinishReason` has a new value, `unknown`. *Migration:* add a case to exhaustive switches.
- **BREAKING:** `LLMProvider.stream` returns `Stream<LLMStreamEvent>`; `LLMChunk` and `StreamContract` are removed. *Migration:* switch on the events; `StreamDone` carries the whole response.
- **BREAKING:** `AIError` is one class with a string `code`; `AuthenticationFailure`, `RateLimited`, `AINetworkError`, `InvalidRequest`, `ProviderFailure` and `Cancelled` are removed. *Migration:* catch `AIError` and compare `code` with `AIErrorCode` values.
- **BREAKING:** `AgentTool` is an abstract class to extend, with `definition` and `execute(JsonMap)`; `name`, `description`, `inputSchema`, `ToolSchema` and `ToolInput` are removed. *Migration:* `extends AgentTool` and return a `ToolDefinition`.
- **BREAKING:** `AgentStep` is now `toolCall`, `result` and `status`; `action`, `input`, `output` and `metadata` are removed. *Migration:* use `toolCall.name`, `toolCall.arguments`, `result.output`, `result.metadata`.
- **BREAKING:** `AgentRequest.maxSteps` means the maximum number of model calls. *Migration:* allow one call more than the number of tool rounds you expect.

### Added
- `OpenAICompatibleProvider` for `/chat/completions` servers, with completion, streaming and an injectable `AITransport` (`dart:io` by default; web needs a custom one)
- `Agent`, a tool-calling loop with approval, timeouts, step and token limits
- `ContentPart` (`TextPart`, `ImagePart`, `FilePart`, `ThinkingPart`), `ToolDefinition`, `ToolChoice`, `ResponseFormat`, `AICancellationToken`
- `LLMRequest.toolChoice`, `responseFormat`, `timeoutMs`, `cancellationToken`
- `LLMResponse.parts`, `rawFinishReason`, `id`; `TokenUsage.cachedPromptTokens`, `reasoningTokens`
- `ToolCall.invalidArguments`; `JsonValue.parse`, `from`, `stringify`, `toDart` and typed accessors
- `AgentRequest.history`, `maxTotalTokens`, `timeoutMs`, `cancellationToken`; `AgentResult.stopReason`, `messages`

## [3.0.0] - 2026-10-06

### Breaking Changes
- **BREAKING:** `ToolCallRequest` removed; `ToolCall` is the single tool-call type. `LLMMessage.toolCalls` is now `List<ToolCall>?`
- **BREAKING:** Minimum `syzygy_foundation_flutter` is now `^3.0.0`
- **BREAKING:** `RAGProvider.retrieve` no longer takes a `topK` parameter; use `RAGOptions.maxResults`: `retrieve(String query, {RAGOptions? options})`
- **BREAKING:** `NetworkError` renamed to `AINetworkError` to avoid a name clash with `NetworkError` exported by `syzygy_foundation_flutter` 2.0+
- **BREAKING:** `StreamContract.stream()` now takes an `LLMRequest request` parameter, matching `LLMProvider.stream(LLMRequest)`
- **BREAKING:** `RAGOptions` is no longer a `const` constructor; `AgentRequest` is no longer a `const` constructor
- **BREAKING (dev tooling):** Lints switched from `flutter_lints` to `lints` (`package:lints/recommended.yaml`), matching Foundation

### Added
- `ToolCall` (`id`, `name`, `arguments: JsonMap`) — tool invocation requested by an LLM response; now the single tool-call type (replaces `ToolCallRequest`)
- `kSyzygyAIVersion` constant (`lib/src/version.dart`), exported from the barrel; `test/version_test.dart` asserts it matches the `pubspec.yaml` version
- `LLMRequest.tools` — optional `List<AgentTool>?` (default null)
- `LLMResponse.toolCalls` — optional `List<ToolCall>?` (default null)
- `RAGOptions.maxResults` — default 10, values below 1 clamped to 1

### Changed
- `AgentRequest.maxSteps` is documented (default 10) and values below 1 are clamped to 1
- `NamespacedMemoryManager` imports sibling files directly instead of the package barrel

## [1.1.0] - 2026-09-24

### Added
- `JsonValue` sealed class hierarchy (`JsonNull`, `JsonBool`, `JsonNumber`, `JsonString`, `JsonArray`, `JsonObject`) with `JsonMap` typedef
- `ToolCallRequest` — structured tool-call invocation with typed `JsonMap` arguments
- `ToolCallResult` — tool-call output with `isError` flag
- `AIError` sealed class with subtypes: `AuthenticationFailure`, `RateLimited`, `NetworkError` (renamed `AINetworkError` in 3.0.0), `InvalidRequest`, `ProviderFailure`, `Cancelled`
- `StreamContract` — documented abstract class defining streaming completion, cancellation, partial-result, and retry semantics
- `RAGOptions` — query options with `scoreThreshold` and `metadata`
- `LLMMessage.toolCalls` and `LLMMessage.toolCallResult` fields
- `LLMRequest.requestId` and `LLMRequest.correlationId` fields
- `LLMResponse.providerName` and `LLMResponse.modelName` fields
- `LLMChunk.providerName` and `LLMChunk.modelName` fields
- `id` on `RAGChunk` — optional chunk identifier (`String?`)
- `RAGChunk.source`, `RAGChunk.documentId` fields
- `NamespacedMemoryManager` — separate interface extending `MemoryManager` with `addToNamespace`, `retrieveFromNamespace`, `deleteEntry`, `clearNamespace` methods
- `test/contract_parity_test.dart` — compile-time shape checks for all new contracts

### Changed
- `flutter_lints` dev dependency bumped to `^6.0.0`
- Version bumped to `1.1.0`
- `RateLimited.retryAfter` (`Duration?`) replaced by `retryAfterMs` (`int?`, milliseconds)
- `MessageRole.toolCall` removed — use `MessageRole.tool` for tool-call messages
- Namespace methods moved out of `MemoryManager` into the new `NamespacedMemoryManager` interface

## [1.0.0] - 2026-09-22

### Added
- `LLMProvider` — abstract interface for LLM backend integration
- `AgentProtocol` — ReAct loop contract (Reason → Act → Observe)
- `RAGProvider` — retrieval-augmented generation interface
- `MemoryManager` — conversation context management contract

[Unreleased]: https://github.com/Syzygy-Hub/syzygy-ai-flutter/compare/3.5.7...HEAD
[3.5.7]: https://github.com/Syzygy-Hub/syzygy-ai-flutter/compare/3.5.0...3.5.7
[3.5.0]: https://github.com/Syzygy-Hub/syzygy-ai-flutter/compare/3.0.0...3.5.0
[3.0.0]: https://github.com/Syzygy-Hub/syzygy-ai-flutter/compare/1.1.0...3.0.0
[1.1.0]: https://github.com/Syzygy-Hub/syzygy-ai-flutter/compare/1.0.0...1.1.0
[1.0.0]: https://github.com/Syzygy-Hub/syzygy-ai-flutter/releases/tag/1.0.0
