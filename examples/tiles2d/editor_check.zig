//! Editor check of the keyboard during Play (`tiles2d-check --editor`, `zig build test-tiles2d-editor`, needs
//! a GPU). The scene has a `TileMap2D`, so D, B, L, U, G and I are tile tool keys of the editor, G, R and S
//! begin a transform of the selection, and the arrow keys and Space move the keyboard focus of its panels.
//! The script presses Play and sends the keys as window events. Then:
//!
//! - the running game sees every key, and the hero walks right;
//! - the tile tool and the focused widget of the editor stay as they were, and no transform begins;
//! - after a click in the Scene view the game sees no key, and after a click in the Game view it does again,
//!   and the toolbar names the side that has the keyboard;
//! - after Stop, D turns the tile eraser on, G the fill while a tile tool is on, and Esc ends the tool. Then
//!   G with the pointer over the Scene view, the typed number 32 and Enter move the selected hero 32 to the
//!   right as one undo step, and Down moves the keyboard focus.
const e = @import("enginex");
const game = @import("main.zig");
const std = @import("std");

const log = e.log;
const m = e.math;
const Key = e.input.Key;

const keys = [_]Key{ .D, .S, .R, .B, .L, .U, .G, .I, .RIGHT, .SPACE };
const hold_frames_max = 600;
const ticks_to_see = 3;

const Phase = enum { setup, game_has_keys, editor_has_keys, game_has_keys_again, stopped };

