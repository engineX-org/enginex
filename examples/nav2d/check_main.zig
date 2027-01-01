//! The checks of nav2d: the headless check (`--check`), the bake check (`--nav-check`, `--nav-bake`), the
//! bench, the fuzz and the editor check (`--editor --editor-nav-check`). `zig build test-nav2d` and
//! `zig build test-nav2d-editor` run them; `zig build nav2d-check -- <flags>` runs one. The game is `main.zig`.
const e = @import("enginex");
const std = @import("std");
const log = e.log;
const bench = @import("bench.zig");
const check = @import("check.zig");
const editor_check = @import("editor_check.zig");
const game = @import("main.zig");
const level = @import("level.zig");

const nav2d = e.nav2d;

const Check = struct {
    pub const Flags = struct {
        check: bool = false,
        door: game.DoorMode = .open,
        expect_state: ?[:0]const u8 = null,
        fuzz: ?u32 = null,
        fuzz_seed: u64 = 1,
        fuzz_explain: ?[:0]const u8 = null,
        nav_check: bool = false,
        nav_bake: bool = false,
        editor_nav_check: bool = false,
        editor_nav_shots: ?[:0]const u8 = null,
    };

    inner: *game.Game,
    checking: bool,
    gpa: std.mem.Allocator,
    state: check.Check,
    editor_nav: editor_check.Check,

    pub const components = game.Game.components;

    pub fn tool(ctx: *e.app.Ctx, flags: Flags) ?u8 {
        if (flags.fuzz) |n| {
            const rep = nav2d.fuzz.run(e.fileio.alloc, flags.fuzz_seed, n);
            if (rep.failure) |f| {
                nav2d.fuzz.describe(e.fileio.alloc, rep.failed_seed.?);
                log.err("nav2d fuzz: seed {d} failed with {s}\n", .{ rep.failed_seed.?, @errorName(f) });
            }
            log.result(rep.failure == null, "nav2d fuzz: {d} cases, {d} triangles, {d} crossings, {d} points, {d} paths ({d} not compared: the reference squeezes through a closed passage), worst length ratio {d:.4} (seed {d}, from ({d:.3}, {d:.3}) to ({d:.3}, {d:.3})): {s}\n", .{ rep.cases, rep.triangles, rep.splits, rep.points, rep.paths, rep.squeezes, rep.max_ratio, rep.max_seed, rep.max_pair[0].x, rep.max_pair[0].y, rep.max_pair[1].x, rep.max_pair[1].y, if (rep.failure == null) "ok" else "FAILED" });
            return if (rep.failure == null) 0 else 1;
        }
        if (flags.fuzz_explain) |v| {
            var it = std.mem.splitScalar(u8, v, ',');
            var vals: [5]f32 = undefined;
            for (&vals) |*x| x.* = std.fmt.parseFloat(f32, it.next() orelse "0") catch 0;
            nav2d.fuzz.describe(e.fileio.alloc, @intFromFloat(vals[0]));
            nav2d.fuzz.explain(e.fileio.alloc, @intFromFloat(vals[0]), .{ .x = vals[1], .y = vals[2] }, .{ .x = vals[3], .y = vals[4] }) catch return 1;
            return 0;
        }
        if (ctx.flags.bench != null) {
            bench.run(e.fileio.alloc, ctx.source) catch return 1;
            return 0;
        }
        if (flags.nav_check or flags.nav_bake) {
            if (ctx.flags.assets) |a| ctx.assets.files.setRoot(a) else _ = ctx.assets.files.useDefaultRoot();
            return bakedFile(ctx, flags.nav_bake);
        }
        return null;
    }

    pub fn configure(cfg: *e.app.Config, flags: Flags) void {
        game.Game.configure(cfg, .{});
        cfg.lockstep = cfg.lockstep or flags.check;
    }

    pub fn install(ctx: *e.app.Ctx, _: Flags) void {
        game.Game.install(ctx, .{});
    }

    pub fn sceneLoaded(g: *Check, ctx: *e.app.Ctx) void {
        game.Game.sceneLoaded(g.inner, ctx);
    }

    pub fn create(o: struct { gpa: std.mem.Allocator, ctx: *e.app.Ctx, flags: Flags }) !*Check {
        const g = try o.gpa.create(Check);
        errdefer o.gpa.destroy(g);
        g.gpa = o.gpa;
        g.checking = o.flags.check;
        g.state = .{};
        g.inner = try game.Game.create(.{ .gpa = o.gpa, .ctx = o.ctx, .flags = .{ .door = o.flags.door } });
        g.editor_nav = .{ .source = &g.inner.scene_source };
        if (o.flags.editor_nav_shots) |dir| g.editor_nav.dir = dir;
        g.state.expect(o.flags.expect_state);
        return g;
    }

    pub fn destroy(g: *Check) void {
        game.Game.destroy(g.inner);
        g.gpa.destroy(g);
    }

    pub fn tick(g: *Check, ctx: *e.app.Ctx, dt: f32) void {
        g.inner.map.update(ctx.input);
        g.inner.step(ctx, dt);
        if (g.checking) g.state.tick(g.inner) else g.inner.drawOverlay();
    }

    pub fn render(g: *Check, ctx: *e.app.Ctx, alpha: f32) void {
        game.Game.render(g.inner, ctx, alpha);
    }

    pub fn configureEditor(o: *e.editor.Options, flags: Flags) void {
        if (!flags.editor_nav_check) return;
        o.script = .from_game;
    }

    pub fn editorScript(g: *Check) ?e.editor.ScriptHook {
        return g.editor_nav.hook();
    }
};

fn bakedFile(ctx: *e.app.Ctx, write: bool) u8 {
    const gpa = e.fileio.alloc;
    const files = &ctx.assets.files;
    const fresh = level.Fresh.create(.{ .gpa = gpa, .source = ctx.source, .assets = ctx.assets }) catch return 1;
    defer fresh.destroy();
    var mesh = nav2d.bakeLevel(&fresh.world, gpa) catch |err| {
        log.err("nav2d: the scene does not bake: {s}\n", .{@errorName(err)});
        return 1;
    };
    defer mesh.deinit();
    const blob = mesh.save(gpa) catch return 1;
    defer gpa.free(blob);
    const stamp = nav2d.sourceHash(&fresh.world).?;
    if (write) {
        var pb: [1024]u8 = undefined;
        const path = files.path(&pb, level.mesh_asset);
        nav2d.save(path, blob) catch return 1;
        nav2d.saveStamp(path, stamp) catch return 1;
        log.debug("nav2d: baked {d} triangles, {d} bytes to {s}\n", .{ mesh.tris.len, blob.len, path });
        return 0;
    }
    const committed = files.read(level.mesh_asset) orelse {
        log.err("nav2d: nav check FAILED: {s} is missing (zig build nav2d-nav-bake)\n", .{level.mesh_asset});
        return 1;
    };
    defer gpa.free(committed);
    const same = std.mem.eql(u8, committed, blob);
    const stamped = nav2d.readStamp(files, level.mesh_asset);
    const ok = same and stamped != null and stamped.? == stamp;
    log.result(ok, "nav2d: nav check: {s} has {d} bytes, a fresh bake of the scene {d} ({s}); its stamp is {?x}, the scene hashes to {x} {s}\n", .{ level.mesh_asset, committed.len, blob.len, if (same) "the same bytes" else "other bytes", stamped, stamp, if (ok) "ok" else "FAILED (zig build nav2d-nav-bake)" });
    return if (ok) 0 else 1;
}

pub fn main(init: std.process.Init) void {
    e.app.runGame(Check, init, game.options);
}
