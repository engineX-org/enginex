const anim = @import("anim.zig");
const curve = @import("curve.zig");
const ecs = @import("../ecs/ecs.zig");
const log = @import("../log.zig");
const m = @import("../math.zig");
const m3 = @import("../math3d.zig");
const scene = @import("../scene/scene.zig");
const StateHash = @import("../det/statehash.zig").StateHash;
const std = @import("std");
const tr = @import("../transform.zig");
const value = @import("value.zig");

const alloc = std.testing.allocator;
const Entity = ecs.Entity;
const Vec2 = m.Vec2;
const Vec3 = m3.Vec3;
const Quat = m3.Quat;
const Color = m.Color;

const dt: f32 = 1.0 / 60.0;
const AnimEvents = ecs.Events(anim.Event);

const Inner = struct { a: f32 = 0 };

const Rig = struct {
    f: f32 = 0,
    n: i32 = 0,
    small: u8 = 0,
    flag: bool = false,
    p2: Vec2 = .{},
    p3: Vec3 = .{},
    rot: Quat = .{},
    rot_deg: Vec3 = .{},
    tint: Color = .white,
    nest: Inner = .{},
    label: []const u8 = "",
    weights: [4]f32 = @splat(0),

    pub const scene_runtime = .{"rot"};
};

fn registry() scene.Registry {
    return scene.Registry.init(.{ Rig, tr.ChildOf } ++ anim.components);
}

const all_timeline =
    \\.{
    \\    .version = 1,
    \\    .duration = 1,
    \\    .tracks = .{
    \\        .{ .component = "Rig", .field = "f", .keys = .{
    \\            .{ .t = 0, .value = .{ .float = 0 } },
    \\            .{ .t = 0.5, .value = .{ .float = 4 }, .curve = .{ .ease = .in_quad } },
    \\            .{ .t = 1, .value = .{ .float = 10 } },
    \\        } },
    \\        .{ .component = "Rig", .field = "n", .keys = .{
    \\            .{ .t = 0, .value = .{ .int = 0 } },
    \\            .{ .t = 1, .value = .{ .int = 100 } },
    \\        } },
    \\        .{ .component = "Rig", .field = "small", .keys = .{
    \\            .{ .t = 0, .value = .{ .int = 1 }, .curve = .step },
    \\            .{ .t = 0.5, .value = .{ .int = 200 }, .curve = .step },
    \\            .{ .t = 1, .value = .{ .int = 3 } },
    \\        } },
    \\        .{ .component = "Rig", .field = "flag", .keys = .{
    \\            .{ .t = 0, .value = .{ .bool = false } },
    \\            .{ .t = 0.5, .value = .{ .bool = true } },
    \\            .{ .t = 1, .value = .{ .bool = false } },
    \\        } },
    \\        .{ .component = "Rig", .field = "p2", .keys = .{
    \\            .{ .t = 0, .value = .{ .vec2 = .{ 0, 0 } }, .curve = .{ .ease = .out_back } },
    \\            .{ .t = 1, .value = .{ .vec2 = .{ 4, 8 } } },
    \\        } },
    \\        .{ .component = "Rig", .field = "p3", .keys = .{
    \\            .{ .t = 0, .value = .{ .vec3 = .{ 0, 0, 0 } }, .curve = .{ .bezier = .{ 0.42, 0, 0.58, 1 } } },
    \\            .{ .t = 1, .value = .{ .vec3 = .{ 1, 2, 3 } } },
    \\        } },
    \\        .{ .component = "Rig", .field = "rot", .keys = .{
    \\            .{ .t = 0, .value = .{ .quat_deg = .{ 0, 0, 0 } } },
    \\            .{ .t = 1, .value = .{ .quat_deg = .{ 0, 90, 0 } } },
    \\        } },
    \\        .{ .component = "Rig", .field = "tint", .keys = .{
    \\            .{ .t = 0, .value = .{ .color = .{ 1, 0, 0, 1 } } },
    \\            .{ .t = 1, .value = .{ .color = .{ 0, 0.5, 1, 0.25 } } },
    \\        } },
    \\        .{ .component = "Rig", .field = "nest.a", .keys = .{
    \\            .{ .t = 0, .value = .{ .float = 1 } },
    \\            .{ .t = 1, .value = .{ .int = 5 } },
    \\        } },
    \\        .{ .component = "Rig", .field = "p3.y", .keys = .{
    \\            .{ .t = 0, .value = .{ .float = 7 } },
    \\            .{ .t = 1, .value = .{ .float = 9 } },
    \\        } },
    \\        .{ .component = "Rig", .field = "weights.1", .keys = .{
    \\            .{ .t = 0, .value = .{ .float = 0 } },
    \\            .{ .t = 1, .value = .{ .float = 4 } },
    \\        } },
    \\    },
    \\    .events = .{
    \\        .{ .t = 0, .name = "start" },
    \\        .{ .t = 0.25, .name = "quarter" },
    \\        .{ .t = 0.5, .name = "half" },
    \\        .{ .t = 0.5, .name = "half2" },
    \\        .{ .t = 1, .name = "end" },
    \\    },
    \\}
    \\
;

const bad_kind_timeline =
    \\.{ .version = 1, .tracks = .{ .{ .component = "Rig", .field = "f", .keys = .{
    \\    .{ .t = 0, .value = .{ .float = 0 } },
    \\    .{ .t = 1, .value = .{ .vec2 = .{ 1, 1 } } },
    \\} } } }
;

const bad_field_timeline =
    \\.{ .version = 1, .tracks = .{ .{ .component = "Rig", .field = "speed", .keys = .{
    \\    .{ .t = 0, .value = .{ .float = 0 } },
    \\} } } }
;

const bad_order_timeline =
    \\.{ .version = 1, .tracks = .{ .{ .component = "Rig", .field = "f", .keys = .{
    \\    .{ .t = 1, .value = .{ .float = 0 } },
    \\    .{ .t = 0.5, .value = .{ .float = 1 } },
    \\} } } }
;

const tree_timeline =
    \\.{ .version = 1, .duration = 1, .tracks = .{
    \\    .{ .component = "Rig", .field = "f", .keys = .{ .{ .t = 0, .value = .{ .float = 0 } }, .{ .t = 1, .value = .{ .float = 10 } } } },
    \\    .{ .component = "Rig", .field = "f", .path = "Door", .keys = .{ .{ .t = 0, .value = .{ .float = 0 } }, .{ .t = 1, .value = .{ .float = 20 } } } },
    \\    .{ .component = "Rig", .field = "p2", .path = "Door/Hinge", .keys = .{ .{ .t = 0, .value = .{ .vec2 = .{ 0, 0 } } }, .{ .t = 1, .value = .{ .vec2 = .{ 30, 40 } } } } },
    \\    .{ .component = "Rig", .field = "n", .path = "Door/Hinge", .keys = .{ .{ .t = 0, .value = .{ .int = 0 } }, .{ .t = 1, .value = .{ .int = 7 } } } },
    \\} }
;

const missing_child_timeline =
    \\.{ .version = 1, .tracks = .{
    \\    .{ .component = "Rig", .field = "f", .keys = .{ .{ .t = 0, .value = .{ .float = 0 } } } },
    \\    .{ .component = "Rig", .field = "f", .path = "Door/Lamp", .keys = .{ .{ .t = 0, .value = .{ .float = 1 } } } },
    \\} }
;

const director_timeline =
    \\.{ .version = 1, .tracks = .{
    \\    .{ .component = "Rig", .field = "f", .path = "#Lamp", .keys = .{ .{ .t = 0, .value = .{ .float = 0 } }, .{ .t = 1, .value = .{ .float = 3 } } } },
    \\    .{ .component = "Rig", .field = "n", .path = "#Lamp/Bulb", .keys = .{ .{ .t = 0, .value = .{ .int = 0 } }, .{ .t = 1, .value = .{ .int = 2 } } } },
    \\} }
;

const director_missing_timeline =
    \\.{ .version = 1, .tracks = .{
    \\    .{ .component = "Rig", .field = "f", .path = "#Nope", .keys = .{ .{ .t = 0, .value = .{ .float = 1 } } } },
    \\} }
;

const lamp_timeline =
    \\.{ .version = 1, .tracks = .{
    \\    .{ .component = "Rig", .field = "f", .path = "#Lamp", .keys = .{ .{ .t = 0, .value = .{ .float = 0 } }, .{ .t = 1, .value = .{ .float = 5 } } } },
    \\    .{ .component = "Rig", .field = "n", .path = "#Lamp/Bulb", .keys = .{ .{ .t = 0, .value = .{ .int = 0 } }, .{ .t = 1, .value = .{ .int = 9 } } } },
    \\    .{ .component = "Rig", .field = "p2", .keys = .{ .{ .t = 0, .value = .{ .vec2 = .{ 0, 0 } } }, .{ .t = 1, .value = .{ .vec2 = .{ 1, 2 } } } } },
    \\} }
;

const lamp_missing_timeline =
    \\.{ .version = 1, .tracks = .{
    \\    .{ .component = "Rig", .field = "f", .path = "#Hall", .keys = .{ .{ .t = 0, .value = .{ .float = 1 } } } },
    \\} }
;

const door_prefab =
    \\.{
    \\    .version = 1,
    \\    .entities = .{
    \\        .{ .local = 1, .name = "Door", .components = .{ .Rig = .{}, .TimelinePlayer = .{ .asset = "anim/lamp.timeline" } } },
    \\        .{ .local = 2, .name = "Lamp", .components = .{ .Rig = .{}, .ChildOf = .{ .parent = 1 } } },
    \\        .{ .local = 3, .name = "Bulb", .components = .{ .Rig = .{}, .ChildOf = .{ .parent = 2 } } },
    \\    },
    \\}
    \\
;

fn gateTimeline(comptime to: []const u8) [:0]const u8 {
    const t = ".{ .version = 1, .tracks = .{ .{ .component = \"Rig\", .field = \"f\", .path = \"#Gate\", .keys = .{ .{ .t = 0, .value = .{ .float = 0 } }, .{ .t = 1, .value = .{ .float = " ++ to ++ " } } } } } }" ++ "\x00";
    return t[0 .. t.len - 1 :0];
}

fn gateScene(comptime timeline: []const u8, comptime gates: u32) [:0]const u8 {
    comptime var text: []const u8 = ".{ .version = 1, .entities = .{\n";
    inline for (0..gates) |i| text = text ++ std.fmt.comptimePrint("    .{{ .id = {d}, .name = \"Gate\", .components = .{{ .Rig = .{{}} }} }},\n", .{i + 1});
    text = text ++ std.fmt.comptimePrint("    .{{ .id = {d}, .name = \"director\", .components = .{{ .Rig = .{{}}, .TimelinePlayer = .{{ .asset = \"{s}\" }} }} }},\n}} }}\n", .{ gates + 1, timeline });
    const t = text ++ "\x00";
    return t[0 .. t.len - 1 :0];
}

