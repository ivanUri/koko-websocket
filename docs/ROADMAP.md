# Status and remaining work

0.5.0-dev includes framing, bounded streaming reassembly, incremental UTF-8,
close handling, HTTP/1.1 upgrade, subprotocol negotiation, a blocking stream
adapter, POSIX TCP/TLS examples, vector masking and test drivers.

Before 1.0:

- Validate the transport example on more platforms and exercise long-running
  connections, concurrent peers and backpressure in a real application.
- Expand handshake interoperability, including repeated protocol offer fields.
- Integrate with Koko Core separately and run CDP and WPT regressions.
- Review API stability and release packaging. Compression is outside the
  current unextended RFC 6455 profile.
