const std = @import("std");
const frame = @import("frame.zig");
const deflate = @import("compression.zig");

pub const Event = struct {
    opcode: frame.Opcode,
    payload: []const u8,

    /// For a close event the payload includes the optional status code.
    pub fn closeCode(self: Event) ?u16 {
        if (self.opcode != .close or self.payload.len < 2) return null;
        return (@as(u16, self.payload[0]) << 8) | self.payload[1];
    }
};

fn validateClose(payload: []const u8, sender: ?frame.Peer) !void {
    if (payload.len == 0) return;
    const event = Event{ .opcode = .close, .payload = payload };
    const code = event.closeCode() orelse return error.InvalidCloseLength;
    switch (code) {
        1000...1003, 1007...1009, 1011...1014, 3000...4999 => {},
        1010 => if (sender == .server) return error.InvalidCloseCode,
        else => return error.InvalidCloseCode,
    }
    if (!std.unicode.utf8ValidateSlice(payload[2..])) return error.InvalidUtf8;
}

// Carry only the remaining continuation count and the allowed next-byte range.
const Utf8 = struct {
    left: u2 = 0,
    low: u8 = 0x80,
    high: u8 = 0xbf,

    fn feed(self: *Utf8, bytes: []const u8, final: bool) !void {
        if (self.left == 0 and final) {
            if (!std.unicode.utf8ValidateSlice(bytes)) return error.InvalidUtf8;
            return;
        }
        for (bytes) |b| {
            if (self.left != 0) {
                if (b < self.low or b > self.high) return error.InvalidUtf8;
                self.left -= 1;
                self.low = 0x80;
                self.high = 0xbf;
                continue;
            }
            switch (b) {
                0...0x7f => {},
                0xc2...0xdf => self.left = 1,
                0xe0...0xef => {
                    self.left = 2;
                    if (b == 0xe0) self.low = 0xa0;
                    if (b == 0xed) self.high = 0x9f;
                },
                0xf0...0xf4 => {
                    self.left = 3;
                    if (b == 0xf0) self.low = 0x90;
                    if (b == 0xf4) self.high = 0x8f;
                },
                else => return error.InvalidUtf8,
            }
        }
        if (final and self.left != 0) return error.InvalidUtf8;
    }
};