const files = [_]scene.EmbeddedFile{
    .{ .path = "anim/gate_a.timeline", .bytes = gateTimeline("4") },
    .{ .path = "anim/gate_b.timeline", .bytes = gateTimeline("8") },
    .{ .path = "scenes/a.scene", .bytes = gateScene("anim/gate_a.timeline", 1) },
    .{ .path = "scenes/b.scene", .bytes = gateScene("anim/gate_b.timeline", 1) },
    .{ .path = "scenes/twice.scene", .bytes = gateScene("anim/gate_a.timeline", 2) },
    .{ .path = "anim/all.timeline", .bytes = all_timeline },
    .{ .path = "anim/bad_kind.timeline", .bytes = bad_kind_timeline },
    .{ .path = "anim/bad_field.timeline", .bytes = bad_field_timeline },
    .{ .path = "anim/bad_order.timeline", .bytes = bad_order_timeline },
    .{ .path = "anim/tree.timeline", .bytes = tree_timeline },
    .{ .path = "anim/missing_child.timeline", .bytes = missing_child_timeline },
    .{ .path = "anim/director.timeline", .bytes = director_timeline },
    .{ .path = "anim/director_missing.timeline", .bytes = director_missing_timeline },
    .{ .path = "anim/lamp.timeline", .bytes = lamp_timeline },
    .{ .path = "anim/lamp_missing.timeline", .bytes = lamp_missing_timeline },
    .{ .path = "prefabs/door.scene", .bytes = door_prefab },
};
const embedded: scene.EmbeddedSource = .{ .files = &files };

const rig_only =
    \\.{
    \\    .version = 1,
    \\    .entities = .{
    \\        .{ .id = 1, .components = .{ .Rig = .{} } },
    \\    },
    \\}
    \\
;

const rig_looping =
    \\.{
    \\    .version = 1,
    \\    .entities = .{
    \\        .{
    \\            .id = 1,
    \\            .name = "rig",
    \\            .components = .{
    \\                .Rig = .{},
    \\                .TimelinePlayer = .{ .asset = "anim/all.timeline", .loop = true },
    \\            },
    \\        },
    \\    },
    \\}
    \\
;

const rig_once =
    \\.{
    \\    .version = 1,
    \\    .entities = .{
    \\        .{
    \\            .id = 1,
    \\            .components = .{
    \\                .Rig = .{},
    \\                .TimelinePlayer = .{ .asset = "anim/all.timeline" },
    \\            },
    \\        },
    \\    },
    \\}
    \\
;

const Fx = struct {
    world: ecs.World,
    reg: scene.Registry,
    prefabs: scene.Prefabs,
    loaded: ?scene.LoadResult = null,
    tick: u32 = 0,
    gpa: std.mem.Allocator,
    cursor: AnimEvents.Cursor = .{},
    last: []const anim.Event = &.{},

    fn create(o: struct { gpa: std.mem.Allocator, text: ?[:0]const u8, pad: usize = 0 }) !*Fx {
        const f = try o.gpa.create(Fx);
        errdefer o.gpa.destroy(f);
        f.reg = registry();
        f.* = .{ .gpa = o.gpa, .reg = f.reg, .world = try ecs.World.init(.{ .gpa = alloc, .threads = 0, .link = null }), .prefabs = scene.Prefabs.init(.{ .gpa = alloc, .reg = &f.reg, .source = embedded.source() }) };
        anim.install(&f.world, .{ .registry = &f.reg, .source = embedded.source() });
        for (0..o.pad) |_| _ = f.world.spawn(.{Rig{}});
        if (o.text) |t| {
            var diag: scene.Diag = .{};
            f.loaded = scene.loadBytes(&f.world, &f.prefabs, "s.scene", t, .{ .diag = &diag }) catch |e| {
                log.err("{s}\n", .{diag.message()});
                return e;
            };
        }
        return f;
    }

    fn destroy(f: *Fx) void {
        if (f.loaded) |*l| l.deinit();
        f.prefabs.deinit();
        f.world.deinit();
        f.gpa.destroy(f);
    }

    fn an(f: *Fx) *anim.Anim {
        return f.world.resource(anim.Anim).?;
    }

    fn events(f: *Fx) []const anim.Event {
        return f.last;
    }

    fn step(f: *Fx) void {
        f.world.update(dt);
        f.last = f.world.resource(AnimEvents).?.read(&f.cursor);
        f.tick += 1;
    }

    fn entity(f: *Fx, id: u32) Entity {
        return f.loaded.?.find(id).?;
    }

    fn rig(f: *Fx, e: Entity) *Rig {
        return f.world.get(Rig, e).?;
    }

    fn saved(f: *Fx) ![]u8 {
        var out: std.Io.Writer.Allocating = .init(alloc);
        errdefer out.deinit();
        try scene.save(&f.world, &f.prefabs, &out.writer, .{});
        return out.toOwnedSlice();
    }

    fn run(f: *Fx, n: u32, eh: *StateHash) void {
        for (0..n) |_| {
            f.step();
            for (f.events()) |ev| {
                eh.update(f.tick);
                eh.update(ev.kind);
                eh.update(ev.tag);
                for (ev.name) |c| eh.update(c);
            }
        }
    }
};

fn bits(x: f32) u32 {
    return @bitCast(x);
}

fn countOf(evs: []const anim.Event, kind: anim.EventKind) usize {
    var n: usize = 0;
    for (evs) |ev| {
        if (ev.kind == kind) n += 1;
    }
    return n;
}

fn tweenCount(f: *Fx) usize {
    return f.world.query(.{anim.Tween}).count();
}

const EaseRow = struct { ease: anim.Ease, ref: [5]f64 };
const BezRow = struct { p: [4]f32, ref: [5]f64 };
const table_us = [5]f32{ 0.1, 0.25, 0.5, 0.75, 0.9 };

fn withinUlp(got: f32, ref: f64, n: usize) bool {
    const r: f32 = @floatCast(ref);
    var lo = r;
    var hi = r;
    for (0..n) |_| {
        lo = std.math.nextAfter(f32, lo, -std.math.inf(f32));
        hi = std.math.nextAfter(f32, hi, std.math.inf(f32));
    }
    return got >= lo and got <= hi;
}

const ease_table = [_]EaseRow{
    .{ .ease = .linear, .ref = .{ 0.10000000149011612, 0.25, 0.5, 0.75, 0.8999999761581421 } },
    .{ .ease = .in_quad, .ref = .{ 0.010000000298023226, 0.0625, 0.25, 0.5625, 0.8099999570846563 } },
    .{ .ease = .out_quad, .ref = .{ 0.19000000268220907, 0.4375, 0.75, 0.9375, 0.9899999952316278 } },
    .{ .ease = .in_out_quad, .ref = .{ 0.020000000596046452, 0.125, 0.5, 0.875, 0.9799999904632557 } },
    .{ .ease = .smooth, .ref = .{ 0.02800000080466271, 0.15625, 0.5, 0.84375, 0.9719999871253954 } },
    .{ .ease = .smoother, .ref = .{ 0.008560000362098223, 0.103515625, 0.5, 0.896484375, 0.9914399942064274 } },
    .{ .ease = .in_cubic, .ref = .{ 0.0010000000447034842, 0.015625, 0.125, 0.421875, 0.7289999420642869 } },
    .{ .ease = .out_cubic, .ref = .{ 0.2710000036209822, 0.578125, 0.875, 0.984375, 0.9989999992847441 } },
    .{ .ease = .in_out_cubic, .ref = .{ 0.004000000178813937, 0.0625, 0.5, 0.9375, 0.9959999971389764 } },
    .{ .ease = .in_quart, .ref = .{ 0.00010000000596046462, 0.00390625, 0.0625, 0.31640625, 0.6560999304771451 } },
    .{ .ease = .out_quart, .ref = .{ 0.34390000434517864, 0.68359375, 0.9375, 0.99609375, 0.9998999999046325 } },
    .{ .ease = .in_out_quart, .ref = .{ 0.0008000000476837169, 0.03125, 0.5, 0.96875, 0.9991999992370603 } },
    .{ .ease = .in_quint, .ref = .{ 1.0000000745058082e-05, 0.0009765625, 0.03125, 0.2373046875, 0.5904899217867893 } },
    .{ .ease = .out_quint, .ref = .{ 0.4095100048883259, 0.7626953125, 0.96875, 0.9990234375, 0.999989999988079 } },
    .{ .ease = .in_out_quint, .ref = .{ 0.00016000001192092932, 0.015625, 0.5, 0.984375, 0.9998399998092651 } },
    .{ .ease = .in_sine, .ref = .{ 0.012311659771023553, 0.07612046748871326, 0.2928932188134524, 0.6173165676349102, 0.8435654979701467 } },
    .{ .ease = .out_sine, .ref = .{ 0.15643446735208227, 0.3826834323650898, 0.7071067811865475, 0.9238795325112867, 0.9876883347365564 } },
    .{ .ease = .in_out_sine, .ref = .{ 0.024471742575729705, 0.1464466094067262, 0.49999999999999994, 0.8535533905932737, 0.9755282465746719 } },
    .{ .ease = .in_expo, .ref = .{ 0.001953125020173238, 0.005524271728019903, 0.03125, 0.1767766952966369, 0.4999999173704239 } },
    .{ .ease = .out_expo, .ref = .{ 0.500000005164349, 0.8232233047033631, 0.96875, 0.99447572827198, 0.9980468746772282 } },
    .{ .ease = .in_out_expo, .ref = .{ 0.0019531250403464766, 0.015625, 0.5, 0.984375, 0.9980468743544563 } },
    .{ .ease = .in_circ, .ref = .{ 0.0050125630431423485, 0.031754163448145745, 0.1339745962155614, 0.3385621722338523, 0.5641100564186601 } },
    .{ .ease = .out_circ, .ref = .{ 0.43588989743077217, 0.6614378277661477, 0.8660254037844386, 0.9682458365518543, 0.9949874347104228 } },
    .{ .ease = .in_out_circ, .ref = .{ 0.010102051747533036, 0.0669872981077807, 0.5, 0.9330127018922193, 0.9898979436899362 } },
    .{ .ease = .in_back, .ref = .{ -0.014314220386340323, -0.06413656250000001, -0.08769750000000004, 0.1825903124999998, 0.5911719365059265 } },
    .{ .ease = .out_back, .ref = .{ 0.40882798521838004, 0.8174096875000002, 1.0876975, 1.0641365625, 1.0143142261814457 } },
    .{ .ease = .in_out_back, .ref = .{ -0.03751855290386668, -0.09968184375, 0.5, 1.09968184375, 1.0375185664618674 } },
    .{ .ease = .in_elastic, .ref = .{ 0.001953125020173237, -0.005524271728019903, -0.015625000000000045, 0.08838834764831832, -0.25000017490687837 } },
    .{ .ease = .out_elastic, .ref = .{ 1.2500000109316836, 0.9116116523516816, 1.015625, 1.00552427172802, 0.9980468746772284 } },
    .{ .ease = .in_out_elastic, .ref = .{ 0.0003391565239733074, 0.011969444423734044, 0.5, 0.988030555576266, 0.9996608445715134 } },
    .{ .ease = .in_bounce, .ref = .{ 0.011875001844018795, 0.02734375, 0.234375, 0.52734375, 0.9243749639391856 } },
    .{ .ease = .out_bounce, .ref = .{ 0.07562500225380064, 0.47265625, 0.765625, 0.97265625, 0.9881249704957051 } },
    .{ .ease = .in_out_bounce, .ref = .{ 0.02999999959021804, 0.1171875, 0.5, 0.8828125, 0.9700000065565195 } },
};
const bezier_table = [_]BezRow{
    .{ .p = .{ 0.42, 0.0, 0.58, 1.0 }, .ref = .{ 0.019722454147701792, 0.1291619310473198, 0.5, 0.8708380689526802, 0.980277536861438 } },
    .{ .p = .{ 0.25, 0.1, 0.25, 1.0 }, .ref = .{ 0.09479630801046122, 0.40851059135539586, 0.802403387584857, 0.9604589783489741, 0.9943164746843993 } },
    .{ .p = .{ 0.0, 0.0, 1.0, 1.0 }, .ref = .{ 0.10000000149011609, 0.25000000000000006, 0.5, 0.75, 0.8999999761581419 } },
    .{ .p = .{ 0.3, 1.5, 0.7, -0.5 }, .ref = .{ 0.37118741860330734, 0.5828829429446232, 0.5, 0.4171170570553766, 0.6288125234006319 } },
};

