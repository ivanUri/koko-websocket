# Benchmark report

Snapshot: 2026-12-15. Toolchain: Zig 0.17.1, ReleaseFast. Host: Windows
x86_64 in `F:\koko-project`; CPU/RAM values are not re-measured in this run.

## What is measured

`tools/bench.zig` compares the SIMD-capable `frame.mask` path against a scalar
XOR loop for cache-resident buffers of 16, 125, 1 KiB, 16 KiB and 64 KiB. Each
implementation runs five batches of approximately 64 MiB per size. This is a
codec microbenchmark only: it excludes TCP, TLS, framing setup, entropy,
allocation, scheduling and application work.

## Interpretation

The benchmark is useful for detecting a masking regression. It is not evidence
for end-to-end messages/second, latency, CPU cycles/byte, memory per connection,
syscalls, or network throughput. The repository's historical raw samples are
in `docs/bench.csv`; no before/after claim is made for this audit until the
benchmark is rerun on a controlled Linux host and compared with a baseline.

The current Windows run produced these median cache-resident rates from five
samples per implementation (decimal GB/s):

| Payload | Scalar reference | `frame.mask` vector path |
| ---: | ---: | ---: |
| 16 B | 2.48 | 5.32 |
| 125 B | 5.29 | 12.75 |
| 1 KiB | 6.22 | 30.14 |
| 16 KiB | 6.25 | 36.25 |
| 64 KiB | 5.79 | 34.68 |

These figures are an optimization signal for the masking loop only. They must
not be promoted to WebSocket throughput or latency claims.

Required follow-up measurements:

- p50/p95/p99 latency and throughput over loopback TCP and real network;
- concurrent connections and slow-consumer backpressure;
- allocations/message, peak RSS, syscalls/message, cache and branch misses;
- plain WS vs TLS, masked client input vs unmasked server output;
- payloads 0, 16, 64, 125, 126, 256, 1 KiB, 4 KiB, 16 KiB, 64 KiB and 1 MiB.

Status: `MICROBENCHMARK_ONLY`.

