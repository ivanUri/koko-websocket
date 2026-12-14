# Validation of 0.5.0-dev

## Current audit run (2026-12-15)

After the protocol hardening batch, `zig test src/root.zig` passes 44/44 on
Windows x86_64 with Zig 0.17.1. The new coverage includes reserved 64-bit frame
lengths, partially overlapping masking windows, client-only close status 1010,
nonblocking protocol-error close frames and connection-pool generation
retirement. Cross-build, Linux coverage fuzzing and Autobahn were not rerun in
this Windows-only audit; see `docs/FINAL_COMPLETION_REPORT.md`.

Linux x86-64, Zig 0.17.1. Run commands from the checkout root.

## Tests and fuzzing

~~~sh
zig build test
zig build test -Doptimize=ReleaseFast
zig build test -Dllvm=true --fuzz=50K -j2
tools/build-echo.sh
tools/loopback.sh
~~~

21 test entries, including 10,000 deterministic byte streams. The LLVM
instrumented run completed 50,528 iterations without a reported failure
([log](fuzz.txt)). The fuzzer checks masked binary round trips and arbitrary
decoder input. Its coverage is limited, particularly for valid HTTP messages.
Use LLVM for the fuzz command because the native debug backend produced
an empty coverage map on this host.

The POSIX/OpenSSL example was tested over WS and WSS with the echo
subprotocol, a local certificate and a negative untrusted CA check.

## Autobahn

Run the echo build above, then run each script in an isolated test environment
with wstest and Python 3 on PATH. The client test starts a temporary Autobahn
listener. Keep the test environment off public networks.

~~~sh
tools/autobahn.sh
tools/autobahn-client.sh
~~~

TestSuite 25.10.1, Autobahn Python 0.10.9, Twisted 20.3.0, PyPy 2.7.
The legacy runner used txaio.use_twisted() before importing wstest.
These are test-only dependencies. Both directions used plain loopback WS.
Each role returned 298 OK and 3 INFORMATIONAL (7.1.6, 7.13.1, 7.13.2),
including close behavior. No FAILED or NON-STRICT outcomes.
[Results by case](autobahn.csv). Groups 1–7, 9 and 10 only.
No permessage-deflate or compression tests. Detailed local reports are
under zig-out/autobahn and zig-out/autobahn-client.

## Masking microbenchmark

Run tools/bench.sh to emit CSV. AMD EPYC 9V74, ReleaseFast, five timed
batches per size and implementation, approximately 64 MiB per batch.
The same disjoint buffers are reused. The key changes each iteration.
Median decimal GB/s below, computed from [raw samples](bench.csv).
The reference is a byte loop compiled with the same optimizer.
These figures measure cache-resident XOR copying, excluding network I/O,
TLS, framing, entropy and allocation. Shared-host timing varies.

| Payload bytes | Reference GB/s | Vector GB/s |
|---:|---:|---:|
| 16 | 1.41 | 3.47 |
| 125 | 2.74 | 8.98 |
| 1024 | 3.55 | 44.44 |
| 16384 | 3.45 | 38.67 |
| 65536 | 3.52 | 41.06 |
