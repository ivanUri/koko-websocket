const ws = @import("websocket");
const std = @import("std");
const Stream = opaque {
    extern fn BIO_read(*Stream, [*]u8, c_int) c_int;
    extern fn BIO_write(*Stream, [*]const u8, c_int) c_int;
    extern fn RAND_bytes([*]u8, c_int) c_int;
    pub fn read(s: *Stream, buf: []u8) !usize {
        const n = BIO_read(s, buf.ptr, @intCast(buf.len));
        if (n < 0) return error.ReadFailed;
        return @intCast(n);
    }
    pub fn writeAll(s: *Stream, buf: []const u8) !void {
        var i: usize = 0;
        while (i < buf.len) {
            const n = BIO_write(s, buf[i..].ptr, @intCast(buf.len - i));
            if (n <= 0) return error.WriteFailed;
            i += @intCast(n);
        }
    }
    pub fn random(_: *Stream, buf: []u8) !void {
        if (RAND_bytes(buf.ptr, @intCast(buf.len)) != 1) return error.RandomFailed;
    }
};

// One peer at a time. Concurrent sessions need separate buffers.
var data: [32 * 1024 * 1024]u8 = undefined;
var tx: [data.len + 14]u8 = undefined;
var rx: [16384]u8 = undefined;
export fn run_session(stream: *Stream, authority: ?[*:0]const u8, path: ?[*:0]const u8) c_int {
    run(stream, authority, path) catch |err| {
        std.debug.print("session: {s}\n", .{@errorName(err)});
        return 1;
    };
    return 0;
}
fn run(stream: *Stream, authority: ?[*:0]const u8, path: ?[*:0]const u8) !void {
    var s = ws.Session(*Stream).init(stream, if (authority != null) .server else .client, &data, &rx, &tx);
    const message = "hello from koko";
    const check_echo = authority != null and path == null;
    if (path) |target| {
        _ = try s.connect(std.mem.span(authority.?), std.mem.span(target), null);
    } else if (authority) |host| {
        const p = try s.connect(std.mem.span(host), "/", "echo");
        if (p == null or !std.mem.eql(u8, p.?, "echo")) return error.NoEchoProtocol;
        try s.send(.text, message);
    } else {
        const req = s.request() catch |err| {
            try stream.writeAll(if (err == error.BadVersion) "HTTP/1.1 426 Upgrade Required\r\nSec-WebSocket-Version: 13\r\nConnection: close\r\nContent-Length: 0\r\n\r\n" else "HTTP/1.1 400 Bad Request\r\nConnection: close\r\nContent-Length: 0\r\n\r\n");
            return err;
        };
        try s.accept(req, req.select(&.{"echo"}));
    }
    var echoed = false;
    while (true) {
        const event = try s.receive();
        switch (event.opcode) {
            .close => {
                if (check_echo and (!echoed or event.closeCode() != 1000)) return error.EchoFailed;
                return;
            },
            .text, .binary => if (check_echo) {
                if (event.opcode != .text or !std.mem.eql(u8, event.payload, message)) return error.EchoFailed;
                echoed = true;
                try s.send(.close, "\x03\xe8");
            } else try s.send(event.opcode, event.payload),
            else => {},
        }
    }
}

extern fn echo_main(c_int, [*][*:0]u8) c_int;
pub export fn main(argc: c_int, argv: [*][*:0]u8) c_int {
    return echo_main(argc, argv);
}
