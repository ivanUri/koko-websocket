//! Post-upgrade nonblocking protocol driver. Caller owns socket, clock and RNG.
//! All buffers must be disjoint; operations must be serialized.
const std = @import("std");
const codec = @import("connection.zig");
const frame = @import("frame.zig");
const Queue = @import("write_queue.zig").WriteQueue;
const Heartbeat = @import("heartbeat.zig").Heartbeat;

pub const Nonblocking = struct {
    const PendingPing = struct {
        nonce: [8]u8,
        remaining: usize,
        queued_at: u64,
    };

    conn: codec.Connection,
    queue: Queue,
    scratch: []u8,
    compression_payload: ?[]u8 = null,
    heartbeat: ?Heartbeat = null,
    /// A heartbeat ping is not peer-outstanding until all of its wire bytes
    /// have been accepted by the transport. This prevents a slow socket from
    /// being mistaken for an unresponsive peer.
    pending_ping: ?PendingPing = null,
    close_started: ?u64 = null,
    close_timeout_ms: u64,
    last_now: u64 = 0,
    const reserve = 131;

    fn protocolClose(err: anyerror) []const u8 {
        return switch (err) {
            error.InvalidUtf8, error.InvalidCompression => "\x03\xef",
            error.PayloadTooLarge => "\x03\xf1",
            error.InvalidCloseLength,
            error.InvalidCloseCode,
            error.ReservedBitsSet,
            error.InvalidOpcode,
            error.WrongMasking,
            error.FragmentedControlFrame,
            error.ControlPayloadTooLong,
            error.NonCanonicalLength,
            error.InvalidLength,
            error.UnexpectedContinuation,
            error.ExpectedContinuation,
            => "\x03\xea",
            else => "\x03\xea",
        };
    }

    pub fn init(peer: frame.Peer, message: []u8, output: []u8, scratch: []u8, close_timeout_ms: u64) !Nonblocking {
        if (output.len < reserve or scratch.len < reserve or close_timeout_ms == 0) return error.InvalidConfiguration;
        return .{ .conn = codec.Connection.init(peer, message), .queue = Queue.init(output), .scratch = scratch, .close_timeout_ms = close_timeout_ms };
    }

    /// Compressed variant using the stateless no-context-takeover profile.
    /// `compression_payload` is also used as the decompressor input scratch,
    /// so it must be at least `message.len + 4` and large enough for the
    /// largest compressed outbound message.
    pub fn initCompressed(
        peer: frame.Peer,
        message: []u8,
        decompressed: []u8,
        output: []u8,
        scratch: []u8,
        compression_payload: []u8,
        workspace: []u8,
        close_timeout_ms: u64,
    ) !Nonblocking {
        if (output.len < reserve or scratch.len < reserve or close_timeout_ms == 0) return error.InvalidConfiguration;
        const conn = try codec.Connection.initCompressed(peer, message, decompressed, compression_payload, workspace);
        return .{
            .conn = conn,
            .queue = Queue.init(output),
            .scratch = scratch,
            .compression_payload = compression_payload,
            .close_timeout_ms = close_timeout_ms,
        };
    }

    /// Fresh unpredictable key for every client frame; null for server frames.
    /// Data writes preserve capacity for one maximum-size automatic control reply.
    pub fn send(self: *Nonblocking, op: frame.Opcode, payload: []const u8, key: ?[4]u8, now: u64) !void {
        self.last_now = @max(self.last_now, now);
        const n = try frame.encodedSize(payload.len, key != null);
        const capacity = if (op.isControl()) self.queue.available() else self.queue.available() -| reserve;
        if (n > capacity) return error.Backpressure;
        const encoded_len = try self.conn.write(self.scratch, op, payload, key);
        try self.queue.enqueue(self.scratch[0..encoded_len]);
        if (op == .close and self.close_started == null) self.close_started = self.last_now;
    }

    pub fn sendCompressed(self: *Nonblocking, op: frame.Opcode, payload: []const u8, key: ?[4]u8, now: u64) !void {
        self.last_now = @max(self.last_now, now);
        if (self.compression_payload == null) return error.CompressionNotNegotiated;
        if (self.queue.available() < reserve) return error.Backpressure;
        const encoded_len = try self.conn.writeCompressed(self.scratch, self.compression_payload.?, op, payload, key);
        try self.queue.enqueue(self.scratch[0..encoded_len]);
    }

    /// Stop reading when capacity for an automatic reply is unavailable.
    /// On Backpressure no input is consumed. Retry after draining output.
    /// Client callers supply a fresh key on each invocation.
    pub fn receive(self: *Nonblocking, input: *[]const u8, key: ?[4]u8, now: u64) !?codec.Event {
        self.last_now = @max(self.last_now, now);
        if ((self.conn.peer == .server) != (key != null)) return error.WrongMasking;
        // A terminal driver is stable. In particular, do not turn a repeated
        // receive-after-failure into another protocol close frame.
        if (self.conn.state != .open and self.conn.state != .close_sent) return error.ConnectionClosed;
        if (self.queue.available() < reserve) return error.Backpressure;
        const state_before_read = self.conn.state;
        const event = self.conn.read(input) catch |err| {
            if (self.close_started == null) self.close_started = self.last_now;
            // Connection.read marks protocol failures terminal. Only an open
            // connection is entitled to emit the one error close; a failure
            // after close_sent must not add a second close frame.
            if (state_before_read == .open) {
                const n = try frame.encode(self.scratch, .close, true, protocolClose(err), key);
                try self.queue.enqueue(self.scratch[0..n]);
            }
            return err;
        } orelse return null;
        if (try self.conn.reply(self.scratch, event, key)) |n| try self.queue.enqueue(self.scratch[0..n]);
        if (self.heartbeat) |*h| {
            h.activity(self.last_now);
            if (event.opcode == .pong) _ = h.pong(self.last_now, event.payload);
        }
        if (event.opcode == .close and self.close_started == null) self.close_started = self.last_now;
        return event;
    }

    pub fn pending(self: *const Nonblocking) []const u8 {
        return self.queue.peek();
    }

    pub fn written(self: *Nonblocking, n: usize) !void {
        try self.writtenAt(n, self.last_now);
    }

    /// Acknowledge bytes accepted by the transport at a known monotonic time.
    /// `written` remains available for adapters that do not have a timestamp
    /// at the write callback; those adapters use the most recent driver time.
    pub fn writtenAt(self: *Nonblocking, n: usize, now: u64) !void {
        const ping_complete = if (self.pending_ping) |ping| n >= ping.remaining else false;
        try self.queue.consume(n);
        self.last_now = @max(self.last_now, now);
        if (ping_complete) {
            const ping = self.pending_ping.?;
            self.pending_ping = null;
            if (self.heartbeat) |*h| try h.markPing(self.last_now, ping.nonce);
        } else if (self.pending_ping) |*ping| {
            ping.remaining -= n;
        }
    }

    /// Queue a heartbeat only when no previous output is waiting.
    /// Timeout includes time spent waiting for the queued ping to reach the wire.
    pub fn tick(self: *Nonblocking, now: u64, nonce: [8]u8, key: ?[4]u8) !void {
        self.last_now = @max(self.last_now, now);
        if (self.finished()) return;
        if (self.close_started) |started| {
            if (self.last_now -| started >= self.close_timeout_ms) return error.CloseTimeout;
        }
        if (self.conn.state != .open) return;
        if (self.heartbeat) |*h| {
            if (self.pending_ping) |ping| {
                if (self.last_now -| ping.queued_at >= self.close_timeout_ms) return error.WriteStallTimeout;
                return;
            }
            switch (h.poll(self.last_now)) {
                .none => {},
                .timeout => return error.HeartbeatTimeout,
                .ping => {
                    if (self.queue.pending() != 0) return error.Backpressure;
                    try self.send(.ping, &nonce, key, now);
                    self.pending_ping = .{
                        .nonce = nonce,
                        .remaining = try frame.encodedSize(8, key != null),
                        .queued_at = self.last_now,
                    };
                },
            }
        }
    }

    pub fn finished(self: *const Nonblocking) bool {
        return (self.conn.state == .closed or self.conn.state == .failed) and self.queue.pending() == 0;
    }
};

