//! Test drivers that play the game through the player's input fields:
//! the Chapter I autopilot and the mechanics and jump probes.
const e = @import("enginex");
const std = @import("std");
const log = e.log;
const m = e.math;
const Vec2 = m.Vec2;
const v2 = m.v2;
const game_mod = @import("game.zig");
const Game = game_mod.Game;
const comps = @import("components.zig");
const Enemy = @import("enemy.zig").Enemy;
const level = @import("level.zig");
const player_mod = @import("player.zig");
const alloc = e.fileio.alloc;
const tile = level.tile;

pub const Step = union(enum) {
    wait: f32,
    shot: []const u8,
    confirm,
    talk,
    mark,
    land,
    go: f32,
    climb,
    beam,
    swing_right,
    swing_left,
    quit,
};

const steps = [_]Step{
    .{ .wait = 0.8 },             .{ .shot = "00_title" },  .confirm,                   .{ .wait = 1.4 },         .{ .shot = "01_start" },
    .mark,                        .{ .go = 8.0 },           .{ .shot = "02_briefing" }, .talk,                    .{ .go = 29.0 },
    .{ .shot = "03_yard" },       .{ .go = 34.5 },          .{ .go = 44.0 },            .{ .shot = "04_rebel" },  .{ .go = 76.5 },
    .{ .shot = "05_street_end" }, .{ .go = 80.5 },          .land,                      .mark,                    .{ .shot = "06_mine_landing" },
    .{ .go = 98.5 },              .{ .shot = "07_pit" },    .{ .go = 107.0 },           .{ .shot = "08_drill" },  .{ .go = 132.0 },
    .{ .shot = "09_barricade" },  .{ .go = 137.5 },         .{ .shot = "10_reveal" },   .talk,                    .{ .go = 147.0 },
    .talk,                        .{ .shot = "11_escape" }, .mark,                      .{ .go = 107.0 },         .swing_left,
    .{ .shot = "11b_swing" },     .{ .go = 80.5 },          .{ .shot = "12_shaft" },    .climb,                   .mark,
    .{ .shot = "13_top" },        .{ .go = 59.5 },          .beam,                      .{ .shot = "14_beam" },   .{ .go = 88.8 },
    .swing_right,                 .{ .shot = "14b_chasm" }, .{ .go = 104.0 },           .{ .shot = "15_finale" }, .talk,
    .{ .wait = 3.0 },             .{ .shot = "16_end" },    .quit,
};

pub const Options = struct {
    sloppy: bool = false,
    shots_dir: ?[]const u8 = null,
    log_path: ?[]const u8 = null,
};

