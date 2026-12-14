//! Blocking adapter. The caller owns the stream and all backing buffers.
const std = @import("std");
const hs = @import("handshake.zig");
const frame = @import("frame.zig");
const codec = @import("connection.zig");
const Bytes = []const u8;

pub fn Session(comptime Stream: type) type {
    return struct {
        const Self = @This();
        stream: Stream,
        conn: codec.Connection,
        rx: []u8,
        tx: []u8,
        pending: Bytes = "",
        ready: bool = false,
        requested: bool = false,

        pub fn init(stream: Stream, peer: frame.Peer, storage: []u8, rx: []u8, tx: []u8) Self {
            return .{ .stream = stream, .conn = codec.Connection.init(peer, storage), .rx = rx, .tx = tx };
        }

        fn header(self: *Self) !Bytes {
            if (self.ready) return error.AlreadyUpgraded;
            const buf = self.rx[0..@min(hs.max_header, self.rx.len)];
            var n: usize = 0;
            while (n < buf.len) {
                const got = try self.stream.read(buf[n..]);
                if (got == 0) return error.EndOfStream;
                if (got > buf.len - n) return error.InvalidRead;
                const start = n -| 3;
                n += got;
                if (std.mem.findPos(u8, buf[0..n], start, "\r\n\r\n")) |i| {
                    self.pending = buf[i + 4 .. n];
                    return buf[0 .. i + 4];
                }
            }
            return error.HeaderTooLarge;
        }

        /// Returned protocol borrows rx until next receive.
        pub fn connect(self: *Self, host: Bytes, path: Bytes, offers: ?Bytes) !?Bytes {
            if (self.conn.peer != .server or self.ready) return error.InvalidState;
            var random: [16]u8 = undefined;
            try self.stream.random(&random);
            const key = hs.clientKey(random);
            const req = hs.Request{ .host = host, .path = path, .offered = offers, .key = &key };
            try self.stream.writeAll(try req.encode(self.tx));
            const selected = try req.verify(try self.header());
            self.ready = true;
            return selected;
        }

        /// Inspect path, origin and host before accepting an upgrade.
        pub fn request(self: *Self) !hs.Request {
            if (self.conn.peer != .client or self.ready or self.requested) return error.InvalidState;
            const req = try hs.parseRequest(try self.header());
            self.requested = true;
            return req;
        }
        pub fn accept(self: *Self, req: hs.Request, selected: ?Bytes) !void {
            if (self.conn.peer != .client or self.ready or !self.requested) return error.InvalidState;
            try self.stream.writeAll(try req.response(self.tx, selected));
            self.ready = true;
        }

        fn mask(self: *Self) !?[4]u8 {
            if (self.conn.peer == .client) return null;
            var key: [4]u8 = undefined;
            try self.stream.random(&key);
            return key;
        }
        pub fn send(self: *Self, op: frame.Opcode, data: Bytes) !void {
            if (!self.ready) return error.InvalidState;
            const n = try self.conn.write(self.tx, op, data, try self.mask());
            errdefer self.conn.state = .failed;
            try self.stream.writeAll(self.tx[0..n]);
        }

        /// Ping and close replies are flushed before returning their events.
        pub fn receive(self: *Self) !codec.Event {
            if (!self.ready) return error.InvalidState;
            if (self.conn.state == .closed or self.conn.state == .failed) return error.ConnectionClosed;
            errdefer self.conn.state = .failed;
            while (true) {
                if (self.pending.len == 0) {
                    const n = try self.stream.read(self.rx);
                    if (n == 0) return error.AbnormalClosure;
                    if (n > self.rx.len) return error.InvalidRead;
                    self.pending = self.rx[0..n];
                }
                const sent = self.conn.state == .close_sent;
                const event = self.conn.read(&self.pending) catch |err| {
                    const code: Bytes = switch (err) {
                        error.InvalidUtf8 => "\x03\xef",
                        error.PayloadTooLarge => "\x03\xf1",
                        else => "\x03\xea",
                    };
                    if (!sent) {
                        const n = try frame.encode(self.tx, .close, true, code, try self.mask());
                        try self.stream.writeAll(self.tx[0..n]);
                    }
                    return err;
                } orelse continue;
                if (event.opcode == .ping or event.opcode == .close) {
                    if (try self.conn.reply(self.tx, event, try self.mask())) |n| try self.stream.writeAll(self.tx[0..n]);
                }
                return event;
            }
        }
    };
}

test "upgrade and first frame share a single read" {
    const Mock = struct {
        input: Bytes,
        pub fn read(self: *@This(), dst: []u8) !usize {
            const n = @min(dst.len, self.input.len);
            @memcpy(dst[0..n], self.input[0..n]);
            self.input = self.input[n..];
            return n;
        }
        pub fn writeAll(_: *@This(), _: Bytes) !void {}
        pub fn random(_: *@This(), dst: []u8) !void {
            @memset(dst, 0);
        }
    };
    var m = Mock{ .input = "GET / HTTP/1.1\r\nHost: host\r\nConnection: keep-alive, Upgrade\r\nUpgrade: websocket\r\nSec-WebSocket-Version: 13\r\nSec-WebSocket-Key: dGhlIHNhbXBsZSBub25jZQ==\r\n\r\n\x81\x81\x00\x00\x00\x00Z" };
    var rx: [512]u8 = undefined;
    var tx: [512]u8 = undefined;
    var data: [8]u8 = undefined;
    var s = Session(*Mock).init(&m, .client, &data, &rx, &tx);
    try s.accept(try s.request(), null);
    try std.testing.expectEqualStrings("Z", (try s.receive()).payload);
}

test "server upgrade may only be requested once" {
    const Mock = struct {
        input: Bytes,
        pub fn read(self: *@This(), dst: []u8) !usize {
            const n = @min(dst.len, self.input.len);
            @memcpy(dst[0..n], self.input[0..n]);
            self.input = self.input[n..];
            return n;
        }
        pub fn writeAll(_: *@This(), _: Bytes) !void {}
        pub fn random(_: *@This(), dst: []u8) !void {
            @memset(dst, 0);
        }
    };
    var mock = Mock{ .input = "GET / HTTP/1.1\r\nHost: example.org\r\nUpgrade: websocket\r\nConnection: Upgrade\r\nSec-WebSocket-Key: dGhlIHNhbXBsZSBub25jZQ==\r\nSec-WebSocket-Version: 13\r\n\r\n" };
    var data: [16]u8 = undefined;
    var rx: [512]u8 = undefined;
    var tx: [512]u8 = undefined;
    var session = Session(*Mock).init(&mock, .client, &data, &rx, &tx);
    const request = try session.request();
    try std.testing.expectError(error.InvalidState, session.request());
    try session.accept(request, null);
    try std.testing.expectError(error.InvalidState, session.request());
    try std.testing.expectError(error.InvalidState, session.accept(request, null));
}

test "rejects stream reads larger than the supplied buffer" {
    const Bad = struct {
        pub fn read(_: *@This(), dst: Bytes) !usize {
            return dst.len + 1;
        }
    };
    var bad: Bad = .{};
    var data: [16]u8 = undefined;
    var rx: [128]u8 = undefined;
    var tx: [128]u8 = undefined;
    var session = Session(*Bad).init(&bad, .client, &data, &rx, &tx);
    try std.testing.expectError(error.InvalidRead, session.request());
}
