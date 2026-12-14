//! Transport-independent RFC 6455 frame codec.
//! Frames borrow input memory; no network I/O or hidden allocations.
const std = @import("std");

pub const Opcode = enum(u4) {
    continuation = 0,
    text = 1,
    binary = 2,
    close = 8,
    ping = 9,
    pong = 10,

    pub fn isControl(self: Opcode) bool {
        return @backingInt(self) >= 8;
    }
};

/// Identity of the peer that SENT a received frame.
pub const Peer = enum { client, server };

pub const ParseError = error{
    ReservedBitsSet,
    InvalidOpcode,
    WrongMasking,
    FragmentedControlFrame,
    ControlPayloadTooLong,
    NonCanonicalLength,
    InvalidLength,
    PayloadTooLarge,
};

pub const EncodeError = error{
    BufferTooSmall,
    FragmentedControlFrame,
    ControlPayloadTooLong,
    PayloadTooLarge,
    InvalidLength,
};

pub const Frame = struct {
    fin: bool,
    opcode: Opcode,
    /// RSV1 is the per-message extension bit. It is only accepted when the
    /// caller explicitly enables an extension-aware parser.
    rsv1: bool = false,
    /// Raw wire bytes, potentially still masked. Borrowed from parse() input.
    payload: []const u8,
    mask_key: ?[4]u8,
    bytes_consumed: usize,

    pub fn copyPayload(self: Frame, out: []u8) EncodeError![]u8 {
        if (out.len < self.payload.len) return error.BufferTooSmall;
        const dst = out[0..self.payload.len];
        if (self.mask_key) |key| mask(dst, self.payload, key, 0) else @memmove(dst, self.payload);
        return out[0..self.payload.len];
    }
};

fn opcodeFromByte(value: u8) ParseError!Opcode {
    return switch (value) {
        0 => .continuation,
        1 => .text,
        2 => .binary,
        8 => .close,
        9 => .ping,
        10 => .pong,
        else => error.InvalidOpcode,
    };
}

/// Parses one frame. Returns null for an incomplete frame.
/// Caller must retain input bytes and enforce bounded read buffers.
pub fn parse(input: []const u8, peer: Peer, max_payload_bytes: usize) ParseError!?Frame {
    return parseWithRsv1(input, peer, max_payload_bytes, false);
}

/// Parses one frame while optionally allowing RSV1 for a negotiated
/// per-message extension. RSV1 is still rejected on continuation/control
/// frames by `parseHeaderWithRsv1`.
pub fn parseWithRsv1(input: []const u8, peer: Peer, max_payload_bytes: usize, allow_rsv1: bool) ParseError!?Frame {
    const h = (try parseHeaderWithRsv1(input, peer, max_payload_bytes, allow_rsv1)) orelse return null;
    if (h.len > input.len - h.size) return null;
    return .{
        .fin = h.fin,
        .opcode = h.opcode,
        .rsv1 = h.rsv1,
        .mask_key = h.key,
        .payload = input[h.size..][0..h.len],
        .bytes_consumed = h.size + h.len,
    };
}

pub const Header = struct {
    fin: bool,
    opcode: Opcode,
    rsv1: bool,
    key: ?[4]u8,
    size: usize,
    len: usize,
};

/// Checks lengths and masking without waiting for the payload.
pub fn parseHeader(input: []const u8, peer: Peer, max_payload_bytes: usize) ParseError!?Header {
    return parseHeaderWithRsv1(input, peer, max_payload_bytes, false);
}

pub fn parseHeaderWithRsv1(input: []const u8, peer: Peer, max_payload_bytes: usize, allow_rsv1: bool) ParseError!?Header {
    if (input.len < 2) return null;
    const a = input[0];
    const b = input[1];
    const rsv1 = (a & 0x40) != 0;
    if ((a & 0x30) != 0 or (rsv1 and !allow_rsv1)) return error.ReservedBitsSet;

    const fin = (a & 0x80) != 0;
    const op = try opcodeFromByte(a & 0x0f);
    if (rsv1 and (op.isControl() or op == .continuation)) return error.ReservedBitsSet;
    const masked = (b & 0x80) != 0;
    if (masked != (peer == .client)) return error.WrongMasking;
    if (op.isControl() and !fin) return error.FragmentedControlFrame;

    var at: usize = 2;
    const marker = b & 0x7f;
    var len: u64 = marker;
    if (marker == 126) {
        if (input.len < at + 2) return null;
        len = (@as(u64, input[at]) << 8) | @as(u64, input[at + 1]);
        at += 2;
        if (len < 126) return error.NonCanonicalLength;
    } else if (marker == 127) {
        if (input.len < at + 8) return null;
        if ((input[at] & 0x80) != 0) return error.InvalidLength;
        len = 0;
        for (input[at .. at + 8]) |byte| {
            len = (len << 8) | @as(u64, byte);
        }
        at += 8;
        if (len <= 65535) return error.NonCanonicalLength;
    }
    if (op.isControl() and len > 125) return error.ControlPayloadTooLong;
    if (len > @as(u64, @intCast(max_payload_bytes))) return error.PayloadTooLarge;

    var key: ?[4]u8 = null;
    if (masked) {
        if (input.len < at + 4) return null;
        key = .{ input[at], input[at + 1], input[at + 2], input[at + 3] };
        at += 4;
    }
    return .{ .fin = fin, .opcode = op, .rsv1 = rsv1, .key = key, .size = at, .len = @intCast(len) };
}

