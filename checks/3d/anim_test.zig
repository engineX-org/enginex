const std = @import("std");
const e = @import("enginex");
const test_env = @import("test_env.zig");
const anim = @import("animation/anim.zig");
const animgraph = @import("animation/animgraph.zig");
const animlod = @import("animation/animlod.zig");
const attach = @import("animation/attach.zig");
const lodsync = @import("animation/lodsync.zig");

fn expectPass(code: u8) !void {
    try std.testing.expectEqual(@as(u8, 0), code);
}

test "anim: a door tween and a light timeline give events on their ticks and the same numbers with 0 and all workers" {
    const guard = try test_env.Guard.enter();
    defer guard.leave();
    try expectPass(anim.run(e.fileio.alloc));
}

test "anim: an animation graph on the hero's model keeps its states, weights, events and hashes across workers and a reload" {
    const guard = try test_env.Guard.enter();
    defer guard.leave();
    try expectPass(animgraph.run(e.fileio.alloc));
}

test "anim: the animation level of detail keeps palettes, no pop and the same hashes on a crowd" {
    const guard = try test_env.Guard.enter();
    defer guard.leave();
    try expectPass(animlod.run(e.fileio.alloc));
}

test "anim: a prop on a joint follows the skin with rate LOD, a budget, a pin and after a hidden period" {
    const guard = try test_env.Guard.enter();
    defer guard.leave();
    try expectPass(attach.run(e.fileio.alloc));
}

test "anim: a model loaded before LOD was turned on gets its levels, and loses them when it is turned off" {
    const guard = try test_env.Guard.enter();
    defer guard.leave();
    try expectPass(lodsync.run(e.fileio.alloc));
}
