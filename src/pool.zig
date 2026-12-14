const std = @import("std");

/// Single-owner pool with caller-provided slots and stale handle detection.
pub fn Pool(comptime T: type) type {
    return struct {
        const Self = @This();
        pub const Handle = struct { index: usize, generation: u64 };
        pub const Slot = struct {
            value: T = undefined,
            generation: u64 = 1,
            next: ?usize = null,
            occupied: bool = false,
        };
        slots: []Slot,
        free: ?usize,
        count: usize = 0,

        pub fn init(slots: []Slot) Self {
            for (slots, 0..) |*s, i| s.* = .{ .next = if (i + 1 < slots.len) i + 1 else null };
            return .{ .slots = slots, .free = if (slots.len == 0) null else 0 };
        }
        pub fn insert(self: *Self, value: T) !Handle {
            const i = self.free orelse return error.PoolFull;
            const s = &self.slots[i];
            self.free = s.next;
            s.value = value;
            s.occupied = true;
            self.count += 1;
            return .{ .index = i, .generation = s.generation };
        }
        pub fn get(self: *Self, h: Handle) ?*T {
            if (h.index >= self.slots.len) return null;
            const s = &self.slots[h.index];
            if (!s.occupied or s.generation != h.generation) return null;
            return &s.value;
        }
        pub fn remove(self: *Self, h: Handle) !T {
            const value = (self.get(h) orelse return error.StaleHandle).*;
            const s = &self.slots[h.index];
            s.occupied = false;
            self.count -= 1;
            // Never recycle a slot after its generation space is exhausted:
            // wrapping would make an ancient handle valid again.
            if (s.generation == std.math.maxInt(u64)) {
                s.next = null;
            } else {
                s.generation += 1;
                s.next = self.free;
                self.free = h.index;
            }
            return value;
        }
    };
}

test "bounded pool rejects stale handles after reuse" {
    const P = Pool(u32);
    var slots: [2]P.Slot = undefined;
    var p = P.init(&slots);
    const a = try p.insert(7);
    _ = try p.insert(8);
    try std.testing.expectError(error.PoolFull, p.insert(9));
    try std.testing.expectEqual(@as(u32, 7), try p.remove(a));
    const b = try p.insert(10);
    try std.testing.expect(p.get(a) == null);
    try std.testing.expectEqual(@as(u32, 10), p.get(b).?.*);
}

test "pool retires a slot instead of wrapping its generation" {
    const P = Pool(u8);
    var slots: [1]P.Slot = undefined;
    var p = P.init(&slots);
    slots[0].generation = std.math.maxInt(u64);
    const h = try p.insert(1);
    _ = try p.remove(h);
    try std.testing.expectError(error.PoolFull, p.insert(2));
}
