# Repository audit

Snapshot: 2026-12-15 (Asia/Bangkok). Baseline commit: `138333104567323745ed7427e273d8ba175ca3c8`.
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
| AUD-008 | P1 | repository scope | RFC 7692 compression and RFC 8441/9220 HTTP/2/HTTP/3 bootstrapping are not implemented. | Explicitly unsupported/delegated; no false negotiation. |

## Baseline evidence

Before this audit, the local suite passed with 21 test entries in the historical
report. After the fixes above, `zig test src/root.zig` passes 44/44, including
new regressions for reserved length, overlap, close status 1010, protocol-error
close, and generation retirement.

No working-tree changes were overwritten. The repository was fetched and
fast-forwarded from `origin/main` before implementation.

