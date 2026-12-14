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
pub const handshake = @import("handshake.zig");
test {
    _ = handshake;
}
pub const Session = @import("session.zig").Session;
test {
    _ = @import("session.zig");
}
test {
    _ = @import("fuzz.zig");
}

pub const WriteQueue = @import("write_queue.zig").WriteQueue;
pub const Heartbeat = @import("heartbeat.zig").Heartbeat;
test {
    _ = @import("write_queue.zig");
    _ = @import("heartbeat.zig");
}

pub const Nonblocking = @import("nonblocking.zig").Nonblocking;
test {
    _ = @import("nonblocking.zig");
}

pub const Vectored = @import("vectored.zig").Vectored;
test {
    _ = @import("vectored.zig");
}

pub const Pool = @import("pool.zig").Pool;
pub const Pump = @import("transport.zig").Pump;
pub const compression = @import("compression.zig");
test {
    _ = @import("pool.zig");
    _ = @import("transport.zig");
    _ = compression;
}
