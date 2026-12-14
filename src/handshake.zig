//! HTTP/1.1 Upgrade. Parsed slices borrow the HTTP header buffer.
const std = @import("std");
const mem = std.mem;
const Bytes = []const u8;
const eq = std.ascii.eqlIgnoreCase;
const b64 = std.base64.standard;
pub const max_header = 16384;

/// The only compression profile implemented by koko-websocket. Both sides
/// reset the DEFLATE window for every message, so the codec remains bounded by
/// caller-owned workspaces.
pub const PerMessageDeflate = struct {
    pub const offer = "permessage-deflate; client_no_context_takeover; server_no_context_takeover";
    pub const response = offer;

    pub fn offered(header: Bytes) bool {
        var extensions = mem.splitScalar(u8, header, ',');
        while (extensions.next()) |extension| {
            var parameters = mem.splitScalar(u8, extension, ';');
            const name = mem.trim(u8, parameters.next() orelse "", " \t");
            if (eq(name, "permessage-deflate")) return true;
        }
        return false;
    }

    /// Validate only the parameters this implementation understands. Other
    /// extension names in the same header are ignored and can be negotiated by
    /// another layer.
    pub fn validOffer(header: Bytes) bool {
        var extensions = mem.splitScalar(u8, header, ',');
        while (extensions.next()) |extension| {
            var parameters = mem.splitScalar(u8, extension, ';');
            const name = mem.trim(u8, parameters.next() orelse "", " \t");
            if (!eq(name, "permessage-deflate")) continue;
            var seen_client_no_context = false;
            var seen_server_no_context = false;
            var seen_client_window = false;
            var seen_server_window = false;
            while (parameters.next()) |raw| {
                const parameter = mem.trim(u8, raw, " \t");
                const equals = mem.findScalar(u8, parameter, '=');
                const parameter_name = mem.trim(u8, if (equals) |i| parameter[0..i] else parameter, " \t");
                const value = if (equals) |i| mem.trim(u8, parameter[i + 1 ..], " \t") else null;
                if (eq(parameter_name, "client_no_context_takeover")) {
                    if (value != null or seen_client_no_context) return false;
                    seen_client_no_context = true;
                } else if (eq(parameter_name, "server_no_context_takeover")) {
                    if (value != null or seen_server_no_context) return false;
                    seen_server_no_context = true;
                } else if (eq(parameter_name, "client_max_window_bits")) {
                    if (seen_client_window) return false;
                    if (value) |v| {
                        const bits = std.fmt.parseInt(u8, v, 10) catch return false;
                        if (bits < 8 or bits > 15) return false;
                    }
                    seen_client_window = true;
                } else if (eq(parameter_name, "server_max_window_bits")) {
                    if (seen_server_window or value == null) return false;
                    const bits = std.fmt.parseInt(u8, value.?, 10) catch return false;
                    if (bits < 8 or bits > 15) return false;
                    seen_server_window = true;
                } else return false;
            }
            return true;
        }
        return false;
    }

    pub fn validResponse(header: Bytes) bool {
        return mem.eql(u8, mem.trim(u8, header, " \t"), response);
    }
};

pub fn acceptKey(key: Bytes) [28]u8 {
    var sha = std.crypto.hash.Sha1.init(.{});
    sha.update(key);
    sha.update("258EAFA5-E914-47DA-95CA-C5AB0DC85B11");
    var digest: [20]u8 = undefined;
    sha.final(&digest);
    var out: [28]u8 = undefined;
    _ = b64.Encoder.encode(&out, &digest);
    return out;
}

pub fn clientKey(random: [16]u8) [24]u8 {
    var out: [24]u8 = undefined;
    _ = b64.Encoder.encode(&out, &random);
    return out;
}

fn visible(s: Bytes) bool {
    for (s) |c| if (c < 33 or c > 126) return false;
    return s.len != 0;
}
fn fieldValue(s: Bytes) bool {
    if (s.len == 0) return false;
    for (s) |c| if ((c < 32 and c != '\t') or c == 127) return false;
    return true;
}
fn token(s: Bytes) bool {
    for (s) |c| if (!std.ascii.isAlphanumeric(c) and mem.findScalar(u8, "!#$%&'*+-.^_|~\x60", c) == null) return false;
    return s.len != 0;
}
fn contains(list: Bytes, value: Bytes, insensitive: bool) bool {
    var parts = mem.splitScalar(u8, list, ',');
    while (parts.next()) |raw| {
        const v = mem.trim(u8, raw, " \t");
        if (if (insensitive) eq(v, value) else mem.eql(u8, v, value)) return true;
    }
    return false;
}
fn protocols(list: Bytes) !void {
    var it = mem.splitScalar(u8, list, ',');
    var count: usize = 0;
    while (it.next()) |part| {
        count += 1;
        const name = mem.trim(u8, part, " \t");
        if (count > 64 or !token(name) or contains(it.rest(), name, false)) return error.BadProtocol;
    }
}

