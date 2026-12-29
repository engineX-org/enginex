//! Manual check of two render graph outputs: one world, two cameras, each with its own
//! background and HUD canvas, and a layer that only the left camera shows.
//!
//!   zig build split-demo -- [--shot=/abs/file.png] [--graph=examples/split_demo/split.zon]
const e = @import("enginex");
const std = @import("std");
const m = e.math;
const Color = m.Color;
const v2 = m.v2;
const Rect = m.Rect;

const Game = struct {
    pub const Flags = struct {
        shot: ?[:0]const u8 = null,
    };

    shot: ?[:0]const u8,
    tick_n: u32,
    gpa: std.mem.Allocator,

    pub fn configure(cfg: *e.app.Config, flags: Flags) void {
        cfg.title = "Render graph: two outputs";
        cfg.lockstep = cfg.lockstep or flags.shot != null;
    }

    pub fn create(o: struct { gpa: std.mem.Allocator, ctx: *e.app.Ctx, flags: Flags }) !*Game {
        const g = try o.gpa.create(Game);
        g.* = .{ .shot = o.flags.shot, .tick_n = 0, .gpa = o.gpa };
        return g;
    }

    pub fn destroy(g: *Game) void {
        g.gpa.destroy(g);
    }

    pub fn tick(g: *Game, _: *e.app.Ctx, _: f32) void {
        g.tick_n += 1;
    }

    pub fn render(g: *Game, ctx: *e.app.Ctx, _: f32) void {
        g.draw(ctx);
    }

    fn draw(g: *const Game, ctx: *e.app.Ctx) void {
        const gx = ctx.gfx;
        const halves = [2]Rect{ Rect.r(0, 0, 0.5, 1), Rect.r(0.5, 0, 0.5, 1) };
        gx.setOutputs(&halves);
        const t: f32 = @floatFromInt(g.tick_n);
        gx.setOutputView(0, .{ .center = v2(200 + 120 * @sin(t * 0.02), 150), .zoom = 1 });
        gx.setOutputView(1, .{ .center = v2(600, 200), .zoom = 2, .mask = 0b1011 });
        for (0..2) |o| {
            const out: u8 = @intCast(o);
            const lw = ctx.canvasSize().x * 0.5;
            const bg = gx.layerFor("bg", out);
            bg.gradientRect(.{ .size = v2(lw, ctx.canvasSize().y) }, if (o == 0) Color.hex("27406b") else Color.hex("5b2a45"), Color.hex("101018"));
            const hud = gx.layerFor("hud", out);
            hud.rect(Rect.r(16, 16, 120, 28), if (o == 0) Color.hex("e8c547") else Color.hex("6ad1b3"));
        }
        const world = gx.layer("world");
        for (0..12) |ix| for (0..8) |iy| {
            const fx: f32 = @floatFromInt(ix);
            const fy: f32 = @floatFromInt(iy);
            const c = if ((ix + iy) % 2 == 0) Color.hex("d9d9d9") else Color.hex("3a3a44");
            world.rect(Rect.r(fx * 100, fy * 80, 96, 76), c);
        };
        const secret = gx.layer("secret");
        secret.rect(Rect.r(150, 100, 240, 120), Color.hex("ff4f4f"));
        if (g.shot) |p| if (g.tick_n == 30) {
            gx.requestScreenshot(p);
        } else if (g.tick_n == 36) ctx.quit(0);
    }
};

pub fn main(init: std.process.Init) void {
    e.app.runGame(Game, init, .{
        .name = "split_demo",
        .graph = "split.zon",
        .files = @import("game_files").files,
        .assets = false,
        .audio = false,
        .width = 1600,
        .height = 900,
    });
}
