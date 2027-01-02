//! `Line3D`: a ribbon of one width through a list of points, such as a fishing line, a rope or a cable. Every
//! tick it builds its triangles into a model of its own (`Models.fromVertices`) that the entity's `Mesh3D`
//! draws, so a line is lit, fogged, hidden by what stands in front of it, casts a shadow and has the motion
//! of its points in the velocity target, like any mesh.
const assets = @import("assets.zig");
const Assets = @import("../Assets.zig");
const cam3d = @import("../camera3d.zig");
const comps = @import("components.zig");
const data_files = @import("../data_files.zig");
const ecs = @import("../ecs/ecs.zig");
const fileio = @import("../fileio.zig");
const m = @import("../math.zig");
const m3 = @import("../math3d.zig");
const model_mod = @import("model.zig");
const std = @import("std");
const tr = @import("../transform.zig");

const Vec3 = m3.Vec3;
const alloc = fileio.alloc;

const default_points = [_]Vec3{ .{}, .{ .y = 1 } };

/// A ribbon of `width` through `points`, in the entity's space. The entity needs a `Transform3D`; it gets a
/// `Mesh3D` that draws the ribbon, which the line sets every tick and a scene file does not hold. Moving the
/// points every tick is what it is for: give `points` a new slice, or change the one it has.
pub const Line3D = struct {
    pub const scene_group = "Rendering";
    pub const scene_dims = .@"3d";
    pub const scene_derives = .{comps.Mesh3D};

    pub const Facing = enum {
        /// Towards the camera, around the line, so it looks as wide from every side: a rope or a cable.
        camera,
        /// Its front towards `up`, as far as the line allows: a strip of road or a ribbon on the ground.
        up,
    };

    /// The points the ribbon goes through, in order, in the entity's space. Fewer than two draw nothing.
    points: []const Vec3 = &default_points,
    /// Width of the ribbon, in the entity's units.
    width: f32 = 0.05,
    /// The colour of the ribbon (sRGB), which the material multiplies.
    color: m.Color = .{},
    /// 0 is a dielectric, 1 a metal.
    metallic: f32 = 0,
    /// 0 is a mirror, 1 fully rough.
    roughness: f32 = 0.8,
    /// A `.material` file that draws the ribbon in place of the render graph's (relative to the graph's folder),
    /// as for `Mesh3D`. Its texture coordinates: `u` runs along the line in metres, `v` across it from 0 to 1.
    material: []const u8 = "",
    facing: Facing = .camera,
    /// With `.up`: the direction the ribbon's front faces.
    up: Vec3 = Vec3.up,
    /// False hides the ribbon from the camera. It still casts a shadow while `cast_shadows` is true.
    visible: bool = true,
    cast_shadows: bool = true,
    rt: Runtime = .{},

    pub const scene_skip = .{"rt"};
    pub const scene_hints = .{
        .width = .{ .min = 0, .max = 100, .step = 0.005 },
        .metallic = .{ .min = 0, .max = 1, .step = 0.01 },
        .roughness = .{ .min = 0, .max = 1, .step = 0.01 },
        .material = .{ .asset = .material, .ext = data_files.material },
        .up = .{ .when = .{ .facing = .{.up} } },
    };

    pub const Runtime = struct {
        model: assets.Handle = assets.invalid,
    };
};

const Lines = struct {
    w: *ecs.World,
    owned: std.ArrayList(Owned) = .empty,
    next_name: u64 = 0,
    positions: std.ArrayList(Vec3) = .empty,
    normals: std.ArrayList(Vec3) = .empty,
    uvs: std.ArrayList(m.Vec2) = .empty,
    indices: std.ArrayList(u32) = .empty,

    const Owned = struct { e: ecs.Entity, model: assets.Handle };

    pub fn deinit(self: *Lines) void {
        if (Assets.of(self.w)) |loaded| for (self.owned.items) |o| {
            if (loaded.models.madeByGame(o.model)) loaded.models.unload(o.model);
        };
        self.owned.deinit(alloc);
        self.positions.deinit(alloc);
        self.normals.deinit(alloc);
        self.uvs.deinit(alloc);
        self.indices.deinit(alloc);
    }

    fn owner(self: *const Lines, model: assets.Handle) ?ecs.Entity {
        for (self.owned.items) |o| if (o.model == model) return o.e;
        return null;
    }

    fn ribbon(self: *Lines, line: *const Line3D, eye: Vec3) void {
        self.positions.clearRetainingCapacity();
        self.normals.clearRetainingCapacity();
        self.uvs.clearRetainingCapacity();
        self.indices.clearRetainingCapacity();
        const pts = line.points;
        const half = line.width * 0.5;
        var along: f32 = 0;
        for (pts, 0..) |p, i| {
            if (i > 0) along += p.sub(pts[i - 1]).length();
            const tangent = pts[@min(i + 1, pts.len - 1)].sub(pts[i -| 1]).normalized();
            const toward = if (line.facing == .camera) eye.sub(p) else line.up;
            var side = tangent.cross(toward).normalized();
            if (side.lengthSq() == 0) side = tangent.cross(if (@abs(tangent.y) < 0.9) Vec3.up else Vec3.right).normalized();
            const front = side.cross(tangent).normalized();
            for ([_]f32{ -1, 1 }, [_]f32{ 0, 1 }) |sign, v| {
                self.positions.append(alloc, p.add(side.scale(sign * half))) catch @panic("oom");
                self.normals.append(alloc, front) catch @panic("oom");
                self.uvs.append(alloc, .{ .x = along, .y = v }) catch @panic("oom");
            }
            if (i == 0) continue;
            const a: u32 = @intCast(2 * (i - 1));
            self.indices.appendSlice(alloc, &.{ a, a + 1, a + 3, a, a + 3, a + 2 }) catch @panic("oom");
        }
    }
};

