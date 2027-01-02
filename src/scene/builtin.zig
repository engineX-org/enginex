//! The components the engine registers for every game: `builtin_components`, the `components` of each module
//! the project profile builds (the 2D modules in a 2D build, all of them in a 3D build). A game lists only its own
//! components; `gameComponents` puts the two together and refuses a built-in listed twice.
//!
//!     pub const components = .{ Mover, Enemy };            // Game.components: the game's own
//!     const reg = scene.Registry.init(scene.gameComponents(.{ Mover, Enemy }));
const profile = @import("../profile.zig");
const reflect = @import("reflect.zig");
const registry = @import("registry.zig");
const std = @import("std");

const anim = @import("../anim/anim.zig");
const audio = @import("../audio.zig");
const behaviour = @import("../behaviour.zig");
const camera2d = @import("../camera2d/camera2d.zig");
const lights2d = @import("../lights2d.zig");
const mesh2d = @import("../mesh2d.zig");
const nav2d = @import("../nav2d/nav2d.zig");
const particles2d = @import("../particles2d.zig");
const physics2d = @import("../physics2d/physics2d.zig");
const skel2d = @import("../skel2d.zig");
const sprite2d = @import("../sprite2d.zig");
const steering = @import("../steering/steering.zig");
const tilemap2d = @import("../tilemap2d.zig");
const timer = @import("../timer.zig");
const transform = @import("../transform.zig");
const ui = @import("../ui/ui.zig");
const render3d = if (profile.has3d) @import("../render3d/render3d.zig") else struct {};
const physics3d = if (profile.has3d) @import("../physics3d/physics3d.zig") else struct {};
const nav3d = if (profile.has3d) @import("../nav3d/nav3d.zig") else struct {};

/// The built-in components of this build, in the order scene files write them: the 3D ones first.
pub const builtin_components = if (profile.has3d) three_d ++ shared else shared;

const shared = transform.components ++ camera2d.components ++ physics2d.components ++ sprite2d.components ++
    tilemap2d.components ++ lights2d.components ++ mesh2d.components ++ particles2d.components ++ skel2d.components ++
    anim.components ++ timer.components ++ nav2d.components ++ steering.components ++ audio.components ++ behaviour.components ++ ui.components;

const three_d = if (profile.has3d) render3d.components ++ physics3d.components ++ nav3d.components else .{};

const Group = struct { module: []const u8, names: []const []const u8 };

fn namesOf(comptime types: anytype) []const []const u8 {
    comptime {
        @setEvalBranchQuota(10_000);
        var out: [types.len][]const u8 = undefined;
        for (types, 0..) |T, i| out[i] = registry.nameOf(T);
        const fin = out;
        return &fin;
    }
}

const shared_groups = [_]Group{
    .{ .module = "transform", .names = namesOf(transform.components) },
    .{ .module = "camera2d", .names = namesOf(camera2d.components) },
    .{ .module = "physics2d", .names = namesOf(physics2d.components) },
    .{ .module = "sprite2d", .names = namesOf(sprite2d.components) },
    .{ .module = "tilemap2d", .names = namesOf(tilemap2d.components) },
    .{ .module = "lights2d", .names = namesOf(lights2d.components) },
    .{ .module = "mesh2d", .names = namesOf(mesh2d.components) },
    .{ .module = "particles2d", .names = namesOf(particles2d.components) },
    .{ .module = "skel2d", .names = namesOf(skel2d.components) },
    .{ .module = "anim", .names = namesOf(anim.components) },
    .{ .module = "timer", .names = namesOf(timer.components) },
    .{ .module = "nav2d", .names = namesOf(nav2d.components) },
    .{ .module = "steering", .names = namesOf(steering.components) },
    .{ .module = "audio", .names = namesOf(audio.components) },
    .{ .module = "behaviour", .names = namesOf(behaviour.components) },
    .{ .module = "ui", .names = namesOf(ui.components) },
};

const three_d_groups = [_]Group{
    .{ .module = "render3d", .names = &.{
        "Transform3D",      "Mesh3D",             "Animator3D",        "MorphWeights", "JointAttachment",
        "IkRig",            "DirectionalLight3D", "PointLight3D",      "SpotLight3D",  "Environment",
        "FogVolume",        "Decal",              "ReflectionProbe3D", "Terrain3D",    "GpuParticles3D",
        "ParticleCollider", "Trail3D",            "Line3D",            "Camera3D",     "CameraSwingArm3D",
        "FirstPerson",      "CameraShake3D",
    } },
    .{ .module = "physics3d", .names = &.{ "Body3D", "CharacterState3D" } },
    .{ .module = "nav3d", .names = &.{ "NavMesh3D", "NavAgent3D" } },
};