test "anim: every easing matches the f64 reference table within 1 ulp (table test: the curves are too many to reach through a timeline)" {
    for (ease_table) |row| {
        try std.testing.expectEqual(@as(f32, 0), row.ease.apply(0));
        try std.testing.expectEqual(@as(f32, 1), row.ease.apply(1));
        try std.testing.expectEqual(@as(f32, 0), row.ease.apply(-3));
        try std.testing.expectEqual(@as(f32, 1), row.ease.apply(7));
        for (table_us, row.ref) |u, ref| {
            const got = row.ease.apply(u);
            if (!withinUlp(got, ref, 1)) {
                log.err("{s}({d}) = {d}, reference {d}\n", .{ @tagName(row.ease), u, got, ref });
                return error.TestUnexpectedResult;
            }
        }
    }
}

test "anim: every easing is listed in the reference table" {
    const names = @typeInfo(anim.Ease).@"enum".field_names;
    try std.testing.expectEqual(names.len, ease_table.len);
}

test "anim: a bezier curve matches the reference table within 1 ulp (table test: the control points are a continuous input)" {
    for (bezier_table) |row| {
        for (table_us, row.ref) |u, ref| {
            const got = curve.bezier(row.p[0], row.p[1], row.p[2], row.p[3], u);
            if (!withinUlp(got, ref, 1)) {
                log.err("bezier {any}({d}) = {d}, reference {d}\n", .{ row.p, u, got, ref });
                return error.TestUnexpectedResult;
            }
        }
        try std.testing.expectEqual(@as(f32, 0), curve.bezier(row.p[0], row.p[1], row.p[2], row.p[3], 0));
        try std.testing.expectEqual(@as(f32, 1), curve.bezier(row.p[0], row.p[1], row.p[2], row.p[3], 1));
    }
}

test "anim: a 0.5 s tween at 60 Hz ends on tick 30, with the value exactly `to`, and says so on that tick" {
    var f = try Fx.create(.{ .gpa = alloc, .text = rig_only });
    defer f.destroy();
    const e = f.entity(1);
    var cmd = f.world.commands();
    try f.an().tween(.{ .cmd = &cmd, .target = e, .path = "Rig.f", .to = .of(10.0), .seconds = 0.5, .tag = 42 });

    var done_tick: u32 = 0;
    while (f.tick < 40) {
        f.step();
        if (countOf(f.events(), .tween_done) > 0) {
            try std.testing.expectEqual(@as(u32, 0), done_tick);
            done_tick = f.tick;
            try std.testing.expectEqual(@as(u32, 0x41200000), bits(f.rig(e).f));
            try std.testing.expectEqual(@as(u32, 42), f.events()[0].tag);
            try std.testing.expect(f.events()[0].target.toBits() == e.toBits());
        } else if (f.tick < 30) {
            try std.testing.expect(f.rig(e).f < 10.0);
            try std.testing.expect(f.rig(e).f > 0.0 or f.tick == 0);
        }
    }
    try std.testing.expectEqual(@as(u32, 30), done_tick);
    try std.testing.expectEqual(@as(usize, 0), tweenCount(f));
    try std.testing.expectEqual(@as(u32, 0x41200000), bits(f.rig(e).f));
}

test "anim: every field kind reaches its target exactly on the tick it ends" {
    var f = try Fx.create(.{ .gpa = alloc, .text = rig_only });
    defer f.destroy();
    const e = f.entity(1);
    var cmd = f.world.commands();
    const an = f.an();
    const q = Quat.axisAngle(Vec3.v(0, 1, 0), 1.0);
    try an.tween(.{ .cmd = &cmd, .target = e, .path = "Rig.f", .to = .of(2.5), .seconds = 0.25, .ease = .out_back });
    try an.tween(.{ .cmd = &cmd, .target = e, .path = "Rig.n", .to = .of(-40), .seconds = 0.25 });
    try an.tween(.{ .cmd = &cmd, .target = e, .path = "Rig.small", .to = .of(300), .seconds = 0.25 });
    try an.tween(.{ .cmd = &cmd, .target = e, .path = "Rig.flag", .to = .of(true), .seconds = 0.25 });
    try an.tween(.{ .cmd = &cmd, .target = e, .path = "Rig.p2", .to = .of(Vec2.v(3, 4)), .seconds = 0.25, .ease = .in_out_cubic });
    try an.tween(.{ .cmd = &cmd, .target = e, .path = "Rig.p3", .to = .of(Vec3.v(1, 2, 3)), .seconds = 0.25 });
    try an.tween(.{ .cmd = &cmd, .target = e, .path = "Rig.rot", .to = .of(q), .seconds = 0.25, .ease = .smooth });
    try an.tween(.{ .cmd = &cmd, .target = e, .path = "Rig.tint", .to = .of(Color.rgba(0, 1, 0, 0.5)), .seconds = 0.25 });
    try an.tween(.{ .cmd = &cmd, .target = e, .path = "Rig.nest.a", .to = .of(3), .seconds = 0.25 });
    try an.tween(.{ .cmd = &cmd, .target = e, .path = "Rig.weights.2", .to = .of(0.75), .seconds = 0.25 });

    for (0..14) |_| f.step();
    try std.testing.expectEqual(@as(usize, 0), f.events().len);
    const mid = f.rig(e).*;
    try std.testing.expect(mid.f > 0 and mid.f != 2.5);
    try std.testing.expect(mid.n < 0 and mid.n > -40);
    try std.testing.expect(!mid.flag);
    try std.testing.expect(mid.p2.x > 0 and mid.p2.x < 3);
    try std.testing.expect(mid.p3.z > 0 and mid.p3.z < 3);
    try std.testing.expect(mid.rot.y > 0 and mid.rot.y < q.y);
    try std.testing.expect(mid.tint.r < 1 and mid.tint.g > 0);
    try std.testing.expect(mid.nest.a > 0 and mid.nest.a < 3);
    try std.testing.expect(mid.weights[2] > 0 and mid.weights[2] < 0.75);

    f.step();
    try std.testing.expectEqual(@as(usize, 10), countOf(f.events(), .tween_done));
    const r = f.rig(e).*;
    try std.testing.expectEqual(@as(f32, 2.5), r.f);
    try std.testing.expectEqual(@as(i32, -40), r.n);
    try std.testing.expectEqual(@as(u8, 255), r.small);
    try std.testing.expect(r.flag);
    try std.testing.expectEqual(Vec2.v(3, 4), r.p2);
    try std.testing.expectEqual(Vec3.v(1, 2, 3), r.p3);
    try std.testing.expectEqual(q, r.rot);
    try std.testing.expectEqual(Color.rgba(0, 1, 0, 0.5), r.tint);
    try std.testing.expectEqual(@as(f32, 3), r.nest.a);
    try std.testing.expectEqual([4]f32{ 0, 0, 0.75, 0 }, r.weights);
}

test "anim: a sequence of three tweens ends on the sum of their durations and a parallel group on the longest" {
    var f = try Fx.create(.{ .gpa = alloc, .text = rig_only });
    defer f.destroy();
    const e = f.entity(1);
    var cmd = f.world.commands();
    var seq = f.an().sequence(&cmd);
    try seq.tween(.{ .target = e, .path = "Rig.f", .to = .of(10.0), .seconds = 0.5 });
    try seq.tween(.{ .target = e, .path = "Rig.f", .to = .of(20.0), .seconds = 0.25 });
    try seq.tween(.{ .target = e, .path = "Rig.f", .to = .of(5.0), .seconds = 0.25, .ease = .in_quad });
    var par = f.an().parallel(&cmd);
    try par.tween(.{ .target = e, .path = "Rig.n", .to = .of(7), .seconds = 0.2 });
    try par.tween(.{ .target = e, .path = "Rig.small", .to = .of(9), .seconds = 0.5 });
    try par.tween(.{ .target = e, .path = "Rig.p2", .to = .of(Vec2.v(1, 1)), .seconds = 0.35 });

    var seq_done: [3]u32 = undefined;
    var seq_n: usize = 0;
    var par_done: [3]u32 = undefined;
    var par_n: usize = 0;
    var seq_group: u32 = 0;
    var par_group: u32 = 0;
    while (f.tick < 70) {
        f.step();
        for (f.events()) |ev| {
            try std.testing.expect(ev.kind != .tween_cancelled and ev.kind != .tween_failed);
            switch (ev.kind) {
                .tween_done => if (ev.group == seq.id) {
                    seq_done[seq_n] = f.tick;
                    seq_n += 1;
                } else {
                    par_done[par_n] = f.tick;
                    par_n += 1;
                },
                .group_done => if (ev.group == seq.id) {
                    seq_group = f.tick;
                } else {
                    par_group = f.tick;
                },
                else => {},
            }
        }
        if (f.tick == 30) try std.testing.expectEqual(@as(f32, 10), f.rig(e).f);
        if (f.tick == 45) try std.testing.expectEqual(@as(f32, 20), f.rig(e).f);
    }
    try std.testing.expectEqual(@as(usize, 3), seq_n);
    try std.testing.expectEqualSlices(u32, &.{ 30, 45, 60 }, &seq_done);
    try std.testing.expectEqual(@as(u32, 60), seq_group);
    try std.testing.expectEqual(@as(f32, 5), f.rig(e).f);
    try std.testing.expectEqual(@as(usize, 3), par_n);
    try std.testing.expectEqualSlices(u32, &.{ 12, 21, 30 }, &par_done);
    try std.testing.expectEqual(@as(u32, 30), par_group);
    try std.testing.expectEqual(@as(usize, 0), tweenCount(f));
}

fn series(o: struct { ticks: usize, interrupt: bool, at: usize, out: []f32 }) !void {
    var f = try Fx.create(.{ .gpa = alloc, .text = rig_only });
    defer f.destroy();
    const e = f.entity(1);
    var cmd = f.world.commands();
    try f.an().tween(.{ .cmd = &cmd, .target = e, .path = "Rig.f", .to = .of(100.0), .seconds = 1.0 });
    o.out[0] = 0;
    for (1..o.ticks + 1) |i| {
        f.step();
        o.out[i] = f.rig(e).f;
        if (o.interrupt and i == o.at) {
            var c2 = f.world.commands();
            try f.an().tween(.{ .cmd = &c2, .target = e, .path = "Rig.f", .to = .of(0.0), .seconds = 1.0 });
        }
        if (o.interrupt and i == o.at + 1) {
            try std.testing.expectEqual(@as(usize, 1), countOf(f.events(), .tween_cancelled));
        }
    }
}

fn largestStep(v: []const f32) f32 {
    var big: f32 = 0;
    for (v[1..], v[0 .. v.len - 1]) |b, a| big = @max(big, @abs(b - a));
    return big;
}

test "anim: an interrupted tween hands off from the current value, with no step larger than the uninterrupted one" {
    var plain: [101]f32 = undefined;
    var cut: [101]f32 = undefined;
    try series(.{ .ticks = 100, .interrupt = false, .at = 0, .out = &plain });
    try series(.{ .ticks = 100, .interrupt = true, .at = 20, .out = &cut });
    const biggest = largestStep(&plain);
    try std.testing.expect(@abs(biggest - 100.0 / 60.0) < 1e-5);
    try std.testing.expectEqualSlices(f32, plain[0..21], cut[0..21]);
    try std.testing.expect(largestStep(&cut) <= biggest);
    try std.testing.expect(@abs(largestStep(cut[20..]) - cut[20] / 60.0) < 1e-4);
    try std.testing.expect(cut[21] < cut[20] and cut[20] - cut[21] <= biggest);
    try std.testing.expectEqual(@as(f32, 0), cut[80]);
    try std.testing.expectEqual(@as(f32, 0), cut[100]);
    try std.testing.expect(@abs(cut[20] - 100.0 * 20.0 / 60.0) < 1e-3);
}

