# Engineering Report

## 1. Executive summary

The WebSocket codec and adapters were audited and validated with Zig 0.17.1.
The initial test target failed because a local variable shadowed the written()
method and generic readiness adapters used an unreachable error-switch branch
when instantiated with a narrow stream error set. Both root causes were fixed.
The blocking session adapter also gained explicit bounds checks for invalid
stream read counts, with a regression test.

Handshake parsing now accepts repeated `Sec-WebSocket-Protocol` offer fields,
validates their combined token budget and rejects cross-field duplicates.

Native builds/tests, deterministic decoder streams, readiness tests,
cross-compilation and the masking benchmark pass on the available Windows host.
Coverage-guided fuzzing is blocked by the Windows Zig backend and is configured
as a Linux CI job instead. Handshake encode/decode now preserves every repeated
`Sec-WebSocket-Protocol` field and rejects inconsistent internal state.

## 2. Repository state before implementation

- Branch: main, clean at commit 6c4d9c1.
- Final validated checkout for this report: main at commit d2fb0b0.
- Declared toolchain: Zig 0.17.1.
- Local baseline: Zig was absent from PATH; the exact 0.17.1 archive was
  installed under the workspace .tools directory for validation.
- Initial baseline: test compilation failed in src/nonblocking.zig and
  src/transport.zig.

## 3. Architecture overview

frame.zig implements RFC 6455 frame parsing, masking and encoding.
connection.zig owns bounded fragmented-message state, UTF-8 and close
semantics. handshake.zig validates HTTP/1.1 upgrade headers. session.zig is a
blocking caller-owned stream adapter. nonblocking.zig, transport.zig,
write_queue.zig, pool.zig and heartbeat.zig provide readiness, queue,
lifecycle and liveness primitives without owning sockets or allocators.

## 4. Findings

- P1: a local encoded-byte count shadowed the written() method.
- P1: narrow generic stream error sets made an otherwise valid else switch
  branch unreachable at compile time.
- P1: blocking session reads did not reject a stream returning more bytes than
  the supplied destination and could slice out of bounds.
- P2: formatting was not enforced in CI.
- P2: the roadmap still described nonblocking queues as unimplemented.
- P2: repeated protocol offer fields were rejected despite being valid HTTP
  header representation.
- P1: parsed repeated protocol fields were not emitted by Request.encode(), and
  manually inconsistent offered/offered_fields state was not rejected.

## 5. Root causes

The nonblocking code was compiled only with broader production-like stream
types, while the unit Fake stream exposed a one-error set. The blocking adapter
trusted a caller-supplied stream contract without converting contract violation
into a library error. Documentation lagged behind the merged readiness work.

## 6. Fixes implemented

- Renamed the local encoded length to avoid method shadowing.
- Replaced unreachable error switches with explicit WouldBlock checks.
- Added InvalidRead checks in HTTP-header and frame-data reads.
- Added a regression test for oversized stream read counts.
- Added bounded repeated protocol-field parsing and cross-field duplicate checks.
- Made Request.encode() emit all parsed protocol fields, added round-trip
  coverage, and rejected inconsistent count/first-field state.
- Formatted all build.zig and src files with Zig 0.17.1.
- Added format, optimization, Linux fuzz and benchmark jobs to CI.
- Updated the roadmap and this report.

## 7. Feature completeness

Implemented features include RFC 6455 framing, masking, incremental UTF-8,
fragment reassembly, ping/pong, close validation, HTTP upgrade and subprotocol
selection, blocking sessions, nonblocking readiness pumping, bounded write
queues, connection pools, heartbeat timeout tracking, and POSIX/OpenSSL example
drivers.

TLS, socket registration, HTTP I/O, deadlines, compression, concurrent peer
management and application policy remain caller responsibilities.

## 8. Public API changes

No intentional breaking API change was made. Invalid stream read counts now
return error.InvalidRead instead of causing a bounds panic.

## 9. Memory-safety and resource audit

Frame headers, control payloads, aggregate message storage, queue segments,
connection slots and session rx/tx buffers were reviewed. Queue consumption is
bounded by pending bytes, frame payloads are bounded by caller storage, and
event payloads are documented as borrowed. The new invalid-read checks close
the identified panic path. No allocator is owned by the library.

