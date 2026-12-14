# Repository audit

Snapshot: 2026-12-15 (Asia/Bangkok). Baseline commit: `f439f480ca7b2a6089385913831f908702b94dfa`.
Toolchain: Zig `0.17.1`, matching `.zigversion`/`build.zig.zon` policy.

## Findings

| ID | Priority | Location | Finding / root cause | Resolution |
| --- | --- | --- | --- | --- |
| AUD-001 | P1 | `src/frame.zig:144` | Encoder could serialize a payload length with the RFC-reserved high bit set on a 64-bit target. | Fixed: return `InvalidLength`; regression test added. |
| AUD-002 | P1 | `src/connection.zig:125` | Close validation did not know which peer sent the frame, so a server-originated 1010 could be accepted. | Fixed: validate against `self.peer`; client-only 1010 test added. |
| AUD-003 | P1 | `src/nonblocking.zig:57` | Protocol errors returned without queuing the required protocol close, leaving the caller to reconstruct failure behavior. | Fixed: queue 1002/1007/1009 close before terminal shutdown; test added. |
| AUD-004 | P2 | `src/frame.zig:234` | Masking was only safe for disjoint or identical buffers, despite borrowed-window use cases. | Fixed: directional overlap-safe scalar path; regression tests added. |
| AUD-005 | P2 | `src/pool.zig:41` | Generation counter wrapped with `+%=` and could theoretically resurrect an ancient handle. | Fixed: retire a max-generation slot instead of recycling it. |
| AUD-006 | P1 | `src/handshake.zig`, `src/session.zig` | HTTP/1.1 upgrade is intentionally bounded and strict, but timeout/TLS/origin/auth policy is caller-owned. | Documented delegation; not hidden as protocol support. |
| AUD-007 | P1 | `examples/native_*.c`, `src/transport.zig` | Native readiness adapters are compile-time/example integrations, not a library-owned event loop with cross-platform runtime evidence. | Remains partial; platform matrix and integration gates are documented. |
| AUD-008 | P1 | repository scope | RFC 8441/9220 HTTP/2/HTTP/3 bootstrapping remains outside this codec. | RFC 7692 now has an explicit bounded no-context profile; HTTP/2/3 remains delegated. |
| AUD-009 | P1 | `src/nonblocking.zig` | A second receive after a protocol failure could enqueue another error-close and reset the close deadline. | Fixed: terminal receive is stable; one-shot close and deadline regression added. |
| AUD-010 | P1 | `src/transport.zig` | `Pump.finished()` treated read EOF as complete even when output was still queued. | Fixed: EOF is a half-close and pending output must drain; transport-state tests added. |
| AUD-011 | P2 | `src/nonblocking.zig`, `src/heartbeat.zig` | Heartbeat timeout started when ping was queued, conflating a stalled write with an unresponsive peer. | Fixed: heartbeat starts after acknowledged ping bytes; separate write-stall timeout added. |

## Baseline evidence

Before this audit, the local suite passed with 44 tests in the historical
report. After the fixes above, `zig test src/root.zig` passes 48/48, including
regressions for terminal close stability, EOF output draining, write failure,
and heartbeat write-versus-peer timing.

No working-tree changes were overwritten. The repository was fetched and
fast-forwarded from `origin/main` before implementation.

The follow-up compression implementation adds explicit RFC 7692 handshake
negotiation, RSV1-aware framing, stateless DEFLATE, caller-bounded expansion,
and nonblocking round-trip coverage. It does not enable compression by default
or implement context takeover.