fn protocolFields(fields: []const Bytes) !void {
    var total: usize = 0;
    for (fields, 0..) |list, i| {
        try protocols(list);
        var current = mem.splitScalar(u8, list, ',');
        while (current.next()) |raw| {
            const name = mem.trim(u8, raw, " \t");
            total += 1;
            if (total > 64) return error.BadProtocol;
            for (fields[i + 1 ..]) |other| if (contains(other, name, false)) return error.BadProtocol;
        }
    }
}

pub const Request = struct {
    host: Bytes,
    path: Bytes,
    key: Bytes,
    offered: ?Bytes = null,
    offered_fields: [16]Bytes = @splat(""),
    offered_count: usize = 0,
    origin: ?Bytes = null,
    extensions: ?Bytes = null,

    pub fn select(self: Request, supported: []const Bytes) ?Bytes {
        if (self.offered_count > self.offered_fields.len) return null;
        if (self.offered_count != 0) {
            for (supported) |s| for (self.offered_fields[0..self.offered_count]) |offers| if (contains(offers, s, false)) return s;
        } else if (self.offered) |offers| {
            for (supported) |s| if (contains(offers, s, false)) return s;
        }
        return null;
    }

    fn hasOffer(self: Request, value: Bytes) bool {
        if (self.offered_count != 0) for (self.offered_fields[0..self.offered_count]) |offers| if (contains(offers, value, false)) return true;
        return contains(self.offered orelse "", value, false);
    }

    fn check(self: Request) !void {
        if (!visible(self.host) or mem.findAny(u8, self.host, "/?#@,\\") != null or !visible(self.path) or self.path[0] != '/' or mem.findScalar(u8, self.path, '#') != null) return error.BadRequest;
        var raw: [16]u8 = undefined;
        if (self.key.len != 24 or !mem.endsWith(u8, self.key, "==")) return error.BadKey;
        b64.Decoder.decode(&raw, self.key) catch return error.BadKey;
        if (!mem.eql(u8, &clientKey(raw), self.key)) return error.BadKey;
        if (self.offered_count > self.offered_fields.len) return error.BadProtocol;
        if (self.offered_count != 0) {
            if (self.offered) |first| if (!mem.eql(u8, first, self.offered_fields[0])) return error.BadProtocol;
            try protocolFields(self.offered_fields[0..self.offered_count]);
        } else if (self.offered) |p| try protocols(p);
        if (self.origin) |o| if (!visible(o)) return error.BadOrigin;
        if (self.extensions) |extension| if (!fieldValue(extension)) return error.BadExtension;
    }

    pub fn encode(self: Request, out: []u8) !Bytes {
        try self.check();
        var remaining = out;
        try appendFmt(&remaining, "GET {s} HTTP/1.1\r\nHost: {s}\r\nUpgrade: websocket\r\nConnection: Upgrade\r\nSec-WebSocket-Version: 13\r\nSec-WebSocket-Key: {s}\r\n", .{ self.path, self.host, self.key });
        if (self.offered_count != 0) {
            for (self.offered_fields[0..self.offered_count]) |offers| try appendFmt(&remaining, "Sec-WebSocket-Protocol: {s}\r\n", .{offers});
        } else if (self.offered) |offers| {
            try appendFmt(&remaining, "Sec-WebSocket-Protocol: {s}\r\n", .{offers});
        }
        if (self.origin) |origin| try appendFmt(&remaining, "Origin: {s}\r\n", .{origin});
        if (self.extensions) |extensions| try appendFmt(&remaining, "Sec-WebSocket-Extensions: {s}\r\n", .{extensions});
        try appendFmt(&remaining, "\r\n", .{});
        return out[0 .. out.len - remaining.len];
    }

    pub fn response(self: Request, out: []u8, selected: ?Bytes) !Bytes {
        return self.responseWithExtensions(out, selected, null);
    }

    pub fn responseWithDeflate(self: Request, out: []u8, selected: ?Bytes) !Bytes {
        const extension: ?Bytes = if (self.extensions) |offer| if (PerMessageDeflate.validOffer(offer)) PerMessageDeflate.response[0..] else null else null;
        return self.responseWithExtensions(out, selected, extension);
    }

    fn responseWithExtensions(self: Request, out: []u8, selected: ?Bytes, extension: ?Bytes) !Bytes {
        try self.check();
        if (selected) |p| if (!token(p) or !self.hasOffer(p)) return error.BadProtocol;
        return std.fmt.bufPrint(out, "HTTP/1.1 101 Switching Protocols\r\nUpgrade: websocket\r\nConnection: Upgrade\r\nSec-WebSocket-Accept: {s}\r\n{s}{s}{s}{s}{s}{s}\r\n", .{
            acceptKey(self.key),
            if (selected != null) "Sec-WebSocket-Protocol: " else "",
            selected orelse "",
            if (selected != null) "\r\n" else "",
            if (extension != null) "Sec-WebSocket-Extensions: " else "",
            extension orelse "",
            if (extension != null) "\r\n" else "",
        });
    }

    pub fn verify(self: Request, bytes: Bytes) !?Bytes {
        return self.verifyWithExtensions(bytes, false);
    }

    pub fn verifyWithDeflate(self: Request, bytes: Bytes) !?Bytes {
        return self.verifyWithExtensions(bytes, true);
    }

    fn verifyWithExtensions(self: Request, bytes: Bytes, allow_deflate: bool) !?Bytes {
        const h = try parse(bytes, true, allow_deflate);
        if (!mem.eql(u8, h.accept orelse return error.BadAccept, &acceptKey(self.key))) return error.BadAccept;
        if (h.protocol) |p| if (!token(p) or !self.hasOffer(p)) return error.BadProtocol;
        if (allow_deflate) {
            const offer = self.extensions orelse return error.CompressionNotNegotiated;
            const extension = h.extensions orelse return error.CompressionNotNegotiated;
            if (!PerMessageDeflate.validResponse(extension) or !PerMessageDeflate.validOffer(offer)) return error.BadExtension;
        } else if (h.extensions != null) return error.UnsupportedHeader;
        return h.protocol;
    }
};

