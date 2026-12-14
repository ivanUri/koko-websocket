//! Monotonic millisecond clock supplied by the application.
const std = @import("std");

pub const Heartbeat = struct {
    interval_ms: u64,
    timeout_ms: u64,
    last_activity: u64,
    sent_at: ?u64 = null,
    nonce: [8]u8 = @splat(0),

    pub const Action = enum { none, ping, timeout };

    pub fn init(now: u64, interval_ms: u64, timeout_ms: u64) !Heartbeat {
        if (interval_ms == 0 or timeout_ms == 0) return error.InvalidInterval;
        return .{ .interval_ms = interval_ms, .timeout_ms = timeout_ms, .last_activity = now };
    }

    pub fn poll(self: *const Heartbeat, now: u64) Action {
        if (self.sent_at) |sent| {
            return if (now -| sent >= self.timeout_ms) .timeout else .none;
        }
        return if (now -| self.last_activity >= self.interval_ms) .ping else .none;
    }

    /// Call only after the ping is successfully queued or written.
    pub fn markPing(self: *Heartbeat, now: u64, nonce: [8]u8) !void {
        if (self.sent_at != null) return error.PingOutstanding;
        self.nonce = nonce;
        self.sent_at = now;
    }

    pub fn activity(self: *Heartbeat, now: u64) void {
        self.last_activity = @max(self.last_activity, now);
    }

    pub fn pong(self: *Heartbeat, now: u64, payload: []const u8) bool {
        if (self.sent_at == null or !std.mem.eql(u8, payload, &self.nonce)) return false;
        self.sent_at = null;
        self.activity(now);
        return true;
    }
};

test "heartbeat matches pong and expires outstanding ping despite traffic" {
    var h = try Heartbeat.init(100, 50, 20);
    try std.testing.expectEqual(Heartbeat.Action.none, h.poll(149));
    try std.testing.expectEqual(Heartbeat.Action.ping, h.poll(150));
    try h.markPing(150, "12345678".*);
    h.activity(169);
    try std.testing.expect(!h.pong(169, "87654321"));
    try std.testing.expectEqual(Heartbeat.Action.timeout, h.poll(170));
    try std.testing.expect(h.pong(170, "12345678"));
    try std.testing.expectEqual(Heartbeat.Action.none, h.poll(219));
    try std.testing.expectEqual(Heartbeat.Action.ping, h.poll(220));
}