test "anim: a cancelled tween and one whose target is gone end with an event and leave the field alone" {
    var f = try Fx.create(.{ .gpa = alloc, .text = rig_only });
    defer f.destroy();
    const e = f.entity(1);
    var cmd = f.world.commands();
    try f.an().tween(.{ .cmd = &cmd, .target = e, .path = "Rig.f", .to = .of(10.0), .seconds = 1.0 });
    try f.an().tween(.{ .cmd = &cmd, .target = e, .path = "Rig.n", .to = .of(10), .seconds = 1.0 });
    for (0..10) |_| f.step();
    const held = f.rig(e).f;
    try f.an().cancel(e, "Rig.f");
    f.step();
    try std.testing.expectEqual(@as(usize, 1), countOf(f.events(), .tween_cancelled));
    try std.testing.expectEqual(held, f.rig(e).f);
    try std.testing.expectEqual(@as(usize, 1), tweenCount(f));
    f.step();
    try std.testing.expectEqual(held, f.rig(e).f);
    f.world.destroy(e);
    f.step();
    try std.testing.expectEqual(@as(usize, 1), countOf(f.events(), .tween_cancelled));
    f.step();
    try std.testing.expectEqual(@as(usize, 0), tweenCount(f));
}

test "anim: a bad path and a kind mismatch are errors with a clear message when the tween is added" {
    var f = try Fx.create(.{ .gpa = alloc, .text = rig_only });
    defer f.destroy();
    const e = f.entity(1);
    const an = f.an();
    var cmd = f.world.commands();

    try std.testing.expectError(error.UnknownComponent, an.tween(.{ .cmd = &cmd, .target = e, .path = "Nope.f", .to = .of(1.0), .seconds = 1 }));
    try std.testing.expect(std.mem.find(u8, an.message(), "no component is registered as 'Nope'") != null);

    try std.testing.expectError(error.UnknownField, an.tween(.{ .cmd = &cmd, .target = e, .path = "Rig.zzz", .to = .of(1.0), .seconds = 1 }));
    try std.testing.expect(std.mem.find(u8, an.message(), "Rig has no field 'zzz' (fields: f, n, small") != null);

    try std.testing.expectError(error.UnknownField, an.tween(.{ .cmd = &cmd, .target = e, .path = "Rig", .to = .of(1.0), .seconds = 1 }));
    try std.testing.expect(std.mem.find(u8, an.message(), "needs a component and a field") != null);

    try std.testing.expectError(error.KindMismatch, an.tween(.{ .cmd = &cmd, .target = e, .path = "Rig.f", .to = .of(Vec2.v(1, 2)), .seconds = 1 }));
    try std.testing.expect(std.mem.find(u8, an.message(), "'Rig.f' is a float field, but the value is a vec2") != null);

    try std.testing.expectError(error.KindMismatch, an.tween(.{ .cmd = &cmd, .target = e, .path = "Rig.n", .to = .of(1.5), .seconds = 1 }));
    try std.testing.expectError(error.KindMismatch, an.tween(.{ .cmd = &cmd, .target = e, .path = "Rig.p3.y", .to = .of(true), .seconds = 1 }));

    try std.testing.expectError(error.NotAnimatable, an.tween(.{ .cmd = &cmd, .target = e, .path = "Rig.label", .to = .of(1.0), .seconds = 1 }));
    try std.testing.expect(std.mem.find(u8, an.message(), "cannot be animated") != null);

    var seq = an.sequence(&cmd);
    try seq.tween(.{ .target = e, .path = "Rig.f", .to = .of(1.0), .seconds = 0.1 });
    try std.testing.expectError(error.UnknownField, seq.tween(.{ .target = e, .path = "Rig.zzz", .to = .of(1.0), .seconds = 0.1 }));

    f.step();
    try std.testing.expectEqual(@as(usize, 0), f.events().len);
    try std.testing.expectEqual(@as(usize, 1), tweenCount(f));
}

fn expectEvents(f: *Fx, want: []const struct { tick: u32, name: []const u8 }, ticks: u32) !void {
    var got: std.ArrayList(u8) = .empty;
    defer got.deinit(alloc);
    var exp: std.ArrayList(u8) = .empty;
    defer exp.deinit(alloc);
    for (want) |w| try exp.print(alloc, "{d}:{s} ", .{ w.tick, w.name });
    while (f.tick < ticks) {
        f.step();
        for (f.events()) |ev| switch (ev.kind) {
            .timeline_event => try got.print(alloc, "{d}:{s} ", .{ f.tick, ev.name }),
            .timeline_done => try got.print(alloc, "{d}:<done> ", .{f.tick}),
            else => return error.TestUnexpectedResult,
        };
    }
    try std.testing.expectEqualStrings(exp.items, got.items);
}

test "anim: a timeline that plays once fires its event keys on the right ticks and ends on the last key" {
    var f = try Fx.create(.{ .gpa = alloc, .text = rig_once });
    defer f.destroy();
    const e = f.entity(1);
    try expectEvents(f, &.{
        .{ .tick = 1, .name = "start" },
        .{ .tick = 15, .name = "quarter" },
        .{ .tick = 30, .name = "half" },
        .{ .tick = 30, .name = "half2" },
        .{ .tick = 60, .name = "end" },
        .{ .tick = 60, .name = "<done>" },
    }, 80);
    const r = f.rig(e).*;
    try std.testing.expectEqual(@as(u32, 0x41200000), bits(r.f));
    try std.testing.expectEqual(@as(i32, 100), r.n);
    try std.testing.expectEqual(@as(u8, 3), r.small);
    try std.testing.expect(!r.flag);
    try std.testing.expectEqual(Vec2.v(4, 8), r.p2);
    try std.testing.expectEqual(Vec3.v(1, 9, 3), r.p3);
    try std.testing.expectEqual(Quat.fromEuler(0, std.math.degreesToRadians(@as(f32, 90)), 0), r.rot);
    try std.testing.expectEqual(Color.rgba(0, 0.5, 1, 0.25), r.tint);
    try std.testing.expectEqual(@as(f32, 5), r.nest.a);
    try std.testing.expectEqual([4]f32{ 0, 4, 0, 0 }, r.weights);
    const p = f.world.get(anim.TimelinePlayer, e).?;
    try std.testing.expect(!p.playing);
    try std.testing.expectEqual(@as(f64, 1), p.time);
}

test "anim: a timeline samples step, linear, ease and bezier keys of every kind" {
    var f = try Fx.create(.{ .gpa = alloc, .text = rig_once });
    defer f.destroy();
    const e = f.entity(1);
    for (0..15) |_| f.step();
    var r = f.rig(e).*;
    try std.testing.expect(@abs(r.f - 2.0) < 1e-3);
    try std.testing.expect(@abs(r.n - 25) <= 1);
    try std.testing.expectEqual(@as(u8, 1), r.small);
    try std.testing.expect(!r.flag);
    try std.testing.expect(r.p3.z > 0 and r.p3.z < 0.75);
    try std.testing.expect(@abs(r.p3.y - 7.5) < 0.05);
    for (0..15) |_| f.step();
    r = f.rig(e).*;
    try std.testing.expectEqual(@as(u8, 200), r.small);
    try std.testing.expect(r.flag);
    try std.testing.expect(@abs(r.f - 4.0) < 1e-3);
    try std.testing.expect(@abs(r.p3.y - 8.0) < 0.05);
}

test "anim: a looping timeline fires its keys again each loop, and a faster player ends sooner" {
    var f = try Fx.create(.{ .gpa = alloc, .text = rig_looping });
    defer f.destroy();
    try expectEvents(f, &.{
        .{ .tick = 1, .name = "start" },
        .{ .tick = 15, .name = "quarter" },
        .{ .tick = 30, .name = "half" },
        .{ .tick = 30, .name = "half2" },
        .{ .tick = 60, .name = "end" },
        .{ .tick = 60, .name = "start" },
        .{ .tick = 75, .name = "quarter" },
        .{ .tick = 90, .name = "half" },
        .{ .tick = 90, .name = "half2" },
        .{ .tick = 120, .name = "end" },
        .{ .tick = 120, .name = "start" },
        .{ .tick = 135, .name = "quarter" },
        .{ .tick = 150, .name = "half" },
        .{ .tick = 150, .name = "half2" },
    }, 150);

    var g = try Fx.create(.{ .gpa = alloc, .text = rig_once });
    defer g.destroy();
    g.world.get(anim.TimelinePlayer, g.entity(1)).?.speed = 2;
    try expectEvents(g, &.{
        .{ .tick = 1, .name = "start" },
        .{ .tick = 8, .name = "quarter" },
        .{ .tick = 15, .name = "half" },
        .{ .tick = 15, .name = "half2" },
        .{ .tick = 30, .name = "end" },
        .{ .tick = 30, .name = "<done>" },
    }, 40);

    var h = try Fx.create(.{ .gpa = alloc, .text = rig_once });
    defer h.destroy();
    h.world.get(anim.TimelinePlayer, h.entity(1)).?.pause();
    for (0..20) |_| h.step();
    try std.testing.expectEqual(@as(f32, 0), h.rig(h.entity(1)).f);
    try std.testing.expectEqual(@as(usize, 0), h.events().len);
    h.world.get(anim.TimelinePlayer, h.entity(1)).?.play();
    h.step();
    try std.testing.expectEqual(@as(usize, 1), h.events().len);
}

fn worldHash(f: *Fx) u64 {
    const reg = registry();
    var h: StateHash = .{};
    var qr = f.world.query(.{Rig}).chunks();
    while (qr.next()) |ch| for (ch.slice(Rig)) |r| {
        var animated = r;
        reg.entries[reg.find("Rig").?].toFile.?(std.mem.asBytes(&animated));
        h.update(animated);
    };
    var qp = f.world.query(.{anim.TimelinePlayer}).chunks();
    while (qp.next()) |ch| for (ch.slice(anim.TimelinePlayer)) |p| h.update(p);
    var qt = f.world.query(.{anim.Tween}).chunks();
    while (qt.next()) |ch| for (ch.slice(anim.Tween)) |t| h.update(t);
    return h.final();
}

test "anim: a timeline with every track kind replays byte for byte, also from a saved and reloaded scene" {
    var eh_a: StateHash = .{};
    var a = try Fx.create(.{ .gpa = alloc, .text = rig_looping });
    defer a.destroy();
    const start_text = try a.saved();
    defer alloc.free(start_text);
    (a).run(150, &eh_a);

    var eh_a2: StateHash = .{};
    var a2 = try Fx.create(.{ .gpa = alloc, .text = rig_looping });
    defer a2.destroy();
    (a2).run(150, &eh_a2);
    try std.testing.expectEqual(worldHash(a), worldHash(a2));
    try std.testing.expectEqual(eh_a.final(), eh_a2.final());

    const start_z = try scene.dupeZ(alloc, start_text);
    defer alloc.free(start_z);
    var eh_b: StateHash = .{};
    var b = try Fx.create(.{ .gpa = alloc, .text = start_z });
    defer b.destroy();
    (b).run(150, &eh_b);
    try std.testing.expectEqual(worldHash(a), worldHash(b));
    try std.testing.expectEqual(eh_a.final(), eh_b.final());

    var scratch: StateHash = .{};
    var eh_tail_a: StateHash = .{};
    var c1 = try Fx.create(.{ .gpa = alloc, .text = rig_looping });
    defer c1.destroy();
    (c1).run(70, &scratch);
    const mid_text = try c1.saved();
    defer alloc.free(mid_text);
    (c1).run(80, &eh_tail_a);

    const mid_z = try scene.dupeZ(alloc, mid_text);
    defer alloc.free(mid_z);
    var c2 = try Fx.create(.{ .gpa = alloc, .text = mid_z });
    defer c2.destroy();
    c2.tick = 70;
    var eh_tail_c: StateHash = .{};
    (c2).run(80, &eh_tail_c);
    try std.testing.expectEqual(worldHash(c1), worldHash(c2));
    try std.testing.expectEqual(worldHash(a), worldHash(c2));
    try std.testing.expectEqual(eh_tail_a.final(), eh_tail_c.final());
}