pub const Autopilot = struct {
    opts: Options,
    i: usize = 0,
    step_t: f32 = 0,
    total: f32 = 0,
    shot_t: f32 = 0,
    phase: u8 = 0,
    phase_t: f32 = 0,
    seen_deaths: i32 = 0,
    ticks: u64 = 0,
    log: std.ArrayList(u8) = .empty,
    done: bool = false,

    fn logLine(ap: *Autopilot, comptime f: []const u8, args: anytype) void {
        var buf: [512]u8 = undefined;
        const s = std.mem.print(&buf, f, args) catch return;
        ap.log.appendSlice(alloc, s) catch @panic("oom");
        ap.log.append(alloc, '\n') catch @panic("oom");
    }

    fn stepName(ap: *const Autopilot, buf: []u8) []const u8 {
        const s = steps[@min(ap.i, steps.len - 1)];
        return switch (s) {
            .wait => |w| std.mem.print(buf, "[wait, {d}]", .{w}) catch "?",
            .shot => |n| std.mem.print(buf, "[shot, {s}]", .{n}) catch "?",
            .go => |x| std.mem.print(buf, "[go, {d}]", .{x}) catch "?",
            else => std.mem.print(buf, "[{s}]", .{@tagName(s)}) catch "?",
        };
    }

    pub fn tick(ap: *Autopilot, g: *Game, delta: f32) void {
        if (ap.done) return;
        const hr = g.hero();
        const p = hr.h;
        ap.ticks += 1;
        ap.total += delta;
        ap.step_t += delta;
        ap.shot_t += delta;
        if (ap.opts.shots_dir != null and ap.shot_t >= 3.0) {
            ap.shot_t = 0;
            var nb: [32]u8 = undefined;
            ap.requestShot(g, std.mem.print(&nb, "auto_{d:0>4}", .{@as(u32, @intFromFloat(ap.total * 10))}) catch "auto");
        }
        var sb: [64]u8 = undefined;
        if (ap.ticks % 600 == 0) {
            log.debug("game_t={d:.1} step={d} {s} x={d:.1} y={d:.1} state={s} timescale={d:.2} hp={d}\n", .{ ap.total, ap.i, ap.stepName(&sb), hr.pos().x / tile, hr.pos().y / tile, @tagName(g.state), g.session.ctx.run.time_scale, p.hp });
        }
        if (@as(i64, @intFromFloat(ap.total * 2)) != @as(i64, @intFromFloat((ap.total - delta) * 2))) {
            ap.logLine("t={d:.1} step={s} x={d:.1} y={d:.1} hp={d} state={s} floor={}", .{ ap.total, ap.stepName(&sb), hr.pos().x / tile, hr.pos().y / tile, p.hp, @tagName(g.state), hr.onFloor() });
        }
        if (ap.total > 600.0) return ap.fail(g, "timeout");
        if (ap.step_t > 90.0) {
            var fb: [96]u8 = undefined;
            return ap.fail(g, std.mem.print(&fb, "stuck on step {s}", .{ap.stepName(&sb)}) catch "stuck");
        }
        clear(p);
        if (g.deaths != ap.seen_deaths and !p.dead and g.screen().fade_a < 0.05) {
            // Respawned: resume from the last movement step.
            ap.seen_deaths = g.deaths;
            ap.logLine("respawn at x={d:.1}, rewinding from step {d}", .{ hr.pos().x / tile, ap.i });
            while (ap.i > 0 and steps[ap.i] != .mark) ap.i -= 1;
            ap.step_t = 0;
            ap.phase = 0;
        }
        if (ap.i >= steps.len) return;
        switch (steps[ap.i]) {
            .wait => |w| if (ap.step_t >= w) ap.next(p),
            .shot => |n| {
                ap.requestShot(g, n);
                ap.next(p);
            },
            .confirm => {
                g.startGame();
                ap.next(p);
            },
            .talk => {
                if (g.state == .dialog) {
                    const period: i64 = if (!ap.opts.sloppy) 40 else 70;
                    if (@mod(@as(i64, @intFromFloat(ap.step_t * 60)), @as(i64, period)) == 0) g.dialogAdvance();
                } else if (ap.step_t > 0.5) ap.next(p);
            },
            .mark => ap.next(p),
            .land => if (hr.onFloor() and ap.step_t > 0.3) ap.next(p),
            .go => |x| {
                if (g.state == .dialog) {
                    if (@mod(@as(i64, @intFromFloat(ap.step_t * 60)), 40) == 0) g.dialogAdvance();
                    return;
                }
                if (ap.go(g, x * tile)) ap.next(p);
            },
            .climb => if (ap.climb(g, delta)) ap.next(p),
            .beam => if (ap.beam(g, delta)) ap.next(p),
            .swing_right => if (ap.swingRight(g, delta)) ap.next(p),
            .swing_left => if (ap.swingLeft(g, delta)) ap.next(p),
            .quit => ap.finish(g, 0),
        }
    }

    fn clear(p: *player_mod.Hero) void {
        p.in_axis = 0;
        p.in_jump_pressed = false;
        p.in_jump_released = false;
        p.in_attack = false;
        p.in_grapple = false;
    }

    fn next(ap: *Autopilot, p: *player_mod.Hero) void {
        ap.i += 1;
        ap.step_t = 0;
        ap.phase = 0;
        ap.phase_t = 0;
        p.in_jump_held = false;
    }

    fn nearestEnemyDx(g: *Game) f32 {
        var best: f32 = 99999.0;
        const hp = g.heroPos();
        var it = g.world.query(.{ Enemy, comps.GlobalTransform2D }).chunks();
        while (it.next()) |ch| {
            for (ch.slice(Enemy), ch.slice(comps.GlobalTransform2D)) |en, t| {
                if (!en.in_group or en.freed or !en.hostile) continue;
                const dx = t.pos.x - hp.x;
                if (@abs(dx) < @abs(best) and @abs(t.pos.y - hp.y) < 100.0) best = dx;
            }
        }
        return best;
    }

    fn go(ap: *Autopilot, g: *Game, x: f32) bool {
        const hr = g.hero();
        const p = hr.h;
        const dx = x - hr.pos().x;
        if ((@abs(dx) < 18.0 and hr.onFloor()) or g.state == .end) return true;
        const dir = m.sign(dx);
        const edx = nearestEnemyDx(g);
        if (@abs(edx) < 150.0) {
            // Face the enemy and strike; a sloppy player strikes late.
            p.in_axis = if (@abs(edx) > 70.0) m.sign(edx) else 0;
            p.facing = if (edx > 0) 1 else -1;
            const period: i64 = if (!ap.opts.sloppy) 12 else 22;
            if (@mod(@as(i64, @intFromFloat(ap.step_t * 60)), @as(i64, period)) == 0) p.in_attack = true;
            if (hr.k.cs.on_wall and hr.onFloor()) {
                p.in_jump_pressed = true;
                p.in_jump_held = true;
            } else if (!hr.onFloor()) {
                p.in_jump_held = hr.vel().y < 0;
            }
            return false;
        }
        p.in_axis = dir;
        const ahead = hr.pos().add(v2(dir * 40.0, 6.0));
        const wall = hr.k.cs.on_wall and m.sign(hr.k.cs.wall_normal.x) == -dir;
        const gap = hr.onFloor() and !g.isSolidPoint(ahead) and !g.isSolidPoint(ahead.add(v2(0, 60)));
        // Do not jump gaps on purpose when the target itself is a drop (the shaft).
        const target_is_drop = !g.isSolidPoint(v2(x, hr.pos().y + 6.0));
        if ((wall or (gap and !target_is_drop)) and hr.onFloor()) {
            p.in_jump_pressed = true;
            p.in_jump_held = true;
        } else if (!hr.onFloor() and hr.vel().y < 0) {
            p.in_jump_held = true;
        } else {
            p.in_jump_held = false;
        }
        return false;
    }

    fn climb(ap: *Autopilot, g: *Game, delta: f32) bool {
        // Shaft: hook the ring above, wait for the reel, jump, hook the next.
        const hr = g.hero();
        const p = hr.h;
        ap.phase_t += delta;
        const top = 10.0 * tile;
        if (hr.pos().y < top + 4.0 and hr.onFloor()) return true;
        if (hr.pos().y < top + 60.0 and p.anchor == null) {
            p.in_axis = -1;
            p.in_jump_held = hr.vel().y < 0;
            return false;
        }
        if (p.anchor == null) {
            if (ap.phase_t > 0.12) {
                p.in_grapple = true;
                ap.phase_t = 0;
            }
        } else if (p.rope_len <= player_mod.rope_min + 1.0 and ap.phase_t > 0.25) {
            if (p.anchor.?.y < top + 20.0) p.in_axis = -1;
            p.in_jump_pressed = true;
            p.in_jump_held = true;
            ap.phase_t = 0;
        }
        if (p.anchor == null and hr.vel().y < 0) p.in_jump_held = true;
        return false;
    }

    fn beam(ap: *Autopilot, g: *Game, delta: f32) bool {
        const hr = g.hero();
        const p = hr.h;
        ap.phase_t += delta;
        if (hr.pos().y < 2.1 * tile and hr.onFloor()) return true;
        switch (ap.phase) {
            0 => if (hr.onFloor()) {
                p.in_jump_pressed = true;
                p.in_jump_held = true;
                ap.phase = 1;
                ap.phase_t = 0;
            },
            1 => {
                p.in_jump_held = true;
                if (hr.vel().y >= -80.0) {
                    p.in_grapple = true;
                    ap.phase = 2;
                    ap.phase_t = 0;
                }
            },
            2 => {
                if (p.anchor == null) {
                    ap.phase = 0;
                } else if (p.rope_len <= player_mod.rope_min + 1.0) {
                    p.in_axis = 1;
                    if (hr.vel().x > 150.0 and hr.vel().y < 50.0) {
                        p.in_jump_pressed = true;
                        p.in_jump_held = true;
                        ap.phase = 3;
                        ap.phase_t = 0;
                    }
                }
            },
            else => {
                p.in_axis = 1;
                p.in_jump_held = true;
                if (hr.onFloor() and hr.pos().y > 5.0 * tile) ap.phase = 0;
            },
        }
        return false;
    }

    fn swingLeft(ap: *Autopilot, g: *Game, delta: f32) bool {
        // Wait for the bridge to fall, hook the ring above the pit, swing, let go over the far side.
        const hr = g.hero();
        const p = hr.h;
        ap.phase_t += delta;
        if (hr.pos().x < 99.5 * tile and hr.onFloor()) return true;
        switch (ap.phase) {
            0 => {
                if (ap.phase_t > 1.6 and hr.onFloor()) {
                    p.in_axis = -1;
                    if (hr.pos().x < 106.6 * tile) {
                        p.in_jump_pressed = true;
                        p.in_jump_held = true;
                        ap.phase = 1;
                        ap.phase_t = 0;
                    }
                } else if (nearestEnemyDx(g) < 150.0 and @abs(nearestEnemyDx(g)) < 150.0) {
                    p.facing = if (nearestEnemyDx(g) > 0) 1 else -1;
                    p.in_attack = @mod(@as(i64, @intFromFloat(ap.phase_t * 60)), 14) == 0;
                }
            },
            1 => {
                p.in_axis = -1;
                p.in_jump_held = true;
                if (ap.phase_t > 0.12) {
                    p.in_grapple = true;
                    ap.phase = 2;
                    ap.phase_t = 0;
                }
            },
            2 => {
                p.in_axis = -1;
                if (p.anchor == null) {
                    ap.phase = if (hr.pos().y < 33.0 * tile) 3 else 0;
                } else if (hr.pos().x < 102.0 * tile and hr.vel().x < -120.0) {
                    p.in_jump_pressed = true;
                    p.in_jump_held = true;
                    ap.phase = 3;
                }
            },
            else => {
                p.in_axis = -1;
                p.in_jump_held = hr.vel().y < 0;
                if (hr.onFloor()) {
                    ap.phase = 0;
                    ap.phase_t = 0;
                }
            },
        }
        return false;
    }

    fn swingRight(ap: *Autopilot, g: *Game, delta: f32) bool {
        // Chain two rings across the bluff chasm.
        const hr = g.hero();
        const p = hr.h;
        ap.phase_t += delta;
        if (hr.pos().x > 100.3 * tile and hr.onFloor()) return true;
        switch (ap.phase) {
            0 => if (hr.onFloor()) {
                p.in_axis = 1;
                if (hr.pos().x > 89.3 * tile) {
                    p.in_jump_pressed = true;
                    p.in_jump_held = true;
                    ap.phase = 1;
                    ap.phase_t = 0;
                }
            },
            1 => {
                p.in_axis = 1;
                p.in_jump_held = true;
                if (ap.phase_t > 0.15) {
                    p.in_grapple = true;
                    ap.phase = 2;
                    ap.phase_t = 0;
                }
            },
            2 => {
                p.in_axis = 1;
                if (p.anchor) |a| {
                    if (a.x < 95.0 * tile and hr.pos().x > a.x + 30.0 and hr.vel().x > 100.0) {
                        p.in_jump_pressed = true;
                        p.in_jump_held = true;
                        ap.phase = 3;
                        ap.phase_t = 0;
                    } else if (a.x > 95.0 * tile and hr.pos().x > a.x + 40.0 and hr.vel().x > 100.0) {
                        p.in_jump_pressed = true;
                        p.in_jump_held = true;
                        ap.phase = 4;
                    }
                } else ap.phase = 4;
            },
            3 => {
                p.in_axis = 1;
                p.in_jump_held = true;
                if (ap.phase_t > 0.12) {
                    p.in_grapple = true;
                    ap.phase = 2;
                }
            },
            else => {
                p.in_axis = 1;
                p.in_jump_held = hr.vel().y < 0;
                if (hr.onFloor()) ap.phase = 0;
            },
        }
        return false;
    }

    fn requestShot(ap: *const Autopilot, g: *Game, name: []const u8) void {
        const dir = ap.opts.shots_dir orelse return;
        var buf: [600]u8 = undefined;
        const path = std.mem.print(&buf, "{s}/{s}.png", .{ dir, name }) catch return;
        g.session.ctx.gfx.requestScreenshot(path);
    }

    fn fail(ap: *Autopilot, g: *Game, msg: []const u8) void {
        log.err("AUTOPILOT FAIL: {s}\n", .{msg});
        ap.logLine("FAIL: {s}", .{msg});
        ap.requestShot(g, "fail");
        ap.finish(g, 1);
    }

    fn finish(ap: *Autopilot, g: *Game, code: u8) void {
        ap.logLine("done code={d} time={d:.1} deaths={d} hp={d}", .{ code, ap.total, g.deaths, g.hero().h.hp });
        if (ap.opts.log_path) |lp| {
            var pb: [512]u8 = undefined;
            const path = std.mem.printSentinel(&pb, "{s}", .{lp}, 0) catch "";
            _ = e.fileio.writeFile(path, ap.log.items);
        }
        // Print the tail of the log.
        var lines: usize = 0;
        var k: usize = ap.log.items.len;
        while (k > 0 and lines < 13) : (k -= 1) {
            if (ap.log.items[k - 1] == '\n') lines += 1;
        }
        log.result(code == 0, "{s}", .{ap.log.items[k..]});
        ap.done = true;
        g.session.ctx.run.requestQuit(code);
    }
};

