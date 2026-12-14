# Security model

## Boundary and trust assumptions

Every byte supplied to `frame.parse`, `Connection.read`, `handshake.parseRequest`
and `Nonblocking.receive` is hostile. The library does not own a socket, TLS
context, allocator, clock, random source, or event loop. The caller must provide
cryptographically random client mask keys, enforce transport deadlines, and
close the underlying transport after terminal failure.

## Enforced limits

- HTTP upgrade input is capped at 16 KiB and must end exactly in CRLF CRLF.
- Control frames are final and at most 125 bytes.
- Extended lengths must be canonical and have a clear high bit.
- Message storage and write queues are caller-sized and bounded.
- Fragmentation is reassembled only within the caller's message buffer.
- Invalid UTF-8, close status/reason, opcode, RSV bits and masking fail the
  connection; nonblocking protocol errors queue 1002, 1007 or 1009 before the
  terminal state.
- Pool handles carry a generation; max-generation slots are retired rather than
  wrapped.
- Queue consumption rejects counts larger than pending bytes.

## Threat coverage

| Threat | Mitigation | Evidence / gap |
| --- | --- | --- |
| Malformed frame and integer overflow | canonical lengths, 64-bit high-bit check, bounded sizes | unit and deterministic fuzz tests; Linux coverage artifact required for broader claims |
| Oversized message/control frame | caller message limit and 125-byte control limit | unit tests; application must choose limits |
| Fragmentation abuse | bounded reassembly and explicit continuation state | unit tests; no long-running load test in this checkout |
| Mask misuse | peer-role validation and overlap-safe unmasking | unit tests; key entropy is caller-owned |
| Header injection/smuggling ambiguity | visible/token validation, exact terminator, body metadata rejection | handshake tests; full HTTP parser is out of scope |
| Queue exhaustion/slow consumer | bounded ring queue, control reserve and `Backpressure` | queue/nonblocking/EOF tests; scheduling policy is caller-owned |
| Stale connection handle | generation validation and non-wrapping retirement | pool regression test |
| TLS/auth/origin abuse | not implemented in this codec | must be enforced by integration layer |
| Compression bomb | caller-bounded decompression output and no-context takeover | expansion is bounded by `decompressed`; fuzz/load coverage remains required |

## Release security position

No known memory-corruption path was found in the exercised Zig paths, but this
is not a sanitizer, kernel, TLS, or production-load audit. Terminal protocol
failure, transport failure and read-half-close are explicit and tested, but
the library still does not own socket cleanup. Release requires
Linux/macOS/Windows native runtime tests, allocation/fault injection over all
adapters, and Autobahn/interoperability evidence.