test "anim: a timeline file that does not fit the registry says which track and why" {
    log.expectErr(.{});
    defer _ = log.endExpectedErr();
    var f = try Fx.create(.{ .gpa = alloc, .text = rig_only });
    defer f.destroy();
    const an = f.an();
    try std.testing.expectError(error.InvalidTimeline, an.load("anim/bad_kind.timeline"));
    try std.testing.expectEqualStrings("anim/bad_kind.timeline: error: track 0 (Rig.f): key 1 is a vec2, but the field is a float", an.message());
    try std.testing.expectError(error.InvalidTimeline, an.load("anim/bad_field.timeline"));
    try std.testing.expect(std.mem.find(u8, an.message(), "anim/bad_field.timeline: error: track 0 (Rig.speed): anim: 'Rig.speed': Rig has no field 'speed'") != null);
    try std.testing.expectError(error.InvalidTimeline, an.load("anim/bad_order.timeline"));
    try std.testing.expect(std.mem.find(u8, an.message(), "key 1 is at 0.5, before the key ahead of it") != null);
    try std.testing.expectError(error.FileNotFound, an.load("anim/missing.timeline"));
    try std.testing.expect(std.mem.find(u8, an.message(), "file not found") != null);
}

test "anim: a player whose timeline cannot be loaded stops and raises timeline_failed" {
    log.expectErr(.{});
    defer _ = log.endExpectedErr();
    var f = try Fx.create(.{
        .gpa = alloc,
        .text =
        \\.{ .version = 1, .entities = .{ .{ .id = 1, .components = .{ .Rig = .{}, .TimelinePlayer = .{ .asset = "anim/bad_field.timeline" } } } } }
        ,
    });
    defer f.destroy();
    f.step();
    try std.testing.expectEqual(@as(usize, 1), countOf(f.events(), .timeline_failed));
    try std.testing.expect(!f.world.get(anim.TimelinePlayer, f.entity(1)).?.playing);
    f.step();
    try std.testing.expectEqual(@as(usize, 0), f.events().len);
}

const tween_scene =
    \\.{
    \\    .version = 1,
    \\    .entities = .{
    \\        .{
    \\            .id = 1,
    \\            .name = "rig",
    \\            .components = .{
    \\                .Rig = .{},
    \\            },
    \\        },
    \\        .{
    \\            .id = 2,
    \\            .components = .{
    \\                .Tween = .{ .target = 1, .path = "Rig.f", .to = .{ .float = 4 }, .duration = 0.5, .ease = .out_cubic, .tag = 9 },
    \\            },
    \\        },
    \\    },
    \\}
    \\
;

test "anim: tweens and players in a scene round trip, with their state, and keep running after a reload" {
    try expectRoundTripText(tween_scene);

    var whole = try Fx.create(.{ .gpa = alloc, .text = tween_scene });
    defer whole.destroy();
    var scratch: StateHash = .{};
    (whole).run(10, &scratch);
    const mid = try whole.saved();
    defer alloc.free(mid);
    const mid_z = try scene.dupeZ(alloc, mid);
    defer alloc.free(mid_z);
    try std.testing.expect(std.mem.find(u8, mid, ".state = .running") != null);
    try std.testing.expect(std.mem.find(u8, mid, ".elapsed") != null);
    try expectRoundTripText(mid_z);

    var reloaded = try Fx.create(.{ .gpa = alloc, .text = mid_z });
    defer reloaded.destroy();
    var done_a: u32 = 0;
    var done_b: u32 = 0;
    for (11..40) |i| {
        whole.step();
        if (countOf(whole.events(), .tween_done) > 0) done_a = @intCast(i);
        reloaded.step();
        if (countOf(reloaded.events(), .tween_done) > 0) done_b = @intCast(i);
        try std.testing.expectEqual(bits(whole.rig(whole.entity(1)).f), bits(reloaded.rig(reloaded.entity(1)).f));
    }
    try std.testing.expectEqual(@as(u32, 30), done_a);
    try std.testing.expectEqual(@as(u32, 30), done_b);
    try std.testing.expectEqual(@as(f32, 4), reloaded.rig(reloaded.entity(1)).f);

    try expectRoundTripText(rig_looping);
}

fn expectRoundTripText(text: [:0]const u8) !void {
    var f = try Fx.create(.{ .gpa = alloc, .text = text });
    defer f.destroy();
    const again = try f.saved();
    defer alloc.free(again);
    try std.testing.expectEqualStrings(text, again);
}

fn treeScene(comptime player: []const u8, comptime ids: [5]u32) [:0]const u8 {
    return std.fmt.comptimePrint(
        \\.{{
        \\    .version = 1,
        \\    .entities = .{{
        \\        .{{ .id = {[a]d}, .name = "root", .components = .{{ .Rig = .{{}}, .TimelinePlayer = .{{ .asset = "{[player]s}" }} }} }},
        \\        .{{ .id = {[b]d}, .name = "Door", .components = .{{ .Rig = .{{}}, .ChildOf = .{{ .parent = {[a]d} }} }} }},
        \\        .{{ .id = {[c]d}, .name = "Hinge", .components = .{{ .Rig = .{{}}, .ChildOf = .{{ .parent = {[b]d} }} }} }},
        \\        .{{ .id = {[d]d}, .name = "Door", .components = .{{ .Rig = .{{}}, .ChildOf = .{{ .parent = {[a]d} }} }} }},
        \\        .{{ .id = {[e]d}, .name = "Hinge", .components = .{{ .Rig = .{{}}, .ChildOf = .{{ .parent = {[d]d} }} }} }},
        \\    }},
        \\}}
        \\
    , .{ .a = ids[0], .b = ids[1], .c = ids[2], .d = ids[3], .e = ids[4], .player = player });
}

const tree_a = treeScene("anim/tree.timeline", .{ 1, 2, 3, 4, 5 });
const tree_b = treeScene("anim/tree.timeline", .{ 40, 10, 20, 30, 50 });

fn expectTreeValues(f: *Fx, ids: [5]u32) !void {
    const root = f.rig(f.entity(ids[0]));
    const door = f.rig(f.entity(ids[1]));
    const hinge = f.rig(f.entity(ids[2]));
    try std.testing.expectEqual(@as(u32, 0x41200000), bits(root.f));
    try std.testing.expectEqual(@as(u32, 0x41a00000), bits(door.f));
    try std.testing.expectEqual(Vec2.v(30, 40), hinge.p2);
    try std.testing.expectEqual(@as(i32, 7), hinge.n);
    try std.testing.expectEqual(@as(f32, 0), root.p2.x);
    try std.testing.expectEqual(@as(f32, 0), door.p2.x);
    try std.testing.expectEqual(@as(f32, 0), hinge.f);
}

test "anim: a timeline drives the target, a child and a grandchild, and lands every value exactly" {
    var f = try Fx.create(.{ .gpa = alloc, .text = tree_a });
    defer f.destroy();
    for (0..30) |_| f.step();
    const door = f.rig(f.entity(2));
    try std.testing.expect(door.f > 9.9 and door.f < 10.1);
    try std.testing.expect(f.rig(f.entity(3)).p2.y > 19.9 and f.rig(f.entity(3)).p2.y < 20.1);
    for (0..40) |_| f.step();
    try expectTreeValues(f, .{ 1, 2, 3, 4, 5 });
    try std.testing.expectEqual(@as(f32, 0), f.rig(f.entity(4)).f);
    try std.testing.expectEqual(@as(f32, 0), f.rig(f.entity(5)).p2.x);
    try std.testing.expectEqual(@as(i32, 0), f.rig(f.entity(5)).n);
}

test "anim: a track whose path names no child fails the player with the track and the missing name" {
    var f = try Fx.create(.{ .gpa = alloc, .text = treeScene("anim/missing_child.timeline", .{ 1, 2, 3, 4, 5 }) });
    defer f.destroy();
    f.step();
    try std.testing.expectEqual(@as(usize, 1), f.events().len);
    const ev = f.events()[0];
    try std.testing.expectEqual(anim.EventKind.timeline_failed, ev.kind);
    try std.testing.expectEqualStrings("anim/missing_child.timeline: track 1 (Rig.f): no child 'Lamp' under 'Door'", ev.name);
    try std.testing.expect(!f.world.get(anim.TimelinePlayer, f.entity(1)).?.playing);
    try std.testing.expectEqual(@as(f32, 0), f.rig(f.entity(1)).f);
    f.step();
    try std.testing.expectEqual(@as(usize, 0), f.events().len);
}

test "anim: paths are names, so a scene with other ids and a saved and reloaded scene bind the same" {
    var a = try Fx.create(.{ .gpa = alloc, .text = tree_a });
    defer a.destroy();
    var b = try Fx.create(.{ .gpa = alloc, .text = tree_b, .pad = 9 });
    defer b.destroy();
    var eh: StateHash = .{};
    (a).run(25, &eh);
    (b).run(25, &eh);
    const mid = try a.saved();
    defer alloc.free(mid);
    const mid_z = try scene.dupeZ(alloc, mid);
    defer alloc.free(mid_z);
    var c = try Fx.create(.{ .gpa = alloc, .text = mid_z, .pad = 3 });
    defer c.destroy();
    (a).run(45, &eh);
    (b).run(45, &eh);
    (c).run(45, &eh);
    try expectTreeValues(a, .{ 1, 2, 3, 4, 5 });
    try expectTreeValues(b, .{ 40, 10, 20, 30, 50 });
    try expectTreeValues(c, .{ 1, 2, 3, 4, 5 });
}

test "anim: a timeline over several entities replays byte for byte" {
    var h: [2]u64 = undefined;
    var e: [2]u64 = undefined;
    for (&h, &e) |*hh, *ee| {
        var eh: StateHash = .{};
        const f = try Fx.create(.{ .gpa = alloc, .text = tree_a });
        defer f.destroy();
        (f).run(80, &eh);
        hh.* = worldHash(f);
        ee.* = eh.final();
    }
    try std.testing.expectEqual(h[0], h[1]);
    try std.testing.expectEqual(e[0], e[1]);
}

test "anim: restart resolves the paths again" {
    var f = try Fx.create(.{ .gpa = alloc, .text = tree_a });
    defer f.destroy();
    for (0..10) |_| f.step();
    f.world.get(scene.Name, f.entity(2)).?.str = "Gate";
    f.world.get(anim.TimelinePlayer, f.entity(1)).?.restart();
    for (0..70) |_| f.step();
    try std.testing.expectEqual(Vec2.v(30, 40), f.rig(f.entity(5)).p2);
    try std.testing.expectEqual(@as(i32, 7), f.rig(f.entity(5)).n);
}

