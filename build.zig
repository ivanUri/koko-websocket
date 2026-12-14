const std = @import("std");
pub fn build(b: *std.Build) void {
    const target = b.standardTargetOptions(.{});
    const optimize = b.standardOptimizeOption(.{});
    const module = b.addModule("websocket", .{ .root_source_file = b.path("src/root.zig"), .target = target, .optimize = optimize });
    const tests = b.addTest(.{ .root_module = module, .use_llvm = b.option(bool, "llvm", "Use LLVM for coverage instrumentation") });
    const run_tests = b.addRunArtifact(tests);
    const step = b.step("test", "Run WebSocket protocol and session tests");
    step.dependOn(&run_tests.step);
}
