# koko-core integration contract

`koko-websocket` remains an independent transport-neutral package. The current
koko-core checkout is `bff2665cbb564ef06357a79e6e9ab859b480ffa2`.

## Ownership

- koko-core owns sockets, TLS, HTTP request routing, deadlines, event-loop
  scheduling, cancellation and application/browser policy.
- koko-websocket owns RFC 6455 framing, bounded message reassembly, close state,
  handshake validation and post-upgrade queue semantics.
- Payload/event slices are borrowed until the next documented mutation; core
  must copy data that outlives the read/queue operation.
- Each connection requires independent message, receive, scratch and output
  storage. A `Pool` handle must be removed only after the OS registration is
  removed, preventing stale readiness events from addressing a reused slot.

## Adapter contract

1. Complete HTTP/TLS upgrade outside the codec or feed the bounded HTTP header
   to `handshake.parseRequest`/`Session.request`.
2. Construct `Connection`/`Nonblocking` only after upgrade and provide the peer
   role correctly.
3. Supply fresh CSPRNG mask keys for every client-originated frame.
4. Feed readable bytes without discarding unconsumed input; drain `Pump.next`
   before rearming reads.
5. Acknowledge exactly the accepted byte count through `writtenAt` (or
   `written`) after `writev`; retain borrowed queue segments until consumed.
6. Drive `tick` from a monotonic clock and close the underlying transport after
   `finished()` or terminal error according to application policy.

## Integration status

`PARTIAL`: no dependency cycle or code copy is introduced, and the contract is
documented. A representative native CDP/WebSocket consumer, V8 worker
shutdown test, TLS run and WPT/CDP regression are not executed in this
checkout. Those are required before claiming koko-core production integration.

