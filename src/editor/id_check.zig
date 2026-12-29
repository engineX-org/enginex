//! A headless check of the Inspector: every component of a registry is drawn in a Dear ImGui context
//! that never reaches a window, and every widget label reports the ID it has in its ID stack
//! (`Inspector.IdProbe`). Two widgets of one frame with one ID make Dear ImGui warn "2 visible items
//! with conflicting ID" and edit the wrong value, so any duplicate is a failure.
//!
//!     const r = try editor.id_check.run(gpa, &registry);
//!     try std.testing.expectEqual(0, r.duplicates);   // r.first says which widgets collided
//!
//! Each component is drawn from its default value, again for every variant of every union and with
//! every optional both set and null, so the payload widgets of a union are drawn too.
const ecs = @import("../ecs/ecs.zig");
const gfx = @import("../gfx.zig");
const ig = @import("ig.zig");
const RunAssets = @import("../Assets.zig");
const scene = @import("../scene/scene.zig");
const std = @import("std");
const c = ig.c;
const doc_mod = @import("doc.zig");
const Editor = @import("Editor.zig");
const FieldRows = @import("FieldRows.zig");
const fields = @import("fields.zig");
const host_mod = @import("host.zig");
const Inspector = @import("Inspector.zig");

const Allocator = std.mem.Allocator;
const Field = scene.Field;

pub const Report = struct {
    /// Components drawn, and frames drawn in all.
    components: usize = 0,
    frames: usize = 0,
    /// Widgets that shared an ID with another widget of the same frame.
    duplicates: u32 = 0,
    first: [320]u8 = undefined,
    first_len: usize = 0,

    /// The first collision, as text; empty when there was none.
    pub fn firstText(r: *const Report) []const u8 {
        return r.first[0..r.first_len];
    }
};

/// The smallest game the editor's document needs: a world, an empty scene and the registry.
const Stub = struct {
    world: ecs.World,
    prefabs: scene.Prefabs,
    loaded: scene.LoadResult,
    source: scene.EmbeddedSource = .{ .files = &.{} },
    files: scene.LayeredSource,

    pub fn editorWorld(s: *Stub) *ecs.World {
        return &s.world;
    }
    pub fn editorScene(s: *Stub) host_mod.SceneRefs {
        return .{ .prefabs = &s.prefabs, .loaded = &s.loaded };
    }
    pub fn editorReload(s: *Stub, bytes: []const u8) void {
        _ = s;
        _ = bytes;
    }
    pub fn editorFiles(s: *Stub) *scene.Source {
        return &s.files.first;
    }
};

/// Draws every component of `reg` in the Inspector's widgets and counts duplicate widget IDs.
pub fn run(gpa: Allocator, reg: *const scene.Registry) !Report {
    var stub: Stub = undefined;
    stub.source = .{ .files = &.{} };
    stub.world = try ecs.World.init(.{ .gpa = gpa, .threads = 0, .link = null });
    defer stub.world.deinit();
    stub.files = .{ .first = scene.Source.none, .second = stub.source.source() };
    stub.prefabs = scene.Prefabs.init(.{ .gpa = gpa, .reg = reg, .source = stub.files.source(), .keep_unknown = true });
    defer stub.prefabs.deinit();
    const empty = try scene.dupeZ(gpa, doc_mod.Doc.empty_scene);
    defer gpa.free(empty);
    stub.loaded = try scene.loadBytes(&stub.world, &stub.prefabs, "scenes/probe.scene", empty, .{});
    defer stub.loaded.deinit();

    const gx = try gfx.Gfx.create(.{ .gpa = gpa, .headless = true });
    defer gx.destroy();
    const loaded = try RunAssets.create(.{ .gpa = gpa });
    defer loaded.destroy();
    const ed = try Editor.create(.{ .gpa = gpa, .config = .{ .host = host_mod.Host.from(Stub, &stub), .scene_path = "scenes/probe.scene" }, .gfx = gx, .assets = loaded });
    defer ed.destroy();
    ed.doc = doc_mod.Doc.init(gpa, ed.opts.boundHost(), .{ .scene_path = ed.opts.scene_path, .source_dir = ".zig-cache/id_check", .console = &ed.console });
    defer ed.doc.deinit();

    const ctx = c.igCreateContext(null);
    defer c.igDestroyContext(ctx);
    const io = ig.io();
    io.*.IniFilename = null;
    io.*.LogFilename = null;
    io.*.DisplaySize = ig.v2(900, 700);
    io.*.DeltaTime = 1.0 / 60.0;
    io.*.BackendFlags |= c.ImGuiBackendFlags_RendererHasTextures;

    var probe: Inspector.IdProbe = .{ .gpa = gpa };
    defer probe.deinit();
    ed.inspector.id_probe = &probe;

    var rep: Report = .{};
    for (reg.entries, 0..) |*en, entry| {
        const buf = try gpa.alignedAlloc(u8, .@"64", @max(en.size, 1));
        defer gpa.free(buf);
        en.initDefault(buf[0..en.size]);
        const rounds = 2 * @max(1, maxVariants(&en.fields));
        for (0..rounds) |round| {
            vary(&en.fields, buf[0..en.size], round);
            c.igNewFrame();
            probe.beginFrame();
            c.igSetNextWindowPos(ig.v2(0, 0), 0);
            c.igSetNextWindowSize(ig.v2(900, 700), 0);
            if (c.igBegin("Inspector", null, 0)) FieldRows.drawEntryFields(ed, entry, buf[0..en.size]);
            c.igEnd();
            c.igEndFrame();
            rep.frames += 1;
        }
        rep.components += 1;
    }
    rep.duplicates = probe.duplicates;
    @memcpy(rep.first[0..probe.first_len], probe.first[0..probe.first_len]);
    rep.first_len = probe.first_len;
    return rep;
}

/// The largest number of variants any union below `f` has.
fn maxVariants(f: *const Field) usize {
    var n: usize = 1;
    switch (f.kind) {
        .@"struct" => for (f.fields) |*sf| {
            n = @max(n, maxVariants(sf));
        },
        .array, .slice, .list, .optional => if (f.elem) |e| {
            n = @max(n, maxVariants(e));
        },
        .@"union" => {
            n = f.names.len;
            for (f.fields) |*pf| n = @max(n, maxVariants(pf));
        },
        .bool, .int, .float, .@"enum", .vec2, .vec3, .quat, .color, .rect, .entity, .string, .void, .dynamic => {},
    }
    return n;
}

/// Sets every union to variant `round / 2` (wrapping) and every optional present on even rounds,
/// down the whole tree, so that over the rounds each variant is seen set and null.
fn vary(f: *const Field, bytes: []u8, round: usize) void {
    switch (f.kind) {
        .@"struct" => for (f.fields) |*sf| vary(sf, bytes[sf.offset..][0..sf.size], round),
        .array => {
            const e = f.elem.?;
            for (0..f.len) |i| vary(e, bytes[i * e.size ..][0..e.size], round + i);
        },
        .optional => {
            const present = round % 2 == 0;
            fields.setOptionalPresent(f, bytes, present);
            if (present) vary(f.elem.?, fields.optionalPayload(f, bytes), round);
        },
        .@"union" => {
            const i = (round / 2) % f.names.len;
            fields.setUnionIndex(f, bytes, i);
            vary(&f.fields[i], fields.unionPayload(f, bytes), round);
        },
        .bool, .int, .float, .@"enum", .vec2, .vec3, .quat, .color, .rect, .entity, .string, .slice, .list, .void, .dynamic => {},
    }
}
