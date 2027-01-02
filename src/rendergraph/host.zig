//! Owns the loaded graph and its plan: loads it from disk or from the copy embedded in the
//! binary, recompiles it when the outputs change, and reloads it when the file changes. A file
//! that does not parse or validate is rejected and the previous graph keeps running.
//!
//! The graph's materials (`.material` files its passes name) are loaded with it, checked against
//! the shaders in the registry, and added to the registry as effects. They are watched like the
//! graph. The host also holds the edits of the render graph panel (pass switches, values) in the
//! parsed graph, and writes the graph back canonically with the comments of its file (`save`).
const fx = @import("effects.zig");
const log = @import("../log.zig");
const m = @import("../math.zig");
const plan_mod = @import("plan.zig");
const schema = @import("schema.zig");
const settings_mod = @import("settings.zig");
const std = @import("std");
const writer = @import("writer.zig");

pub const Settings = settings_mod.Settings;
const material = @import("../material/material.zig");

pub const Plan = plan_mod.Plan;
pub const Material = material.Material;

pub const EmbeddedFile = struct {
    /// The path a pass names it by, relative to the graph's folder.
    name: []const u8,
    text: [:0]const u8,
};

pub const Source = struct {
    /// Shown in error messages, normally the file name.
    name: []const u8,
    /// The graph compiled into the binary. Used when `path` is null or unreadable.
    embedded: [:0]const u8 = "",
    /// The material files compiled into the binary.
    materials: []const EmbeddedFile = &.{},
    /// The file to load and watch. Leave it null in shipping builds. Materials are looked for in
    /// the same folder.
    path: ?[:0]const u8 = null,
    /// Passed to `read` and `write`.
    ctx: ?*anyopaque = null,
    /// Reads `path`; the result is freed with `gpa`. Replaced in tests.
    read: *const fn (ctx: ?*anyopaque, path: [:0]const u8, gpa: std.mem.Allocator) ?[]u8 = readDisk,
    /// Writes a file for `save`. Replaced in tests.
    write: *const fn (ctx: ?*anyopaque, path: [:0]const u8, data: []const u8) bool = writeDisk,
    /// Check the file at most this often.
    poll_ms: u64 = 1000,
    /// Folders with the game's `.glsl` files that shader hot reload watches (editor builds), besides `shaders` in the
    /// project folder, which it always watches.
    shader_dirs: []const []const u8 = &.{},
};

fn readDisk(_: ?*anyopaque, path: [:0]const u8, gpa: std.mem.Allocator) ?[]u8 {
    const fileio = @import("../fileio.zig");
    const data = fileio.readFile(path) orelse return null;
    defer fileio.alloc.free(data);
    return gpa.dupe(u8, data) catch null;
}

fn writeDisk(_: ?*anyopaque, path: [:0]const u8, data: []const u8) bool {
    return @import("../fileio.zig").writeFile(path, data);
}

pub const PollResult = enum { unchanged, reloaded, rejected };

/// One material of the graph and where it comes from.
pub const Mat = struct {
    mat: *Material,
    /// The file on disk, when there is one; watched.
    path: ?[:0]u8,
    hash: u64,
    /// Made from the engine's default text because no file or embedded copy existed: `save` writes it.
    unsaved: bool = false,
};

pub const Caps = struct {
    max_samples: u8 = 8,
    /// Why the backend cannot run the `sdfgi` stage, or null. While set, the stage is refused with this reason.
    sdfgi_unsupported: ?[]const u8 = null,
};

