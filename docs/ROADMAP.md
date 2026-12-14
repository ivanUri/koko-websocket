# Roadmap

## Phase 0 (implemented)

- Parse/encode frame wire format, masking, opcode and reserved bit validation.
- Reject oversized frames early; tests with RFC vectors and malformed frames.
- Zig Package Manager module and multiplatform CI setup.

## Phase 1 (0.2.0-dev)

- Bounded incremental reader, fragmented message reassembly, control frame interleaving.
- UTF-8 validation and close code validation, closing state machine.
- Pending: fuzzing and broader interoperability tests. The codec takes no allocator.

## Phase 2

- HTTP/1.1 upgrade handshake and subprotocol negotiation.
- Transport abstraction and real client/server examples, optional caller-managed TLS.

## Phase 3

- Autobahn conformance, integration tests, benchmark methodology and raw results.
- Integrate into Koko Core on a separate branch with CDP/WPT regressions.

No stable release until conformance, platform support, licensing and security gates pass.