const Headers = struct {
    path: Bytes = "",
    host: ?Bytes = null,
    origin: ?Bytes = null,
    key: ?Bytes = null,
    accept: ?Bytes = null,
    version: ?Bytes = null,
    protocol: ?Bytes = null,
    protocol_fields: [16]Bytes = undefined,
    protocol_count: usize = 0,
    length: ?Bytes = null,
    extensions: ?Bytes = null,
};
fn once(slot: *?Bytes, v: Bytes) !void {
    if (slot.* != null) return error.DuplicateHeader;
    slot.* = v;
}

fn appendFmt(out: *[]u8, comptime format: []const u8, args: anytype) !void {
    const written = try std.fmt.bufPrint(out.*, format, args);
    out.* = out.*[written.len..];
}
fn parse(bytes: Bytes, response: bool, allow_deflate: bool) !Headers {
    if (bytes.len > max_header) return error.HeaderTooLarge;
    if ((mem.find(u8, bytes, "\r\n\r\n") orelse return error.IncompleteHeader) + 4 != bytes.len) return error.BadHeader;
    var it = mem.splitSequence(u8, bytes[0 .. bytes.len - 4], "\r\n");
    const line = it.next().?;
    var h: Headers = .{};
    for (line) |c| if (c < 32 or c == 127) return error.BadHeader;
    if (response) {
        if (!mem.startsWith(u8, line, "HTTP/1.1 101 ")) return error.BadStatus;
    } else {
        if (line.len < 14 or !mem.startsWith(u8, line, "GET ") or !mem.endsWith(u8, line, " HTTP/1.1")) return error.BadRequest;
        h.path = line[4 .. line.len - 9];
    }
    var upgrade = false;
    var connection = false;
    while (it.next()) |field| {
        const i = mem.findScalar(u8, field, ':') orelse return error.BadHeader;
        const name = field[0..i];
        const v = mem.trim(u8, field[i + 1 ..], " \t");
        if (!token(name)) return error.BadHeader;
        for (v) |c| if ((c < 32 and c != '\t') or c == 127) return error.BadHeader;
        if (eq(name, "Connection")) {
            connection = connection or contains(v, "upgrade", true);
        } else if (eq(name, "Upgrade")) {
            upgrade = upgrade or contains(v, "websocket", true);
        } else if (eq(name, "Host")) try once(&h.host, v) else if (eq(name, "Origin")) try once(&h.origin, v) else if (eq(name, "Sec-WebSocket-Key")) try once(&h.key, v) else if (eq(name, "Sec-WebSocket-Accept")) try once(&h.accept, v) else if (eq(name, "Sec-WebSocket-Version")) try once(&h.version, v) else if (eq(name, "Sec-WebSocket-Protocol")) {
            if (response) {
                try once(&h.protocol, v);
            } else {
                if (h.protocol_count == h.protocol_fields.len) return error.BadProtocol;
                h.protocol = h.protocol orelse v;
                h.protocol_fields[h.protocol_count] = v;
                h.protocol_count += 1;
            }
        } else if (eq(name, "Sec-WebSocket-Extensions")) {
            if (response and !allow_deflate) return error.UnsupportedHeader;
            try once(&h.extensions, v);
        } else if (eq(name, "Content-Length")) try once(&h.length, v) else if (eq(name, "Transfer-Encoding")) return error.UnsupportedHeader;
    }
    if (!upgrade or !connection) return error.MissingUpgrade;
    if (h.length != null) return error.BadHeader;
    if (response and (h.key != null or h.version != null or h.host != null)) return error.BadHeader;
    if (!response and h.accept != null) return error.BadHeader;
    return h;
}

