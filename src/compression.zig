//! Stateless per-message DEFLATE primitives for RFC 7692.
//!
//! The caller owns all buffers. Each invocation starts a fresh DEFLATE stream,
//! which deliberately implements the no-context-takeover profile. The framing
//! and extension negotiation layers decide when the returned bytes are carried
//! with RSV1.
const std = @import("std");

pub const Error = error{
    BufferTooSmall,
    InvalidData,
};

pub const workspace_size = std.compress.flate.max_window_len;

/// Compress one complete message into a raw DEFLATE stream.
/// `workspace` must be at least `workspace_size` bytes.
pub fn compress(input: []const u8, output: []u8, workspace: []u8) Error![]const u8 {
    if (workspace.len < workspace_size or output.len <= 8) return error.BufferTooSmall;
    var writer = std.Io.Writer.fixed(output);
    var compressor = std.compress.flate.Compress.Huffman.init(
        &writer,
        workspace[0..workspace_size],
        .raw,
    ) catch return error.BufferTooSmall;
    compressor.writer.writeAll(input) catch return error.BufferTooSmall;
    compressor.finish() catch return error.BufferTooSmall;
    return writer.buffered();
}

/// Decompress one complete RFC 7692 message. The four-byte DEFLATE tail is
/// supplied through `input_scratch` so this routine performs no allocation.
/// `output` bounds expansion and `workspace` is the inflater history buffer.
pub fn decompress(
    input: []const u8,
    output: []u8,
    input_scratch: []u8,
    workspace: []u8,
) Error![]const u8 {
    if (workspace.len < workspace_size or input_scratch.len < input.len + 4)
        return error.BufferTooSmall;
    @memmove(input_scratch[0..input.len], input);
    @memcpy(input_scratch[input.len..][0..4], &[_]u8{ 0, 0, 0xff, 0xff });

    var reader = std.Io.Reader.fixed(input_scratch[0 .. input.len + 4]);
    var inflater = std.compress.flate.Decompress.init(
        &reader,
        .raw,
        workspace[0..workspace_size],
    );
    var writer = std.Io.Writer.fixed(output);
    const n = inflater.reader.streamRemaining(&writer) catch return error.InvalidData;
    return writer.buffered()[0..n];
}

test "RFC 7692 raw DEFLATE round trip" {
    var compressed: [256]u8 = undefined;
    var input_scratch: [260]u8 = undefined;
    var workspace: [workspace_size]u8 = undefined;
    var decoded: [128]u8 = undefined;
    const message = "Hello from koko-websocket";
    const encoded = try compress(message, &compressed, &workspace);
    const round_trip = try decompress(encoded, &decoded, &input_scratch, &workspace);
    try std.testing.expectEqualStrings(message, round_trip);
}

test "compression is bounded by caller buffers" {
    var workspace: [workspace_size]u8 = undefined;
    var compressed: [2]u8 = undefined;
    try std.testing.expectError(error.BufferTooSmall, compress("message", &compressed, &workspace));
    var input_scratch: [4]u8 = undefined;
    var decoded: [2]u8 = undefined;
    try std.testing.expectError(error.BufferTooSmall, decompress("\x00", &decoded, &input_scratch, &workspace));
}