// ----------------------------------------------------------------------------- probes

/// Headless checks for the secret wall, the ember vessel, healing and strike buffering.
pub const MechProbe = struct {
    tick_n: i64 = 0,
    step: u8 = 0,
    mark: i64 = 0,
    fails: u32 = 0,

    pub fn start(pr: *MechProbe, g: *Game) void {
        _ = pr;
        g.startGame();
        g.autopilot_on = true;
        g.flags.briefed = true;
        g.flags.mine = true;
        g.flags.drill = true;
        g.flags.shaft_hint = true;
        g.teleportHero(v2(79.0 * 48, 34 * 48));
    }

    fn check(pr: *MechProbe, o: struct { ok: bool, msg: []const u8 }) void {
        log.result(o.ok, "{s} {s}\n", .{ if (o.ok) "PASS" else "FAIL", o.msg });
        if (!o.ok) pr.fails += 1;
    }

    pub fn tick(pr: *MechProbe, g: *Game) void {
        const hr = g.hero();
        const p = hr.h;
        pr.tick_n += 1;
        const t = pr.tick_n;
        p.in_axis = 0;
        p.in_attack = false;
        p.in_heal = false;
        var mb: [128]u8 = undefined;
        switch (pr.step) {
            0 => if (t > 20) {
                p.facing = -1;
                p.in_axis = -1;
                if (@mod(t, 24) == 0) p.in_attack = true;
                if (g.breakablesLeft() == 0) {
                    pr.check(.{ .ok = t > 80, .msg = std.mem.print(&mb, "cracked wall needs several strikes (broke at tick {d})", .{t}) catch "" });
                    pr.step = 1;
                } else if (t > 400) {
                    pr.check(.{ .ok = false, .msg = "cracked wall breaks under strikes" });
                    pr.step = 1;
                }
            },
            1 => {
                p.in_axis = -1;
                if (g.state == .dialog) g.dialogAdvance();
                if (p.max_hp == 6) {
                    pr.check(.{ .ok = true, .msg = "ember vessel raises max health to 6" });
                    pr.step = 2;
                    pr.mark = t;
                } else if (t > 900) {
                    pr.check(.{ .ok = false, .msg = "ember vessel raises max health to 6" });
                    pr.step = 2;
                    pr.mark = t;
                }
            },
            2 => {
                if (g.state == .dialog) {
                    g.dialogAdvance();
                    return;
                }
                p.hp = 3;
                p.ember = 1.0;
                pr.step = 3;
                pr.mark = t;
            },
            3 => {
                p.in_heal = true;
                if (p.hp == 4) {
                    pr.check(.{ .ok = t - pr.mark >= 45 and t - pr.mark <= 60, .msg = std.mem.print(&mb, "holding heal restores one mask in ~0.85 s ({d} ticks)", .{t - pr.mark}) catch "" });
                    pr.check(.{ .ok = @abs(p.ember - (1.0 - player_mod.heal_cost)) < 0.01, .msg = "heal spends one third of the ember" });
                    pr.step = 4;
                    pr.mark = t;
                } else if (t - pr.mark > 120) {
                    pr.check(.{ .ok = false, .msg = "holding heal restores one mask" });
                    pr.step = 4;
                    pr.mark = t;
                }
            },
            4 => {
                // Press strike mid-cooldown; it should fire as soon as the cooldown ends.
                if (t - pr.mark == 1) p.in_attack = true;
                if (t - pr.mark == 10) p.in_attack = true;
                if (t - pr.mark == 20) {
                    pr.check(.{ .ok = p.attack_cd > player_mod.attack_cooldown - 0.1, .msg = "buffered strike fires right after cooldown" });
                    pr.step = 5;
                }
            },
            else => {
                log.result(pr.fails == 0, "RESULT {s}\n", .{if (pr.fails == 0) "ok" else "FAILED"});
                g.session.ctx.run.requestQuit(if (pr.fails == 0) 0 else 1);
                pr.step = 99;
            },
        }
    }
};

