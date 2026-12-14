# Final completion report

Date: 2026-12-15 (Asia/Bangkok)
Baseline commit: `f439f480ca7b2a6089385913831f908702b94dfa`.
Final commit: `8edc6f6df1a244fab8354da6fa7992e93c4b2fe1`.

## Executive summary

This batch hardened the existing RFC 6455 codec and nonblocking adapters. It
does not turn the package into a complete WebSocket server, HTTP/2/3 stack,
TLS layer or browser WebSocket implementation.

## Follow-up: bounded RFC 7692 profile

The subsequent hardening pass adds explicit `permessage-deflate` negotiation,
RSV1-aware frames, stateless raw DEFLATE, caller-bounded decompression, and
`Connection`/`Nonblocking` opt-in APIs. Context takeover remains unsupported,
and the default RFC 6455 path is unchanged. Local coverage is now 57 tests;
current Autobahn compression interoperability is still pending.

## Changes in this batch

- reject the reserved high bit in encoded 64-bit frame lengths;
- make masking safe for partially overlapping borrowed windows;
- enforce client-only close status 1010 by tracking the receiving peer;
- queue protocol close frames for nonblocking parse failures;
- make terminal protocol failure one-shot across repeated receives;
- preserve pending output across read EOF and make transport failure terminal;
- start heartbeat peer timeout after a ping write, with a separate write-stall timeout;
- add the layered state-machine and ownership contract;
- harden native adapter EINTR, cleanup and Winsock paths;
- treat failed drivers with drained error-close output as finished;
- retire connection-pool slots at generation exhaustion;
- add regression tests and update public documentation.

## Verification

| Command / evidence | Result |
| --- | --- |
| Zig version | 0.17.1 |
| `zig fmt --check build.zig src` | PASS on Windows after formatting |
| `zig build` | PASS |
| `zig test src/root.zig` | PASS, 48/48 |
| Debug/ReleaseSafe/ReleaseFast/ReleaseSmall tests | PASS after this batch |
| Linux x86_64/aarch64 and macOS x86_64 cross-build | PASS, build-only evidence |
| Native adapter compile gates | PASS with Zig C compiler for Windows/Linux targets |
| `zig build bench` | PASS, masking microbenchmark rerun |
| LLVM coverage-guided fuzz | Windows toolchain limitation; Linux CI job required |
| Autobahn | historical report only; not rerun in this batch |
| benchmark | masking microbenchmark only; no end-to-end claim |

## Weighted evidence score

Provisional score: **66/100**, not a completion percentage.

| Category | Weight | Evidence score |
| --- | ---: | ---: |
| Protocol correctness/compliance | 20 | 14 |
| Connection lifecycle | 10 | 9 |
| Memory safety/ownership | 10 | 8 |
| Native transport | 15 | 6 |
| Concurrency/backpressure | 10 | 6 |
| Security/robustness | 10 | 7 |
| Testing/validation | 10 | 8 |
| Performance | 5 | 2 |
| koko-core integration | 5 | 1 |
| Documentation/release readiness | 5 | 5 |

## Release decision

`NO-GO` for stable production release. P1 gaps remain in native runtime
execution on all supported operating systems, concurrent server/client
integration, TLS/application policy and current full interoperability runs.
Context-takeover compression and HTTP/2/HTTP/3 remain explicitly
unsupported/delegated, not silently marked complete. The bounded stateless
RFC 7692 profile is covered by the follow-up section above.

