//! Out-of-focus silhouettes between the camera and the play plane.
const e = @import("enginex");
const std = @import("std");
const m = e.math;
const gfx = e.gfx;
const Vec2 = m.Vec2;
const Rect = m.Rect;
const Color = m.Color;
const v2 = m.v2;
const level = @import("level.zig");
const terrain = @import("terrain.zig");
const alloc = e.fileio.alloc;

const depth: f32 = 1.6;
const tile = level.tile;
const bottom = [_][]const u8{ "grass", "fence", "boulder", "post", "rubble" };
const mine_bottom = [_][]const u8{ "boulder", "rubble", "post", "rubble" };
const top = [_][]const u8{ "vines", "chain", "stalactites" };

const Piece = struct { tex: *gfx.Texture, anchor: Vec2, k: f32, flip: bool, hang: bool, alpha: f32 };

pub const Foreground = struct {
    pieces: std.ArrayList(Piece) = .empty,

    fn add(f: *Foreground, o: struct { assets: *e.Assets, name: []const u8, anchor: Vec2, hang: bool, k0: f32, flip: bool }) void {
        const k = if (std.mem.eql(u8, o.name, "post")) o.k0 * 0.62 else o.k0;
        var buf: [64]u8 = undefined;
        const tex = o.assets.texture(std.mem.print(&buf, "art/fg/{s}.png", .{o.name}) catch @panic("print buffer too small"));
        f.pieces.append(alloc, .{ .tex = tex, .anchor = o.anchor, .k = k, .flip = o.flip, .hang = o.hang, .alpha = if (o.hang) 0.82 else 0.92 }) catch @panic("oom");
    }

    pub fn setup(assets: *e.Assets, specs: []const terrain.Spec) Foreground {
        var f = Foreground{};
        var rng = m.Rng.init(91);
        for (specs) |s| {
            const r = s.r;
            if (s.style.lens == .none or r.size.x < 4.0) continue;
            const mine = s.style.lens == .mine;
            // Only the main walking floors get near-lens pieces; raised ledges would float when seen from below.
            const main_floor = (!mine and r.pos.y == 10.0) or (mine and r.pos.y == 34.0);
            if (main_floor and r.size.x >= 10.0) {
                var x = r.pos.x + rng.range(1, 6);
                while (x < r.end().x - 1.0) {
                    const name = if (mine) mine_bottom[rng.below(mine_bottom.len)] else bottom[rng.below(bottom.len)];
                    const k = rng.range(0.8, 1.1);
                    const flip = rng.randf() < 0.5;
                    f.add(.{ .assets = assets, .name = name, .anchor = v2(x * tile, (r.pos.y + 2.3) * tile), .hang = false, .k0 = k, .flip = flip });
                    x += rng.range(9, 17);
                }
            }
            // Hanging pieces under mine ceilings.
            if (mine and r.end().y >= 24.0 and r.end().y <= 28.0 and r.pos.y < 30.0) {
                var x2 = r.pos.x + rng.range(1, 5);
                while (x2 < r.end().x - 1.0) {
                    const name2 = top[rng.below(top.len)];
                    const k = rng.range(0.55, 0.75);
                    const flip = rng.randf() < 0.5;
                    f.add(.{ .assets = assets, .name = name2, .anchor = v2(x2 * tile, 25.6 * tile), .hang = true, .k0 = k, .flip = flip });
                    x2 += rng.range(8, 15);
                }
            }
        }
        // The bluff above the mine reads as a ceiling from inside the cave.
        for ([2]f32{ 88.0, 104.0 }) |x3| {
            const i: usize = @intFromFloat(x3);
            f.add(.{ .assets = assets, .name = top[i % 3], .anchor = v2(x3 * tile, 25.6 * tile), .hang = true, .k0 = 0.6, .flip = i % 2 == 0 });
        }
        return f;
    }

    pub fn draw(f: *const Foreground, cv: *gfx.Canvas, cam: Vec2, view: Vec2, tint: Color) void {
        const half = view.scale(0.5);
        for (f.pieces.items) |p| {
            const pos = p.anchor.sub(cam).scale(depth).add(half);
            const sz = p.tex.size().scale(p.k);
            if (!(pos.x > -sz.x and pos.x < view.x + sz.x and pos.y > -sz.y - 40 and pos.y < view.y + sz.y + 40)) continue;
            // Sprite offset (-w/2, 0 or -h) in texture pixels, scaled with the sprite.
            const off = v2(-p.tex.w * 0.5, if (p.hang) 0 else -p.tex.h).scale(p.k);
            cv.texRect(.{ .tex = p.tex, .r = .{ .pos = pos.add(off), .size = sz }, .tile = false, .col = tint.withAlpha(p.alpha), .flip_h = p.flip });
        }
    }
};
