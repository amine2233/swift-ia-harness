# ``AIHarnessClient``

Consume a server's `GenerationFrame` stream from iOS, macOS or a CLI.

## Overview

```swift
let client = GenerationClient(baseURL: URL(string: "http://127.0.0.1:8080")!, logger: logger)
let frames: AsyncThrowingStream<GenerationFrame<TicketDraft, PartialTicketDraft>, any Error> =
    client.stream("api/tickets/draft", body: DraftTicketRequest(idea: "Export the board as CSV"))
for try await frame in frames { … }
```

The stream ends after the `result` frame or throws an `ErrorDTO`: the server's own error, or a client-side code —
`NETWORK_OFFLINE`, `NETWORK_TIMEOUT`, `SERVER_UNREACHABLE`, `TLS_ERROR`, `HTTP_<status>` (with `Retry-After`),
`PROTOCOL_ERROR` (unreadable frame), `INCOMPLETE_STREAM` (closed before the result). Cancelling the consuming
task cancels the request.

The network goes through an `AIHTTPTransport` (dependency inversion): `URLSessionHTTPTransport` by default —
streaming on Apple platforms, the whole body at once on Linux —, `AsyncHTTPClientHTTPTransport` to stream on Linux
too, `FakeHTTPTransport` in tests:

```swift
let client = GenerationClient(baseURL: url, transport: AsyncHTTPClientHTTPTransport(client: .shared))
```

## Topics

- ``GenerationClient``