pub const Host = struct {
    gpa: std.mem.Allocator,
    reg: *fx.Registry,
    source: Source,
    parsed: schema.Parsed,
    plan: Plan,
    mats: std.ArrayList(Mat) = .empty,
    /// Counts successful loads; the renderer rebuilds its GPU objects when it changes.
    generation: u32 = 1,
    last_hash: u64 = 0,
    last_poll_ms: u64 = 0,
    /// Text of the last rejected reload.
    diag: schema.Diag = .{},
    /// The graph in memory differs from the file (the panel edited it).
    dirty: bool = false,
    /// A material was changed in memory and not saved.
    mat_dirty: bool = false,
    /// The graph as the file has it, kept from the first time game code adds to the running graph. Panel
    /// additions go into it too; what game code adds does not. `save` writes it with the current `Settings`.
    file_graph: ?schema.Graph = null,
    /// Set while `Gfx.addToGraph` runs: the additions are the game's, not edits of the file.
    adding_for_game: bool = false,
    caps: Caps = .{},

    pub const InitError = error{ InvalidGraph, OutOfMemory };

    /// `diag` receives the reason when loading fails.
    pub fn init(gpa: std.mem.Allocator, reg: *fx.Registry, source: Source, viewports: []const m.Rect, diag: *schema.Diag) InitError!Host {
        var text: ?[:0]u8 = null;
        defer if (text) |t| gpa.free(t);
        var name = source.name;
        if (source.path) |p| {
            if (source.read(source.ctx, p, gpa)) |raw| {
                defer gpa.free(raw);
                text = try gpa.dupeSentinel(u8, raw, 0);
                name = p;
            }
        }
        const src: [:0]const u8 = text orelse source.embedded;
        if (src.len == 0) {
            diag.print("{s}: no render graph (empty source)\n", .{name});
            return error.InvalidGraph;
        }
        var parsed = try schema.parse(gpa, name, src, diag);
        errdefer parsed.deinit();
        var h = Host{
            .gpa = gpa,
            .reg = reg,
            .source = source,
            .parsed = parsed,
            .plan = undefined,
            .last_hash = std.hash.Wyhash.hash(0, src),
        };
        errdefer h.freeMaterials();
        try h.loadMaterials(&parsed.graph, diag);
        h.plan = try plan_mod.compile(.{ .gpa = gpa, .file = name, .graph = &parsed.graph, .reg = reg.slice(), .viewports = viewports, .diag = diag });
        return h;
    }

    pub fn deinit(h: *Host) void {
        h.plan.deinit();
        h.parsed.deinit();
        h.freeMaterials();
    }

    fn freeMaterials(h: *Host) void {
        for (h.mats.items) |mt| freeMat(h.gpa, mt);
        h.mats.deinit(h.gpa);
        h.mats = .empty;
    }

    fn freeMat(gpa: std.mem.Allocator, mt: Mat) void {
        mt.mat.deinit();
        gpa.destroy(mt.mat);
        if (mt.path) |p| gpa.free(p);
    }

    /// Changes a parameter of a material for good: in the material (a Save writes it) and in every mesh and pass that
    /// draws with it, live. Returns false for a name or size the material does not have.
    pub fn setMaterialParam(h: *Host, o: struct { material: []const u8, field: []const u8, vals: []const f32 }) bool {
        const mat = h.findMaterial(o.material) orelse return false;
        if (!mat.set(o.field, o.vals)) return false;
        h.setMaterialPasses(o.material, o.field, o.vals);
        h.mat_dirty = true;
        return true;
    }

    /// Changes what every mesh and pass that draws with a material shows, and not the material's file: a Save still
    /// writes the file's value. The value holds until the material loads again. Returns false as `setMaterialParam`
    /// does.
    pub fn setMaterialLive(h: *Host, o: struct { material: []const u8, field: []const u8, vals: []const f32 }) bool {
        const mat = h.findMaterial(o.material) orelse return false;
        if (!mat.setLive(o.field, o.vals)) return false;
        h.setMaterialPasses(o.material, o.field, o.vals);
        return true;
    }

    /// Puts every material back to the values of its file, undoing each `setMaterialLive`.
    pub fn resetMaterialLive(h: *Host) void {
        for (h.mats.items) |mt| for (mt.mat.values) |v| {
            if (std.mem.eql(f32, v.live, v.value)) continue;
            @memcpy(v.live, v.value);
            h.setMaterialPasses(mt.mat.name, v.name, v.value);
        };
    }

    fn setMaterialPasses(h: *Host, material_name: []const u8, field: []const u8, vals: []const f32) void {
        var nm: [160]u8 = undefined;
        for (h.parsed.graph.passes) |p| {
            const ref = switch (p.kind) {
                .fullscreen => |fp| fp.material,
                .present => |pp| pp.material,
                else => continue,
            };
            if (!std.mem.eql(u8, ref, material_name)) continue;
            const full = std.mem.print(&nm, "{s}.{s}", .{ p.name, field }) catch continue;
            const ui = h.plan.uniformIndex(full) orelse {
                log.warn("rendergraph: cannot set {s}: the plan has no such uniform", .{full});
                continue;
            };
            h.plan.setUniform(h.reg.slice(), ui, vals) catch |err| log.warn("rendergraph: cannot set {s}: {s}", .{ full, @errorName(err) });
        }
    }

    /// The material called `name` (the path a pass names it by).
    pub fn findMaterial(h: *const Host, name: []const u8) ?*Material {
        for (h.mats.items) |mt| if (std.mem.eql(u8, mt.mat.name, name)) return mt.mat;
        return null;
    }

    /// The folder of the graph file, as `Source.name` names it from the project folder: a material's name is its path
    /// from this folder. Empty for a graph in the project folder itself.
    pub fn materialFolder(h: *const Host) []const u8 {
        return std.Io.Dir.path.dirname(h.source.name) orelse "";
    }

    /// True when the material `name` has a file next to the graph or an embedded copy, so that it loads.
    pub fn hasMaterial(h: *const Host, name: []const u8) bool {
        for (h.source.materials) |e| if (std.mem.eql(u8, e.name, name)) return true;
        const disk = h.materialDiskPath(name) orelse return false;
        defer h.gpa.free(disk);
        return @import("../fileio.zig").exists(disk);
    }

    fn materialDiskPath(h: *const Host, name: []const u8) ?[:0]u8 {
        const gp = h.source.path orelse return null;
        const slash = std.mem.findLastAny(u8, gp, "/\\");
        const dir = if (slash) |s| gp[0 .. s + 1] else "";
        return h.gpa.printSentinel("{s}{s}", .{ dir, name }, 0) catch null;
    }

    /// Loads the materials the graph names that are not loaded yet.
    fn loadMaterials(h: *Host, graph: *const schema.Graph, diag: *schema.Diag) InitError!void {
        var ok = true;
        for (graph.passes) |p| {
            var names: [1][]const u8 = .{""};
            switch (p.kind) {
                .fullscreen => |fp| names[0] = fp.material,
                .present => |pp| names[0] = pp.material,
                .scene3d => |sp| {
                    names[0] = sp.material;
                },
                else => continue,
            }
            for (names) |name| {
                if (name.len == 0 or h.findMaterial(name) != null) continue;
                if (!try h.loadMaterial(name, diag)) ok = false;
            }
        }
        if (!ok) return error.InvalidGraph;
    }

    /// Loads a material the graph does not name (a mesh's own), once; the registry then has it.
    pub fn ensureMaterial(h: *Host, name: []const u8, diag: *schema.Diag) InitError!void {
        if (h.findMaterial(name) != null) return;
        if (!try h.loadMaterial(name, diag)) return error.InvalidGraph;
    }

    /// Like `ensureMaterial`, but a material that no file or embedded copy provides is made from
    /// `fallback`, and the next `save` writes it next to the graph.
    pub fn ensureMaterialOr(h: *Host, name: []const u8, fallback: [:0]const u8, diag: *schema.Diag) InitError!void {
        if (h.findMaterial(name) != null) return;
        if (!try h.loadMaterialOr(name, fallback, diag)) return error.InvalidGraph;
    }

    fn loadMaterial(h: *Host, name: []const u8, diag: *schema.Diag) InitError!bool {
        return h.loadMaterialOr(name, "", diag);
    }

    fn loadMaterialOr(h: *Host, name: []const u8, fallback: [:0]const u8, diag: *schema.Diag) InitError!bool {
        const disk = h.materialDiskPath(name);
        var keep_disk = false;
        defer if (!keep_disk) if (disk) |d| h.gpa.free(d);
        var text: ?[:0]u8 = null;
        defer if (text) |t| h.gpa.free(t);
        var hash: u64 = 0;
        if (disk) |d| {
            if (h.source.read(h.source.ctx, d, h.gpa)) |raw| {
                defer h.gpa.free(raw);
                hash = std.hash.Wyhash.hash(0, raw);
                text = try h.gpa.dupeSentinel(u8, raw, 0);
            }
        }
        if (text == null) for (h.source.materials) |e| if (std.mem.eql(u8, e.name, name)) {
            text = try h.gpa.dupeSentinel(u8, e.text, 0);
        };
        var from_fallback = false;
        if (text == null and fallback.len > 0) {
            text = try h.gpa.dupeSentinel(u8, fallback, 0);
            from_fallback = true;
        }
        const src = text orelse {
            diag.print("{s}: material '{s}': no such file{s}{s}\n", .{ h.source.name, name, if (disk != null) " at " else "", if (disk) |d| d else "" });
            return false;
        };
        const mat = try h.gpa.create(Material);
        errdefer h.gpa.destroy(mat);
        mat.* = material.load(h.gpa, disk orelse name, src, h.reg, diag) catch |err| switch (err) {
            error.InvalidMaterial => {
                h.gpa.destroy(mat);
                return false;
            },
            error.OutOfMemory => return error.OutOfMemory,
        };
        // The registry and the editor know it by the name the graph uses, not by the file path.
        const nm = try mat.arena.allocator().dupe(u8, name);
        mat.name = nm;
        mat.desc.name = nm;
        h.reg.put(mat.desc) catch {
            diag.print("{s}: material '{s}': the effect registry is full\n", .{ h.source.name, name });
            mat.deinit();
            return false;
        };
        try h.mats.append(h.gpa, .{ .mat = mat, .path = disk, .hash = hash, .unsaved = from_fallback and disk != null });
        keep_disk = true;
        return true;
    }

    /// Builds the plan again for new output viewports. Values set by the game stay.
    pub fn setOutputs(h: *Host, viewports: []const m.Rect) bool {
        var d: schema.Diag = .{};
        var np = plan_mod.compile(.{ .gpa = h.gpa, .file = h.source.name, .graph = &h.parsed.graph, .reg = h.reg.slice(), .viewports = viewports, .diag = &d }) catch {
            h.diag = d;
            return false;
        };
        np.inheritUniforms(h.reg.slice(), &h.plan);
        h.plan.deinit();
        h.plan = np;
        h.generation += 1;
        return true;
    }

    /// Compiles the graph again for the outputs it runs on. The effects of `fresh` take their
    /// defaults again (a material or a shader changed) instead of the values of the old plan.
    pub fn recompile(h: *Host, fresh: []const u16) bool {
        var d: schema.Diag = .{};
        var np = plan_mod.compile(.{ .gpa = h.gpa, .file = h.source.name, .graph = &h.parsed.graph, .reg = h.reg.slice(), .viewports = h.plan.viewports[0..h.plan.outputs], .diag = &d }) catch {
            h.diag = d;
            return false;
        };
        np.inheritUniformsExcept(h.reg.slice(), &h.plan, fresh);
        h.plan.deinit();
        h.plan = np;
        h.generation += 1;
        return true;
    }

    /// Call once per frame with a millisecond clock. Looks at the file at most every
    /// `source.poll_ms` and swaps in the new graph when it parses and validates. Material files
    /// are looked at the same way.
    pub fn poll(h: *Host, now_ms: u64) PollResult {
        const path = h.source.path orelse return .unchanged;
        if (now_ms -% h.last_poll_ms < h.source.poll_ms) return .unchanged;
        h.last_poll_ms = now_ms;

        var mat_changed = false;
        var fresh: std.ArrayList(u16) = .empty;
        defer fresh.deinit(h.gpa);
        for (h.mats.items) |*mt| {
            const mp = mt.path orelse continue;
            const raw = h.source.read(h.source.ctx, mp, h.gpa) orelse continue;
            defer h.gpa.free(raw);
            const hash = std.hash.Wyhash.hash(0, raw);
            if (hash == mt.hash) continue;
            mt.hash = hash;
            const text = h.gpa.dupeSentinel(u8, raw, 0) catch continue;
            defer h.gpa.free(text);
            h.diag.reset();
            var nm = material.load(h.gpa, mp, text, h.reg, &h.diag) catch return .rejected;
            const keep_name = nm.arena.allocator().dupe(u8, mt.mat.name) catch {
                nm.deinit();
                return .rejected;
            };
            nm.name = keep_name;
            nm.desc.name = keep_name;
            h.reg.put(nm.desc) catch {
                nm.deinit();
                return .rejected;
            };
            if (h.reg.find(mt.mat.name)) |ei| fresh.append(h.gpa, ei) catch return .rejected;
            mt.mat.deinit();
            mt.mat.* = nm;
            mat_changed = true;
        }

        var graph_changed = false;
        var parsed_new: ?schema.Parsed = null;
        if (h.source.read(h.source.ctx, path, h.gpa)) |raw| {
            defer h.gpa.free(raw);
            const hash = std.hash.Wyhash.hash(0, raw);
            if (hash != h.last_hash) {
                h.last_hash = hash;
                const text = h.gpa.dupeSentinel(u8, raw, 0) catch return .unchanged;
                defer h.gpa.free(text);
                h.diag.reset();
                parsed_new = schema.parse(h.gpa, path, text, &h.diag) catch return .rejected;
                graph_changed = true;
            }
        }
        if (!graph_changed and !mat_changed) return .unchanged;

        var parsed = parsed_new orelse blk: {
            // Only a material changed: the graph stays, its plan is built again.
            break :blk null;
        };
        if (parsed) |*pn| {
            h.loadMaterials(&pn.graph, &h.diag) catch {
                pn.deinit();
                return .rejected;
            };
            var np = plan_mod.compile(.{ .gpa = h.gpa, .file = path, .graph = &pn.graph, .reg = h.reg.slice(), .viewports = h.plan.viewports[0..h.plan.outputs], .diag = &h.diag }) catch {
                pn.deinit();
                return .rejected;
            };
            np.inheritUniformsExcept(h.reg.slice(), &h.plan, fresh.items);
            h.plan.deinit();
            h.parsed.deinit();
            h.plan = np;
            h.parsed = pn.*;
            h.dirty = false;
            h.file_graph = null;
        } else {
            if (!h.recompile(fresh.items)) return .rejected;
        }
        h.generation += 1;
        return .reloaded;
    }

    // ------------------------------------------------------------------ edits of the panel

    /// The pass of the graph in memory, for edits that the caller plans again afterwards.
    pub fn passMut(h: *Host, pass: usize) *schema.Pass {
        return @constCast(&h.parsed.graph.passes[pass]);
    }

    /// Turns the drawing of a pass on or off. A present pass stays on unless its effect can be
    /// bypassed (FXAA). A depth prepass or the velocity stage that an enabled pass reads keeps running
    /// while it is switched off (`isEnabled` says whether it runs, `readers` by whom). Returns false when
    /// refused. A graph with multisampled targets is planned again, because the pass that resolves a target
    /// is the last one that still draws.
    pub fn setEnabled(h: *Host, o: struct { pass: usize, on: bool }) bool {
        if (o.pass >= h.parsed.graph.passes.len) return false;
        const p = h.passMut(o.pass);
        if (p.kind == .present and !h.canBypass(p.*)) return false;
        if (p.enabled == o.on) return true;
        p.enabled = o.on;
        h.dirty = true;
        if (h.hasMultisampled() or h.plan.history_step != null or h.isFsr2(p.*) or h.hasSmaa() or isVolfog(p.*) or isSdfgi(p.*) or isParticles(p.*) or isSsr(p.*)) {
            _ = h.recompile(&.{});
        } else h.plan.refreshRunning(&h.parsed.graph);
        return true;
    }

    /// The pass is the ssr stage: switching it changes what the plan warns about.
    fn isSsr(p: schema.Pass) bool {
        return p.kind == .scene3d and p.kind.scene3d.stage == .ssr;
    }

    /// The pass is the volumetric fog stage: switching it changes what the plan warns about.
    fn isVolfog(p: schema.Pass) bool {
        return p.kind == .scene3d and p.kind.scene3d.stage == .volumetric_fog;
    }

    /// The pass is the SDFGI stage: switching it changes what the plan warns about.
    fn isSdfgi(p: schema.Pass) bool {
        return p.kind == .scene3d and p.kind.scene3d.stage == .sdfgi;
    }

    /// The pass is the particles stage: switching it changes what the plan warns about.
    fn isParticles(p: schema.Pass) bool {
        return p.kind == .scene3d and p.kind.scene3d.stage == .particles;
    }

    /// The graph has an SMAA pass: switching any antialiasing pass changes what the plan warns about.
    fn hasSmaa(h: *const Host) bool {
        for (h.parsed.graph.passes) |p| {
            if (p.kind != .present) continue;
            const e = h.reg.find(schema.effectRef(p.kind.present.effect, p.kind.present.material)) orelse continue;
            if (h.reg.get(e).smaa or h.reg.get(e).stand_in.len > 0) return true;
        }
        return false;
    }

    /// The pass runs the `fsr2` effect: switching it changes the render scale, the jitter and the warnings.
    fn isFsr2(h: *const Host, p: schema.Pass) bool {
        if (p.kind != .fullscreen) return false;
        const fp = p.kind.fullscreen;
        const e = h.reg.find(schema.effectRef(fp.effect, fp.material)) orelse return false;
        return h.reg.get(e).fsr2;
    }

    /// Sets the graph's `render_scale` and plans again: the `scaled` targets are made at the new size.
    /// Returns false for a value outside the range the graph accepts, and changes nothing then.
    pub fn setRenderScale(h: *Host, scale: f32) bool {
        const g: *schema.Graph = @constCast(&h.parsed.graph);
        if (!(scale >= plan_mod.min_render_scale and scale <= plan_mod.max_render_scale)) return false;
        if (g.render_scale == scale) return true;
        const old = g.render_scale;
        g.render_scale = scale;
        h.diag.reset();
        if (!h.recompile(&.{})) {
            g.render_scale = old;
            return false;
        }
        h.dirty = true;
        return true;
    }

    /// True when the pass is a fullscreen or present pass of an effect that copies its input
    /// when the pass is off.
    pub fn canBypass(h: *const Host, p: schema.Pass) bool {
        const name = switch (p.kind) {
            .fullscreen => |fp| schema.effectRef(fp.effect, fp.material),
            .present => |pp| schema.effectRef(pp.effect, pp.material),
            else => return false,
        };
        const i = h.reg.find(name) orelse return false;
        return h.reg.get(i).bypass;
    }

    fn hasMultisampled(h: *const Host) bool {
        for (h.parsed.graph.targets) |t| if (t.samples > 1) return true;
        return false;
    }

    /// Sets the sample count of a target and plans the graph again. The targets a pass draws
    /// into together (the colour and depth of a mesh pass, the targets of one canvas pass) change
    /// with it, because they must agree. Returns false when the graph does not accept the count
    /// (the reason is in `diag`); every count stays as it was then.
    pub fn setSamples(h: *Host, target: usize, samples: u8) bool {
        const targets: []schema.Target = @constCast(h.parsed.graph.targets);
        if (target >= targets.len) return false;
        if (targets[target].samples == samples) return true;
        const max_targets = 64;
        if (targets.len > max_targets) return false;
        var old: [max_targets]u8 = undefined;
        for (targets, 0..) |t, i| old[i] = t.samples;
        h.applySamples(target, samples);
        h.diag.reset();
        if (!h.recompile(&.{})) {
            for (targets, 0..) |*t, i| t.samples = old[i];
            return false;
        }
        h.dirty = true;
        return true;
    }

    /// Sets the clear colour of target `target` (null: no clear), then plans again. Returns false when the
    /// graph does not accept it (a target that needs a clear, for one); the reason is in `diag` and the
    /// old colour stays.
    pub fn setClear(h: *Host, o: struct { target: usize, clear: ?[4]f32 }) bool {
        const targets: []schema.Target = @constCast(h.parsed.graph.targets);
        if (o.target >= targets.len) return false;
        const old = targets[o.target].clear;
        targets[o.target].clear = o.clear;
        h.diag.reset();
        if (!h.recompile(&.{})) {
            targets[o.target].clear = old;
            return false;
        }
        h.dirty = true;
        return true;
    }

    /// `setSamples` without planning again: the caller does that and undoes the counts when the plan
    /// is refused. At most 64 targets.
    pub fn applySamples(h: *Host, target: usize, samples: u8) void {
        const targets: []schema.Target = @constCast(h.parsed.graph.targets);
        var moved: [64]bool = @splat(false);
        moved[target] = true;
        targets[target].samples = samples;
        var changed = true;
        while (changed) {
            changed = false;
            for (h.parsed.graph.passes) |p| {
                var pair: [2]?usize = .{ null, null };
                switch (p.kind) {
                    .scene3d => |sp| if (sp.color.len > 0 and sp.depth.len > 0) {
                        pair = .{ h.targetIndex(sp.color), h.targetIndex(sp.depth) };
                    },
                    .canvas => |cp| if (cp.targets.len == 2) {
                        pair = .{ h.targetIndex(cp.targets[0]), h.targetIndex(cp.targets[1]) };
                    },
                    else => {},
                }
                const a_i = pair[0] orelse continue;
                const b_i = pair[1] orelse continue;
                if (moved[a_i] != moved[b_i]) {
                    moved[a_i] = true;
                    moved[b_i] = true;
                    targets[a_i].samples = samples;
                    targets[b_i].samples = samples;
                    changed = true;
                }
            }
        }
    }

    fn targetIndex(h: *const Host, name: []const u8) ?usize {
        for (h.parsed.graph.targets, 0..) |t, i| if (std.mem.eql(u8, t.name, name)) return i;
        return null;
    }

    /// Whether the pass runs: it is switched on, or an enabled pass reads what it writes (`readers`).
    pub fn isEnabled(h: *const Host, pass: usize) bool {
        return h.plan.passes[pass].on;
    }

    /// The names of the enabled passes that keep `pass` running while it is switched off: those that read what
    /// it writes. Returns how many there are; `out` takes the first ones.
    pub fn readers(h: *const Host, pass: usize, out: [][]const u8) usize {
        return schema.readersOf(&h.parsed.graph, pass, out);
    }

    /// Sets a field of a pass the way the graph's `set` does: the running plan and the graph in
    /// memory (so Save writes it). Returns false for a name or size the effect does not have.
    pub fn setConstant(h: *Host, pass: usize, field: []const u8, vals: []const f32) bool {
        if (pass >= h.parsed.graph.passes.len) return false;
        var nm: [128]u8 = undefined;
        const full = std.mem.print(&nm, "{s}.{s}", .{ h.parsed.graph.passes[pass].name, field }) catch return false;
        const ui = h.plan.uniformIndex(full) orelse return false;
        h.plan.setUniform(h.reg.slice(), ui, vals) catch return false;
        defer if (std.mem.eql(u8, field, "quality") and h.plan.passes[pass].effect != null and h.reg.get(h.plan.passes[pass].effect.?).fsr2) {
            // The quality of an FSR2 pass sets the size of the scene targets.
            _ = h.recompile(&.{});
        };
        const arena = h.parsed.arena.allocator();
        const p = h.passMut(pass);
        const set_ptr: *[]const schema.Constant = switch (p.kind) {
            .fullscreen => |*fp| @constCast(&fp.set),
            .present => |*pp| @constCast(&pp.set),
            else => return false,
        };
        for (set_ptr.*) |k| if (std.mem.eql(u8, k.name, field)) {
            const dst: []f32 = @constCast(k.value);
            if (dst.len == vals.len) {
                @memcpy(dst, vals);
                h.dirty = true;
                return true;
            }
        };
        // A new entry (or one of another size, which the plan check has refused above).
        const list = arena.alloc(schema.Constant, set_ptr.len + 1) catch return false;
        var n: usize = 0;
        for (set_ptr.*) |k| {
            if (std.mem.eql(u8, k.name, field)) continue;
            list[n] = k;
            n += 1;
        }
        list[n] = .{ .name = arena.dupe(u8, field) catch return false, .value = arena.dupe(f32, vals) catch return false };
        n += 1;
        set_ptr.* = list[0..n];
        h.dirty = true;
        return true;
    }

    /// The running graph in the canonical layout, without the comments of its file.
    pub fn graphText(h: *const Host, gpa: std.mem.Allocator) std.mem.Allocator.Error![]u8 {
        return writer.toOwned(gpa, h.parsed.graph, .{});
    }

    pub const SaveError = error{ NoFile, WriteFailed, OutOfMemory };

    /// Keeps a copy of the graph as it is, once, for `file_graph`.
    pub fn keepFileGraph(h: *Host) std.mem.Allocator.Error!void {
        if (h.file_graph != null) return;
        const a = h.parsed.arena.allocator();
        var g = h.parsed.graph;
        g.passes = try a.dupe(schema.Pass, g.passes);
        g.targets = try a.dupe(schema.Target, g.targets);
        h.file_graph = g;
    }

    fn materialUsed(g: schema.Graph, name: []const u8) bool {
        for (g.passes) |p| {
            const used = switch (p.kind) {
                .fullscreen => |fp| fp.material,
                .present => |pp| pp.material,
                .scene3d => |sp| sp.material,
                else => "",
            };
            if (std.mem.eql(u8, used, name)) return true;
        }
        return false;
    }

    /// The running graph's settings, to keep or to apply later.
    pub fn captureSettings(h: *Host, arena: std.mem.Allocator) std.mem.Allocator.Error!Settings {
        return Settings.capture(arena, &h.parsed.graph);
    }

    /// Applies settings over the running graph by name and plans it again. False, with the graph as before and
    /// the reason in `diag`, when the plan refuses them.
    pub fn applySettings(h: *Host, s: Settings) bool {
        var arena = std.heap.ArenaAllocator.init(h.gpa);
        defer arena.deinit();
        const before = Settings.capture(arena.allocator(), &h.parsed.graph) catch return false;
        const g: *schema.Graph = @constCast(&h.parsed.graph);
        s.apply(h.parsed.arena.allocator(), g) catch return false;
        h.diag.reset();
        if (!h.recompile(&.{})) {
            before.apply(h.parsed.arena.allocator(), g) catch |err| log.err("rendergraph: cannot restore the settings: {s}", .{@errorName(err)});
            _ = h.recompile(&.{});
            return false;
        }
        for (s.passes) |ps| for (ps.set) |c| {
            for (h.parsed.graph.passes, 0..) |p, i| if (std.mem.eql(u8, p.name, ps.name)) {
                const copy = h.gpa.dupe(f32, c.value) catch continue;
                defer h.gpa.free(copy);
                _ = h.setConstant(i, c.name, copy);
            };
        };
        h.dirty = true;
        return true;
    }

    fn savedText(h: *Host) SaveError![]u8 {
        var tmp = std.heap.ArenaAllocator.init(h.gpa);
        defer tmp.deinit();
        const a = tmp.allocator();
        const disk: ?[]u8 = if (h.source.path) |p| h.source.read(h.source.ctx, p, a) else null;
        const text: [:0]const u8 = if (disk) |d| try a.dupeSentinel(u8, d, 0) else h.source.embedded;
        const comments = try writer.Comments.collect(a, text);
        if (h.file_graph == null) return writer.toOwned(h.gpa, h.parsed.graph, comments);
        const now = try Settings.capture(a, &h.parsed.graph);
        try now.apply(h.parsed.arena.allocator(), &h.file_graph.?);
        return writer.toOwned(h.gpa, h.file_graph.?, comments);
    }

    /// Writes the graph to the file it was loaded from.
    pub fn save(h: *Host) SaveError!void {
        const path = h.source.path orelse return error.NoFile;
        const text = try h.savedText();
        defer h.gpa.free(text);
        if (!h.source.write(h.source.ctx, path, text)) return error.WriteFailed;
        h.last_hash = std.hash.Wyhash.hash(0, text);
        h.dirty = false;
        for (h.mats.items) |*mt| {
            if (!mt.unsaved) continue;
            if (h.file_graph) |fg| if (!materialUsed(fg, mt.mat.name)) continue;
            const mp = mt.path orelse continue;
            const mtext = try mt.mat.text(h.gpa);
            defer h.gpa.free(mtext);
            if (!h.source.write(h.source.ctx, mp, mtext)) return error.WriteFailed;
            mt.hash = std.hash.Wyhash.hash(0, mtext);
            mt.unsaved = false;
        }
    }

    /// Writes a material to its file and remembers the new content, so it does not reload.
    pub fn saveMaterial(h: *Host, name: []const u8) SaveError!void {
        for (h.mats.items) |*mt| {
            if (!std.mem.eql(u8, mt.mat.name, name)) continue;
            const path = mt.path orelse return error.NoFile;
            const text = try mt.mat.text(h.gpa);
            defer h.gpa.free(text);
            if (!h.source.write(h.source.ctx, path, text)) return error.WriteFailed;
            mt.hash = std.hash.Wyhash.hash(0, text);
            h.mat_dirty = false;
            return;
        }
        return error.NoFile;
    }
};

