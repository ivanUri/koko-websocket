# koko-websocket

**0.5.0-dev · Zig 0.17.1 · MIT.** A dependency-free RFC 6455 codec with
HTTP/1.1 Upgrade, blocking sessions, readiness-driven transport, bounded write
queues, connection pools and heartbeat support. The library owns no sockets,
TLS context or allocator; callers provide transport policy and cryptographic
mask keys. The optional loopback example uses POSIX and OpenSSL.

## Choose an API

- `ws.handshake` builds and verifies HTTP upgrades. Pass exactly one complete
  header ending in CRLF CRLF to `parseRequest` or `Request.verify`. The limit
  is 16 KiB. Requests accept one or more comma-separated protocol fields (up to
  16 fields and 64 distinct tokens). Protocol names are case-sensitive. No
  extensions.
- `ws.Connection` decodes chunks after upgrade and encodes complete messages.
- `ws.Session(Stream)` wraps a blocking stream with `read([]u8) !usize`,
  `writeAll([]const u8) !void` and `random([]u8) !void`. Random bytes must
  come from a cryptographic RNG. Pass a stream pointer and disjoint buffers
  to `init(stream, peer, message, rx, tx)`. Use 16 KiB for rx and at least
  max(16 KiB, maximum outbound payload + 14) for tx. Keep buffers alive.
  The stream may already be wrapped in TLS. The caller handles connecting,
  certificate checks, deadlines, shutdown, and closing on errors.

Client: use peer `.server`, call `try session.connect(host, path, "chat, v2")`
and check the optional selected protocol before receiving. Server: use peer
`.client`, call `const req = try session.request();`, apply host, path, origin
and authentication policy, then `try session.accept(req, req.select(&.{"v2"}));`.
For custom HTTP headers, handle HTTP separately with the low-level APIs.
Request fields and selected protocol borrow rx. Copy before the next receive.

Both roles use `try session.send(.text, "hello")` and `try session.receive()`.
Session replies to ping/close automatically. Stop on close. Serialize operations.
Status 1010 is accepted only when sent by a client; server writes and inbound
server frames using 1010 are rejected. See [working example](examples/echo.zig).

## TCP and TLS loopback

On Linux with Zig, a C compiler, OpenSSL headers and CLI, run:

```sh
tools/build-echo.sh
tools/loopback.sh
```

The example binds 127.0.0.1 and handles one peer at a time (32 MiB message limit).
Run `zig-out/bin/echo server 9001` and `zig-out/bin/echo client 9001` in separate
terminals. For WSS append the certificate chain and private key paths to the
server command and a trusted CA file to the client command. The example client
verifies localhost and requests the echo subprotocol.

See [validation and benchmarks](docs/VALIDATION.md) and [roadmap](docs/ROADMAP.md).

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
Control frames have separate storage. Text is validated incrementally.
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

## Nonblocking integration (post-upgrade)

Use `ws.Nonblocking.init(peer, message, output, scratch, close_timeout_ms)`
after HTTP Upgrade. The driver owns no socket or allocator. Supply disjoint
buffers; output and scratch must each hold at least 131 bytes. Scratch must
also fit the largest outbound frame. Feed readable bytes to `receive`,
queue messages with `send`, write `pending()` to the transport and acknowledge
only the actual byte count with `written(n)`. On Backpressure stop reading
or producing messages until output drains. Keep unread input for retry.
Supply fresh cryptographically random client mask keys and monotonic times.
Set `heartbeat` to a configured `ws.Heartbeat` and call `tick` from the event
loop. Close the transport on terminal protocol or timeout errors; on normal
close wait for `finished()`. Native socket polling, TLS and handshake I/O
remain application responsibilities. Compression is not negotiated implicitly;
see the opt-in profile below.

### Readiness adapters and connection pools

`Pool(T)` manages caller-owned slots with constant-time insert/remove and
versioned handles. Keep slot storage stable; remove connections only after
unregistering their transport. Serialize access on the event-loop owner.

`Pump` wraps the post-upgrade nonblocking driver. Register read/write interest
using wantsRead/wantsWrite. On readiness call readReady/writeReady with a
stream implementing read and writev; normalize EAGAIN/WSAEWOULDBLOCK to
error.WouldBlock. Drain buffered events with next before rearming reads,
including after write progress; retain application events until accepted.
Use level-triggered readiness or explicitly reschedule unfinished work.
Call driver.tick on a monotonic timer. Use `writtenAt(n, now)` when the event
loop can timestamp accepted bytes; heartbeat timeout begins only after a ping
has been fully written. EOF without a close handshake is abnormal, but a read
EOF is still a half-close and does not discard pending output; inspect
`finished()` separately. Native OS registration and HTTP upgrade remain
external to Pump. See [the state machine](docs/STATE_MACHINE.md).

### Optional per-message compression

The package exposes a bounded RFC 7692 profile. Opt in during the handshake
with `ws.handshake.PerMessageDeflate.offer`, use
`request.responseWithDeflate(...)` on the server and
`request.verifyWithDeflate(...)` on the client, then construct
`Connection.initCompressed(...)` or `Nonblocking.initCompressed(...)`.
Use `writeCompressed`/`sendCompressed` only for complete text or binary
messages. This profile uses `client_no_context_takeover` and
`server_no_context_takeover`; compression is never enabled implicitly, and
all decompression, compression and DEFLATE-history buffers remain caller-owned.
The base `init`/`send` APIs remain unextended RFC 6455.