/// Builds the ribbon of every `Line3D` of `w` into its model, on the CPU, and points the entity's `Mesh3D` at
/// it, with the sides of a `.camera` line turned towards the camera of the last tick (the origin without a 3D
/// camera); frees the models of lines that are gone. `render3d.install` runs it every tick in `.post_update`,
/// after the cameras, headless too; the frame puts the changes on the GPU. An editor that does not tick the
/// world calls it after its edits.
pub fn update(w: *ecs.World) void {
    const loaded = Assets.of(w) orelse return;
    const eye = if (w.resource(cam3d.CameraBrain3D)) |b| b.cur.pos else Vec3{};
    build(.{ .w = w, .models = &loaded.models, .eye = eye });
}

fn build(o: struct { w: *ecs.World, models: *assets.Models, eye: Vec3 }) void {
    const w = o.w;
    if (w.resource(Lines) == null) {
        if (w.query(.{Line3D}).count() == 0) return;
        w.insertResource(Lines{ .w = w });
    }
    const lines = w.resource(Lines).?;
    var i: usize = 0;
    while (i < lines.owned.items.len) {
        const own = lines.owned.items[i];
        const kept = w.isAlive(own.e) and if (w.get(Line3D, own.e)) |l| l.rt.model == own.model else false;
        if (kept) {
            i += 1;
            continue;
        }
        if (w.isAlive(own.e)) if (w.get(comps.Mesh3D, own.e)) |mr| if (mr.rt.asset == own.model) {
            mr.mesh = "";
            mr.rt.asset = assets.invalid;
        };
        if (o.models.madeByGame(own.model)) o.models.unload(own.model);
        _ = lines.owned.swapRemove(i);
    }
    var it = w.query(.{ *Line3D, *comps.Mesh3D, tr.GlobalTransform3D }).chunks();
    while (it.next()) |ch| {
        for (ch.entities(), ch.slice(Line3D), ch.slice(comps.Mesh3D), ch.slice(tr.GlobalTransform3D)) |e, *line, *mr, g| {
            const drawn = line.points.len >= 2;
            mr.visible = line.visible and drawn;
            mr.cast_shadows = line.cast_shadows and drawn;
            mr.gi_mode = .dynamic;
            if (!std.mem.eql(u8, mr.material, line.material)) {
                mr.material = line.material;
                mr.rt.material = 0xffff;
                mr.rt.failed = false;
            }
            if (!drawn) continue;
            const mine = o.models.madeByGame(line.rt.model) and if (lines.owner(line.rt.model)) |own| own == e else false;
            const eye = m3.Mat4.compose(g.pos, g.rot, g.scale).inverseAffine().transformPoint(o.eye);
            lines.ribbon(line, eye);
            var name_buf: [64]u8 = undefined;
            const name = if (mine) o.models.get(line.rt.model).path else (std.mem.print(&name_buf, model_mod.runtime_prefix ++ "line3d/{d}", .{lines.next_name}) catch continue);
            const c = line.color.toLinear();
            const h = o.models.fromVertices(.{
                .name = name,
                .positions = lines.positions.items,
                .normals = lines.normals.items,
                .uvs = lines.uvs.items,
                .indices = lines.indices.items,
                .material = .{ .base_color = .{ c.r, c.g, c.b, c.a }, .metallic = line.metallic, .roughness = line.roughness, .double_sided = true },
            }) catch continue;
            if (!mine) {
                lines.next_name += 1;
                line.rt.model = h;
                lines.owned.append(alloc, .{ .e = e, .model = h }) catch @panic("oom");
            }
            mr.mesh = o.models.get(h).path;
            mr.rt.asset = h;
        }
    }
}