pub const Connection = struct {
    pub const CompressionBuffers = struct {
        /// Destination for the decompressed message event.
        decompressed: []u8,
        /// Temporary input space used to append RFC 7692's DEFLATE tail.
        input_scratch: []u8,
        /// DEFLATE history workspace. No allocator is used.
        workspace: []u8,
    };
    pub const State = enum { open, close_sent, close_received, closed, failed };
    utf8: Utf8 = .{},
    peer: frame.Peer,
    storage: []u8,
    state: State = .open,
    header: [14]u8 = undefined,
    used: usize = 0,
    current: ?frame.Header = null,
    offset: usize = 0,
    control: [125]u8 = undefined,
    kind: ?frame.Opcode = null,
    length: usize = 0,
    compression: ?CompressionBuffers = null,
    compressed_message: bool = false,

    pub fn init(peer: frame.Peer, storage: []u8) Connection {
        return .{ .peer = peer, .storage = storage };
    }

    /// Enables the stateless `permessage-deflate` profile. The negotiated
    /// handshake must guarantee no context takeover in both directions. The
    /// normal `init` path remains strict RFC 6455 and rejects RSV1.
    pub fn initCompressed(
        peer: frame.Peer,
        storage: []u8,
        decompressed: []u8,
        input_scratch: []u8,
        workspace: []u8,
    ) !Connection {
        if (input_scratch.len < storage.len + 4 or workspace.len < deflate.workspace_size)
            return error.InvalidCompressionConfiguration;
        var result = init(peer, storage);
        result.compression = .{
            .decompressed = decompressed,
            .input_scratch = input_scratch,
            .workspace = workspace,
        };
        return result;
    }

    /// Consume input up to one event. Event bytes expire on the next read.
    pub fn read(self: *Connection, input: *[]const u8) !?Event {
        if (self.state != .open and self.state != .close_sent) return error.ConnectionClosed;
        errdefer self.state = .failed;
        while (input.len != 0) {
            if (self.current == null) {
                self.header[self.used] = input.*[0];
                self.used += 1;
                input.* = input.*[1..];
                const h = (try frame.parseHeaderWithRsv1(
                    self.header[0..self.used],
                    self.peer,
                    @max(125, self.storage.len - self.length),
                    self.compression != null,
                )) orelse continue;
                if (!h.opcode.isControl()) {
                    if (h.opcode == .continuation) {
                        if (self.kind == null) return error.UnexpectedContinuation;
                        if (h.rsv1) return error.ReservedBitsSet;
                    } else {
                        if (self.kind != null) return error.ExpectedContinuation;
                        self.kind = h.opcode;
                        self.compressed_message = h.rsv1;
                    }
                    if (h.len > self.storage.len - self.length) return error.PayloadTooLarge;
                }
                self.current = h;
                self.used = 0;
                self.offset = 0;
            }
            const h = self.current.?;
            const dest: []u8 = if (h.opcode.isControl()) &self.control else self.storage[self.length..];
            const n = @min(input.len, h.len - self.offset);
            const out = dest[self.offset..][0..n];
            if (h.key) |key| {
                frame.mask(out, input.*[0..n], key, self.offset);
            } else @memcpy(out, input.*[0..n]);
            input.* = input.*[n..];
            self.offset += n;
            if (!h.opcode.isControl() and self.kind == .text and !self.compressed_message)
                try self.utf8.feed(out, h.fin and self.offset == h.len);
            if (self.offset != h.len) return null;
            if (!h.opcode.isControl() and self.kind == .text and h.len == 0 and h.fin and !self.compressed_message)
                try self.utf8.feed("", true);
            self.current = null;
            if (h.opcode.isControl()) {
                const payload = dest[0..h.len];
                if (h.opcode == .close) {
                    // 1010 is a client-only status code. The peer field is the
                    // sender of the received frame, so reject it from a server.
                    try validateClose(payload, self.peer);
                    self.state = if (self.state == .close_sent) .closed else .close_received;
                    self.kind = null;
                    self.length = 0;
                    self.compressed_message = false;
                }
                return .{ .opcode = h.opcode, .payload = payload };
            }
            self.length += h.len;
            if (!h.fin) continue;
            var data: []const u8 = self.storage[0..self.length];
            const kind = self.kind.?;

            if (self.compressed_message) {
                const buffers = self.compression orelse return error.ReservedBitsSet;
                data = deflate.decompress(
                    data,
                    buffers.decompressed,
                    buffers.input_scratch,
                    buffers.workspace,
                ) catch |err| {
                    return switch (err) {
                        error.BufferTooSmall => error.PayloadTooLarge,
                        error.InvalidData => error.InvalidCompression,
                    };
                };
                if (kind == .text and !std.unicode.utf8ValidateSlice(data)) return error.InvalidUtf8;
            }

            self.kind = null;
            self.length = 0;
            self.compressed_message = false;
            if (self.state == .open) return .{ .opcode = kind, .payload = data };
        }
        return null;
    }

    /// Encode one complete message or control frame. Queue the result in order.
    pub fn write(self: *Connection, out: []u8, op: frame.Opcode, data: []const u8, key: ?[4]u8) !usize {
        switch (self.state) {
            .open => {},
            .close_received => if (op != .close) return error.ConnectionClosed,
            .close_sent => if (op != .pong) return error.ConnectionClosed,
            else => return error.ConnectionClosed,
        }
        if ((self.peer == .server) != (key != null)) return error.WrongMasking;
        switch (op) {
            .continuation => return error.UnexpectedContinuation,
            .text => if (!std.unicode.utf8ValidateSlice(data)) return error.InvalidUtf8,
            .close => try validateClose(data, if (self.peer == .server) .client else .server),
            else => {},
        }
        const n = try frame.encode(out, op, true, data, key);
        if (op == .close) self.state = if (self.state == .open) .close_sent else .closed;
        return n;
    }

    /// Compress and encode one complete data message with RSV1. This is
    /// intentionally explicit: callers can fall back to `write` for small or
    /// incompressible messages and keep compression policy at the application
    /// layer.
    pub fn writeCompressed(
        self: *Connection,
        out: []u8,
        compressed_payload: []u8,
        op: frame.Opcode,
        data: []const u8,
        key: ?[4]u8,
    ) !usize {
        if (self.compression == null) return error.CompressionNotNegotiated;
        switch (self.state) {
            .open => {},
            .close_received => return error.ConnectionClosed,
            else => return error.ConnectionClosed,
        }
        if (op != .text and op != .binary) return error.CompressionUnsupported;
        if ((self.peer == .server) != (key != null)) return error.WrongMasking;
        if (op == .text and !std.unicode.utf8ValidateSlice(data)) return error.InvalidUtf8;
        const buffers = self.compression.?;
        const compressed = try deflate.compress(data, compressed_payload, buffers.workspace);
        return frame.encodeWithRsv1(out, op, true, compressed, key, true);
    }

    /// Respond before reading again. A server must not echo client-only 1010.
    pub fn reply(self: *Connection, out: []u8, event: Event, key: ?[4]u8) !?usize {
        switch (event.opcode) {
            .ping => return try self.write(out, .pong, event.payload, key),
            .close => if (self.state == .close_received) {
                const data = if (event.closeCode() == 1010) "" else event.payload;
                return try self.write(out, .close, data, key);
            },
            else => {},
        }
        return null;
    }
};

