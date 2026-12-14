//! Borrowed server frame for writev/WSASend adapters. No payload copy.
const std = @import("std");
const frame = @import("frame.zig");

pub const Vectored = struct {
    header: [14]u8 = undefined,
    header_len: usize = 0,
    payload: []const u8,
    offset: usize = 0,

    /// Payload must remain immutable until done. Serialize frames on the wire.
    pub fn init(op: frame.Opcode, payload: []const u8) !Vectored {
        if (op != .binary and op != .text) return error.UnsupportedOpcode;
        if (op == .text and !std.unicode.utf8ValidateSlice(payload)) return error.InvalidUtf8;
        var result: Vectored = .{ .payload = payload };
        result.header_len = try frame.encodeHeader(&result.header, op, true, payload.len, null);
        return result;
    }

    pub fn remaining(self: *const Vectored) usize {
        return self.header_len + self.payload.len - self.offset;
    }

    /// Borrow both slices until the next mutation. Empty slices may be omitted.
    pub fn slices(self: *const Vectored) [2][]const u8 {
        const h = @min(self.offset, self.header_len);
        const p = self.offset - h;
        return .{ self.header[h..self.header_len], self.payload[p..] };
    }

    pub fn advance(self: *Vectored, n: usize) !void {
        if (n > self.remaining()) return error.InvalidConsumption;
        self.offset += n;
    }
};

test "vectored partial write across header boundary" {
    var v = try Vectored.init(.text, "hello");
    try std.testing.expectEqualStrings("\x81\x05", v.slices()[0]);
    try v.advance(3);
    try std.testing.expectEqualStrings("", v.slices()[0]);
    try std.testing.expectEqualStrings("ello", v.slices()[1]);
    try std.testing.expectError(error.InvalidConsumption, v.advance(5));
    try v.advance(4);
    try std.testing.expectEqual(@as(usize, 0), v.remaining());
}