test "backpressure preserves input and automatic pong survives partial writes" {
    var message: [32]u8 = undefined;
    var output: [140]u8 = undefined;
    var scratch: [140]u8 = undefined;
    var s = try Nonblocking.init(.client, &message, &output, &scratch, 100);
    try s.send(.binary, "1234567", null, 0);
    try std.testing.expectError(error.Backpressure, s.send(.binary, "x", null, 0));
    var input: []const u8 = "\x89\x81\x00\x00\x00\x00Q";
    const e = (try s.receive(&input, null, 1)).?;
    try std.testing.expectEqual(frame.Opcode.ping, e.opcode);
    try std.testing.expectEqualStrings("\x82\x071234567\x8a\x01Q", s.pending());
    try s.written(9);
    try std.testing.expectEqualStrings("\x8a\x01Q", s.pending());
}

test "close handshake flushes before transport shutdown" {
    var message: [16]u8 = undefined;
    var output: [256]u8 = undefined;
    var scratch: [131]u8 = undefined;
    var s = try Nonblocking.init(.client, &message, &output, &scratch, 100);
    var input: []const u8 = "\x88\x80\x00\x00\x00\x00";
    _ = try s.receive(&input, null, 10);
    try std.testing.expect(!s.finished());
    try std.testing.expectEqualStrings("\x88\x00", s.pending());
    try s.written(2);
    try std.testing.expect(s.finished());
}

test "protocol errors queue a close frame before terminal shutdown" {
    var message: [16]u8 = undefined;
    var output: [256]u8 = undefined;
    var scratch: [131]u8 = undefined;
    var s = try Nonblocking.init(.client, &message, &output, &scratch, 100);
    var input: []const u8 = "\x81\x81\x00\x00\x00\x00\xff";
    try std.testing.expectError(error.InvalidUtf8, s.receive(&input, null, 10));
    try std.testing.expectEqualStrings("\x88\x02\x03\xef", s.pending());
    try s.written(4);
    try std.testing.expect(s.finished());
}

