//! particles2d: GPU particles in 2D (`enginex.particles2d`) and their rendered check.
//!
//!   zig build particles2d -- [--scene=burst|sheet|blend|cull|fountain|lit|demo|bench]
//!                            [--shot=/abs/file.png] [--shot-frame=N] [--res=1280x720] [--lockstep] [--cpu] [--check [--repeat]]
//!   zig build test-particles2d                    (window and GPU: the rendered check, `--check` then `--check --repeat`)
//!   zig build -Doptimize=ReleaseFast particles2d -- --bench=out.json --amount=100000 [--additive]
//!         --frames=600 --warmup=120 --no-vsync --unthrottled --res=1280x720
//!
//! `--cpu` simulates on the CPU where compute shaders exist. Keys: 1 to 7 pick a scene, Esc quits.
const std = @import("std");
const e = @import("enginex");
const scenes = @import("scenes.zig");
const check = @import("check.zig");

const gfx = e.gfx;
const Scene = scenes.Scene;

var frame: u32 = 0;
var check_state: check.Check = .{};
var map: e.input.ActionMap(enum { quit, s1, s2, s3, s4, s5, s6, s7 }) = .{};

const Game = struct {
    pub const Flags = struct {
        scene: Scene = .demo,
        shot: ?[:0]const u8 = null,
        shot_frame: u32 = 200,
        amount: u32 = 10_000,
        additive: bool = false,
        cpu: bool = false,
        check: bool = false,
        repeat: bool = false,
    };

    flags: Flags,
    bench: bool,

    pub fn graphName(ctx: *e.app.Ctx, flags: Flags) []const u8 {
        return if (ctx.flags.bench != null and !flags.check) "plain.zon" else "particles2d.zon";
    }

    pub fn configure(cfg: *e.app.Config, flags: Flags) void {
        cfg.title = "particles2d";
        if (flags.check) {
            cfg.lockstep = true;
            if (cfg.shot_size == null) cfg.shot_size = .{ 1280, 720 };
        }
    }

    pub fn init(g: *Game, ctx: *e.app.Ctx, flags: Flags) !void {
        g.* = .{ .flags = flags, .bench = ctx.flags.bench != null };
        scenes.bench_amount = flags.amount;
        scenes.bench_additive = flags.additive;
        e.particles2d.force_cpu = flags.cpu;
        check_state.repeat = flags.repeat;
        try scenes.init();
        map.bind(.quit, &.{.{ .key = .ESCAPE }});
        map.bind(.s1, &.{.{ .key = ._1 }});
        map.bind(.s2, &.{.{ .key = ._2 }});
        map.bind(.s3, &.{.{ .key = ._3 }});
        map.bind(.s4, &.{.{ .key = ._4 }});
        map.bind(.s5, &.{.{ .key = ._5 }});
        map.bind(.s6, &.{.{ .key = ._6 }});
        map.bind(.s7, &.{.{ .key = ._7 }});
    }

    pub fn deinit(_: *Game) void {
        scenes.deinit();
    }

    pub fn tick(_: *Game, ctx: *e.app.Ctx, dt: f32) void {
        map.update();
        if (map.justPressed(.quit)) ctx.quit(0);
        const order = [_]Scene{ .burst, .sheet, .blend, .cull, .fountain, .lit, .demo };
        inline for (.{ .s1, .s2, .s3, .s4, .s5, .s6, .s7 }, 0..) |a, i| {
            if (map.justPressed(a)) scenes.setup(order[i]);
        }
        scenes.tick(dt);
    }

    pub fn render(g: *Game, ctx: *e.app.Ctx, alpha: f32) void {
        defer frame += 1;
        if (g.flags.check) {
            if (check_state.drive(frame)) |code| {
                ctx.quit(code);
                return;
            }
            scenes.record(alpha, check_state.eye);
        } else if (g.bench) {
            if (frame == 0) scenes.setup(.bench);
            scenes.record(alpha, e.math.v2(0, 0));
        } else {
            if (frame == 0) scenes.setup(g.flags.scene);
            scenes.record(alpha, e.math.v2(0, 0));
            if (g.flags.shot) |p| {
                if (frame == g.flags.shot_frame) gfx.requestScreenshot(p);
                if (frame == g.flags.shot_frame + 6) ctx.quit(0);
            }
        }
    }
};

pub fn main(init: std.process.Init) void {
    e.app.runGame(Game, init, .{
        .name = "particles2d",
        .graph = "particles2d.zon",
        .files = @import("game_files").files,
        .assets = false,
        .audio = false,
        .width = 1280,
        .height = 720,
    });
}
