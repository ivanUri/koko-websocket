# Specification coverage

Snapshot: 2026-12-15. Statuses are evidence-based: `SUPPORTED` means the
declared bounded behavior has direct tests; `PARTIAL` means only a subset of a
specification is implemented; `DELEGATED` means the caller or another layer
owns it; `UNSUPPORTED` means this package rejects or does not negotiate it.

Normative references: [RFC 6455](https://datatracker.ietf.org/doc/html/rfc6455),
[RFC 7692](https://datatracker.ietf.org/doc/html/rfc7692),
[RFC 8441](https://datatracker.ietf.org/doc/html/rfc8441),
[RFC 9220](https://datatracker.ietf.org/doc/html/rfc9220),
[RFC 9110](https://www.rfc-editor.org/rfc/rfc9110.html), and the
[WHATWG WebSockets Standard](https://websockets.spec.whatwg.org/).

| Specification / section | Requirement | Implementation | Tests | Status |
| --- | --- | --- | --- | --- |
| RFC 6455 §4 | Opening handshake and negotiated protocol | `src/handshake.zig` | handshake unit tests, session tests | PARTIAL |
| RFC 6455 §5.2 | Frame ABNF, FIN/RSV/opcode/length | `src/frame.zig` | malformed, canonical length, truncation and round-trip tests | SUPPORTED for bounded RFC 6455 frames |
| RFC 6455 §5.3 | Client masking and server unmasked output | `src/frame.zig`, `src/connection.zig` | masked vector, all-phase masking, overlap tests | SUPPORTED for caller-supplied keys |
| RFC 6455 §5.4 | Fragmentation and interleaved control frames | `src/connection.zig` | split frames, continuation and ping tests | SUPPORTED for no-extension messages |
| RFC 6455 §5.5 | Ping/pong/close control rules | `src/connection.zig`, `src/nonblocking.zig` | reply, close, invalid control tests | PARTIAL; transport shutdown remains caller-owned |
| RFC 6455 §7.1/§7.4 | Closing handshake and status codes | `src/connection.zig` | close state, invalid codes, 1010 role test | PARTIAL |
| RFC 6455 §10.3 | Unpredictable client mask keys | public API docs | caller responsibility; no RNG dependency | DELEGATED |
| RFC 7692 §6-7 | bounded permessage-deflate with RSV1 | `src/handshake.zig`, `src/compression.zig`, `src/frame.zig`, `src/connection.zig` | handshake, raw DEFLATE, RSV1, expansion-bound and nonblocking round-trip tests | SUPPORTED for stateless no-context-takeover profile |
| RFC 8441 §4 | Extended CONNECT over HTTP/2 | no HTTP/2 transport | none | DELEGATED |
| RFC 9220 §3 | Extended CONNECT over HTTP/3 | no HTTP/3/QUIC transport | none | DELEGATED |
| RFC 9110 §§5-7 | HTTP field syntax, upgrade routing and framing metadata | bounded parser in `src/handshake.zig` | duplicate/body/injection-oriented tests | PARTIAL; full HTTP stack is external |
| WHATWG WebSockets | browser object lifecycle, Origin/CORS, cookies, redirects, TLS policy | no browser policy layer | none | DELEGATED to koko-core/application |

The package deliberately has no hidden browser policy, TLS stack, or HTTP/2/3
transport. Compression is explicit and bounded: only the stateless
no-context-takeover profile is accepted, and an unsolicited or non-matching
extension response is rejected so compressed bytes cannot be mistaken for
uncompressed payloads.