## 10. Security audit

The codec rejects reserved bits, invalid opcodes, wrong masking, noncanonical
lengths, oversized control frames, invalid UTF-8 and invalid close codes.
Handshake parsing rejects duplicate/ambiguous security-sensitive headers,
request bodies and unnegotiated response extensions. Client mask entropy is
explicitly caller-supplied and must be cryptographically random. No TLS,
origin policy, authentication or deadline is built in.

## 11. Test commands executed

    zig fmt --check build.zig src
    zig build
    zig build test
    zig build test -Doptimize=Debug
    zig build test -Doptimize=ReleaseSafe
    zig build test -Doptimize=ReleaseFast
    zig build test -Doptimize=ReleaseSmall
    zig build test -Dllvm=true --fuzz=50K -j2
    zig build-exe -O ReleaseFast --dep websocket -Mroot=tools/bench.zig -Mwebsocket=src/root.zig -femit-bin=zig-out/bin/bench
    zig build -Dtarget=x86_64-linux-gnu
    zig build -Dtarget=aarch64-linux-gnu
    zig build -Dtarget=x86_64-macos

The fuzz command was attempted on Windows and failed with Zig's explicit
'--fuzz not yet implemented for windows' limitation. It is not counted as a
test failure.

## 12. Test results

- VERIFIED: all configured Zig test targets pass in Debug, ReleaseSafe,
  ReleaseFast and ReleaseSmall.
- VERIFIED: deterministic random decoder stream test covers 10,000 inputs.
- VERIFIED: format and native build checks pass.
- VERIFIED: repeated protocol fields encode/decode losslessly and conflicting
  internal handshake state is rejected.
- VERIFIED: cross-compilation builds pass for all three targets above.
- FAIL: 0 code/test failures observed; the Windows fuzz command is BLOCKED by
  the toolchain and is configured for Linux CI.
- SKIP: no test case was intentionally skipped.

## 13. Fuzzing

The deterministic random stream regression ran 10,000 inputs successfully.
Coverage-guided fuzzing was not executable on Windows with Zig 0.17.1. The
Linux CI fuzz job runs the documented 50K smoke target. No local coverage or
fuzz duration is claimed for the blocked Windows run.

## 14. Benchmark

The ReleaseFast masking benchmark ran five batches for each size and emitted
raw CSV. On this Windows host the vector implementation was faster than the
scalar reference for every tested size from 16 through 65,536 bytes. Raw
samples are produced by tools/bench.zig; no pre-change sample was captured, so
no before/after performance claim is made.

## 15. Validation environment

- OS: Windows 10 Pro 10.0.19045, x86_64.
- CPU: AMD Ryzen 9 5900X, 24 logical processors.
- RAM: 31.91 GiB visible.
- Zig: 0.17.1.

## 16. Cross-platform validation matrix

| Target | Evidence | Result |
|---|---|---|
| Windows x86_64 | Native build and tests executed | VERIFIED |
| Linux x86_64 | Zig cross-build | VERIFIED build only |
| Linux aarch64 | Zig cross-build | VERIFIED build only |
| macOS x86_64 | Zig cross-build | VERIFIED build only |

Cross-compilation is not a claim that tests ran on those operating systems.

## 17. CI changes

The matrix now checks formatting and Debug, ReleaseSafe, ReleaseFast and
ReleaseSmall tests. A Linux-only fuzz job runs the coverage-guided target and a
Linux benchmark job builds and executes the masking benchmark.

## 18. Remaining limitations

The library does not own sockets, TLS, HTTP upgrade I/O, OS readiness
registration, deadlines, authentication, compression or concurrent connection
coordination. The POSIX/OpenSSL echo examples are not independent production
servers.

## 19. Blockers

No known P0 blocker remains in the exercised codec and adapter paths. A
production release remains blocked by application-level deadlines, TLS and
authentication integration, real concurrent-load validation and cross-platform
runtime testing.

## 20. Release-readiness assessment

PARTIAL. The bounded codec and caller-owned adapters are VERIFIED for the
available native and compile targets. The package is not a complete production
WebSocket server and must not be labeled so until the remaining integration and
runtime interoperability gates are completed.
