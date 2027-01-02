//! checks3d: the engine's rendered 3D checks, one program. `zig build test-checks3d-<name>` runs one check;
//! the list is `manifest.zig`.
//!
//!   zig build checks3d -- --check=<name> [--run=<name>] [--lockstep] [--offscreen]
//!
//! A manifest entry names the features `Gfx.addToGraph` puts into `checks3d.zon` before the check starts; a run can name its own.
//! A check module has a `Check` struct. Optional on it: `start(self, run, shots)` after it is zeroed,
//! `ready(self, world)` once the scene is loaded, a module-level `prepare(run)` before it loads, `tick(self, world, frames, dt)` before the world updates, `step(self, world, frames, ticks) ?u8` after each
//! rendered frame (an exit code ends the run), and `hook(self)` for the editor script of an editor entry.
//! A check whose features the backend lacks is skipped: it exits 0, or 1 for a run that must fail.
const e = @import("enginex");
const std = @import("std");
const log = e.log;
const manifest = @import("manifest.zig");
const modules = @import("modules.zig");
const shd_bend = @import("shd_bend");
const shd_depthresolve = @import("shd_depthresolve");
const shd_depthresolve_water = @import("shd_depthresolve_water");
const shd_textures = @import("shd_textures");
const shd_water = @import("shd_water");
const shd_worldpos = @import("shd_worldpos");

const ecs = e.ecs;
const render3d = e.render3d;

const checks = manifest.checks;

fn Module(comptime i: usize) type {
    return @field(modules, checks[i].name);
}

const storage_size = blk: {
    var n: usize = 0;
    for (0..checks.len) |i| n = @max(n, @sizeOf(Module(i).Check));
    break :blk n;
};

const storage_align = blk: {
    var n: usize = 1;
    for (0..checks.len) |i| n = @max(n, @alignOf(Module(i).Check));
    break :blk n;
};

const Stepper = struct {
    ptr: *anyopaque,
    stepFn: ?*const fn (*anyopaque, *ecs.World, u32, u32) ?u8,
    tickFn: ?*const fn (*anyopaque, *ecs.World, u32, f32) void,
};

fn entry(name: []const u8) ?manifest.Check {
    for (checks) |c| if (std.mem.eql(u8, c.name, name)) return c;
    return null;
}

fn runOf(f: Game.Flags) []const u8 {
    return f.run orelse manifest.default_run;
}

fn hasRun(c: manifest.Check, run: []const u8) bool {
    for (c.runs) |r| if (std.mem.eql(u8, r.name, run)) return true;
    return false;
}

fn expectsFail(f: Game.Flags) bool {
    const c = entry(f.check orelse return false) orelse return false;
    for (c.runs) |r| if (std.mem.eql(u8, r.name, runOf(f))) return r.fails;
    return false;
}

fn msaaOf(f: Game.Flags) bool {
    const c = entry(f.check orelse return true) orelse return true;
    return c.msaa;
}

fn featuresOf(f: Game.Flags) []const []const u8 {
    const c = entry(f.check orelse return &.{}) orelse return &.{};
    for (c.runs) |r| if (std.mem.eql(u8, r.name, runOf(f))) return r.features orelse c.features;
    return c.features;
}

fn unsupported(gx: *e.gfx.Gfx, f: Game.Flags) ?[]const u8 {
    for (featuresOf(f)) |name| {
        const feature = std.meta.stringToEnum(e.gfx.QualityFeature, name) orelse continue;
        if (gx.featureUnsupported(feature)) |why| return why;
    }
    return null;
}

fn addFeatures(gx: *e.gfx.Gfx, f: Game.Flags) !void {
    for (featuresOf(f)) |name| {
        const feature = std.meta.stringToEnum(e.gfx.QualityFeature, name) orelse {
            log.err("checks3d: the manifest names a feature {s} that addToGraph does not know\n", .{name});
            return error.UnknownFeature;
        };
        gx.addToGraph(feature) catch |err| {
            log.err("checks3d: addToGraph({s}): {s}\n", .{ name, @errorName(err) });
            return err;
        };
        if (std.meta.stringToEnum(e.gfx.Stage, name)) |stage| gx.setStage(.{ .s = stage, .on = true }) catch |err| {
            log.err("checks3d: setStage({s}): {s}\n", .{ name, @errorName(err) });
            return err;
        };
    }
    if (!msaaOf(f)) gx.setAntialiasing(.none) catch |err| {
        log.err("checks3d: setAntialiasing(.none): {s}\n", .{@errorName(err)});
        return err;
    };
}

