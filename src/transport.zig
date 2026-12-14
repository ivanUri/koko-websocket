//! Post-upgrade readiness adapter. Socket implementation supplies read/writev.
const std = @import("std");
const Driver = @import("nonblocking.zig").Nonblocking;
const Event = @import("connection.zig").Event;

pub const Pump = struct {
    driver: Driver,
    input: []u8,
    begin: usize = 0,
    end: usize = 0,
    eof: bool = false,

    pub fn init(driver: Driver, input: []u8) !Pump {
        if (input.len == 0) return error.InvalidConfiguration;
        return .{ .driver = driver, .input = input };
    }

    pub fn wantsRead(self: *const Pump) bool {
        return !self.eof and self.begin == self.end and
            self.driver.queue.available() >= 131 and
            (self.driver.conn.state == .open or self.driver.conn.state == .close_sent);
    }

    pub fn wantsWrite(self: *const Pump) bool {
        return self.driver.queue.pending() != 0;
    }

    /// Stream.read returns error.WouldBlock or zero on EOF.
    pub fn readReady(self: *Pump, stream: anytype) !void {
        if (!self.wantsRead()) return;
        const n = stream.read(self.input) catch |err| switch (err) {
            error.WouldBlock => return,
            else => return err,
        };
        if (n > self.input.len) return error.InvalidConsumption;
        self.begin = 0;
        self.end = n;
        self.eof = n == 0;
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
        const n = stream.writev(self.driver.queue.segments()) catch |err| switch (err) {
            error.WouldBlock => return,
            else => return err,
        };
        if (n == 0) return error.WriteZero;
        try self.driver.written(n);
    }

    pub fn finished(self: *const Pump) bool {
        return self.driver.finished() or (self.eof and self.begin == self.end);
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

test "readiness pump preserves partial writes" {
    var msg: [32]u8 = undefined;
    var out: [256]u8 = undefined;
    var scratch: [256]u8 = undefined;
    var input: [32]u8 = undefined;
    var p = try Pump.init(try Driver.init(.server, &msg, &out, &scratch, 100), &input);
    var fake: Fake = .{};
    try p.readReady(&fake);
    try std.testing.expect(!p.wantsRead());
    const event = (try p.next(.{1,2,3,4}, 0)).?;
    try std.testing.expectEqualStrings("x", event.payload);
    try p.driver.send(.binary, "x", .{1,2,3,4}, 0);
    try p.writeReady(&fake);
    try std.testing.expectEqual(@as(usize, 6), p.driver.queue.pending());
}
