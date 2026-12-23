const std = @import("std");
const e = @import("enginex");

const ecs = e.ecs;

pub fn byName(world: *ecs.World, name: []const u8) ?ecs.Entity {
    var it = world.query(.{e.scene.Name}).chunks();
    while (it.next()) |ch| {
        for (ch.entities(), ch.slice(e.scene.Name)) |ent, n| if (std.mem.eql(u8, n.str, name)) return ent;
    }
    return null;
}
