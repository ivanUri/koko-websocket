const std = @import("std");
const ws = @import("root.zig");

fn exercise(bytes: []const u8) !void {
    var out: [512]u8 = undefined;
    var wire: [526]u8 = undefined;
    const key = [4]u8{ 0x1c, 0x89, 0, 0xff };
    const n = try ws.frame.encode(&wire, .binary, true, bytes, key);
    const split = if (bytes.len == 0) 0 else bytes[0] % (n + 1);
    var a: []const u8 = wire[0..split];
    var b: []const u8 = wire[split..n];
    var c = ws.Connection.init(.client, &out);
    const event = (try c.read(&a)) orelse (try c.read(&b)).?;
    try std.testing.expectEqualSlices(u8, bytes, event.payload);
    for ([_]ws.Peer{ .client, .server }) |peer| {
        c = ws.Connection.init(peer, &out);
        var input = bytes;
        while (input.len != 0) {
            const before = input.len;
            _ = c.read(&input) catch break;
            try std.testing.expect(input.len < before);
            if (c.state != .open) break;
        }
    }
    _ = ws.handshake.parseRequest(bytes) catch return;
}

fn generate(_: void, smith: *std.testing.Smith) !void {
    var buf: [512]u8 = undefined;
    const n = smith.slice(&buf);
    try exercise(buf[0..n]);
}

test "fuzz masked roundtrip and bounded decoding" {
    try std.testing.fuzz({}, generate, .{});
}

test "deterministic random byte streams" {
    var seed: u64 = 0xdb47324a13;
    var buf: [512]u8 = undefined;
    for (0..10000) |i| {
        const data = buf[0 .. i % 513];
        for (data) |*b| {
            seed ^= seed << 13;
            seed ^= seed >> 7;
            seed ^= seed << 17;
            b.* = @truncate(seed);
        }
        try exercise(data);
    }
}