fn prepare(ctx: *e.app.Ctx, name: []const u8, run: []const u8) void {
    inline for (0..checks.len) |i| {
        if (std.mem.eql(u8, checks[i].name, name)) {
            if (@hasDecl(Module(i), "prepare")) Module(i).prepare(ctx, run);
        }
    }
}

/// A CPU bench entry is a program: its module has `bench(ctx, crowd, only)` and no scene is loaded.
fn runBench(name: []const u8, ctx: *e.app.Ctx, f: Game.Flags) ?u8 {
    inline for (0..checks.len) |i| {
        if (std.mem.eql(u8, checks[i].name, name) and @hasDecl(Module(i), "bench")) return Module(i).bench(ctx, f.crowd, f.only);
    }
    return 2;
}

fn listChecks() void {
    log.err("checks3d: --check=<name>, one of:", .{});
    for (checks) |c| log.err(" {s}", .{c.name});
    log.err("\n", .{});
}

pub const Game = struct {
    pub const Flags = struct {
        check: ?[:0]const u8 = null,
        run: ?[:0]const u8 = null,
        /// The size of the crowd of a bench entry.
        crowd: u32 = 5000,
        /// The one configuration of a bench entry to run.
        only: ?[:0]const u8 = null,
    };

    stepper: ?Stepper,
    check: ?[:0]const u8,
    ticks: u32,
    frames: u32,
    gpa: std.mem.Allocator,
    storage: [storage_size]u8 align(storage_align),

    pub fn install(ctx: *e.app.Ctx, f: Flags) !void {
        if (expectsFail(f)) log.expectErr(.{});
        if (f.check) |name| prepare(ctx, name, runOf(f));
        const w = ctx.world;
        e.transform.install3D(w);
        e.camera3d.install(w);
        render3d.install(w);
        e.anim.install(w, .{ .registry = ctx.registry, .source = ctx.source });
    }

    pub fn create(o: struct { gpa: std.mem.Allocator, ctx: *e.app.Ctx, flags: Flags }) !*Game {
        const gx = o.ctx.gfx;
        const f = o.flags;
        const g = try o.gpa.create(Game);
        errdefer o.gpa.destroy(g);
        g.gpa = o.gpa;
        g.ticks = 0;
        g.frames = 0;
        if (unsupported(gx, f)) |why| {
            const must_fail = expectsFail(f);
            if (must_fail) log.err("checks3d: FAIL {s}: skipped, so it cannot pass: {s}\n", .{ f.check.?, why }) else log.info("checks3d: skipped {s}: {s}\n", .{ f.check.?, why });
            g.stepper = null;
            g.check = null;
            o.ctx.quit(if (must_fail) 1 else 0);
            return g;
        }
        try addFeatures(gx, f);
        g.check = f.check;
        g.stepper = if (f.check) |name| g.begin(name, runOf(f), o.ctx.flags.shots, o.ctx.world) else null;
        return g;
    }

    pub fn destroy(g: *Game) void {
        g.gpa.destroy(g);
    }

    pub fn tool(ctx: *e.app.Ctx, f: Flags) ?u8 {
        const name = f.check orelse {
            if (ctx.flags.scene_fmt != null or ctx.flags.scene_check != null or ctx.flags.graph_fmt != null or ctx.flags.graph_check != null) return null;
            listChecks();
            return 2;
        };
        const c = entry(name) orelse {
            log.err("checks3d: no check named {s}\n", .{name});
            listChecks();
            return 2;
        };
        if (!hasRun(c, runOf(f))) {
            log.err("checks3d: {s} has no run named {s}\n", .{ name, runOf(f) });
            return 2;
        }
        if (c.bench == .cpu) return runBench(name, ctx, f);
        if (ctx.mode == .headless) {
            log.err("checks3d: --check={s} needs a window or an offscreen target\n", .{name});
            return 2;
        }
        return null;
    }

    pub fn wantsShots(f: Flags) bool {
        return f.check != null;
    }

    pub fn sceneName(_: *e.app.Ctx, f: Flags) ?[]const u8 {
        const c = entry(f.check orelse return null) orelse return null;
        return c.scene;
    }

    pub fn graphName(_: *e.app.Ctx, f: Flags) []const u8 {
        const c = entry(f.check orelse return options.graph) orelse return options.graph;
        for (c.runs) |r| if (std.mem.eql(u8, r.name, runOf(f))) return r.graph orelse c.graph;
        return c.graph;
    }

    pub fn configure(cfg: *e.app.Config, f: Flags) void {
        const c = entry(f.check orelse return) orelse return;
        for (c.runs) |r| if (std.mem.eql(u8, r.name, runOf(f))) {
            if (r.buffer_pool_size) |n| cfg.buffer_pool_size = n;
            if (r.uniform_buffer_size) |n| cfg.uniform_buffer_size = n;
        };
    }

    pub fn configureEditor(o: *e.editor.Options, f: Flags) void {
        o.new_entity_components = &.{"Transform3D"};
        o.grid = 1;
        if (f.check) |name| inline for (0..checks.len) |i| {
            if (std.mem.eql(u8, checks[i].name, name) and @hasDecl(Module(i).Check, "hook")) o.script = .from_game;
        };
    }

    pub fn tick(g: *Game, ctx: *e.app.Ctx, dt: f32) void {
        g.ticks += 1;
        if (g.stepper) |s| if (s.tickFn) |f| f(s.ptr, ctx.world, g.frames, dt);
    }

    pub fn render(g: *Game, ctx: *e.app.Ctx, _: f32) void {
        const gx = ctx.gfx;
        g.frames += 1;
        if (g.frames == 1 and g.stepper != null) if (gx.software_renderer) |name| {
            log.err("checks3d: FAIL OpenGL renders in software ({s}): the pictures say nothing about the graphics card\n", .{name});
            ctx.quit(1);
            return;
        };
        if (g.stepper) |s| if (s.stepFn) |f| if (f(s.ptr, ctx.world, g.frames, g.ticks)) |code| ctx.quit(code);
    }

    fn begin(g: *Game, name: []const u8, run: []const u8, shots: ?[]const u8, loaded: ?*ecs.World) ?Stepper {
        inline for (0..checks.len) |i| {
            if (std.mem.eql(u8, checks[i].name, name)) {
                const M = Module(i);
                const c: *M.Check = @ptrCast(@alignCast(&g.storage));
                c.* = .{};
                if (@hasDecl(M.Check, "start")) c.start(run, shots);
                if (@hasDecl(M.Check, "ready")) if (loaded) |w| c.ready(w);
                const wrap = struct {
                    fn step(p: *anyopaque, world: *ecs.World, frames: u32, ticks: u32) ?u8 {
                        const self: *M.Check = @ptrCast(@alignCast(p));
                        return self.step(world, frames, ticks);
                    }
                    fn tick(p: *anyopaque, world: *ecs.World, frames: u32, dt: f32) void {
                        const self: *M.Check = @ptrCast(@alignCast(p));
                        self.tick(world, frames, dt);
                    }
                };
                return .{
                    .ptr = c,
                    .stepFn = if (@hasDecl(M.Check, "step")) wrap.step else null,
                    .tickFn = if (@hasDecl(M.Check, "tick")) wrap.tick else null,
                };
            }
        }
        return null;
    }

    pub fn editorScript(g: *Game) ?e.editor.ScriptHook {
        const name = g.check orelse return null;
        inline for (0..checks.len) |i| {
            if (std.mem.eql(u8, checks[i].name, name)) {
                const M = Module(i);
                if (!@hasDecl(M.Check, "hook")) return null;
                const c: *M.Check = @ptrCast(@alignCast(&g.storage));
                return c.hook();
            }
        }
        return null;
    }
};

pub const options: e.app.Options = .{
    .name = "checks3d",
    .graph = "checks3d.zon",
    .audio = false,
    .loading_frame = true,
    .high_dpi = false,
    .shot_scale = 1,
    .shaders = &.{ e.gfx.Program.of(shd_water, "water"), e.gfx.Program.of(shd_water, "water_depth"), e.gfx.Program.of(shd_water, "water_velocity"), e.gfx.Program.of(shd_worldpos, "worldpos"), e.gfx.Program.of(shd_depthresolve, "depthresolve"), e.gfx.Program.of(shd_depthresolve_water, "depthresolve_water"), e.gfx.Program.of(shd_textures, "textures"), e.gfx.Program.of(shd_textures, "textures_quad"), e.gfx.Program.of(shd_bend, "bend"), e.gfx.Program.of(shd_bend, "bend_depth"), e.gfx.Program.of(shd_bend, "bend_velocity") },
};

pub fn main(init: std.process.Init) void {
    var o = options;
    o.files = @import("game_files").files;
    e.app.runGame(Game, init, o);
}