/// The built-ins and the game's own components, for `scene.Registry.init`. A built-in in `own` is a compile error.
pub fn gameComponents(comptime own: anytype) @TypeOf(builtin_components ++ own) {
    comptime {
        for (own) |T| {
            for (builtin_components) |B| {
                if (T == B) @compileError("scene: " ++ registry.nameOf(T) ++ " is a built-in component that enginex registers for every game; remove it from the game's components");
            }
        }
    }
    return builtin_components ++ own;
}

const Home = struct { module: []const u8, three_d: bool };

fn homeOf(name: []const u8) ?Home {
    for (shared_groups) |g| {
        for (g.names) |n| if (std.mem.eql(u8, n, name)) return .{ .module = g.module, .three_d = false };
    }
    for (three_d_groups) |g| {
        for (g.names) |n| if (std.mem.eql(u8, n, name)) return .{ .module = g.module, .three_d = true };
    }
    return null;
}

fn within(a: []const u8, b: []const u8, limit: usize) bool {
    if (std.ascii.eqlIgnoreCase(a, b)) return true;
    if (a.len > 48 or b.len > 48) return false;
    if (a.len > b.len + limit or b.len > a.len + limit) return false;
    var prev: [49]u8 = undefined;
    var cur: [49]u8 = undefined;
    for (0..b.len + 1) |j| prev[j] = @intCast(j);
    for (a, 0..) |ca, i| {
        cur[0] = @intCast(i + 1);
        for (b, 0..) |cb, j| {
            const sub = prev[j] + @intFromBool(std.ascii.toLower(ca) != std.ascii.toLower(cb));
            cur[j + 1] = @min(sub, @min(prev[j + 1], cur[j]) + 1);
        }
        prev = cur;
    }
    return prev[b.len] <= limit;
}

const max_close = 3;

fn closeNames(reg: *const registry.Registry, name: []const u8, out: *[max_close][]const u8) usize {
    const limit: usize = if (name.len <= 4) 1 else 2;
    var n: usize = 0;
    for (reg.entries) |en| {
        if (n == max_close) break;
        if (within(name, en.name, limit)) {
            out[n] = en.name;
            n += 1;
        }
    }
    for (shared_groups) |g| {
        for (g.names) |known| {
            if (n == max_close) break;
            if (!within(name, known, limit)) continue;
            if (reg.find(known) != null) continue;
            out[n] = known;
            n += 1;
        }
    }
    return n;
}

/// The error for a `.components` or `.remove` name the registry lacks.
pub fn unknown(ctx: *reflect.ReadCtx, loc: std.zig.Ast.Location, reg: *const registry.Registry, name: []const u8) error{InvalidScene} {
    if (homeOf(name)) |home| {
        if (home.three_d and !profile.has3d) {
            return ctx.fail(loc, ".{s} is a 3D component (enginex.{s}.components); this game builds the 2D profile, set `.profile = .@\"3d\"` in build.zig", .{ name, home.module });
        }
        return ctx.fail(loc, ".{s} is a built-in component (enginex.{s}.components) that this registry does not list; start it from `scene.builtin_components`", .{ name, home.module });
    }
    var close: [max_close][]const u8 = undefined;
    const n = closeNames(reg, name, &close);
    if (n == 0) return ctx.fail(loc, "unknown component .{s}", .{name});
    var buf: [256]u8 = undefined;
    var w: std.Io.Writer = .fixed(&buf);
    for (close[0..n], 0..) |c, i| w.print("{s}.{s}", .{ if (i == 0) "" else ", ", c }) catch break;
    return ctx.fail(loc, "unknown component .{s}; did you mean {s}?", .{ name, w.buffered() });
}

test "builtin: the module table lists every built-in of the build, in order" {
    comptime var expect: [builtin_components.len][]const u8 = undefined;
    comptime var i = 0;
    if (profile.has3d) {
        inline for (three_d_groups) |g| {
            inline for (g.names) |n| {
                expect[i] = n;
                i += 1;
            }
        }
    }
    inline for (shared_groups) |g| {
        inline for (g.names) |n| {
            expect[i] = n;
            i += 1;
        }
    }
    try std.testing.expectEqual(builtin_components.len, i);
    inline for (builtin_components, 0..) |T, k| try std.testing.expectEqualStrings(expect[k], registry.nameOf(T));
}

test "builtin: every built-in sets a scene_group, so only the game's own are listed under Game" {
    inline for (builtin_components) |T| {
        try std.testing.expect(@hasDecl(T, "scene_group"));
        try std.testing.expect(!std.mem.eql(u8, T.scene_group, registry.own_group));
    }
}
