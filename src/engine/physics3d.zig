//! 3D physics seam, shaped after Jolt's BodyInterface so a Jolt backend can drop in.
//!
//! Game code talks only to `World3D`. Today it is backed by `RefBackend`, a tiny
//! reference implementation (AABB bodies, gravity, ray casts) that keeps the API exercised.
//!
//! To plug in Jolt:
//!   1. Add `joltc` (C API for Jolt) as a lazy dependency in build.zig.zon and compile it
//!      plus JoltPhysics' C++ sources when `-Djolt=true`.
//!   2. Write `physics3d_jolt.zig` exposing the same functions as `RefBackend`, mapping
//!      BodyDesc -> JPH_BodyCreationSettings, step() -> JPH_PhysicsSystem_Update, and
//!      raycast() -> JPH_NarrowPhaseQuery_CastRay.
//!   3. Flip `Backend` below to that file under `build_options.jolt`.
//! Units match Jolt: metres, y up, right-handed. Convert from the 2D pixel space with
//! `pixels_per_metre` when mixing the two.
const std = @import("std");
const build_options = @import("build_options");

pub const pixels_per_metre: f32 = 48.0;

pub const Vec3 = extern struct {
    x: f32 = 0,
    y: f32 = 0,
    z: f32 = 0,

    pub fn add(a: Vec3, b: Vec3) Vec3 {
        return .{ .x = a.x + b.x, .y = a.y + b.y, .z = a.z + b.z };
    }
    pub fn sub(a: Vec3, b: Vec3) Vec3 {
        return .{ .x = a.x - b.x, .y = a.y - b.y, .z = a.z - b.z };
    }
    pub fn scale(a: Vec3, k: f32) Vec3 {
        return .{ .x = a.x * k, .y = a.y * k, .z = a.z * k };
    }
};

pub const Quat = extern struct { x: f32 = 0, y: f32 = 0, z: f32 = 0, w: f32 = 1 };

pub const MotionType = enum { static, kinematic, dynamic };

pub const Shape = union(enum) {
    box: Vec3, // half extents
    sphere: f32, // radius
    capsule: struct { half_height: f32, radius: f32 },
};

pub const BodyDesc = struct {
    shape: Shape,
    motion: MotionType = .static,
    position: Vec3 = .{},
    rotation: Quat = .{},
    layer: u16 = 0,
};

pub const BodyHandle = enum(u32) { invalid = std.math.maxInt(u32), _ };

pub const RayHit = struct { body: BodyHandle, point: Vec3, fraction: f32 };

/// Reference backend: axis-aligned bounds, explicit Euler, no contacts between bodies.
pub const RefBackend = struct {
    const Body = struct { desc: BodyDesc, vel: Vec3 = .{}, alive: bool = true };
    bodies: std.ArrayList(Body) = .empty,
    gravity: Vec3 = .{ .y = -9.81 },

    pub fn init() RefBackend {
        return .{};
    }
    pub fn deinit(w: *RefBackend) void {
        w.bodies.deinit(std.heap.c_allocator);
    }
    pub fn addBody(w: *RefBackend, d: BodyDesc) BodyHandle {
        w.bodies.append(std.heap.c_allocator, .{ .desc = d }) catch return .invalid;
        return @enumFromInt(w.bodies.items.len - 1);
    }
    pub fn removeBody(w: *RefBackend, h: BodyHandle) void {
        w.bodies.items[@intFromEnum(h)].alive = false;
    }
    pub fn position(w: *RefBackend, h: BodyHandle) Vec3 {
        return w.bodies.items[@intFromEnum(h)].desc.position;
    }
    pub fn setPosition(w: *RefBackend, h: BodyHandle, p: Vec3) void {
        w.bodies.items[@intFromEnum(h)].desc.position = p;
    }
    pub fn setVelocity(w: *RefBackend, h: BodyHandle, v: Vec3) void {
        w.bodies.items[@intFromEnum(h)].vel = v;
    }
    pub fn step(w: *RefBackend, dt: f32) void {
        for (w.bodies.items) |*b| {
            if (!b.alive or b.desc.motion == .static) continue;
            if (b.desc.motion == .dynamic) b.vel = b.vel.add(w.gravity.scale(dt));
            b.desc.position = b.desc.position.add(b.vel.scale(dt));
        }
    }
    pub fn raycast(w: *RefBackend, from: Vec3, to: Vec3) ?RayHit {
        var best: ?RayHit = null;
        const d = to.sub(from);
        for (w.bodies.items, 0..) |b, i| {
            if (!b.alive) continue;
            const he: Vec3 = switch (b.desc.shape) {
                .box => |e| e,
                .sphere => |r| .{ .x = r, .y = r, .z = r },
                .capsule => |cp| .{ .x = cp.radius, .y = cp.half_height + cp.radius, .z = cp.radius },
            };
            const lo = b.desc.position.sub(he);
            const hi = b.desc.position.add(he);
            var t0: f32 = 0;
            var t1: f32 = 1;
            inline for (.{ "x", "y", "z" }) |ax| {
                const o = @field(from, ax);
                const dd = @field(d, ax);
                if (@abs(dd) < 1e-9) {
                    if (o < @field(lo, ax) or o > @field(hi, ax)) t1 = -1;
                } else {
                    var a = (@field(lo, ax) - o) / dd;
                    var bb = (@field(hi, ax) - o) / dd;
                    if (a > bb) std.mem.swap(f32, &a, &bb);
                    t0 = @max(t0, a);
                    t1 = @min(t1, bb);
                }
            }
            if (t0 <= t1 and (best == null or t0 < best.?.fraction)) {
                best = .{ .body = @enumFromInt(i), .point = from.add(d.scale(t0)), .fraction = t0 };
            }
        }
        return best;
    }
};

pub const Backend = if (build_options.jolt)
    @compileError("-Djolt=true: the Jolt backend is not vendored yet; see the steps at the top of physics3d.zig")
else
    RefBackend;

/// The API game code uses for 3D physics.
pub const World3D = Backend;

test "reference backend: dynamic body falls and rays hit boxes" {
    var w = World3D.init();
    defer w.deinit();
    const floor = w.addBody(.{ .shape = .{ .box = .{ .x = 10, .y = 0.5, .z = 10 } } });
    const ball = w.addBody(.{ .shape = .{ .sphere = 0.5 }, .motion = .dynamic, .position = .{ .y = 5 } });
    for (0..30) |_| w.step(1.0 / 60.0);
    try std.testing.expect(w.position(ball).y < 5);
    const hit = w.raycast(.{ .y = 3 }, .{ .y = -3 }) orelse return error.NoHit;
    try std.testing.expectEqual(floor, hit.body);
}
