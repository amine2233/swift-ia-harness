# ``AIHarnessWire``

The streaming contract between a server and its clients.

## Overview

A run is sent as Server-Sent Events, one ``GenerationFrame`` per event:

```
event: stage   data: {"step":"wait","detail":null,"elapsed_ms":12}
event: partial data: {"title":"Export the board…"}
event: usage   data: {"input_tokens":120,"output_tokens":80,"cost_usd":0.001,"estimated":true}
event: result  data: {"output":{…},"provider":"claude","model":"claude-sonnet-5-5","usage":{…}}
event: error   data: {"code":"AI_RATE_LIMITED","message":"…","retryable":true,"retry_after":4,"suggestion":"…"}
```

``GenerationFrame/init(_:)`` converts a generator event; ``GenerationFrame/encoded()`` writes it;
``SSE/Parser`` and ``GenerationFrame/decode(_:)`` read it back. Unknown event names are ignored, so servers can
add events without breaking clients.

``ErrorDTO`` is the error vocabulary shared by both sides (see the core's *Error handling* article for codes).

## Topics

- ``GenerationFrame``
- ``GeneratedDTO``
- ``ErrorDTO``
- ``TextDTO``
- ``SSE``