/// Computes encoded frame size; includes variable header and optional mask key.
pub fn encodedSize(payload_len: usize, masked: bool) EncodeError!usize {
    const extra: usize = if (payload_len <= 125) 0 else if (payload_len <= 65535) 2 else 8;
    const key_len: usize = if (masked) 4 else 0;
    const header_len = 2 + extra + key_len;
    return std.math.add(usize, header_len, payload_len) catch return error.PayloadTooLarge;
}

/// Writes one wire frame. Output and payload must not overlap.
/// Client callers must supply a fresh, CSPRNG-generated 4-byte mask key.
/// Server callers must use null. Entropy generation is caller responsibility.
pub fn encodeHeader(output: []u8, opcode: Opcode, fin: bool, payload_len: usize, mask_key: ?[4]u8) EncodeError!usize {
    return encodeHeaderWithRsv1(output, opcode, fin, payload_len, mask_key, false);
}

pub fn encodeHeaderWithRsv1(output: []u8, opcode: Opcode, fin: bool, payload_len: usize, mask_key: ?[4]u8, rsv1: bool) EncodeError!usize {
    if (opcode.isControl() and !fin) return error.FragmentedControlFrame;
    if (rsv1 and (opcode.isControl() or opcode == .continuation)) return error.FragmentedControlFrame;
    if (opcode.isControl() and payload_len > 125) return error.ControlPayloadTooLong;
    // RFC 6455 reserves the most-significant bit of the 64-bit extended
    // length. Reject values that cannot be represented on the wire.
    if (@as(u64, @intCast(payload_len)) > 0x7fff_ffff_ffff_ffff) return error.InvalidLength;
    const size = try encodedSize(payload_len, mask_key != null);
    if (output.len < size - payload_len) return error.BufferTooSmall;
    output[0] = @as(u8, @backingInt(opcode)) | (if (fin) @as(u8, 0x80) else @as(u8, 0)) |
        (if (rsv1) @as(u8, 0x40) else @as(u8, 0));

    const mask_flag: u8 = if (mask_key != null) 0x80 else 0;
    var at: usize = 2;
    if (payload_len <= 125) {
        output[1] = mask_flag | @as(u8, @intCast(payload_len));
    } else if (payload_len <= 65535) {
        output[1] = mask_flag | 126;
        output[2] = @intCast((payload_len >> 8) & 0xff);
        output[3] = @intCast(payload_len & 0xff);
        at += 2;
    } else {
        output[1] = mask_flag | 127;
        const n: u64 = @intCast(payload_len);
        for (0..8) |i| {
            const shift: u6 = @intCast((7 - i) * 8);
            output[2 + i] = @intCast((n >> shift) & 0xff);
        }
        at += 8;
    }
    if (mask_key) |key| {
        for (key) |byte| {
            output[at] = byte;
            at += 1;
        }
    }
    return at;
}

/// Writes one complete frame using the shared header encoder.
pub fn encode(output: []u8, opcode: Opcode, fin: bool, payload: []const u8, mask_key: ?[4]u8) EncodeError!usize {
    return encodeWithRsv1(output, opcode, fin, payload, mask_key, false);
}

pub fn encodeWithRsv1(output: []u8, opcode: Opcode, fin: bool, payload: []const u8, mask_key: ?[4]u8, rsv1: bool) EncodeError!usize {
    const size = try encodedSize(payload.len, mask_key != null);
    if (output.len < size) return error.BufferTooSmall;
    const at = try encodeHeaderWithRsv1(output, opcode, fin, payload.len, mask_key, rsv1);
    if (mask_key) |key| mask(output[at..size], payload, key, 0) else @memcpy(output[at..size], payload);
    return size;
}

test "unmasked server frame and trailing frame" {
    const bytes = "\x81\x05hello\x89\x00";
    const parsed = (try parse(bytes, .server, 32)).?;
    try std.testing.expectEqual(Opcode.text, parsed.opcode);
    try std.testing.expectEqual(@as(usize, 7), parsed.bytes_consumed);
    try std.testing.expectEqualStrings("hello", parsed.payload);
    try std.testing.expectEqual(Opcode.ping, (try parse(bytes[7..], .server, 32)).?.opcode);
}

