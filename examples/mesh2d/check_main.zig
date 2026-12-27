// zlinter-disable example_flag_parser - the trim report runs before the runner starts and takes file names
//! The rendered checks, the fill bench and the trim report of mesh2d. `zig build test-mesh2d`, `test-mesh2d-smaa`
//! and `test-mesh2d-aa-add` run the checks; `zig build mesh2d-check` runs the bench and the trim report. The game
//! is `main.zig`.
const e = @import("enginex");
const std = @import("std");
const log = e.log;
const aa_add_check = @import("aa_add_check.zig");
const check = @import("check.zig");
const Scenes = @import("Scenes.zig");
const smaa_check = @import("smaa_check.zig");

const gfx = e.gfx;

const Mode = enum { check, bench, smaa_check, aa_add_check };

const Game = struct {
    pub const Flags = struct {
        image: [:0]const u8 = "examples/courier/assets/art/bg/outpost_mid.png",
        layers: u32 = 8,
        mode: Scenes.Mode = .quad,
        check: bool = false,
        smaa_check: bool = false,
        aa_add_check: bool = false,
    };

    mode: Mode,
    frame: u32,
    scenes: Scenes,
    check: check.Check,
    aa_add: aa_add_check.Check,
    gpa: std.mem.Allocator,

    fn modeOf(bench: bool, flags: Flags) Mode {
        if (flags.aa_add_check) return .aa_add_check;
        if (flags.smaa_check) return .smaa_check;
        if (flags.check) return .check;
        if (bench) return .bench;
        log.err("mesh2d-check: needs --check, --smaa-check, --aa-add-check or --bench=<file>\n", .{});
        std.process.exit(2);
    }

    pub fn graphName(ctx: *e.app.Ctx, flags: Flags) []const u8 {
        if (flags.smaa_check) return "smaa.zon";
        return if (modeOf(ctx.flags.bench != null, flags) == .bench) "plain.zon" else "mesh2d.zon";
    }

    pub fn configure(cfg: *e.app.Config, flags: Flags) void {
        cfg.title = "mesh2d";
        if (flags.check or flags.smaa_check or flags.aa_add_check) {
            cfg.lockstep = true;
            if (cfg.shot_size == null) cfg.shot_size = .{ .w = 1600, .h = 900 };
        }
    }

    pub fn create(o: struct { gpa: std.mem.Allocator, ctx: *e.app.Ctx, flags: Flags }) !*Game {
        const mode = modeOf(o.ctx.flags.bench != null, o.flags);
        const g = try o.gpa.create(Game);
        errdefer o.gpa.destroy(g);
        g.* = .{
            .mode = mode,
            .frame = 0,
            .scenes = try Scenes.init(.{
                .assets = o.ctx.assets,
                .want_real = mode != .bench,
                .bench_path = if (mode == .bench) o.flags.image else null,
                .bench_layers = o.flags.layers,
                .bench_mode = o.flags.mode,
            }),
            .check = .{ .scenes = &g.scenes },
            .aa_add = .{},
            .gpa = o.gpa,
        };
        return g;
    }

    pub fn destroy(g: *Game) void {
        g.scenes.deinit();
        g.gpa.destroy(g);
    }

    pub fn render(g: *Game, ctx: *e.app.Ctx, alpha: f32) void {
        const gx = ctx.gfx;
        defer g.frame += 1;
        switch (g.mode) {
            .bench => {
                if (g.frame == 0) g.scenes.setup(gx, .bench);
                g.scenes.record(gx, alpha);
            },
            .aa_add_check => {
                if (g.frame == 0) g.scenes.setup(gx, .aa_add);
                if (g.aa_add.drive(gx, g.frame)) |code| {
                    ctx.quit(code);
                    return;
                }
                g.scenes.record(gx, alpha);
            },
            .smaa_check => {
                if (g.frame == 0) g.scenes.setup(gx, .smaa);
                if (smaa_check.drive(gx, g.frame)) |code| {
                    ctx.quit(code);
                    return;
                }
                g.scenes.record(gx, alpha);
            },
            .check => {
                if (g.check.drive(gx, g.frame)) |code| {
                    ctx.quit(code);
                    return;
                }
                g.scenes.record(gx, alpha);
            },
        }
    }
};

fn hasFlag(args: []const [:0]const u8, name: []const u8) bool {
    for (args[1..]) |a| if (a.len == name.len + 2 and std.mem.startsWith(u8, a, "--") and std.mem.eql(u8, a[2..], name)) return true;
    return false;
}

/// Trims the art files named on the command line (or Courier's) and prints what is left, with no window.
fn trimReport(args: []const [:0]const u8) void {
    const gpa = e.fileio.alloc;
    var any = false;
    for (args[1..]) |a| {
        if (!std.mem.endsWith(u8, a, ".png")) continue;
        any = true;
        reportOne(gpa, a);
    }
    if (!any) for (Scenes.real_paths) |p| reportOne(gpa, p);
}

fn reportOne(gpa: std.mem.Allocator, path: [:0]const u8) void {
    const img = gfx.readImageFile(path) orelse {
        log.err("mesh2d: cannot read {s}\n", .{path});
        return;
    };
    defer img.deinit();
    var mesh = e.mesh2d.trim(gpa, img.px, @intCast(img.w), @intCast(img.h), .{}) catch return;
    defer mesh.deinit(gpa);
    var quad = e.mesh2d.rectMesh(gpa, @intCast(img.w), @intCast(img.h)) catch return;
    defer quad.deinit(gpa);
    const cov = e.mesh2d.coverageGaps(.{ .a = gpa, .mesh = mesh, .rgba = img.px, .w = @intCast(img.w), .h = @intCast(img.h), .alpha_threshold = 0 }) catch return;
    log.debug("{s}: {d} x {d}, {d} vertices, {d} triangles, {d:.1} % of the rectangle, missed {d}, doubled {d}\n", .{ path, img.w, img.h, mesh.vertices.len, mesh.triangleCount(), mesh.area() / quad.area() * 100, cov.missed, cov.doubled });
}

pub fn main(init: std.process.Init) !void {
    const args = try init.minimal.args.toSlice(init.arena.allocator());
    if (hasFlag(args, "trim-report")) return trimReport(args);
    e.app.runGame(Game, init, .{
        .name = "mesh2d",
        .graph = "mesh2d.zon",
        .files = @import("game_files").files,
        .assets = false,
        .audio = false,
        .width = 1600,
        .height = 900,
    });
}
