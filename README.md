# koko-websocket

Small, transport-independent RFC 6455 framing primitives written in Zig.

**Status: experimental protocol codec, not yet production-ready.** The initial implementation covers parsing/encoding WebSocket wire frames, payload masking, length/RSV/opcode validation, payload size limits, and unit tests. It is **not** a complete WebSocket client or server. Message reassembly, UTF-8 validation, upgrade handshake, TLS, I/O, Autobahn conformance and benchmarks remain to be implemented.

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
