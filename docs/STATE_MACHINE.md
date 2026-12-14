# Runtime state machine

This package deliberately uses layered state instead of one combined enum.
`Connection` owns protocol state, `Nonblocking` owns queued output and
deadlines, and `Pump` owns transport readiness. The layers are single-owner;
callers serialize operations on a connection.

## Connection protocol states

| State | `read` | `write` | Incoming close | Failure/cleanup |
| --- | --- | --- | --- | --- |
| `open` | Consume frames and emit events | Encode data/control | Move to `close_received` and emit event | Move to `failed`; no application event |
| `close_sent` | Consume until peer close; data is not emitted | Only automatic pong is allowed | Move to `closed` | Move to `failed`; never emit another error close |
| `close_received` | Reject further input | Only close acknowledgement | Invalid API ordering | Caller flushes acknowledgement, then `closed` |
| `closed` | Reject without mutation | Reject without mutation | Reject without mutation | Idempotent caller cleanup |
| `failed` | Reject without mutation | Reject without mutation | Reject without mutation | Idempotent caller cleanup |

Frame parsing consumes bytes only after a complete header byte is retained;
payload bytes are consumed as they are copied into connection-owned storage.
Incomplete input returns no event and preserves the unconsumed caller slice.
Control frames are handled immediately and may generate one pong or close
reply. Application events borrow connection storage until the next read.

The protocol error path is one-shot: an open connection becomes `failed`, and
`Nonblocking` appends at most one error close. A subsequent receive returns
`ConnectionClosed` without changing the queue or deadline.

## Nonblocking/session layer

| Event | Result | Output/deadline ownership |
| --- | --- | --- |
| `send(data)` | Encode atomically or return `Backpressure` | Queue owns copied frame bytes; close deadline starts once |
| readable bytes | Decode at most one event | Caller retains bytes not consumed; automatic reply is queued in order |
| queue full/reserve unavailable | `Backpressure` | No input is consumed and no state changes |
| local close | `close_sent` | Flush queue; close timeout is monotonic and not reset |
| peer close | Acknowledge once | `closed` after acknowledgement is encoded; flush before shutdown |
| protocol error | `failed` | One 1002/1007/1009 close is queued when possible |
| ping queued | Pending write | Heartbeat timeout has not started |
| ping fully written | Peer heartbeat outstanding | Pong nonce and timeout are checked |
| heartbeat write stall | `WriteStallTimeout` | Caller closes the transport and releases buffers |

`writtenAt(n, now)` must be called with the number of bytes actually accepted
by the transport. `written(n)` is a compatibility helper for adapters that only
have a last-known timestamp. Queue segments remain valid until acknowledged.

## Transport layer

| Pump state | Read interest | Write interest | Completion |
| --- | --- | --- | --- |
| `open` | Allowed when input is drained and reserve exists | Allowed | Protocol state decides |
| `read_eof` | Disabled | Still allowed | Only after input and output drain |
| `read_failed` | Disabled | Disabled | Immediate terminal transport failure |
| `write_failed` | Disabled | Disabled | Immediate terminal transport failure |

EOF is a read-side half-close, not permission to discard pending output.
WouldBlock leaves all state unchanged. A zero write or non-WouldBlock I/O
error is terminal because retrying it would create an event-loop busy loop.
The pump never owns or closes a descriptor; the integration layer performs
OS deregistration and final socket cleanup after `finished()`.

## Resource ownership

- `Connection.storage`, control storage, scratch and queue storage are
  caller-owned and must remain live and disjoint for the connection lifetime.
- Parsed/event payloads are borrowed. Applications copy them before the next
  mutation if they need to retain them.
- `WriteQueue` owns encoded bytes copied into its ring until `writtenAt` or
  `written` consumes them.
- `Vectored` borrows its payload until every byte has been acknowledged.
- Pool handles are generation-checked; a slot is removed only after external
  readiness registration is removed.

Compression, TLS, HTTP policy, OS registration, cancellation and application
limits remain explicit integration-layer responsibilities and are not implied
by these states.
