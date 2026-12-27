//! Declares a system order that contradicts itself. Exits with 7 and a message that names both systems and their sets.
const enginex = @import("enginex");
const std = @import("std");
const ecs = enginex.ecs;

pub const panic = std.debug.FullPanic(failed);

fn failed(msg: []const u8, _: ?usize) noreturn {
    enginex.log.err("{s}\n", .{msg});
    std.process.exit(7);
}

// zlinter-disable-next-line no_empty_block - the check orders two systems that do nothing
fn first(_: *ecs.World) void {}
// zlinter-disable-next-line no_empty_block - the check orders two systems that do nothing
fn second(_: *ecs.World) void {}

pub fn main() !void {
    var w = try ecs.World.init(.{ .gpa = std.heap.page_allocator, .threads = 0, .link = null });
    defer w.deinit();
    w.addSystemIn(.update, .physics, "physics.step", first);
    w.addSystemIn(.update, .camera, "camera.follow", second);
    w.configureSet(.update, .camera, .{ .after = &.{.physics} });
    w.configureSet(.update, .physics, .{ .after = &.{.camera} });
}
