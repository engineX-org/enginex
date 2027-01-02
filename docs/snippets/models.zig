const e = @import("enginex");
const std = @import("std");

const gpa = std.testing.allocator;

// ANCHOR: collider
const Layer = enum { world, player };
const L = e.physics3d.Layers(Layer);
const ModelCollider = e.render3d.collider.ModelCollider(Layer);

const Game = struct {
    pub const components = .{ModelCollider};

    pub fn install(ctx: *e.app.Ctx) void {
        e.installDefaults(ctx.world);
        var layers = L.Matrix.none();
        layers.collide(.player, .world);
        e.physics3d.install(ctx.world, .{ .layers = layers });
        e.render3d.collider.install(ctx.world, Layer);
    }
};
// ANCHOR_END: collider

// ANCHOR: shape
fn crateShape(world: *e.ecs.World) ?e.physics3d.Shape {
    const made = e.render3d.collider.shapeFor(world, .{ .source = "builtin:cube", .mode = .box, .scale = .{ .x = 2, .y = 1, .z = 2 } }) orelse return null;
    return made.shape;
}
// ANCHOR_END: shape

const options: e.app.Options = .{
    .name = "models-doc",
    .files = &.{ .{ .path = "project.zon", .bytes = ".{ .version = 1, .start_scene = \"scenes/main.scene\" }" }, .{ .path = "scenes/main.scene", .bytes = @embedFile("models.scene") } },
    .assets = false,
    .audio = false,
};

test "models: a ModelCollider gives the entity a static body and a collider made from its model" {
    var h = try e.app.Harness(Game).init(gpa, options);
    defer h.deinit();
    h.tick(1);
    for ([_]u32{ 2, 3 }) |id| {
        const ent = h.ctx.scenes.first().?.find(id).?;
        try std.testing.expect(h.ctx.world.has(L.Collider3D, ent));
        try std.testing.expect(h.ctx.world.has(e.physics3d.Body3D, ent));
    }
}

test "models: shapeFor bakes the scale into a box around the model" {
    var h = try e.app.Harness(Game).init(gpa, options);
    defer h.deinit();
    const shape = crateShape(h.ctx.world).?;
    try std.testing.expectApproxEqAbs(@as(f32, 1), shape.box.x, 1e-5);
    try std.testing.expectApproxEqAbs(@as(f32, 0.5), shape.box.y, 1e-5);
    try std.testing.expectApproxEqAbs(@as(f32, 1), shape.box.z, 1e-5);
}

const fishing_files = [_]e.scene.EmbeddedFile{
    .{ .path = "project.zon", .bytes = ".{ .version = 1, .start_scene = \"scenes/dock.scene\" }" },
    .{
        .path = "scenes/dock.scene",
        .bytes =
        \\.{ .version = 1, .entities = .{
        \\    .{ .id = 1, .name = "flag", .components = .{ .Transform3D = .{ .pos = .{ 0, 2, -3 } }, .Mesh3D = .{ .mesh = "runtime:flag" } } },
        \\    .{ .id = 2, .name = "fishing line", .components = .{ .Transform3D = .{}, .Line3D = .{ .width = 0.01, .color = "e8e8e0" } } },
        \\} }
        ,
    },
};

// ANCHOR: vertices
const Flag = struct {
    positions: [9]e.math3d.Vec3 = undefined,
    time: f32 = 0,

    const indices = [_]u32{ 0, 1, 4, 0, 4, 3, 1, 2, 5, 1, 5, 4, 3, 4, 7, 3, 7, 6, 4, 5, 8, 4, 8, 7 };

    fn wave(f: *Flag, models: *e.Assets.Models, dt: f32) !void {
        f.time += dt;
        for (0..3) |y| for (0..3) |x| {
            const fx: f32 = @floatFromInt(x);
            f.positions[y * 3 + x] = .{ .x = fx, .y = @floatFromInt(y), .z = 0.2 * fx * @sin(f.time * 3 + fx) };
        };
        _ = try models.fromVertices(.{
            .name = "runtime:flag",
            .positions = &f.positions,
            .indices = &indices,
            .material = .{ .base_color = .{ 0.8, 0.1, 0.1, 1 }, .double_sided = true },
        });
    }
};
// ANCHOR_END: vertices

// ANCHOR: line
const Cast = struct {
    points: [16]e.math3d.Vec3 = undefined,

    fn hang(c: *Cast, line: *e.render3d.Line3D, tip: e.math3d.Vec3, float: e.math3d.Vec3) void {
        for (&c.points, 0..) |*p, i| {
            const t = @as(f32, @floatFromInt(i)) / (c.points.len - 1);
            p.* = tip.lerp(float, t);
            p.y -= 0.8 * t * (1 - t);
        }
        line.points = &c.points;
    }
};
// ANCHOR_END: line

