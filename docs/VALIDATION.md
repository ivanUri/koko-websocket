# Validation of 0.5.0-dev

## Current audit run (2026-12-15)

After the runtime-correctness batch, `zig test src/root.zig` passes 48/48 on
Windows x86_64 with Zig 0.17.1. The new coverage includes terminal close
stability, EOF output draining, terminal write failure, and heartbeat timing
after acknowledged ping writes. Cross-builds and native adapter compilation
were rerun; Linux coverage fuzzing and Autobahn were not rerun in this
Windows-only audit.

Linux x86-64, Zig 0.17.1. Run commands from the checkout root.

## Tests and fuzzing

~~~sh
zig build test
zig build test -Doptimize=ReleaseFast
zig build test -Dllvm=true --fuzz=50K -j2
tools/build-echo.sh
tools/loopback.sh
~~~

48 test entries, including 10,000 deterministic byte streams. The LLVM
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
The historical Autobahn run did not exercise permessage-deflate. Current local
coverage includes RFC 7692 handshake, raw DEFLATE, RSV1, expansion-bound and
nonblocking round-trip tests; an updated external Autobahn compression run is
still required before claiming full interoperability.

## Masking microbenchmark

Run `zig build bench` to emit CSV. The 2026-12-15 Windows x86_64 rerun used
ReleaseFast, five timed batches per size and implementation, approximately
64 MiB per batch. The same disjoint buffers are reused and the key changes
each iteration. Median decimal GB/s below, computed from the command output.
The reference is a byte loop compiled with the same optimizer.
These figures measure cache-resident XOR copying, excluding network I/O,
TLS, framing, entropy and allocation. Shared-host timing varies.

| Payload bytes | Reference GB/s | Vector GB/s |
|---:|---:|---:|
| 16 | 2.43 | 5.23 |
| 125 | 5.18 | 12.67 |
| 1024 | 6.09 | 29.42 |
| 16384 | 6.20 | 35.87 |
| 65536 | 5.75 | 35.49 |
