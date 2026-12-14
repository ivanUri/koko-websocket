# koko-websocket

Transport-independent RFC 6455 frame and message codec written in Zig.

**Experimental, 0.2.0-dev.** Start after HTTP Upgrade. The caller owns transport,
TLS, timeouts, write queues and mask key generation. No heap allocation in the
codec. Autobahn conformance and performance have not been established.

## Receiving messages as a server

Keep one connection and its scratch buffer per peer. Pass each network chunk
to the loop below, preserving the connection across calls.

```zig
const ws = @import("websocket");
var storage: [4096]u8 = undefined;
var conn = ws.Connection.init(.client, &storage); // remote peer is a client
var response: [127]u8 = undefined;
var remaining: []const u8 = chunk;
while (try conn.read(&remaining)) |event| {
    if (try conn.reply(&response, event, null)) |n| {
        try transport.writeAll(response[0..n]);
    }
    switch (event.opcode) {
        .text, .binary => try handleMessage(event.payload),
        .close => break,
        else => {},
    }
}
```

Here `chunk`, `transport` and `handleMessage` belong to your application.
Use disjoint input, output and storage. Copy borrowed events before the next
read if retaining them. A null event means the chunk was consumed. The storage
size limits the whole reassembled message, including unfragmented data.
Control frames have separate storage. Text is validated at message completion.
Close payloads include the two-byte code when present, accessible via
`event.closeCode()`. A read error is terminal. Abort the transport on failure.

Use `conn.write(&response, .close, "", null)` to initiate a server close.
Flush encoded bytes in order and keep reading until the peer closes or a timeout
expires. State `.closed` describes the protocol, so flush before ending I/O.
Clients use peer `.server`, a fresh random key for each write/reply and up to
131 bytes for control output. Use low-level frame.encode for outbound fragments.

## Build

Target Zig: **0.17.1** (aligned with koko-core).

```sh
zig build test
zig build test -Doptimize=ReleaseFast
```

## API example

```zig
const ws = @import("websocket");
var buffer: [64]u8 = undefined;
const n = try ws.frame.encode(&buffer, .text, true, "hello", null);
const parsed = (try ws.frame.parse(buffer[0..n], .server, 1024)).?;
```

Use `.client` for incoming client frames (must be masked) and `.server` for incoming server frames (must not be masked). Supply a **fresh cryptographically unpredictable** 4-byte mask key when encoding client frames. Frame payload bytes returned by `parse` borrow input memory and may still be masked: call `copyPayload` to decode them to owned output. `parse` returns null on incomplete frames; the caller must retain and bound its input buffer.

The core has no socket, TLS, V8, Rust or Koko Core dependencies. See [roadmap](docs/ROADMAP.md) for missing protocol features.

## Licensing

The initial code is an independent implementation of RFC 6455 distributed under MIT. The original WebSocket files in koko-core have AGPL notices and have **not** been copied into this package. See [NOTICE](NOTICE.md).