/// The graph text `source` in the canonical layout, with its comments. `diag` receives the reason
/// when it does not parse. The result is owned by the caller.
pub fn formatText(o: struct { gpa: std.mem.Allocator, file: []const u8, source: [:0]const u8, diag: *schema.Diag }) schema.ParseError![]u8 {
    var parsed = try schema.parse(o.gpa, o.file, o.source, o.diag);
    defer parsed.deinit();
    const comments = try writer.Comments.collect(parsed.arena.allocator(), o.source);
    return writer.toOwned(o.gpa, parsed.graph, comments);
}

/// `--graph-fmt` and `--graph-check`: parses the graph file at `path` and writes it back in the
/// canonical layout, with its comments (`check` only compares). Returns the exit code: 0, or 1 for a
/// file that does not parse, cannot be written, or (with `check`) is not canonical.
pub fn formatFile(path: []const u8, check: bool) u8 {
    const fileio = @import("../fileio.zig");
    const gpa = fileio.alloc;
    const pz = gpa.dupeSentinel(u8, path, 0) catch return 1;
    defer gpa.free(pz);
    const raw = fileio.readFile(pz) orelse {
        log.err("{s}: cannot read the file\n", .{path});
        return 1;
    };
    defer gpa.free(raw);
    const src = gpa.dupeSentinel(u8, raw, 0) catch return 1;
    defer gpa.free(src);
    var d: schema.Diag = .{};
    const out = formatText(.{ .gpa = gpa, .file = path, .source = src, .diag = &d }) catch {
        log.err("{s}\n", .{d.message()});
        return 1;
    };
    defer gpa.free(out);
    if (std.mem.eql(u8, out, raw)) return 0;
    if (check) {
        log.err("{s}: not in canonical form (run --graph-fmt={s})\n", .{ path, path });
        return 1;
    }
    if (!fileio.writeFile(pz, out)) {
        log.err("{s}: cannot write the file\n", .{path});
        return 1;
    }
    return 0;
}
