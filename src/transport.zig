//! Post-upgrade readiness adapter. Socket implementation supplies read/writev.
const std = @import("std");
const Driver = @import("nonblocking.zig").Nonblocking;
const Event = @import("connection.zig").Event;

pub const Pump = struct {
    pub const TransportState = enum {
        open,
        read_eof,
        read_failed,
        write_failed,
    };

    driver: Driver,
    input: []u8,
    begin: usize = 0,
    end: usize = 0,
    eof: bool = false,
    transport_state: TransportState = .open,

    pub fn init(driver: Driver, input: []u8) !Pump {
        if (input.len == 0) return error.InvalidConfiguration;
        return .{ .driver = driver, .input = input };
    }

    pub fn wantsRead(self: *const Pump) bool {
        return self.transport_state == .open and !self.eof and self.begin == self.end and
            self.driver.queue.available() >= 131 and
            (self.driver.conn.state == .open or self.driver.conn.state == .close_sent);
    }

    pub fn wantsWrite(self: *const Pump) bool {
        // A read EOF is a TCP half-close: pending output may still be
        // flushed. A transport error is different; retrying writes would
        // spin forever against a broken descriptor.
        return self.transport_state != .read_failed and
            self.transport_state != .write_failed and self.driver.queue.pending() != 0;
    }

    /// Stream.read returns error.WouldBlock or zero on EOF.
    pub fn readReady(self: *Pump, stream: anytype) !void {
        if (!self.wantsRead()) return;
        const n = stream.read(self.input) catch |err| {
            if (err == error.WouldBlock) return;
            self.transport_state = .read_failed;
            return err;
        };
        if (n > self.input.len) {
            self.transport_state = .read_failed;
            return error.InvalidConsumption;
        }
        self.begin = 0;
        self.end = n;
        if (n == 0) {
            self.eof = true;
            self.transport_state = .read_eof;
        }
    }

    /// Process at most one event. Caller handles it before invoking again.
    pub fn next(self: *Pump, key: ?[4]u8, now: u64) !?Event {
        if (self.begin == self.end) return null;
        var bytes: []const u8 = self.input[self.begin..self.end];
        defer self.begin = self.end - bytes.len;
        return self.driver.receive(&bytes, key, now);
    }

    /// Stream.writev returns actual bytes accepted or error.WouldBlock.
    pub fn writeReady(self: *Pump, stream: anytype) !void {
        if (!self.wantsWrite()) return;
        const n = stream.writev(self.driver.queue.segments()) catch |err| {
            if (err == error.WouldBlock) return;
            self.transport_state = .write_failed;
            return err;
        };
        if (n == 0) {
            self.transport_state = .write_failed;
            return error.WriteZero;
        }
        self.driver.written(n) catch |err| {
            self.transport_state = .write_failed;
            return err;
        };
    }

    /// Variant for event loops that timestamp a completed write. This keeps
    /// heartbeat peer timeouts separate from time spent in a write queue.
    pub fn writeReadyAt(self: *Pump, stream: anytype, now: u64) !void {
        if (!self.wantsWrite()) return;
        const n = stream.writev(self.driver.queue.segments()) catch |err| {
            if (err == error.WouldBlock) return;
            self.transport_state = .write_failed;
            return err;
        };
        if (n == 0) {
            self.transport_state = .write_failed;
            return error.WriteZero;
        }
        self.driver.writtenAt(n, now) catch |err| {
            self.transport_state = .write_failed;
            return err;
        };
    }

    pub fn finished(self: *const Pump) bool {
        if (self.transport_state == .read_failed or self.transport_state == .write_failed) return true;
        // Do not declare EOF complete while output remains. The peer may have
        // half-closed its read direction while the local close handshake is
        // still flushable.
        return self.driver.finished() or
            (self.transport_state == .read_eof and self.begin == self.end and !self.wantsWrite());
    }
};

const Fake = struct {
    read_count: usize = 0,
    fn read(self: *Fake, out: []u8) error{WouldBlock}!usize {
        if (self.read_count != 0) return error.WouldBlock;
        self.read_count += 1;
        @memcpy(out[0..3], "\x81\x01x");
        return 3;
    }
    fn writev(_: *Fake, parts: [2][]const u8) error{WouldBlock}!usize {
        return @min(1, parts[0].len + parts[1].len);
    }
};

const Eof = struct {
    fn read(_: *@This(), _: []u8) error{WouldBlock}!usize {
        return 0;
    }
    fn writev(_: *@This(), parts: [2][]const u8) error{WouldBlock}!usize {
        return parts[0].len + parts[1].len;
    }
};

test "readiness pump preserves partial writes" {
    var msg: [32]u8 = undefined;
    var out: [256]u8 = undefined;
    var scratch: [256]u8 = undefined;
    var input: [32]u8 = undefined;
    var p = try Pump.init(try Driver.init(.server, &msg, &out, &scratch, 100), &input);
    var fake: Fake = .{};
    try p.readReady(&fake);
    try std.testing.expect(!p.wantsRead());
    const event = (try p.next(.{ 1, 2, 3, 4 }, 0)).?;
    try std.testing.expectEqualStrings("x", event.payload);
    try p.driver.send(.binary, "x", .{ 1, 2, 3, 4 }, 0);
    try p.writeReady(&fake);
    try std.testing.expectEqual(@as(usize, 6), p.driver.queue.pending());
}

test "read EOF drains pending output before finishing" {
    var msg: [32]u8 = undefined;
    var out: [256]u8 = undefined;
    var scratch: [256]u8 = undefined;
    var input: [32]u8 = undefined;
    var p = try Pump.init(try Driver.init(.server, &msg, &out, &scratch, 100), &input);
    try p.driver.send(.close, "", .{ 1, 2, 3, 4 }, 0);
    var eof: Eof = .{};
    try p.readReady(&eof);
    try std.testing.expectEqual(Pump.TransportState.read_eof, p.transport_state);
    try std.testing.expect(!p.finished());
    try p.writeReady(&eof);
    try std.testing.expect(p.finished());
}

test "write failure is terminal and does not spin on queued bytes" {
    const Broken = struct {
        fn writev(_: *@This(), _: [2][]const u8) error{Broken}!usize {
            return error.Broken;
        }
    };
    var msg: [32]u8 = undefined;
    var out: [256]u8 = undefined;
    var scratch: [256]u8 = undefined;
    var input: [32]u8 = undefined;
    var p = try Pump.init(try Driver.init(.server, &msg, &out, &scratch, 100), &input);
    try p.driver.send(.close, "", .{ 1, 2, 3, 4 }, 0);
    var broken: Broken = .{};
    try std.testing.expectError(error.Broken, p.writeReady(&broken));
    try std.testing.expectEqual(Pump.TransportState.write_failed, p.transport_state);
    try std.testing.expect(p.finished());
    try std.testing.expect(!p.wantsWrite());
}