const Dock = struct {
    flag: Flag = .{},
    cast: Cast = .{},
    gpa: std.mem.Allocator,

    pub fn install(ctx: *e.app.Ctx) void {
        e.installDefaults(ctx.world);
    }

    pub fn create(o: struct { gpa: std.mem.Allocator, ctx: *e.app.Ctx }) !*Dock {
        const d = try o.gpa.create(Dock);
        d.* = .{ .gpa = o.gpa };
        return d;
    }

    pub fn destroy(d: *Dock) void {
        d.gpa.destroy(d);
    }

    pub fn tick(d: *Dock, ctx: *e.app.Ctx, dt: f32) void {
        d.flag.wave(&ctx.assets.models, dt) catch {};
        var it = ctx.world.query(.{*e.render3d.Line3D}).chunks();
        while (it.next()) |ch| for (ch.slice(e.render3d.Line3D)) |*line| d.cast.hang(line, .{ .x = -1, .y = 2.5, .z = 0 }, .{ .x = 3, .y = 0, .z = -4 });
    }
};

const dock_options: e.app.Options = .{
    .name = "models-doc",
    .files = &fishing_files,
    .assets = false,
    .audio = false,
};

test "models: fromVertices gives the flag new vertices every tick and the fishing line hangs through its points" {
    var h = try e.app.Harness(Dock).init(gpa, dock_options);
    defer h.deinit();
    h.tick(1);
    const models = &h.ctx.assets.models;
    const flag = models.find("runtime:flag").?;
    const z1 = models.get(flag).model.meshes[0].vertices[2].pos[2];
    h.tick(1);
    try std.testing.expectEqual(flag, models.find("runtime:flag").?);
    try std.testing.expectEqual(@as(usize, 9), models.get(flag).model.meshes[0].vertices.len);
    try std.testing.expect(models.get(flag).model.meshes[0].vertices[2].pos[2] != z1);
    var it = h.ctx.world.query(.{e.render3d.Line3D}).chunks();
    const line = it.next().?.slice(e.render3d.Line3D)[0];
    try std.testing.expectEqual(@as(usize, 16), line.points.len);
    try std.testing.expect(line.points[8].y < 1.25);
}

// ANCHOR: bounds
fn deckHeight(world: *e.ecs.World, boat: e.ecs.Entity) ?f32 {
    const box = e.render3d.modelBounds(.{ .w = world, .e = boat }) orelse return null;
    return box.world.max.y;
}
// ANCHOR_END: bounds

test "models: a model's import settings stand it on y = 0 at half its size, and modelBounds measures it" {
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    var dir_buf: [64]u8 = undefined;
    const dir = try std.fmt.bufPrint(&dir_buf, ".zig-cache/tmp/{s}", .{&tmp.sub_path});
    const glb = e.fileio.readFile("assets/3d/checks/uv1_quads.glb").?;
    defer e.fileio.alloc.free(glb);
    var path_buf: [96]u8 = undefined;
    try std.testing.expect(e.fileio.writeFile(try std.mem.printSentinel(&path_buf, "{s}/boat.glb", .{dir}, 0), glb));
    try std.testing.expect(e.fileio.writeFile(try std.mem.printSentinel(&path_buf, "{s}/boat.glb.import", .{dir}, 0), @embedFile("models_boat.glb.import")));

    var h = try e.app.Harness(Game).init(gpa, options);
    defer h.deinit();
    h.ctx.assets.files.setRoot(dir);
    const boat = h.ctx.world.spawn(.{ e.transform.Transform3D{ .pos = .{ .y = 1 } }, e.render3d.Mesh3D{ .mesh = "boat.glb" } });
    const box = e.render3d.modelBounds(.{ .w = h.ctx.world, .e = boat }).?;
    try std.testing.expectApproxEqAbs(@as(f32, 0), box.local.min.y, 1e-4);
    try std.testing.expectApproxEqAbs(@as(f32, 0), box.local.center().x, 1e-4);
    try std.testing.expectApproxEqAbs(box.local.max.y + 1, deckHeight(h.ctx.world, boat).?, 1e-4);
    const md = &h.ctx.assets.models.get(h.ctx.assets.models.find("boat.glb").?).model;
    try std.testing.expectEqual(e.render3d.model_import.Settings.Up.z, md.import.up);
}

// ANCHOR: pool
const city_options: e.app.Options = .{
    .name = "city",
    .files = options.files,
    .assets = false,
    .audio = false,
    .buffer_pool_size = 16384,
    .image_pool_size = 8192,
    .view_pool_size = 16384,
};
// ANCHOR_END: pool