pub fn parseRequest(bytes: Bytes) !Request {
    const h = try parse(bytes, false, false);
    if (!mem.eql(u8, h.version orelse "", "13")) return error.BadVersion;
    const req = Request{ .path = h.path, .key = h.key orelse return error.BadKey, .host = h.host orelse return error.BadRequest, .offered = h.protocol, .offered_fields = h.protocol_fields, .offered_count = h.protocol_count, .origin = h.origin, .extensions = h.extensions };
    try req.check();
    return req;
}

test "RFC handshake and server preference" {
    const t = std.testing;
    const req = Request{ .host = "example.org", .path = "/chat", .key = "dGhlIHNhbXBsZSBub25jZQ==", .offered = "a, chat" };
    try t.expectEqualStrings("s3pPLMBiTxaQ9kYGzzhZRbK+xOo=", &acceptKey(req.key));
    var a: [512]u8 = undefined;
    var b: [512]u8 = undefined;
    const r = try parseRequest(try req.encode(&a));
    const res = try r.response(&b, r.select(&.{ "chat", "a" }));
    try t.expectEqualStrings("chat", (try req.verify(res)).?);
    try t.expectError(error.BadProtocol, r.response(&b, "Chat"));
    var other = req;
    other.key = "AAAAAAAAAAAAAAAAAAAAAA==";
    try t.expectError(error.BadAccept, other.verify(res));
    other.host = "bad\r\nOther: x";
    try t.expectError(error.BadRequest, other.encode(&a));
    try t.expectError(error.BadProtocol, protocols("test, test"));
}

test "reject malformed upgrade, extensions, body and ambiguous headers" {
    const t = std.testing;
    const base = "GET / HTTP/1.1\r\nHost: test\r\nUpgrade: websocket\r\nConnection: Upgrade\r\nSec-WebSocket-Key: dGhlIHNhbXBsZSBub25jZQ==\r\n";
    const full = base ++ "Sec-WebSocket-Version: 13\r\n";
    try t.expectError(error.BadVersion, parseRequest(base ++ "Sec-WebSocket-Version: 12\r\n\r\n"));
    try t.expectError(error.DuplicateHeader, parseRequest(full ++ "Host: other\r\n\r\n"));
    try t.expectError(error.BadHeader, parseRequest(full ++ "Content-Length: 1\r\n\r\n"));
    try t.expectError(error.IncompleteHeader, parseRequest(full));
    const req = try parseRequest(full ++ "\r\n");
    const response = "HTTP/1.1 101 Switching Protocols\r\nConnection: Upgrade\r\nUpgrade: websocket\r\nSec-WebSocket-Accept: s3pPLMBiTxaQ9kYGzzhZRbK+xOo=\r\n";
    try t.expectError(error.UnsupportedHeader, req.verify(response ++ "Sec-WebSocket-Extensions: x\r\n\r\n"));
    try t.expectError(error.BadProtocol, req.verify(response ++ "Sec-WebSocket-Protocol: bogus\r\n\r\n"));
}