test "anim: the inspector notes of a player name the entity of each track or what is not found" {
    const reg = registry();
    var ok = try Fx.create(.{ .gpa = alloc, .text = tree_a });
    defer ok.destroy();
    var notes: scene.Notes = .{};
    const en = &reg.entries[reg.find("TimelinePlayer").?];
    en.notes.?(&ok.world, ok.entity(1), &notes);
    try std.testing.expectEqual(@as(usize, 4), notes.len);
    try std.testing.expectEqualStrings("track 0 Rig.f: root", notes.all()[0].message());
    try std.testing.expectEqualStrings("track 1 Rig.f: Door", notes.all()[1].message());
    try std.testing.expectEqualStrings("track 3 Rig.n: Hinge", notes.all()[3].message());
    for (notes.all()) |n| try std.testing.expect(n.ok);

    var bad = try Fx.create(.{ .gpa = alloc, .text = treeScene("anim/missing_child.timeline", .{ 1, 2, 3, 4, 5 }) });
    defer bad.destroy();
    var bn: scene.Notes = .{};
    en.notes.?(&bad.world, bad.entity(1), &bn);
    try std.testing.expectEqual(@as(usize, 2), bn.len);
    try std.testing.expect(bn.all()[0].ok);
    try std.testing.expect(!bn.all()[1].ok);
    try std.testing.expectEqualStrings("track 1 Rig.f: not found: Lamp", bn.all()[1].message());
}

const hall_scene =
    \\.{
    \\    .version = 1,
    \\    .entities = .{
    \\        .{ .id = 1, .name = "Lamp", .components = .{ .Rig = .{} } },
    \\        .{ .id = 2, .name = "Bulb", .components = .{ .Rig = .{}, .ChildOf = .{ .parent = 1 } } },
    \\        .{ .id = 3, .name = "director", .components = .{ .Rig = .{}, .TimelinePlayer = .{ .asset = "anim/director.timeline" } } },
    \\        .{ .id = 4, .name = "doorA", .prefab = "prefabs/door.scene" },
    \\        .{ .id = 8, .name = "doorB", .prefab = "prefabs/door.scene", .components = .{ .TimelinePlayer = .{ .playing = false } } },
    \\    },
    \\}
    \\
;

fn kid(f: *Fx, parent: Entity, name: []const u8) Entity {
    var q = f.world.query(.{ tr.ChildOf, scene.Name }).chunks();
    while (q.next()) |ch| {
        for (ch.entities(), ch.slice(tr.ChildOf), ch.slice(scene.Name)) |e, co, nm| {
            if (co.parent.toBits() == parent.toBits() and std.mem.eql(u8, nm.str, name)) return e;
        }
    }
    unreachable;
}

test "anim: #Name finds the entity in the scene, and a prefab instance's entities do not clash with it" {
    var f = try Fx.create(.{ .gpa = alloc, .text = hall_scene });
    defer f.destroy();
    for (0..70) |_| f.step();
    try std.testing.expectEqual(@as(u32, 0x40400000), bits(f.rig(f.entity(1)).f));
    try std.testing.expectEqual(@as(i32, 2), f.rig(f.entity(2)).n);
    const lamp_a = kid(f, f.entity(4), "Lamp");
    try std.testing.expectEqual(@as(f32, 3), f.rig(f.entity(1)).f);
    try std.testing.expect(lamp_a.toBits() != f.entity(1).toBits());
}

test "anim: one prefab instanced twice, each instance's timeline reaches its own entities" {
    var f = try Fx.create(.{ .gpa = alloc, .text = hall_scene });
    defer f.destroy();
    const lamp_a = kid(f, f.entity(4), "Lamp");
    const lamp_b = kid(f, f.entity(8), "Lamp");
    try std.testing.expect(lamp_a.toBits() != lamp_b.toBits());
    for (0..70) |_| f.step();
    try std.testing.expectEqual(@as(u32, 0x40a00000), bits(f.rig(lamp_a).f));
    try std.testing.expectEqual(@as(i32, 9), f.rig(kid(f, lamp_a, "Bulb")).n);
    try std.testing.expectEqual(Vec2.v(1, 2), f.rig(f.entity(4)).p2);
    try std.testing.expectEqual(@as(f32, 0), f.rig(lamp_b).f);
    try std.testing.expectEqual(@as(i32, 0), f.rig(kid(f, lamp_b, "Bulb")).n);
    f.world.get(anim.TimelinePlayer, f.entity(8)).?.play();
    for (0..70) |_| f.step();
    try std.testing.expectEqual(@as(u32, 0x40a00000), bits(f.rig(lamp_b).f));
    try std.testing.expectEqual(@as(i32, 9), f.rig(kid(f, lamp_b, "Bulb")).n);
    try std.testing.expectEqual(Vec2.v(1, 2), f.rig(f.entity(8)).p2);
    try std.testing.expectEqual(@as(f32, 3), f.rig(f.entity(1)).f);
}

test "anim: a scene with prefab instances saved and reloaded binds the same, and replays byte for byte" {
    var h: [3]u64 = undefined;
    for (0..2) |k| {
        var f = try Fx.create(.{ .gpa = alloc, .text = hall_scene });
        defer f.destroy();
        var eh: StateHash = .{};
        (f).run(100, &eh);
        h[k] = worldHash(f);
    }
    try std.testing.expectEqual(h[0], h[1]);

    var a = try Fx.create(.{ .gpa = alloc, .text = hall_scene });
    defer a.destroy();
    var eh: StateHash = .{};
    (a).run(30, &eh);
    const mid = try a.saved();
    defer alloc.free(mid);
    const mid_z = try scene.dupeZ(alloc, mid);
    defer alloc.free(mid_z);
    var b = try Fx.create(.{ .gpa = alloc, .text = mid_z, .pad = 5 });
    defer b.destroy();
    (a).run(70, &eh);
    (b).run(70, &eh);
    try std.testing.expectEqual(@as(u32, 0x40400000), bits(b.rig(b.entity(1)).f));
    try std.testing.expectEqual(@as(u32, 0x40a00000), bits(b.rig(kid(b, b.entity(4), "Lamp")).f));
    try std.testing.expectEqual(@as(f32, 0), b.rig(kid(b, b.entity(8), "Lamp")).f);
    try std.testing.expectEqual(b.rig(kid(b, b.entity(4), "Lamp")).f, a.rig(kid(a, a.entity(4), "Lamp")).f);
}

fn failureOf(text: [:0]const u8) !?[]const u8 {
    const f = try Fx.create(.{ .gpa = alloc, .text = text });
    defer f.destroy();
    f.step();
    for (f.events()) |ev| if (ev.kind == .timeline_failed) return try alloc.dupe(u8, ev.name);
    return null;
}

test "anim: a missing name and a duplicate name fail the player with the track and both entities" {
    const missing = (try failureOf(
        \\.{ .version = 1, .entities = .{
        \\    .{ .id = 3, .name = "director", .components = .{ .Rig = .{}, .TimelinePlayer = .{ .asset = "anim/director_missing.timeline" } } },
        \\} }
    )).?;
    defer alloc.free(missing);
    try std.testing.expectEqualStrings("anim/director_missing.timeline: track 0 (Rig.f): no entity called 'Nope' in this scene", missing);

    const twin = (try failureOf(
        \\.{ .version = 1, .entities = .{
        \\    .{ .id = 1, .name = "Lamp", .components = .{ .Rig = .{} } },
        \\    .{ .id = 2, .name = "Bulb", .components = .{ .Rig = .{}, .ChildOf = .{ .parent = 1 } } },
        \\    .{ .id = 3, .name = "director", .components = .{ .Rig = .{}, .TimelinePlayer = .{ .asset = "anim/director.timeline" } } },
        \\    .{ .id = 5, .name = "Lamp", .components = .{ .Rig = .{}, .ChildOf = .{ .parent = 3 } } },
        \\} }
    )).?;
    defer alloc.free(twin);
    try std.testing.expectEqualStrings("anim/director.timeline: track 0 (Rig.f): 'Lamp' is called by 2 entities in this scene: scene id 1 (no parent) and scene id 5 (parent 'director')", twin);

    const inst = (try failureOf(
        \\.{ .version = 1, .entities = .{
        \\    .{ .id = 1, .name = "Hall", .components = .{ .Rig = .{} } },
        \\    .{ .id = 4, .name = "doorA", .prefab = "prefabs/door.scene", .components = .{ .TimelinePlayer = .{ .asset = "anim/lamp_missing.timeline" } } },
        \\} }
    )).?;
    defer alloc.free(inst);
    try std.testing.expectEqualStrings("anim/lamp_missing.timeline: track 0 (Rig.f): no entity called 'Hall' in this prefab instance", inst);
}

test "anim: Anim.find and tween paths with #Name take the scope from the entity they are given" {
    var f = try Fx.create(.{ .gpa = alloc, .text = hall_scene });
    defer f.destroy();
    const an = f.an();
    const director = f.entity(3);
    try std.testing.expect((try an.find(director, "#Lamp")).toBits() == f.entity(1).toBits());
    try std.testing.expect((try an.find(director, "#Lamp/Bulb")).toBits() == f.entity(2).toBits());
    try std.testing.expect((try an.find(f.entity(1), "Bulb")).toBits() == f.entity(2).toBits());
    const lamp_b = kid(f, f.entity(8), "Lamp");
    try std.testing.expect((try an.find(kid(f, lamp_b, "Bulb"), "#Lamp")).toBits() == lamp_b.toBits());
    try std.testing.expectError(error.NotFound, an.find(director, "#Nope"));
    try std.testing.expectEqualStrings("anim: '#Nope': no entity called 'Nope' in this scene", an.message());
    try std.testing.expectError(error.NotFound, an.find(director, "#Lamp/Wick"));
    try std.testing.expectEqualStrings("anim: '#Lamp/Wick': no child 'Wick' under 'Lamp'", an.message());

    var cmd = f.world.commands();
    try an.tween(.{ .cmd = &cmd, .target = director, .path = "#Lamp.Rig.small", .to = .of(7), .seconds = 0.5 });
    try an.tween(.{ .cmd = &cmd, .target = kid(f, lamp_b, "Bulb"), .path = "#Lamp/Bulb.Rig.n", .to = .of(4), .seconds = 0.5 });
    try std.testing.expectError(error.NotFound, an.tween(.{ .cmd = &cmd, .target = director, .path = "#Nope.Rig.f", .to = .of(7.0), .seconds = 0.5 }));
    try std.testing.expectError(error.UnknownField, an.tween(.{ .cmd = &cmd, .target = director, .path = "#Lamp", .to = .of(7.0), .seconds = 0.5 }));
    try std.testing.expectError(error.UnknownField, an.tween(.{ .cmd = &cmd, .target = director, .path = "#Lamp.Rig.zzz", .to = .of(7.0), .seconds = 0.5 }));
    for (0..30) |_| f.step();
    try std.testing.expectEqual(@as(u8, 7), f.rig(f.entity(1)).small);
    try std.testing.expectEqual(@as(i32, 4), f.rig(kid(f, lamp_b, "Bulb")).n);
    try std.testing.expectEqual(@as(usize, 2), countOf(f.events(), .tween_done));
}

const Limb = struct { at: Vec2 = .{}, bend: f32 = 0, tips: [2]Vec3 = @splat(.{}), name: []const u8 = "" };
const Mode = enum { a, b };
const Odd = struct {
    wide: f64 = 0,
    big: i64 = 0,
    tiny: i8 = 0,
    on: bool = false,
    mode: Mode = .a,
    area: m.Rect = .{},
    who: Entity = Entity.null_entity,
    maybe: ?f32 = null,
    names: []const []const u8 = &.{},
    pts: [3]Vec2 = @splat(.{}),
    tags: [2]Mode = @splat(.a),
    limb: Limb = .{},
    limbs: [2]Limb = @splat(.{}),
    val: anim.Value = .{ .float = 0 },
    x: f32 = 0,
};

