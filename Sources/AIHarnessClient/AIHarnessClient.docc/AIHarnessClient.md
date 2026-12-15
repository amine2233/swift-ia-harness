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

On Linux (swift-corelibs-foundation) the body is read at once instead of streamed.

## Topics

- ``GenerationClient``