test "ignore extension offers but reject unexpected extension responses and ambiguous bodies" {
    const t = std.testing;
    const base = "GET / HTTP/1.1\r\nHost: example.org\r\nUpgrade: websocket\r\nConnection: Upgrade\r\nSec-WebSocket-Key: dGhlIHNhbXBsZSBub25jZQ==\r\nSec-WebSocket-Version: 13\r\n";
    _ = try parseRequest(base ++ "Sec-WebSocket-Extensions: permessage-deflate\r\n\r\n");
    try t.expectError(error.BadHeader, parseRequest(base ++ "Content-Length: 0\r\n\r\n"));
    const req = try parseRequest(base ++ "\r\n");
    const response = "HTTP/1.1 101 Switching Protocols\r\nConnection: Upgrade\r\nUpgrade: websocket\r\nSec-WebSocket-Accept: s3pPLMBiTxaQ9kYGzzhZRbK+xOo=\r\n";
    try t.expectError(error.UnsupportedHeader, req.verify(response ++ "Sec-WebSocket-Extensions: permessage-deflate\r\n\r\n"));
    try t.expectError(error.BadHeader, req.verify(response ++ "Sec-WebSocket-Key: dGhlIHNhbXBsZSBub25jZQ==\r\n\r\n"));
}

test "accept repeated protocol offer fields and reject cross-field duplicates" {
    const base = "GET / HTTP/1.1\r\nHost: example.org\r\nUpgrade: websocket\r\nConnection: Upgrade\r\nSec-WebSocket-Key: dGhlIHNhbXBsZSBub25jZQ==\r\nSec-WebSocket-Version: 13\r\n";
    const req = try parseRequest(base ++ "Sec-WebSocket-Protocol: chat\r\nSec-WebSocket-Protocol: superchat, v2\r\n\r\n");
    try std.testing.expectEqualStrings("superchat", req.select(&.{ "superchat", "chat" }).?);
    var out: [512]u8 = undefined;
    const response = try req.response(&out, "superchat");
    try std.testing.expectEqualStrings("superchat", (try req.verify(response)).?);
    var encoded: [512]u8 = undefined;
    const encoded_request = try req.encode(&encoded);
    const round_trip = try parseRequest(encoded_request);
    try std.testing.expectEqualStrings("v2", round_trip.select(&.{"v2"}).?);
    try std.testing.expectError(error.BadProtocol, parseRequest(base ++ "Sec-WebSocket-Protocol: chat\r\nSec-WebSocket-Protocol: superchat, chat\r\n\r\n"));
    var conflicting = req;
    conflicting.offered = "bogus";
    try std.testing.expectError(error.BadProtocol, conflicting.encode(&encoded));
    conflicting = req;
    conflicting.offered_count = conflicting.offered_fields.len + 1;
    try std.testing.expectEqual(@as(?[]const u8, null), conflicting.select(&.{"chat"}));
    try std.testing.expectError(error.BadProtocol, conflicting.encode(&encoded));
}

test "negotiate bounded no-context per-message deflate" {
    var request_buffer: [1024]u8 = undefined;
    var response_buffer: [1024]u8 = undefined;
    const request = Request{
        .host = "example.org",
        .path = "/chat",
        .key = "dGhlIHNhbXBsZSBub25jZQ==",
        .extensions = "permessage-deflate; client_max_window_bits",
    };
    const encoded = try request.encode(&request_buffer);
    const parsed = try parseRequest(encoded);
    try std.testing.expect(PerMessageDeflate.validOffer(parsed.extensions.?));
    const response = try parsed.responseWithDeflate(&response_buffer, null);
    try std.testing.expect(std.mem.indexOf(u8, response, "Sec-WebSocket-Extensions: permessage-deflate") != null);
    _ = try request.verifyWithDeflate(response);

    var invalid = response_buffer;
    const invalid_response = try std.fmt.bufPrint(&invalid, "HTTP/1.1 101 Switching Protocols\r\nUpgrade: websocket\r\nConnection: Upgrade\r\nSec-WebSocket-Accept: {s}\r\nSec-WebSocket-Extensions: permessage-deflate; unknown\r\n\r\n", .{acceptKey(request.key)});
    try std.testing.expectError(error.BadExtension, request.verifyWithDeflate(invalid_response));
}