const Listed = struct {
    paths: std.ArrayList([]u8) = .empty,
    slots: std.ArrayList(anim.Slot) = .empty,

    fn add(ctx: *anyopaque, path: []const u8, slot: anim.Slot) void {
        const l: *Listed = @ptrCast(@alignCast(ctx));
        l.paths.append(alloc, alloc.dupe(u8, path) catch @panic("oom")) catch @panic("oom");
        l.slots.append(alloc, slot) catch @panic("oom");
    }

    fn find(l: *const Listed, path: []const u8) ?anim.Slot {
        for (l.paths.items, l.slots.items) |p, s| if (std.mem.eql(u8, p, path)) return s;
        return null;
    }

    fn deinit(l: *Listed) void {
        for (l.paths.items) |p| alloc.free(p);
        l.paths.deinit(alloc);
        l.slots.deinit(alloc);
    }
};

const path_tails = [_][]const u8{ "", ".x", ".y", ".z", ".w", ".r", ".g", ".b", ".a", ".0", ".1", ".2", ".3", ".4", ".00", ".01", ".+1", ".1_0", ".pos", ".size", ".xy", ".0.x", ".x.x", ".at", ".float", "." };

fn expectSameAnswer(reg: *const scene.Registry, listed: *const Listed, path: []const u8, seen: *Listed) !void {
    var diag: scene.Diag = .{};
    const want = listed.find(path);
    if (value.resolve(reg, path, &diag)) |slot| {
        const w = want orelse {
            log.err("resolve takes '{s}', which the list lacks\n", .{path});
            return error.TestUnexpectedResult;
        };
        try std.testing.expectEqual(w, slot);
        if (seen.find(path) == null) Listed.add(seen, path, slot);
    } else |_| {
        if (want != null) {
            log.err("the list has '{s}', which resolve refuses: {s}\n", .{ path, diag.message() });
            return error.TestUnexpectedResult;
        }
    }
}

fn tryPaths(reg: *const scene.Registry, listed: *const Listed, f: *const scene.Field, prefix: []const u8, seen: *Listed) !void {
    for (f.fields) |*sf| {
        var buf: [300]u8 = undefined;
        const base = try std.mem.print(&buf, "{s}.{s}", .{ prefix, sf.name });
        for (path_tails) |tail| {
            var pb: [320]u8 = undefined;
            try expectSameAnswer(reg, listed, try std.mem.print(&pb, "{s}{s}", .{ base, tail }), seen);
        }
        for (0..sf.len + 2) |i| {
            var pb: [320]u8 = undefined;
            try expectSameAnswer(reg, listed, try std.mem.print(&pb, "{s}.{d}", .{ base, i }), seen);
        }
        try tryPaths(reg, listed, sf, base, seen);
        if (sf.elem) |el| try tryPaths(reg, listed, el, base, seen);
    }
}

test "anim: the paths animatableFields lists are the paths resolve accepts, with the same slots (table test: every field shape times every way to end a path)" {
    const reg = scene.Registry.init(.{ Rig, Odd, tr.Transform2D, tr.ChildOf } ++ anim.components);
    var total: usize = 0;
    for (reg.entries, 0..) |*en, i| {
        var listed: Listed = .{};
        defer listed.deinit();
        value.animatableFields(&reg, i, .{ .ctx = &listed, .add = Listed.add });
        for (listed.paths.items, listed.slots.items, 0..) |p, s, k| {
            var diag: scene.Diag = .{};
            try std.testing.expectEqual(s, try value.resolve(&reg, p, &diag));
            for (listed.paths.items[0..k]) |earlier| try std.testing.expect(!std.mem.eql(u8, earlier, p));
        }
        var seen: Listed = .{};
        defer seen.deinit();
        try tryPaths(&reg, &listed, &en.fields, en.name, &seen);
        try expectSameAnswer(&reg, &listed, en.name, &seen);
        try std.testing.expectEqual(listed.paths.items.len, seen.paths.items.len);
        total += seen.paths.items.len;
    }
    var odd: Listed = .{};
    defer odd.deinit();
    value.animatableFields(&reg, reg.find("Odd").?, .{ .ctx = &odd, .add = Listed.add });
    for ([_][]const u8{ "Odd.wide", "Odd.big", "Odd.tiny", "Odd.on", "Odd.pts.2", "Odd.limb.at", "Odd.limb.at.y", "Odd.limb.bend", "Odd.limb.tips.1", "Odd.x" }) |p| try std.testing.expect(odd.find(p) != null);
    for ([_][]const u8{ "Odd.mode", "Odd.area", "Odd.area.pos", "Odd.who", "Odd.maybe", "Odd.names", "Odd.pts", "Odd.pts.3", "Odd.pts.0.x", "Odd.tags.0", "Odd.limb", "Odd.limb.name", "Odd.limbs.0", "Odd.limbs.0.bend", "Odd.val", "Odd.val.float" }) |p| try std.testing.expect(odd.find(p) == null);
    try std.testing.expectEqual(anim.Value.Kind.float, odd.find("Odd.limb.at.y").?.kind);
    try std.testing.expect(total > 60);
}

const Counter = struct {
    fired: u32 = 0,
    last_tag: u32 = 0,

    fn call(ctx: *anyopaque, tag: u32) void {
        const c: *Counter = @ptrCast(@alignCast(ctx));
        c.fired += 1;
        c.last_tag = tag;
    }

    fn callback(c: *Counter) anim.Callback {
        return .{ .f = call, .ctx = c };
    }
};

fn stepScaled(f: *Fx, scaled: f32) void {
    f.world.updateScaled(scaled, dt);
    f.last = f.world.resource(AnimEvents).?.read(&f.cursor);
    f.tick += 1;
}

test "anim: a delayed call fires once, on the tick its time ends, with its tag and its callback" {
    var f = try Fx.create(.{ .gpa = alloc, .text = rig_only });
    defer f.destroy();
    var counter: Counter = .{};
    var cmd = f.world.commands();
    _ = f.an().after(&cmd, 0.5, .{ .tag = 7, .callback = counter.callback() });

    var fired_tick: u32 = 0;
    var events: usize = 0;
    while (f.tick < 120) {
        f.step();
        const n = countOf(f.events(), .call_done);
        events += n;
        if (n > 0) {
            fired_tick = f.tick;
            try std.testing.expectEqual(@as(u32, 7), f.events()[0].tag);
        }
    }
    try std.testing.expectEqual(@as(u32, 30), fired_tick);
    try std.testing.expectEqual(@as(usize, 1), events);
    try std.testing.expectEqual(@as(u32, 1), counter.fired);
    try std.testing.expectEqual(@as(u32, 7), counter.last_tag);
    try std.testing.expectEqual(@as(usize, 0), f.world.query(.{anim.DelayedCall}).count());
}

test "anim: a cancelled delayed call never fires, and cancelling one that has fired changes nothing" {
    var f = try Fx.create(.{ .gpa = alloc, .text = rig_only });
    defer f.destroy();
    var counter: Counter = .{};
    var cmd = f.world.commands();
    const slow = f.an().after(&cmd, 0.5, .{ .tag = 1, .callback = counter.callback() });
    const quick = f.an().after(&cmd, 0.1, .{ .tag = 2, .callback = counter.callback() });
    for (0..10) |_| f.step();
    f.an().cancelCall(slow);
    f.step();
    try std.testing.expectEqual(@as(usize, 1), countOf(f.events(), .call_cancelled));
    var done: usize = 0;
    for (0..120) |_| {
        f.step();
        done += countOf(f.events(), .call_done);
    }
    try std.testing.expectEqual(@as(usize, 0), done);
    try std.testing.expectEqual(@as(u32, 1), counter.fired);
    try std.testing.expectEqual(@as(u32, 2), counter.last_tag);
    f.an().cancelCall(quick);
    f.step();
    f.step();
    try std.testing.expectEqual(@as(usize, 0), countOf(f.events(), .call_cancelled));
}

test "anim: a call cancelled in the tick it was made does not fire" {
    var f = try Fx.create(.{ .gpa = alloc, .text = rig_only });
    defer f.destroy();
    var counter: Counter = .{};
    var cmd = f.world.commands();
    const id = f.an().after(&cmd, 0.05, .{ .callback = counter.callback() });
    f.an().cancelCall(id);
    for (0..60) |_| f.step();
    try std.testing.expectEqual(@as(u32, 0), counter.fired);
}

test "anim: unscaled tweens and calls keep running under a time scale of 0, scaled ones wait" {
    var f = try Fx.create(.{ .gpa = alloc, .text = rig_only });
    defer f.destroy();
    const e = f.entity(1);
    var scaled_count: Counter = .{};
    var real_count: Counter = .{};
    var cmd = f.world.commands();
    try f.an().tween(.{ .cmd = &cmd, .target = e, .path = "Rig.f", .to = .of(10.0), .seconds = 0.5 });
    try f.an().tween(.{ .cmd = &cmd, .target = e, .path = "Rig.n", .to = .of(100), .seconds = 0.5, .unscaled = true });
    _ = f.an().after(&cmd, 0.25, .{ .callback = scaled_count.callback() });
    _ = f.an().after(&cmd, 0.25, .{ .unscaled = true, .callback = real_count.callback() });

    f.step();
    for (0..29) |_| stepScaled(f, 0);
    try std.testing.expectApproxEqAbs(@as(f32, 10.0 / 30.0), f.rig(e).f, 1e-5);
    try std.testing.expectEqual(@as(i32, 100), f.rig(e).n);
    try std.testing.expectEqual(@as(u32, 0), scaled_count.fired);
    try std.testing.expectEqual(@as(u32, 1), real_count.fired);
    try std.testing.expectEqual(@as(usize, 1), tweenCount(f));

    for (0..29) |_| f.step();
    try std.testing.expectEqual(@as(f32, 10), f.rig(e).f);
    try std.testing.expectEqual(@as(u32, 1), scaled_count.fired);
    try std.testing.expectEqual(@as(u32, 1), real_count.fired);
}

test "anim: a value that is not a component field is tweened as a field of a component on a named entity" {
    var f = try Fx.create(.{ .gpa = alloc, .text = screen_scene });
    defer f.destroy();
    const other = f.entity(2);
    var cmd = f.world.commands();
    try f.an().tween(.{ .cmd = &cmd, .target = other, .path = "#Screen.Rig.f", .to = .of(1.0), .seconds = 0.5 });
    for (0..30) |_| f.step();
    try std.testing.expectEqual(@as(f32, 1), f.rig(f.entity(1)).f);
    try std.testing.expectEqual(@as(f32, 0), f.rig(other).f);
}

const screen_scene =
    \\.{
    \\    .version = 1,
    \\    .entities = .{
    \\        .{ .id = 1, .name = "Screen", .components = .{ .Rig = .{} } },
    \\        .{ .id = 2, .name = "Other", .components = .{ .Rig = .{} } },
    \\    },
    \\}
    \\
;

const call_scene =
    \\.{
    \\    .version = 1,
    \\    .entities = .{
    \\        .{
    \\            .id = 1,
    \\            .components = .{
    \\                .DelayedCall = .{ .delay = 0.5, .tag = 9, .id = 3, .elapsed = 0.25 },
    \\            },
    \\        },
    \\    },
    \\}
    \\
;

test "anim: a delayed call in a scene round trips with its state and sends its event after a reload" {
    try expectRoundTripText(call_scene);
    var f = try Fx.create(.{ .gpa = alloc, .text = call_scene });
    defer f.destroy();
    var done_tick: u32 = 0;
    while (f.tick < 60) {
        f.step();
        if (countOf(f.events(), .call_done) > 0) {
            done_tick = f.tick;
            try std.testing.expectEqual(@as(u32, 9), f.events()[0].tag);
        }
    }
    try std.testing.expectEqual(@as(u32, 15), done_tick);
}

