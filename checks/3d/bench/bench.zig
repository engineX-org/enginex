const common = @import("../common.zig");
const e = @import("enginex");
const std = @import("std");

const ecs = e.ecs;
const render3d = e.render3d;

const no_value: void = {};

pub fn is(run: []const u8, name: []const u8) bool {
    return std.mem.eql(u8, run, name);
}

pub fn environment(world: *ecs.World) ?*render3d.Environment {
    const ent = common.byName(world, "environment") orelse return null;
    return world.get(render3d.Environment, ent);
}

pub fn Staged(comptime stage: e.gfx.Stage, H: type) type {
    return struct {
        run: []const u8 = "",
        state: if (@hasDecl(H, "State")) H.State else void = if (@hasDecl(H, "State")) .{} else no_value,

        pub fn start(self: *@This(), run: []const u8, _: ?[]const u8) void {
            self.run = run;
        }

        pub fn step(self: *@This(), world: *ecs.World, frames: u32, _: u32) ?u8 {
            const gx = e.gfx.Gfx.of(world).?;
            if (frames == 1) {
                if (std.mem.startsWith(u8, self.run, "off")) gx.setStage(.{ .s = stage, .on = false }) catch |err| {
                    e.log.err("checks3d: {s} cannot be switched off: {s}\n", .{ @tagName(stage), @errorName(err) });
                    return 1;
                };
                if (@hasDecl(H, "tune")) if (@hasDecl(H, "State")) H.tune(&self.state, self.run, world) else H.tune(self.run, world);
            }
            if (@hasDecl(H, "frame")) if (@hasDecl(H, "State")) H.frame(&self.state, self.run, world, frames) else H.frame(self.run, world, frames);
            return null;
        }
    };
}
