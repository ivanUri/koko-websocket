const std = @import("std");
const frame = @import("websocket").frame;

noinline fn reference(dst: []u8, src: []const u8, key: [4]u8) void {
    for (dst, src, 0..) |*b, c, i| b.* = c ^ key[i & 3];
}
noinline fn vector(dst: []u8, src: []const u8, key: [4]u8) void {
    frame.mask(dst, src, key, 0);
}
pub fn main(init: std.process.Init) void {
    var src: [65536]u8 = undefined;
    var dst: [65536]u8 = undefined;
    for (&src, 0..) |*b, i| b.* = @truncate(i);
    std.debug.print("bytes,implementation,iterations,ns\n", .{});
    for ([_]usize{ 16, 125, 1024, 16384, 65536 }) |size| {
        const count = 64 * 1024 * 1024 / size;
        for (0..5) |_| {
            inline for (.{ reference, vector }, .{ "reference", "vector" }) |f, name| {
                const start = std.Io.Clock.awake.now(init.io);
                for (0..count) |i| {
                    f(dst[0..size], src[0..size], .{ @truncate(i), 2, 3, 4 });
                    std.mem.doNotOptimizeAway(dst[0..size]);
                }
                const elapsed = start.durationTo(std.Io.Clock.awake.now(init.io)).toNanoseconds();
                std.debug.print("{d},{s},{d},{d}\n", .{ size, name, count, elapsed });
            }
        }
    }
}