const t = std.testing;
const test_key = [4]u8{ 1, 2, 3, 4 };

test "fragmented UTF-8 with ping, pong and trailing binary" {
    var buf: [3]u8 = undefined;
    var c = Connection.init(.server, &buf);
    var wire: []const u8 = "\x01\x01\xe2\x89\x01Q\x8a\x00\x80\x02\x82\xac\x82\x00";
    const ping = (try c.read(&wire)).?;
    var out: [16]u8 = undefined;
    const n = (try c.reply(&out, ping, test_key)).?;
    const pong = (try frame.parse(out[0..n], .client, 1)).?;
    try t.expectEqual(frame.Opcode.pong, pong.opcode);
    var tmp: [1]u8 = undefined;
    try t.expectEqualStrings("Q", try pong.copyPayload(&tmp));
    try t.expectEqual(frame.Opcode.pong, (try c.read(&wire)).?.opcode);
    try t.expectEqualStrings("€", (try c.read(&wire)).?.payload);
    try t.expectEqual(frame.Opcode.binary, (try c.read(&wire)).?.opcode);
    try t.expectEqual(0, wire.len);
}

test "masked extended frame at every split" {
    var buf: [126]u8 = undefined;
    var wire: [134]u8 = undefined;
    const data: [126]u8 = @splat(0xfe);
    const n = try frame.encode(&wire, .binary, true, &data, test_key);
    for (0..n) |i| {
        var c = Connection.init(.client, &buf);
        var a: []const u8 = wire[0..i];
        var b: []const u8 = wire[i..n];
        try t.expect(try c.read(&a) == null);
        try t.expectEqualSlices(u8, &data, (try c.read(&b)).?.payload);
    }
}

fn reject(bytes: []const u8, expected: anyerror) !void {
    var buf: [4]u8 = undefined;
    var c = Connection.init(.server, &buf);
    var wire = bytes;
    try t.expectError(expected, c.read(&wire));
    try t.expectEqual(Connection.State.failed, c.state);
    try t.expectError(error.ConnectionClosed, c.read(&wire));
}

test "invalid sequences, aggregate limit and close errors" {
    try reject("\x80\x00", error.UnexpectedContinuation);
    try reject("\x01\x00\x82\x00", error.ExpectedContinuation);
    try reject("\x02\x03abc\x80\x02", error.PayloadTooLarge);
    try reject("\x01\x01\xc2\x80\x00", error.InvalidUtf8);
    try reject("\x88\x01a", error.InvalidCloseLength);
    try reject("\x88\x02\x03\xed", error.InvalidCloseCode);

    try reject("\x88\x03\x03\xe8\xff", error.InvalidUtf8);
}

test "two peers close once, failed write is retryable" {
    var a = Connection.init(.server, &.{});
    var b = Connection.init(.client, &.{});
    var out: [32]u8 = undefined;
    try t.expectError(error.WrongMasking, a.write(&out, .close, "", null));
    try t.expectError(error.InvalidUtf8, a.write(&out, .text, "\xff", test_key));
    const n = try a.write(&out, .close, "\x03\xe8bye", test_key);
    try t.expectError(error.ConnectionClosed, a.write(&out, .binary, "", test_key));
    var wire: []const u8 = out[0..n];
    const close = (try b.read(&wire)).?;
    try t.expectEqual(@as(u16, 1000), close.closeCode().?);
    try t.expectError(error.BufferTooSmall, b.reply(out[0..1], close, null));
    try t.expectEqual(Connection.State.close_received, b.state);
    wire = out[0..(try b.reply(&out, close, null)).?];
    const ack = (try a.read(&wire)).?;
    try t.expectEqualStrings("\x03\xe8bye", ack.payload);
    try t.expect(try a.reply(&out, ack, test_key) == null);
    try t.expectEqual(Connection.State.closed, a.state);
    try t.expectEqual(Connection.State.closed, b.state);
}

