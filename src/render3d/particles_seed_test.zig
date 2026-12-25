//! An emitter's random stream comes from its `seed` and the id it has in its scene file, not from the other
//! entities of the world.
const std = @import("std");
const log = @import("../log.zig");
const ecs = @import("../ecs/ecs.zig");
const scene = @import("../scene/scene.zig");
const tr = @import("../transform.zig");
const comps = @import("components.zig");
const particles = @import("particles.zig");
const process = @import("../particles/process.zig");
const m3 = @import("../math3d.zig");

const alloc = std.testing.allocator;

const emitter =
    \\        .{
    \\            .id = 7,
    \\            .name = "burst",
    \\            .components = .{
    \\                .Transform3D = .{},
    \\                .GpuParticles3D = .{ .amount = 64, .lifetime = 3, .one_shot = true, .explosiveness = 1, .seed = 5, .process = .{ .spread_deg = 180, .initial_velocity_min = 1, .initial_velocity_max = 4 } },
    \\            },
    \\        },
    \\
;
const other =
    \\        .{
    \\            .id = 8,
    \\            .name = "twin",
    \\            .components = .{
    \\                .Transform3D = .{},
    \\                .GpuParticles3D = .{ .amount = 64, .lifetime = 3, .one_shot = true, .explosiveness = 1, .seed = 5, .process = .{ .spread_deg = 180, .initial_velocity_min = 1, .initial_velocity_max = 4 } },
    \\            },
    \\        },
    \\
;
const unrelated =
    \\        .{
    \\            .id = 1,
    \\            .name = "rock",
    \\            .components = .{ .Transform3D = .{ .pos = .{ 3, 0, 0 } } },
    \\        },
    \\        .{
    \\            .id = 2,
    \\            .name = "lamp",
    \\            .components = .{ .Transform3D = .{ .pos = .{ 0, 2, 0 } }, .PointLight3D = .{} },
    \\        },
    \\
;

var reg_storage: scene.Registry = undefined;
var reg_ready = false;

fn registry() *const scene.Registry {
    if (!reg_ready) {
        reg_storage = scene.Registry.init(scene.builtin_components);
        reg_ready = true;
    }
    return &reg_storage;
}

fn byName(w: *ecs.World, name: []const u8) ecs.Entity {
    var it = w.query(.{scene.Name}).chunks();
    while (it.next()) |ch| {
        for (ch.entities(), ch.slice(scene.Name)) |ent, n| if (std.mem.eql(u8, n.str, name)) return ent;
    }
    unreachable;
}

const Made = struct {
    w: ecs.World,
    prefabs: scene.Prefabs,
    loaded: scene.LoadResult,

    fn deinit(m: *Made) void {
        m.loaded.deinit();
        m.prefabs.deinit();
        m.w.deinit();
    }
};

fn load(made: *Made, entities: []const u8) !void {
    made.w = try ecs.World.init(alloc, .{ .threads = 0 });
    made.prefabs = scene.Prefabs.init(alloc, registry(), scene.Source.none);
    const text = try std.fmt.allocPrintSentinel(alloc, ".{{\n    .version = 1,\n    .entities = .{{\n{s}    }},\n}}\n", .{entities}, 0);
    defer alloc.free(text);
    var diag: scene.Diag = .{};
    made.loaded = scene.loadBytes(&made.w, &made.prefabs, "t.scene", text, .{ .diag = &diag }) catch |err| {
        log.err("{s}\n", .{diag.message()});
        return err;
    };
}

fn bytesOf(w: *ecs.World, name: []const u8) ![]u8 {
    const ent = byName(w, name);
    var p = w.get(comps.GpuParticles3D, ent).?.*;
    p.emitting = true;
    const g = w.get(tr.Transform3D, ent).?;
    const xf = process.xfOf(m3.Mat4.compose(g.pos, g.rot, g.scale));
    var st = try particles.replay(alloc, p, particles.saltOf(w, ent), xf, 20, 1.0 / 60.0, &.{});
    defer st.deinit(alloc);
    var out: std.ArrayList(u8) = .empty;
    errdefer out.deinit(alloc);
    for ([_][]const @TypeOf(st.a[0]){ st.a, st.b, st.c }) |plane| try out.appendSlice(alloc, std.mem.sliceAsBytes(plane));
    return out.toOwnedSlice(alloc);
}

test "particles: an emitter makes the same particles with an unrelated entity before it in the scene" {
    var alone: Made = undefined;
    try load(&alone, emitter);
    defer alone.deinit();
    var crowded: Made = undefined;
    try load(&crowded, unrelated ++ emitter);
    defer crowded.deinit();
    const a = try bytesOf(&alone.w, "burst");
    defer alloc.free(a);
    const b = try bytesOf(&crowded.w, "burst");
    defer alloc.free(b);
    try std.testing.expectEqualSlices(u8, a, b);
}

test "particles: two emitters with the same seed make different particles" {
    var both: Made = undefined;
    try load(&both, emitter ++ other);
    defer both.deinit();
    const a = try bytesOf(&both.w, "burst");
    defer alloc.free(a);
    const b = try bytesOf(&both.w, "twin");
    defer alloc.free(b);
    try std.testing.expect(!std.mem.eql(u8, a, b));
}

test "particles: emitters spawned at run time have streams of their own" {
    var w = try ecs.World.init(alloc, .{ .threads = 0 });
    defer w.deinit();
    const p: comps.GpuParticles3D = .{ .amount = 64, .lifetime = 3, .one_shot = true, .explosiveness = 1, .seed = 5 };
    const first = w.spawn(.{ tr.Transform3D{}, p });
    const second = w.spawn(.{ tr.Transform3D{}, p });
    try std.testing.expect(particles.saltOf(&w, first) != particles.saltOf(&w, second));
}