/// Headless: measure jump height and airtime for held, tapped and half-held jumps, and check
/// them against reference heights.
pub const JumpProbe = struct {
    tick_n: i64 = 0,
    trial: usize = 0,
    start_y: f32 = 0,
    min_y: f32 = 0,
    t0: i64 = 0,
    state: enum { settle, jump, done } = .settle,
    heights: [3]f32 = .{ 0, 0, 0 },
    airtimes: [3]f32 = .{ 0, 0, 0 },
    const hold_ticks = [3]i64{ 99, 1, 8 };

    pub fn start(pr: *JumpProbe, g: *Game) void {
        _ = pr;
        g.startGame();
        g.autopilot_on = true;
        g.teleportHero(v2(20 * 48, 10 * 48));
        g.flags.briefed = true;
    }

    pub fn tick(pr: *JumpProbe, g: *Game) void {
        const hr = g.hero();
        const p = hr.h;
        pr.tick_n += 1;
        p.in_axis = 0;
        p.in_jump_pressed = false;
        switch (pr.state) {
            .settle => if (pr.tick_n > 30 and hr.onFloor()) {
                pr.state = .jump;
                pr.t0 = pr.tick_n;
                pr.start_y = hr.pos().y;
                pr.min_y = pr.start_y;
                p.in_jump_pressed = true;
                p.in_jump_held = true;
            },
            .jump => {
                p.in_jump_held = pr.tick_n - pr.t0 < hold_ticks[pr.trial];
                pr.min_y = @min(pr.min_y, hr.pos().y);
                if (pr.tick_n - pr.t0 > 3 and hr.onFloor()) {
                    const h = (pr.start_y - pr.min_y) / 48.0;
                    const air = @as(f32, @floatFromInt(pr.tick_n - pr.t0)) / 60.0;
                    pr.heights[pr.trial] = h;
                    pr.airtimes[pr.trial] = air;
                    log.debug("hold={d} ticks: height {d:.2} tiles, airtime {d:.2} s\n", .{ hold_ticks[pr.trial], h, air });
                    pr.trial += 1;
                    pr.tick_n = 0;
                    pr.state = if (pr.trial < hold_ticks.len) .settle else .done;
                }
            },
            .done => {
                // Reference heights in tiles for held, tapped and half-held jumps.
                const want = [3]f32{ 3.93, 0.97, 1.93 };
                var ok = true;
                for (want, pr.heights) |w, h| ok = ok and @abs(w - h) < 0.05;
                log.result(ok, "RESULT {s}\n", .{if (ok) "ok" else "FAILED"});
                g.session.ctx.run.requestQuit(if (ok) 0 else 1);
                pr.state = .settle;
                pr.trial = 99;
            },
        }
    }
};