test "reject invalid UTF-8 before message or frame completion" {
    try reject("\x01\x01\xf4\x80\x03\x90", error.InvalidUtf8);
    try reject("\x81\x04\xf4\x90", error.InvalidUtf8);
    try reject("\x01\x02\xed\xa0", error.InvalidUtf8);
    try reject("\x01\x02\xe0\x80", error.InvalidUtf8);
    try reject("\x01\x02\xf0\x80", error.InvalidUtf8);
}

test "1010 is accepted from a client and rejected from a server" {
    var server = Connection.init(.client, &.{});
    var client = Connection.init(.server, &.{});
    var buf: [16]u8 = undefined;
    var client_wire: []const u8 = "\x88\x82\x00\x00\x00\x00\x03\xf2";
    const close = (try server.read(&client_wire)).?;
    try t.expectEqual(@as(u16, 1010), close.closeCode().?);
    var server_wire: []const u8 = "\x88\x02\x03\xf2";
    try t.expectError(error.InvalidCloseCode, client.read(&server_wire));
    var server_writer = Connection.init(.client, &.{});
    try t.expectError(error.InvalidCloseCode, server_writer.write(&buf, .close, close.payload, null));
}

test "empty final continuation rejects incomplete UTF-8" {
    try reject("\x01\x01\xc2\x80\x00", error.InvalidUtf8);
}

test "empty terminal frame accepts complete UTF-8" {
    var storage: [8]u8 = undefined;
    var c = Connection.init(.server, &storage);
    var bytes: []const u8 = "\x01\x02\xc2\xa2\x80\x00";
    const event = (try c.read(&bytes)).?;
    try t.expectEqual(frame.Opcode.text, event.opcode);
    try t.expectEqualStrings("¢", event.payload);
}

test "negotiated per-message deflate round trips with RSV1" {
    var storage: [256]u8 = undefined;
    var decompressed: [256]u8 = undefined;
    var input_scratch: [260]u8 = undefined;
    var workspace: [deflate.workspace_size]u8 = undefined;
    var compressed: [256]u8 = undefined;
    var wire: [512]u8 = undefined;
    const message = "compressible compressible compressible";

    var server = try Connection.initCompressed(.client, &storage, &decompressed, &input_scratch, &workspace);
    const payload = try deflate.compress(message, &compressed, &workspace);
    const n = try frame.encodeWithRsv1(&wire, .text, true, payload, test_key, true);
    var input: []const u8 = wire[0..n];
    const event = (try server.read(&input)).?;
    try t.expectEqual(frame.Opcode.text, event.opcode);
    try t.expectEqualStrings(message, event.payload);

    var output: [512]u8 = undefined;
    const written = try server.writeCompressed(&output, &compressed, .text, message, null);
    const parsed = (try frame.parseWithRsv1(output[0..written], .server, 256, true)).?;
    try t.expect(parsed.rsv1);
    const decoded = try deflate.decompress(parsed.payload, &decompressed, &input_scratch, &workspace);
    try t.expectEqualStrings(message, decoded);
}

test "RSV1 requires explicit extension negotiation" {
    var wire: [64]u8 = undefined;
    const n = try frame.encodeWithRsv1(&wire, .binary, true, "x", null, true);
    try t.expectError(error.ReservedBitsSet, frame.parse(wire[0..n], .server, 64));
}

test "compressed message may be fragmented with control frames interleaved" {
    var storage: [256]u8 = undefined;
    var decompressed: [256]u8 = undefined;
    var input_scratch: [260]u8 = undefined;
    var workspace: [deflate.workspace_size]u8 = undefined;
    var compressed: [256]u8 = undefined;
    var wire: [512]u8 = undefined;
    const message = "fragmented compressed message";
    const payload = try deflate.compress(message, &compressed, &workspace);
    const split = payload.len / 2;
    const first = try frame.encodeWithRsv1(&wire, .text, false, payload[0..split], test_key, true);
    const ping = try frame.encode(wire[first..], .ping, true, "x", test_key);
    const last = try frame.encode(wire[first + ping ..], .continuation, true, payload[split..], .{ 4, 3, 2, 1 });
    var server = try Connection.initCompressed(.client, &storage, &decompressed, &input_scratch, &workspace);
    var input: []const u8 = wire[0 .. first + ping + last];
    const event = (try server.read(&input)).?;
    try t.expectEqual(frame.Opcode.ping, event.opcode);
    const message_event = (try server.read(&input)).?;
    try t.expectEqualStrings(message, message_event.payload);
}
