//! Caller-owned FIFO for nonblocking transport adapters.
//! Enqueue complete encoded frames atomically; consume only bytes actually written.
const std = @import("std");

pub const WriteQueue = struct {
    storage: []u8,
    head: usize = 0,
    len: usize = 0,

    pub fn init(storage: []u8) WriteQueue {
        return .{ .storage = storage };
    }

    pub fn pending(self: *const WriteQueue) usize {
        return self.len;
    }

    pub fn available(self: *const WriteQueue) usize {
        return self.storage.len - self.len;
    }

    /// Input must not overlap queue storage. Failure leaves queue unchanged.
    pub fn enqueue(self: *WriteQueue, bytes: []const u8) !void {
        if (bytes.len > self.available()) return error.Backpressure;
        if (bytes.len == 0) return;
        const tail = if (self.len >= self.storage.len - self.head)
            self.len - (self.storage.len - self.head)
        else
            self.head + self.len;
        const first = @min(bytes.len, self.storage.len - tail);
        @memcpy(self.storage[tail..][0..first], bytes[0..first]);
        @memcpy(self.storage[0 .. bytes.len - first], bytes[first..]);
        self.len += bytes.len;
    }

    /// Borrow the next contiguous region until enqueue or consume.
    pub fn peek(self: *const WriteQueue) []const u8 {
        return self.storage[self.head..][0..@min(self.len, self.storage.len - self.head)];
    }

    /// Both readable ring segments, in wire order.
    pub fn segments(self: *const WriteQueue) [2][]const u8 {
        const first = self.peek();
        return .{ first, self.storage[0 .. self.len - first.len] };
    }

    pub fn consume(self: *WriteQueue, n: usize) !void {
        if (n > self.len) return error.InvalidConsumption;
        self.len -= n;
        if (self.len == 0) {
            self.head = 0;
        } else {
            const remaining = self.storage.len - self.head;
            self.head = if (n >= remaining) n - remaining else self.head + n;
        }
    }
};

test "partial writes wrap and preserve FIFO with atomic backpressure" {
    var buf: [8]u8 = undefined;
    var q = WriteQueue.init(&buf);
    try q.enqueue("abcdef");
    try q.consume(5);
    try q.enqueue("123456");
    try std.testing.expectError(error.Backpressure, q.enqueue("xx"));
    try std.testing.expectEqual(@as(usize, 7), q.pending());
    try std.testing.expectEqualStrings("f12", q.peek());
    try q.consume(3);
    try std.testing.expectEqualStrings("3456", q.peek());
    try std.testing.expectError(error.InvalidConsumption, q.consume(5));
    try q.consume(4);
    try std.testing.expectEqual(@as(usize, 8), q.available());
}

test "zero capacity and empty writes" {
    var q = WriteQueue.init(&.{});
    try q.enqueue("");
    try q.consume(0);
    try std.testing.expectEqualStrings("", q.peek());
    try std.testing.expectError(error.Backpressure, q.enqueue("x"));
}

test "vectored ring drain" {
    var buf: [8]u8 = undefined;
    var q = WriteQueue.init(&buf);
    try q.enqueue("abcdef");
    try q.consume(5);
    try q.enqueue("123456");
    try std.testing.expectEqualStrings("f12", q.segments()[0]);
    try std.testing.expectEqualStrings("3456", q.segments()[1]);
}