test "RFC 6455 masked Hello vector" {
    const wire = "\x81\x85\x37\xfa\x21\x3d\x7f\x9f\x4d\x51\x58";
    const decoded = (try parse(wire, .client, 1024)).?;
    var buffer: [5]u8 = undefined;
    try std.testing.expectEqualStrings("Hello", try decoded.copyPayload(&buffer));
    var encoded: [32]u8 = undefined;
    const n = try encode(&encoded, .text, true, "Hello", .{ 0x37, 0xfa, 0x21, 0x3d });
    try std.testing.expectEqualSlices(u8, wire, encoded[0..n]);
}

test "incomplete and malformed frames" {
    try std.testing.expect((try parse("\x81", .server, 16)) == null);
    try std.testing.expectError(error.WrongMasking, parse("\x81\x00", .client, 16));
    try std.testing.expectError(error.ReservedBitsSet, parse("\xc1\x00", .server, 16));
    try std.testing.expectError(error.InvalidOpcode, parse("\x83\x00", .server, 16));
    try std.testing.expectError(error.FragmentedControlFrame, parse("\x09\x00", .server, 16));
    try std.testing.expectError(error.NonCanonicalLength, parse("\x81\x7e\x00\x7d", .server, 1024));
    try std.testing.expectError(error.InvalidLength, parse("\x82\x7f\x80\x00\x00\x00\x00\x00\x00\x00", .server, 1024));
    try std.testing.expectError(error.PayloadTooLarge, parse("\x82\x7e\x01\x00", .server, 16));
    try std.testing.expectError(error.ControlPayloadTooLong, parse("\x89\x7e\x00\x7e", .server, 1024));
}

test "encoder rejects a 64-bit length with the reserved high bit" {
    var header: [14]u8 = undefined;
    try std.testing.expectError(error.InvalidLength, encodeHeader(&header, .binary, true, 0x8000_0000_0000_0000, null));
}

test "126-byte payload extended size" {
    const bytes: [126]u8 = @splat(0xa5);
    var wire: [256]u8 = undefined;
    const n = try encode(&wire, .binary, true, &bytes, null);
    const decoded = (try parse(wire[0..n], .server, 126)).?;
    try std.testing.expectEqualSlices(u8, &bytes, decoded.payload);
}

/// Equal-length buffers may be identical or disjoint. Offset is within the frame.
pub fn mask(dst: []u8, src: []const u8, key: [4]u8, offset: usize) void {
    std.debug.assert(dst.len == src.len);
    if (dst.len == 0) return;
    // Preserve source bytes for partially overlapping windows. The fast path
    // below remains available for disjoint buffers and in-place unmasking.
    const dst_addr = @intFromPtr(dst.ptr);
    const src_addr = @intFromPtr(src.ptr);
    if (dst_addr > src_addr and dst_addr - src_addr < src.len) {
        var backwards = src.len;
        while (backwards != 0) {
            backwards -= 1;
            dst[backwards] = src[backwards] ^ key[(offset +% backwards) & 3];
        }
        return;
    }
    if (src_addr > dst_addr and src_addr - dst_addr < dst.len) {
        for (src, 0..) |byte, i| dst[i] = byte ^ key[(offset +% i) & 3];
        return;
    }
    var i: usize = 0;
    if (src.len >= 16) {
        var pattern: [16]u8 = undefined;
        inline for (0..16) |j| pattern[j] = key[(offset +% j) & 3];
        const k: @Vector(16, u8) = pattern;
        while (src.len - i >= 16) : (i += 16) {
            const v: @Vector(16, u8) = src[i..][0..16].*;
            dst[i..][0..16].* = v ^ k;
        }
    }
    while (i < src.len) : (i += 1) dst[i] = src[i] ^ key[(offset +% i) & 3];
}

test "mask matches scalar for all phases, tails and in-place unmask" {
    const key = [4]u8{ 1, 17, 78, 254 };
    var data: [131]u8 = undefined;
    for (&data, 0..) |*b, i| b.* = @intCast(i);
    var out: [131]u8 = undefined;
    for (0..4) |phase| for (0..131) |n| {
        mask(out[1..][0..n], data[0..n], key, phase);
        for (0..n) |i| try std.testing.expectEqual(data[i] ^ key[(phase + i) & 3], out[1 + i]);
        mask(out[1..][0..n], out[1..][0..n], key, phase);
        try std.testing.expectEqualSlices(u8, data[0..n], out[1..][0..n]);
    };
}

test "mask preserves partially overlapping source and destination" {
    const key = [4]u8{ 1, 17, 78, 254 };
    var data: [32]u8 = undefined;
    for (&data, 0..) |*byte, i| byte.* = @intCast(i);
    var expected: [8]u8 = undefined;
    for (0..expected.len) |i| expected[i] = data[i] ^ key[i & 3];
    mask(data[4..12], data[0..8], key, 0);
    try std.testing.expectEqualSlices(u8, &expected, data[4..12]);
    for (&data, 0..) |*byte, i| byte.* = @intCast(i);
    for (0..expected.len) |i| expected[i] = data[4 + i] ^ key[i & 3];
    mask(data[0..8], data[4..12], key, 0);
    try std.testing.expectEqualSlices(u8, &expected, data[0..8]);
}
