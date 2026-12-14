//! Koko WebSocket — transport-independent wire codec.
pub const frame = @import("frame.zig");
pub const Frame = frame.Frame;
pub const Peer = frame.Peer;
pub const Opcode = frame.Opcode;
test {
    _ = @import("frame.zig");
}

pub const Connection = @import("connection.zig").Connection;
pub const Event = @import("connection.zig").Event;
test {
    _ = @import("connection.zig");
}