pub const Check = struct {
    ok: bool = true,
    seen: [keys.len]bool = @splat(false),
    ticks: u32 = 0,
    phase: Phase = .setup,
    phase_start: u32 = 0,
    key_at: usize = 0,
    ticks_at_press: u32 = 0,
    hero_start: m.Vec2 = .{},
    tile_tool: ?[]const u8 = null,
    focus: u32 = 0,

    pub fn hook(self: *Check) e.editor.ScriptHook {
        return .{ .ctx = self, .step = step };
    }

    pub fn tick(self: *Check, in: *const e.input.State) void {
        self.ticks += 1;
        for (keys, &self.seen) |k, *seen| {
            if (in.keyDown(k)) seen.* = true;
        }
    }

    fn fail(self: *Check, comptime fmt: []const u8, args: anytype) void {
        log.err("tiles2d: editor keys: FAIL " ++ fmt ++ "\n", args);
        self.ok = false;
    }

    fn enter(self: *Check, phase: Phase, frame: u32) void {
        self.phase = phase;
        self.phase_start = frame;
        self.seen = @splat(false);
    }

    fn tileTool(s: *e.editor.Session) ?[]const u8 {
        return if (s.ed.tile_paint.tool) |t| @tagName(t) else null;
    }

    fn heroPos(s: *e.editor.Session) m.Vec2 {
        var it = s.doc().world().query(.{ e.transform.Transform2D, game.Hero }).chunks();
        return it.next().?.slice(e.transform.Transform2D)[0].pos;
    }

    fn expectEditorUnchanged(self: *Check, s: *e.editor.Session, when: []const u8) void {
        const tile = tileTool(s);
        if ((tile == null) != (self.tile_tool == null)) self.fail("the tile tool is {s} {s}, it was {s} at Play", .{ tile orelse "off", when, self.tile_tool orelse "off" });
        if (s.ed.key_transform.on()) self.fail("a transform of the selection began {s}", .{when});
        if (s.focusedWidget() != self.focus) self.fail("the keyboard focus of the editor moved {s}", .{when});
    }

    fn centre(self: *Check, rect: ?[4]f32, name: []const u8) [2]f32 {
        const r = rect orelse {
            self.fail("the {s} view is not shown", .{name});
            return .{ 0, 0 };
        };
        return .{ r[0] + r[2] * 0.5, r[1] + r[3] * 0.5 };
    }

    fn step(ctx: ?*anyopaque, s: *e.editor.Session, frame: u32) void {
        const self: *Check = @ptrCast(@alignCast(ctx.?));
        const f = frame - self.phase_start;
        switch (self.phase) {
            .setup => switch (frame) {
                5 => {
                    s.hideGraphPanel();
                    s.splitViews();
                },
                30 => s.focusWindow("Hierarchy"),
                40 => {
                    self.tile_tool = tileTool(s);
                    self.focus = s.focusedWidget();
                    s.report("play", s.doc().play());
                    self.hero_start = heroPos(s);
                    self.enter(.game_has_keys, frame);
                },
                else => {},
            },
            .game_has_keys => {
                const k = keys[self.key_at];
                if (f == 2) s.key(.{ .key = k, .down = true });
                if (f <= 2 or (!self.seen[self.key_at] and f < hold_frames_max)) return;
                s.key(.{ .key = k, .down = false });
                if (!self.seen[self.key_at]) self.fail("the running game did not see {s}", .{@tagName(k)});
                self.key_at += 1;
                self.phase_start = frame;
                if (self.key_at < keys.len) return;
                self.expectEditorUnchanged(s, "after the game took the keys");
                if (!s.ed.game_keys) self.fail("the toolbar says the editor has the keyboard after Play", .{});
                if (heroPos(s).x <= self.hero_start.x) self.fail("the hero did not walk right while D and Right were held", .{});
                self.enter(.editor_has_keys, frame);
            },
            .editor_has_keys => {
                const at = self.centre(s.sceneViewRect(), "Scene");
                switch (f) {
                    2 => s.mouse(.{ .at = at, .down = false }),
                    6 => s.mouse(.{ .at = at, .down = true }),
                    8 => s.mouse(.{ .at = at, .down = false }),
                    12 => {
                        self.seen = @splat(false);
                        self.ticks_at_press = self.ticks;
                        s.key(.{ .key = .D, .down = true });
                    },
                    else => {},
                }
                if (f <= 12 or (self.ticks < self.ticks_at_press + ticks_to_see and f < hold_frames_max)) return;
                s.key(.{ .key = .D, .down = false });
                if (self.ticks < self.ticks_at_press + ticks_to_see) self.fail("the game did not tick while D was held", .{});
                if (self.seen[0]) self.fail("the game saw D after a click in the Scene view gave the keyboard to the editor", .{});
                if (tileTool(s) != null) self.fail("D turned a tile tool on while the game ran", .{});
                if (s.ed.game_keys) self.fail("the toolbar says the game has the keyboard after a click in the Scene view", .{});
                self.enter(.game_has_keys_again, frame);
            },
            .game_has_keys_again => {
                const at = self.centre(s.gameViewRect(), "Game");
                switch (f) {
                    2 => s.mouse(.{ .at = at, .down = false }),
                    6 => s.mouse(.{ .at = at, .down = true }),
                    8 => s.mouse(.{ .at = at, .down = false }),
                    12 => s.key(.{ .key = .D, .down = true }),
                    else => {},
                }
                if (f <= 12 or (!self.seen[0] and f < hold_frames_max)) return;
                s.key(.{ .key = .D, .down = false });
                if (!self.seen[0]) self.fail("the game did not see D after a click in the Game view gave it the keyboard", .{});
                s.doc().stop();
                self.enter(.stopped, frame);
            },
            .stopped => switch (f) {
                4 => {
                    if (tileTool(s) != null) self.fail("a tile tool is on after Stop", .{});
                    s.key(.{ .key = .D, .down = true });
                },
                6 => s.key(.{ .key = .D, .down = false }),
                10 => {
                    if (s.ed.tile_paint.tool != .erase) self.fail("after Stop, D did not turn the tile eraser on", .{});
                    s.key(.{ .key = .G, .down = true });
                },
                12 => s.key(.{ .key = .G, .down = false }),
                16 => {
                    if (s.ed.tile_paint.tool != .fill) self.fail("after Stop, G did not turn the tile fill on while a tile tool was on", .{});
                    s.key(.{ .key = .ESCAPE, .down = true });
                },
                18 => s.key(.{ .key = .ESCAPE, .down = false }),
                22 => {
                    if (tileTool(s) != null) self.fail("after Stop, Esc did not end the tile tool", .{});
                    if (s.idNamed("hero")) |hero| s.select(hero) else self.fail("the scene has no entity called hero", .{});
                    s.mouse(.{ .at = self.centre(s.sceneViewRect(), "Scene"), .down = false });
                },
                26 => {
                    self.hero_start = heroPos(s);
                    s.key(.{ .key = .G, .down = true });
                },
                28 => s.key(.{ .key = .G, .down = false }),
                32 => {
                    if (!s.ed.key_transform.on()) self.fail("after Stop, G over the Scene view did not begin a move of the selection", .{});
                    if (tileTool(s) != null) self.fail("G turned the tile fill on with no tile tool on", .{});
                    s.text("32");
                },
                36 => s.key(.{ .key = .ENTER, .down = true }),
                38 => s.key(.{ .key = .ENTER, .down = false }),
                42 => {
                    const moved = heroPos(s).sub(self.hero_start);
                    if (@abs(moved.x - 32) > 1e-3 or @abs(moved.y) > 1e-3) self.fail("G, 32 and Enter moved the hero by {d} {d}, not by 32 0", .{ moved.x, moved.y });
                    if (s.ed.key_transform.on()) self.fail("Enter did not end the move", .{});
                    const newest = s.doc().undoLabel() orelse "";
                    if (!std.mem.eql(u8, newest, "Move")) self.fail("the newest undo step is '{s}', not Move", .{newest});
                    s.focusWindow("Hierarchy");
                },
                46 => {
                    self.focus = s.focusedWidget();
                    s.key(.{ .key = .DOWN, .down = true });
                },
                48 => s.key(.{ .key = .DOWN, .down = false }),
                52 => {
                    if (s.focusedWidget() == self.focus) self.fail("after Stop, Down did not move the keyboard focus of the Hierarchy", .{});
                    if (self.ok) log.debug("tiles2d: editor keys: all checks passed\n", .{});
                    s.quit(if (self.ok) 0 else 1);
                },
                else => {},
            },
        }
    }
};
