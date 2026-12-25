//! Declares a system order that contradicts itself. Exits with 7 and a message that names both systems and their sets.
const std = @import("std");
const enginex = @import("enginex");
const ecs = enginex.ecs;

pub const panic = std.debug.FullPanic(failed);

fn failed(msg: []const u8, _: ?usize) noreturn {
    enginex.log.err("{s}\n", .{msg});
    std.process.exit(7);
}

fn first(_: *ecs.World) void {}
fn second(_: *ecs.World) void {}

pub fn main() !void {
    var w = try ecs.World.init(std.heap.page_allocator, .{ .threads = 0 });
    defer w.deinit();
    w.addSystemIn(.update, .physics, "physics.step", first);
    w.addSystemIn(.update, .camera, "camera.follow", second);
    w.configureSet(.update, .camera, .{ .after = &.{.physics} });
    w.configureSet(.update, .physics, .{ .after = &.{.camera} });
}