test "repeated receive after protocol failure is terminal and does not enqueue again" {
    var message: [16]u8 = undefined;
    var output: [256]u8 = undefined;
    var scratch: [131]u8 = undefined;
    var s = try Nonblocking.init(.client, &message, &output, &scratch, 100);
    var input: []const u8 = "\x81\x81\x00\x00\x00\x00\xff";
    try std.testing.expectError(error.InvalidUtf8, s.receive(&input, null, 10));
    const close_len = s.queue.pending();
    try std.testing.expectEqual(@as(?u64, 10), s.close_started);
    try std.testing.expectError(error.ConnectionClosed, s.receive(&input, null, 99));
    try std.testing.expectEqual(close_len, s.queue.pending());
    try std.testing.expectEqual(@as(?u64, 10), s.close_started);
}

test "heartbeat timeout starts after the ping is written" {
    var message: [16]u8 = undefined;
    var output: [256]u8 = undefined;
    var scratch: [131]u8 = undefined;
    var s = try Nonblocking.init(.client, &message, &output, &scratch, 1_000);
    s.heartbeat = try Heartbeat.init(0, 10, 5);
    const nonce = [8]u8{ 1, 2, 3, 4, 5, 6, 7, 8 };
    try s.tick(10, nonce, null);
    try s.tick(100, nonce, null);
    try std.testing.expectEqual(@as(usize, 10), s.queue.pending());
    try s.writtenAt(10, 100);
    try s.tick(104, nonce, null);
    try std.testing.expectError(error.HeartbeatTimeout, s.tick(105, nonce, null));
}

test "partial heartbeat writes preserve deadline across stale timestamps" {
    var message: [16]u8 = undefined;
    var output: [256]u8 = undefined;
    var scratch: [131]u8 = undefined;
    var s = try Nonblocking.init(.client, &message, &output, &scratch, 100);
    s.heartbeat = try Heartbeat.init(0, 10, 5);
    const nonce = [8]u8{ 1, 2, 3, 4, 5, 6, 7, 8 };
    try s.tick(10, nonce, null);
    try s.writtenAt(3, 20);
    try std.testing.expectEqual(@as(usize, 7), s.pending_ping.?.remaining);
    try std.testing.expect(s.heartbeat.?.sent_at == null);
    try s.writtenAt(7, 19);
    try std.testing.expectEqual(@as(?u64, 20), s.heartbeat.?.sent_at);
    try s.tick(24, nonce, null);
    try std.testing.expectError(error.HeartbeatTimeout, s.tick(25, nonce, null));
}

test "compressed nonblocking driver round trips negotiated RSV1 data" {
    var message: [256]u8 = undefined;
    var decompressed: [256]u8 = undefined;
    var output: [512]u8 = undefined;
    var scratch: [512]u8 = undefined;
    var compression_payload: [512]u8 = undefined;
    var workspace: [@import("compression.zig").workspace_size]u8 = undefined;
    var s = try Nonblocking.initCompressed(
        .client,
        &message,
        &decompressed,
        &output,
        &scratch,
        &compression_payload,
        &workspace,
        100,
    );
    const text = "nonblocking compressed payload";
    try s.sendCompressed(.text, text, null, 1);
    const sent = s.pending();
    const parsed = (try frame.parseWithRsv1(sent, .server, 256, true)).?;
    try std.testing.expect(parsed.rsv1);
    const decoded = try @import("compression.zig").decompress(parsed.payload, &decompressed, &compression_payload, &workspace);
    try std.testing.expectEqualStrings(text, decoded);
    try s.written(sent.len);

    var client_wire: [512]u8 = undefined;
    var client_compressed: [512]u8 = undefined;
    const payload = try @import("compression.zig").compress(text, &client_compressed, &workspace);
    const n = try frame.encodeWithRsv1(&client_wire, .text, true, payload, .{ 1, 2, 3, 4 }, true);
    var input: []const u8 = client_wire[0..n];
    const event = (try s.receive(&input, null, 2)).?;
    try std.testing.expectEqualStrings(text, event.payload);
}

test "invalid compressed data queues a 1007 close" {
    var message: [32]u8 = undefined;
    var decompressed: [32]u8 = undefined;
    var output: [256]u8 = undefined;
    var scratch: [256]u8 = undefined;
    var compression_payload: [64]u8 = undefined;
    var workspace: [@import("compression.zig").workspace_size]u8 = undefined;
    var s = try Nonblocking.initCompressed(.client, &message, &decompressed, &output, &scratch, &compression_payload, &workspace, 100);
    var wire: [64]u8 = undefined;
    const n = try frame.encodeWithRsv1(&wire, .binary, true, "\x00", .{ 1, 2, 3, 4 }, true);
    var input: []const u8 = wire[0..n];
    try std.testing.expectError(error.InvalidCompression, s.receive(&input, null, 1));
    try std.testing.expectEqualStrings("\x88\x02\x03\xef", s.pending());
}
