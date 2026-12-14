# Status and remaining work

0.5.0-dev includes framing, bounded streaming reassembly, incremental UTF-8,
close handling, HTTP/1.1 upgrade, repeated-field subprotocol negotiation, blocking and
readiness-driven adapters, bounded write queues, connection pools, heartbeat
timeouts, POSIX TCP/TLS examples, vector masking and test drivers.

Before 1.0:

- Validate the transport example on more platforms and exercise long-running
  connections and concurrent peers in a real application.
- Integrate with Koko Core separately and run CDP and WPT regressions.
- Review API stability and release packaging. The optional compression profile
  is bounded and stateless; context takeover remains deliberately unsupported.

## Hardening work (December 2026)

The `fix/protocol-hardening-20261214` branch adds regression tests for
zero-length terminal continuation frames following incomplete UTF-8, prevents a
second server-side upgrade request from consuming application data, rejects
ambiguous HTTP Upgrade body/response metadata, and hardens readiness I/O bounds.

Unnegotiated extension **offers** in client requests remain allowed so common
browser handshakes work. An extension in an upgrade **response** is rejected
because the current library cannot decode it.

The runtime correctness batch now defines terminal protocol, transport and
heartbeat transitions in `docs/STATE_MACHINE.md`, preserves output across read
EOF, and adds explicit write-stall handling. Remaining work: per-connection
read/write deadlines beyond the close/heartbeat contracts, independent
cross-platform echo servers, real concurrent-load benchmarks and current
Autobahn reruns. Avoid claiming
completion of these features until verified by CI and interoperability tests.