test "models: a game with a larger buffer pool runs" {
    var h = try e.app.Harness(Game).init(gpa, city_options);
    defer h.deinit();
    h.tick(2);
    try std.testing.expect(h.ctx.world.entityCount() > 0);
}

// ANCHOR: look
fn hitFlash(mesh: *e.render3d.Mesh3D, since_hit: f32) void {
    const k = std.math.clamp(1 - since_hit / 0.2, 0, 1);
    mesh.tint = e.math.Color.white.lerp(.rgb(1, 0.2, 0.2), k);
    mesh.params[0] = k;
}
// ANCHOR_END: look

test "models: a hit flash tints the mesh red and fades back to white in 0.2 s" {
    var mesh: e.render3d.Mesh3D = .{ .mesh = "builtin:cube" };
    hitFlash(&mesh, 0);
    try std.testing.expect(mesh.tint.g < 0.25 and mesh.params[0] == 1);
    hitFlash(&mesh, 0.3);
    try std.testing.expect(mesh.tint.g == 1 and mesh.params[0] == 0);
}

const surfaces_files = [_]e.scene.EmbeddedFile{ .{ .path = "project.zon", .bytes = ".{ .version = 1, .start_scene = \"scenes/knight.scene\" }" }, .{ .path = "scenes/knight.scene", .bytes = @embedFile("models_surfaces.scene") } };

test "models: the knight of the page's scene gives Cloth its own material, Skin the pass's, and the other surfaces the entity's" {
    var h = try e.app.Harness(struct {}).init(gpa, .{ .name = "surfaces-doc", .files = &surfaces_files, .assets = false, .audio = false });
    defer h.deinit();
    var meshes = h.ctx.world.query(.{e.render3d.Mesh3D}).chunks();
    const knight = meshes.next().?.slice(e.render3d.Mesh3D)[0];
    try std.testing.expectEqualStrings("materials/red_wool.material", e.render3d.SurfaceMaterial.find(knight.materials, "Cloth").?);
    try std.testing.expectEqualStrings("", e.render3d.SurfaceMaterial.find(knight.materials, "Skin").?);
    try std.testing.expectEqual(@as(?[]const u8, null), e.render3d.SurfaceMaterial.find(knight.materials, "Armour"));
}

// ANCHOR: hidden
const items = [_][]const u8{ "Sword", "Axe" };

fn hold(mesh: *e.render3d.Mesh3D, held: usize) void {
    mesh.hidden_nodes = if (held == 0) items[1..] else items[0..1];
}
// ANCHOR_END: hidden

test "models: a knight shows the item it holds and hides the other, and its box follows without a reload" {
    var h = try e.app.Harness(Game).init(gpa, options);
    defer h.deinit();
    h.ctx.assets.files.setRoot("assets/3d");
    const knight = h.ctx.world.spawn(.{ e.transform.Transform3D{}, e.render3d.Mesh3D{ .mesh = "checks/knight.glb" } });
    const mesh = h.ctx.world.get(e.render3d.Mesh3D, knight).?;
    hold(mesh, 0);
    const with_sword = e.render3d.modelBounds(.{ .w = h.ctx.world, .e = knight }).?.local;
    hold(mesh, 1);
    const with_axe = e.render3d.modelBounds(.{ .w = h.ctx.world, .e = knight }).?.local;
    try std.testing.expectApproxEqAbs(@as(f32, 0.6), with_sword.max.x, 1e-4);
    try std.testing.expectApproxEqAbs(@as(f32, 1.0), with_axe.max.x, 1e-4);
}

test "models: a ModelCollider on the entity's own mesh is made again when its hidden nodes change" {
    var h = try e.app.Harness(Game).init(gpa, options);
    defer h.deinit();
    h.ctx.assets.files.setRoot("assets/3d");
    const knight = h.ctx.world.spawn(.{ e.transform.Transform3D{}, e.render3d.Mesh3D{ .mesh = "checks/knight.glb" }, ModelCollider{ .mode = .box, .layer = .world } });
    h.tick(1);
    const armed = h.ctx.world.get(L.Collider3D, knight).?.shape.box.x;
    try std.testing.expect(armed > 0.9);
    h.ctx.world.get(e.render3d.Mesh3D, knight).?.hidden_nodes = &.{ "HandL", "HandR" };
    h.tick(1);
    try std.testing.expectApproxEqAbs(@as(f32, 0.3), h.ctx.world.get(L.Collider3D, knight).?.shape.box.x, 1e-4);
    h.ctx.world.get(e.render3d.Mesh3D, knight).?.hidden_nodes = &.{};
    h.tick(1);
    try std.testing.expectEqual(armed, h.ctx.world.get(L.Collider3D, knight).?.shape.box.x);
}
