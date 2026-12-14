//! Post-upgrade nonblocking protocol driver. Caller owns socket, clock and RNG.
//! All buffers must be disjoint; operations must be serialized.
const std = @import("std");
const codec = @import("connection.zig");
const frame = @import("frame.zig");
const Queue = @import("write_queue.zig").WriteQueue;
const Heartbeat = @import("heartbeat.zig").Heartbeat;

pub const Nonblocking = struct {
    conn: codec.Connection,
    queue: Queue,
    scratch: []u8,
    heartbeat: ?Heartbeat = null,
    close_started: ?u64 = null,
    close_timeout_ms: u64,
    const reserve = 131;

    fn protocolClose(err: anyerror) []const u8 {
        return switch (err) {
            error.InvalidUtf8 => "\x03\xef",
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

    /// Fresh unpredictable key for every client frame; null for server frames.
    /// Data writes preserve capacity for one maximum-size automatic control reply.
    pub fn send(self: *Nonblocking, op: frame.Opcode, payload: []const u8, key: ?[4]u8, now: u64) !void {
        const n = try frame.encodedSize(payload.len, key != null);
        const capacity = if (op.isControl()) self.queue.available() else self.queue.available() -| reserve;
        if (n > capacity) return error.Backpressure;
        const encoded_len = try self.conn.write(self.scratch, op, payload, key);
        try self.queue.enqueue(self.scratch[0..encoded_len]);
        if (op == .close) self.close_started = now;
    }

    /// Stop reading when capacity for an automatic reply is unavailable.
    /// On Backpressure no input is consumed. Retry after draining output.
    /// Client callers supply a fresh key on each invocation.
    pub fn receive(self: *Nonblocking, input: *[]const u8, key: ?[4]u8, now: u64) !?codec.Event {
        if ((self.conn.peer == .server) != (key != null)) return error.WrongMasking;
        if (self.queue.available() < reserve) return error.Backpressure;
        const state_before_read = self.conn.state;
        const event = self.conn.read(input) catch |err| {
            self.close_started = now;
            if (state_before_read != .close_sent) {
                const n = try frame.encode(self.scratch, .close, true, protocolClose(err), key);
                try self.queue.enqueue(self.scratch[0..n]);
            }
            return err;
        } orelse return null;
        if (try self.conn.reply(self.scratch, event, key)) |n| try self.queue.enqueue(self.scratch[0..n]);
        if (self.heartbeat) |*h| {
            h.activity(now);
            if (event.opcode == .pong) _ = h.pong(now, event.payload);
        }
        if (event.opcode == .close and self.close_started == null) self.close_started = now;
        return event;
    }

    pub fn pending(self: *const Nonblocking) []const u8 {
        return self.queue.peek();
    }

    pub fn written(self: *Nonblocking, n: usize) !void {
        try self.queue.consume(n);
    }

    /// Queue a heartbeat only when no previous output is waiting.
    /// Timeout includes time spent waiting for the queued ping to reach the wire.
    pub fn tick(self: *Nonblocking, now: u64, nonce: [8]u8, key: ?[4]u8) !void {
        if (self.finished()) return;
        if (self.close_started) |started| {
            if (now -| started >= self.close_timeout_ms) return error.CloseTimeout;
        }
        if (self.conn.state != .open) return;
        if (self.heartbeat) |*h| {
            switch (h.poll(now)) {
                .none => {},
                .timeout => return error.HeartbeatTimeout,
                .ping => {
                    if (self.queue.pending() != 0) return error.Backpressure;
                    try self.send(.ping, &nonce, key, now);
                    try h.markPing(now, nonce);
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