const two_calls_scene =
    \\.{
    \\    .version = 1,
    \\    .entities = .{
    \\        .{
    \\            .id = 1,
    \\            .components = .{
    \\                .DelayedCall = .{ .delay = 0.5, .tag = 1 },
    \\            },
    \\        },
    \\        .{
    \\            .id = 2,
    \\            .components = .{
    \\                .DelayedCall = .{ .delay = 0.5, .tag = 2 },
    \\            },
    \\        },
    \\    },
    \\}
    \\
;

test "anim: delayed calls loaded from a scene get distinct ids, so one can be cancelled and the other fires" {
    var f = try Fx.create(.{ .gpa = alloc, .text = two_calls_scene });
    defer f.destroy();
    f.step();
    const a = f.world.get(anim.DelayedCall, f.entity(1)).?.id;
    const b = f.world.get(anim.DelayedCall, f.entity(2)).?.id;
    try std.testing.expect(a != 0 and b != 0 and a != b);
    f.an().cancelCall(a);
    var tags: [2]u32 = .{ 0, 0 };
    var n: usize = 0;
    for (0..60) |_| {
        f.step();
        for (f.events()) |ev| if (ev.kind == .call_done and n < 2) {
            tags[n] = ev.tag;
            n += 1;
        };
    }
    try std.testing.expectEqual(@as(usize, 1), n);
    try std.testing.expectEqual(@as(u32, 2), tags[0]);
}

const Maker = struct {
    ran: bool = false,
    target: Entity = Entity.null_entity,

    fn call(w: *ecs.World) void {
        const maker = w.resource(Maker).?;
        if (maker.ran) return;
        maker.ran = true;
        var cmd = w.commands();
        _ = w.resource(anim.Anim).?.after(&cmd, 0.5, .{ .tag = 3 });
    }

    fn tween(w: *ecs.World) void {
        const maker = w.resource(Maker).?;
        if (maker.ran) return;
        maker.ran = true;
        var cmd = w.commands();
        w.resource(anim.Anim).?.tween(.{ .cmd = &cmd, .target = maker.target, .path = "Rig.f", .to = .of(10.0), .seconds = 0.5 }) catch |err| @panic(@errorName(err));
    }
};

test "anim: a call made by a system after the step fires on the tick its delay says" {
    var f = try Fx.create(.{ .gpa = alloc, .text = rig_only });
    defer f.destroy();
    f.world.insertResource(Maker{});
    f.world.addSystem(.update, Maker.call);
    var fired: u32 = 0;
    while (f.tick < 60) {
        f.step();
        if (countOf(f.events(), .call_done) > 0) fired = f.tick;
    }
    try std.testing.expectEqual(@as(u32, 30), fired);
}

test "anim: a tween made by a system after the step ends on the tick its duration says, exactly on its target" {
    var f = try Fx.create(.{ .gpa = alloc, .text = rig_only });
    defer f.destroy();
    const target = f.entity(1);
    f.world.insertResource(Maker{ .target = target });
    f.world.addSystem(.update, Maker.tween);
    var done: u32 = 0;
    while (f.tick < 60) {
        f.step();
        if (countOf(f.events(), .tween_done) > 0) done = f.tick;
    }
    try std.testing.expectEqual(@as(u32, 30), done);
    try std.testing.expectEqual(@as(u32, 0x41200000), bits(f.rig(target).f));
}

test "anim: a call made by the game between ticks counts from the next tick, after earlier ticks have run" {
    var f = try Fx.create(.{ .gpa = alloc, .text = rig_only });
    defer f.destroy();
    for (0..5) |_| f.step();
    var cmd = f.world.commands();
    _ = f.an().after(&cmd, 0.5, .{ .tag = 4 });
    const made = f.tick;
    var fired: u32 = 0;
    while (f.tick < made + 60) {
        f.step();
        if (countOf(f.events(), .call_done) > 0) fired = f.tick - made;
    }
    try std.testing.expectEqual(@as(u32, 30), fired);
}

test "anim: a call and a tween made by a system before the step in the same phase also count from that tick" {
    const reg = registry();
    var w = try ecs.World.init(.{ .gpa = alloc, .threads = 0, .link = null });
    defer w.deinit();
    w.insertResource(Maker{});
    w.addSystem(.update, Maker.call);
    anim.install(&w, .{ .registry = &reg, .source = embedded.source() });
    var fired: u32 = 0;
    var cursor: AnimEvents.Cursor = .{};
    for (1..61) |tick| {
        w.update(dt);
        for (w.resource(AnimEvents).?.read(&cursor)) |ev| if (ev.kind == .call_done) {
            fired = @intCast(tick);
        };
    }
    try std.testing.expectEqual(@as(u32, 30), fired);

    var w2 = try ecs.World.init(.{ .gpa = alloc, .threads = 0, .link = null });
    defer w2.deinit();
    w2.insertResource(Maker{ .target = w2.spawn(.{Rig{}}) });
    w2.addSystem(.update, Maker.tween);
    anim.install(&w2, .{ .registry = &reg, .source = embedded.source() });
    var done: u32 = 0;
    var cursor2: AnimEvents.Cursor = .{};
    for (1..61) |tick| {
        w2.update(dt);
        for (w2.resource(AnimEvents).?.read(&cursor2)) |ev| if (ev.kind == .tween_done) {
            done = @intCast(tick);
        };
    }
    try std.testing.expectEqual(@as(u32, 30), done);
}

fn occurrences(text: []const u8, needle: []const u8) usize {
    return std.mem.count(u8, text, needle);
}

test "anim: two scenes loaded into one world each reach their own #Gate, through a save and reload, and a clash inside one scene still fails" {
    var f = try Fx.create(.{ .gpa = alloc, .text = null });
    defer f.destroy();
    var scenes = scene.Scenes.init(alloc, &f.world, &f.prefabs);
    defer scenes.deinit();
    const a = try scenes.load("scenes/a.scene", .{});
    const b = try scenes.load("scenes/b.scene", .{});
    try std.testing.expect(a.scope != b.scope);
    const an = f.an();

    const dir_a = a.find(2).?;
    const dir_b = b.find(2).?;
    var cmd = f.world.commands();
    try an.tween(.{ .cmd = &cmd, .target = dir_a, .path = "#Gate.Rig.n", .to = .of(7), .seconds = 0.25 });
    try an.tween(.{ .cmd = &cmd, .target = dir_b, .path = "#Gate.Rig.n", .to = .of(9), .seconds = 0.25 });

    var notes: scene.Notes = .{};
    anim.TimelinePlayer.sceneNotes(f.world.get(anim.TimelinePlayer, dir_a).?, &f.world, dir_a, &notes);
    anim.TimelinePlayer.sceneNotes(f.world.get(anim.TimelinePlayer, dir_b).?, &f.world, dir_b, &notes);
    try std.testing.expectEqual(@as(usize, 2), notes.len);
    try std.testing.expect(notes.all()[0].ok and notes.all()[1].ok);
    try std.testing.expectEqualStrings("track 0 Rig.f: Gate", notes.all()[0].message());

    for (0..30) |_| f.step();
    var gate_a = a.find(1).?;
    var gate_b = b.find(1).?;
    try std.testing.expectEqual(@as(i32, 7), f.rig(gate_a).n);
    try std.testing.expectEqual(@as(i32, 9), f.rig(gate_b).n);
    try std.testing.expect(f.rig(gate_a).f > 1);
    try std.testing.expectApproxEqRel(f.rig(gate_a).f * 2, f.rig(gate_b).f, 0.01);
    try std.testing.expectEqual(@as(f32, 0), f.rig(dir_a).f);
    for (f.events()) |ev| try std.testing.expect(ev.kind != .timeline_failed);

    var text: std.Io.Writer.Allocating = .init(alloc);
    defer text.deinit();
    try scene.save(&f.world, &f.prefabs, &text.writer, .{ .scope = a.scope });
    try std.testing.expectEqual(@as(usize, 1), occurrences(text.written(), ".name = \"Gate\""));
    try std.testing.expectEqual(@as(usize, 1), occurrences(text.written(), "anim/gate_a.timeline"));

    const before_a = f.rig(gate_a).f;
    const before_b = f.rig(gate_b).f;
    try scene.reload(&f.world, &f.prefabs, a, "scenes/a.scene", .{});
    try std.testing.expect(!f.world.isAlive(gate_a));
    try std.testing.expect(f.world.isAlive(gate_b));
    gate_a = a.find(1).?;
    gate_b = b.find(1).?;
    try std.testing.expectEqual(@as(u32, a.scope), f.world.get(scene.SceneId, gate_a).?.scope);
    for (0..10) |_| f.step();
    try std.testing.expect(f.rig(gate_a).f > before_a);
    try std.testing.expect(f.rig(gate_b).f > before_b);
    try std.testing.expectApproxEqRel(f.rig(gate_a).f * 2, f.rig(gate_b).f, 0.01);
    for (f.events()) |ev| try std.testing.expect(ev.kind != .timeline_failed);

    const twice = try scenes.load("scenes/twice.scene", .{});
    f.step();
    var failed: ?[]const u8 = null;
    for (f.events()) |ev| if (ev.kind == .timeline_failed) {
        failed = ev.name;
    };
    try std.testing.expectEqualStrings("anim/gate_a.timeline: track 0 (Rig.f): 'Gate' is called by 2 entities in this scene: scene id 1 (no parent) and scene id 2 (no parent)", failed.?);
    _ = twice;
}

test "anim: two Scenes on one world get distinct scopes, so each scene's #Gate binds to its own" {
    var f = try Fx.create(.{ .gpa = alloc, .text = null });
    defer f.destroy();
    var first = scene.Scenes.init(alloc, &f.world, &f.prefabs);
    defer first.deinit();
    var second = scene.Scenes.init(alloc, &f.world, &f.prefabs);
    defer second.deinit();
    const a = try first.load("scenes/a.scene", .{});
    const b = try second.load("scenes/b.scene", .{});
    try std.testing.expect(a.scope != b.scope);
    try std.testing.expect(a.scope != 0 and b.scope != 0);
    for (0..30) |_| f.step();
    for (f.events()) |ev| try std.testing.expect(ev.kind != .timeline_failed);
    const fa = f.rig(a.find(1).?).f;
    try std.testing.expect(fa > 1);
    try std.testing.expectApproxEqRel(fa * 2, f.rig(b.find(1).?).f, 0.01);
    try std.testing.expectEqual(@as(f32, 0), f.rig(a.find(2).?).f);
    try std.testing.expectEqual(@as(f32, 0), f.rig(b.find(2).?).f);
}

const SeenEvents = struct { count: usize = 0 };

fn recordSeenEvents(in: ecs.EventReader(anim.Event), seen: ecs.ResMut(SeenEvents)) void {
    seen.get().count = in.read().len;
}

test "anim: a system in the set .react added before anim.install sees the events of the tick they happen in" {
    const reg = registry();
    var w = try ecs.World.init(.{ .gpa = alloc, .threads = 0, .link = null });
    defer w.deinit();
    w.insertResource(SeenEvents{});
    w.addSystemIn(.update, .react, "test.record", recordSeenEvents);
    anim.install(&w, .{ .registry = &reg, .source = embedded.source() });
    var cmd = w.commands();
    _ = w.resource(anim.Anim).?.after(&cmd, 0.5, .{ .tag = 7 });
    var fired: usize = 0;
    var cursor: AnimEvents.Cursor = .{};
    for (0..60) |_| {
        w.update(dt);
        const now = w.resource(AnimEvents).?.read(&cursor).len;
        try std.testing.expectEqual(now, w.resource(SeenEvents).?.count);
        fired += now;
    }
    try std.testing.expectEqual(@as(usize, 1), fired);
}
