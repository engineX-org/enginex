//! HUD, dialogue panel, title/pause/options menus and the end card. Containers are laid out by hand.
const e = @import("enginex");
const std = @import("std");
const m = e.math;
const gfx = e.gfx;
const text = e.text;
const Vec2 = m.Vec2;
const Rect = m.Rect;
const Color = m.Color;
const v2 = m.v2;
const game_mod = @import("game.zig");
const Game = game_mod.Game;
const comps = @import("components.zig");
const player_mod = @import("player.zig");
const Transform2D = comps.Transform2D;
const GpuParticles2D = e.particles2d.GpuParticles2D;
const alloc = e.fileio.alloc;

pub const Ui = struct {
    font_title: text.FontVar,
    font_text: text.FontVar,
    font_italic: text.FontVar,
    menu: Menu,

    pub fn init(g: *Game) Ui {
        const fonts = &g.session.ctx.assets.fonts;
        const cinzel = fonts.load("fonts/Cinzel.ttf");
        const cormorant = fonts.load("fonts/Cormorant.ttf");
        const italic = fonts.load("fonts/Cormorant-Italic.ttf");
        return .{
            // SDF emboldening gives the title and text weights.
            .font_title = .{ .font = cinzel, .embolden = 0.01, .spacing = 2 },
            .font_text = .{ .font = cormorant, .embolden = 0.02 },
            .font_italic = .{ .font = italic, .embolden = 0.0 },
            .menu = Menu.init(g),
        };
    }

    /// Outline 6, soft drop shadow.
    pub fn style(u: *const Ui, size: f32, color: Color, font: ?*const text.FontVar) text.Style {
        return .{
            .font = font orelse &u.font_text,
            .size = size,
            .color = color,
            .outline_size = 6,
            .outline_color = Color.rgba(0.03, 0.03, 0.05, 0.85),
            .shadow_color = Color.rgba(0, 0, 0, 0.55),
            .shadow_offset = v2(1, 2),
        };
    }
};

fn fadeStyle(st: text.Style, a: f32) text.Style {
    var s = st;
    s.color = s.color.fade(a);
    s.outline_color = s.outline_color.fade(a);
    s.shadow_color = s.shadow_color.fade(a);
    return s;
}

/// TextureRect with keep-aspect-centred stretch, as used for the ornamental dividers.
fn divider(o: struct { assets: *e.Assets, cv: *gfx.Canvas, center_x: f32, y: f32, width: f32, a: f32 }) f32 {
    const tex = o.assets.texture("art/ui/divider.png");
    const h = o.width * 40.0 / 348.0;
    o.cv.texRect(.{ .tex = tex, .r = .{ .pos = v2(o.center_x - o.width * 0.5, o.y), .size = v2(o.width, h) }, .tile = false, .col = Color.white.withAlpha(o.a), .flip_h = false });
    return h;
}

fn plate(cv: *gfx.Canvas, r: Rect, a: f32) void {
    cv.styleBox(.{ .r = r, .fill = Color.rgba(0.03, 0.035, 0.05, 0.55 * a), .radius = 6, .shadow = Color.rgba(0.03, 0.035, 0.05, 0.35 * a), .shadow_size = 10 });
}

pub fn draw(g: *Game) void {
    const gx = g.session.ctx.gfx;
    const assets = g.session.ctx.assets;
    const u = &g.ui;
    const cv = gx.layer("hud");
    const view_w = g.session.ctx.canvasSize().x;
    const view_h = g.session.ctx.canvasSize().y;

    // HP: ember vessel that fills from the bottom, then the masks. A scene without a hero has no HUD.
    if (g.screen().hud_a > 0.001 and g.hasHero()) {
        const p = g.hero().h;
        const a = g.screen().hud_a;
        const o = v2(26, 18);
        const vsz = v2(78, 79);
        const vp = o.add(v2(0, 2));
        cv.texRect(.{ .tex = assets.texture("art/ui/vessel_empty.png"), .r = .{ .pos = vp, .size = vsz }, .tile = false, .col = Color.white.withAlpha(a), .flip_h = false });
        const k = m.clamp01(p.ember);
        if (k > 0) {
            const full = assets.texture("art/ui/vessel_full.png");
            const src_h = full.h * k;
            const glow: f32 = 1.0 + (if (k >= player_mod.heal_cost) @as(f32, 0.25) else 0);
            cv.texRegion(full, .{ .pos = v2(vp.x, vp.y + vsz.y * (1.0 - k)), .size = v2(vsz.x, vsz.y * k) }, .{ .pos = v2(0, full.h - src_h), .size = v2(full.w, src_h) }, Color.rgba(glow, glow, glow, a));
        }
        var i: i32 = 0;
        while (i < p.max_hp) : (i += 1) {
            const tex = assets.texture(if (i < p.hp) "art/ui/hp_full.png" else "art/ui/hp_empty.png");
            cv.texRect(.{ .tex = tex, .r = .{ .pos = o.add(v2(90 + @as(f32, @floatFromInt(i)) * 46, 12)), .size = v2(44, 40) }, .tile = false, .col = Color.white.withAlpha(a), .flip_h = false });
        }
        if (g.objective.len > 0) {
            const st = fadeStyle(u.style(22, Color.hex("d6cfbe"), &u.font_italic), a);
            const w = (st.font).measure(st.size, g.objective);
            const h = text.lineHeight(st.font, st.size);
            plate(cv, .{ .pos = v2(104, 66), .size = v2(w + 28, h + 6) }, a);
            _ = text.drawLine(cv, st, v2(104 + 14, 66 + 2), g.objective, null);
        }
    }

    if (g.prompt.len > 0) {
        const st = u.style(24, Color.hex("efe6d2"), &u.font_text);
        _ = text.label(.{ .cv = cv, .st = st, .pos = v2(view_w * 0.5 - 400, view_h - 110), .width = 800, .al = .center, .s = g.prompt });
    }

    if (g.toast_t > 0 and g.toast_text.len > 0) {
        const a = m.clamp01(@min(g.toast_t, 3.0) * 2.0);
        const st = fadeStyle(u.style(25, Color.hex("f0c08c"), &u.font_italic), a);
        const w = (st.font).measure(st.size, g.toast_text) + 28;
        const h = text.lineHeight(st.font, st.size) + 6;
        const r = Rect{ .pos = v2((view_w - w) * 0.5, 372 + (50 - h) * 0.5), .size = v2(w, h) };
        plate(cv, r, a);
        _ = text.drawLine(cv, st, r.pos.add(v2(14, 2)), g.toast_text, null);
    }

    if (g.screen().area_a > 0.001) {
        const a = g.screen().area_a;
        const st_t = fadeStyle(u.style(54, Color.hex("efe3cb"), &u.font_title), a);
        const st_s = fadeStyle(u.style(24, Color.hex("b9b2a4"), &u.font_italic), a);
        const div_h = 420.0 * 40.0 / 348.0;
        const total = div_h * 2 + text.lineHeight(st_t.font, 54) + text.lineHeight(st_s.font, 24) + 12;
        const x0 = view_w * 0.5 - 320;
        var y = 150 + @max(0, (160 - total) * 0.5);
        y += divider(.{ .assets = assets, .cv = cv, .center_x = view_w * 0.5, .y = y, .width = 420, .a = a }) + 4;
        y += text.label(.{ .cv = cv, .st = st_t, .pos = v2(x0, y), .width = 640, .al = .center, .s = g.area_title }) + 4;
        y += text.label(.{ .cv = cv, .st = st_s, .pos = v2(x0, y), .width = 640, .al = .center, .s = g.area_sub }) + 4;
        _ = divider(.{ .assets = assets, .cv = cv, .center_x = view_w * 0.5, .y = y, .width = 420, .a = a });
    }

    if (g.currentLine()) |line| drawDialog(g, cv, line);

    if (g.screen().fade_a > 0.001) cv.rect(.{ .size = v2(view_w, view_h) }, Color.rgba(0.02, 0.02, 0.03, g.screen().fade_a));

    if (g.end_visible and g.screen().end_a > 0.001) {
        const a = g.screen().end_a;
        var big = fadeStyle(u.style(120, Color.hex("f08c48"), &u.font_title), a);
        big.outline_size = 14;
        const small = fadeStyle(u.style(32, Color.hex("ddd5c4"), &u.font_italic), a);
        const hint = fadeStyle(u.style(22, Color.hex("a6a29a"), &u.font_text), a);
        const small_s = g.end_small[0..g.end_small_len];
        const hint_s = "Chapter II  ·  The Emperor's House  —  coming soon\n\nPress Enter to play again";
        const total = text.labelHeight(big, "x") + 520.0 * 40.0 / 348.0 + text.labelHeight(small, small_s) + 70 + text.labelHeight(hint, hint_s) + 6 * 4;
        var y = (view_h - total) * 0.5;
        y += text.label(.{ .cv = cv, .st = big, .pos = v2(0, y), .width = view_w, .al = .center, .s = "Chapter I" }) + 6;
        y += divider(.{ .assets = assets, .cv = cv, .center_x = view_w * 0.5, .y = y, .width = 520, .a = a }) + 6;
        y += text.label(.{ .cv = cv, .st = small, .pos = v2(0, y), .width = view_w, .al = .center, .s = small_s }) + 6;
        y += 70 + 6;
        _ = text.label(.{ .cv = cv, .st = hint, .pos = v2(0, y), .width = view_w, .al = .center, .s = hint_s });
    }

    u.menu.draw(g, cv);

    const flash = g.screen().flash_a;
    if (flash > 0.001) cv.rect(.{ .size = v2(view_w, view_h) }, Color.rgba(1, 1, 1, flash));
}

fn drawDialog(g: *Game, cv: *gfx.Canvas, line: game_mod.Line) void {
    const assets = g.session.ctx.assets;
    const u = &g.ui;
    const view_w = g.session.ctx.canvasSize().x;
    const view_h = g.session.ctx.canvasSize().y;
    const name_st = u.style(26, Color.hex("f0a060"), &u.font_title);
    const hint_st = u.style(16, Color.hex("8c8f99"), &u.font_italic);
    const plain = text.Style{ .font = &u.font_text, .size = 27, .color = Color.hex("ebe4d4") };
    const rs = text.RichStyles{
        .normal = plain,
        .italic = .{ .font = &u.font_italic, .size = 27, .color = Color.hex("ebe4d4") },
        .bold = .{ .font = &u.font_title, .size = 21, .color = Color.hex("ebe4d4") },
        .line_separation = 2,
    };
    const inner_w: f32 = 920;
    const text_h = @max(70, text.rich(.{ .cv = null, .rs = &rs, .pos = .{}, .width = inner_w, .s = line.text, .visible = null }));
    const div_h = 300.0 * 40.0 / 348.0;
    var content = div_h + 4 + text_h + 4 + text.lineHeight(hint_st.font, 16);
    if (line.name.len > 0) content += text.lineHeight(name_st.font, 26) + 4;
    const panel = Rect{ .pos = v2(view_w * 0.5 - 500, view_h - 218), .size = v2(1000, @max(178, content + 26)) };
    cv.styleBox(.{ .r = panel, .fill = Color.rgba(0.03, 0.035, 0.05, 0.86), .radius = 0, .shadow = Color.rgba(0, 0, 0, 0.5), .shadow_size = 18 });
    const border = Color.rgba(0.42, 0.44, 0.5, 0.55);
    cv.rect(.{ .pos = panel.pos, .size = v2(panel.size.x, 1) }, border);
    cv.rect(.{ .pos = v2(panel.pos.x, panel.end().y - 1), .size = v2(panel.size.x, 1) }, border);
    const x0 = panel.pos.x + 40;
    var y = panel.pos.y + 10;
    y += divider(.{ .assets = assets, .cv = cv, .center_x = panel.center().x, .y = y, .width = 300, .a = 1 }) + 4;
    if (line.name.len > 0) y += text.label(.{ .cv = cv, .st = name_st, .pos = v2(x0, y), .width = inner_w, .al = .center, .s = line.name }) + 4;
    const vis: ?usize = if (g.dlg_visible < 0) null else @intCast(g.dlg_visible);
    _ = text.rich(.{ .cv = cv, .rs = &rs, .pos = v2(x0, y), .width = inner_w, .s = line.text, .visible = vis });
    y += text_h + 4;
    _ = text.label(.{ .cv = cv, .st = hint_st, .pos = v2(x0, y), .width = inner_w, .al = .right, .s = "E · Enter · A" });
}

// ----------------------------------------------------------------------------- menu

pub const MenuMode = enum { title, pause, options, hidden };
const ItemId = enum { start, options, quit, resume_, to_title, music, sfx, fullscreen, shake, back };
const Item = struct { name: []const u8, id: ItemId };

pub const Settings = struct { music: i32 = 8, sfx: i32 = 8, fullscreen: bool = false, shake: bool = true };

pub const Menu = struct {
    mode: MenuMode = .title,
    back_to: MenuMode = .title,
    items: [6]Item = undefined,
    n: usize = 0,
    sel: usize = 0,
    heading: []const u8 = "",
    box: Rect = .{},
    logo: bool = true,
    dim_a: f32 = 0,
    embers: e.ecs.Entity = e.ecs.Entity.null_entity,
    settings: Settings = .{},

    pub fn init(g: *Game) Menu {
        var mn = Menu{};
        const embers = Color.rgba(1.0, 0.6, 0.25, 0.0);
        mn.embers = g.world.spawn(.{
            Transform2D{ .pos = v2(640, 760) },
            GpuParticles2D{
                .amount = 60,
                .lifetime = 7.0,
                .preprocess = 7.0,
                .seed = 17,
                .size = v2(1, 1),
                .square = true,
                .visible = false,
                .layer = "hud",
                .process = .{
                    .emission_shape = .box,
                    .emission_extents = Game.vec3(700, 10),
                    .direction = Game.vec3(0.15, -1),
                    .spread_deg = 20,
                    .gravity = Game.vec3(6, -12),
                    .initial_velocity_min = 30,
                    .initial_velocity_max = 70,
                    .scale_min = 1.5,
                    .scale_max = 3.5,
                    .color_ramp = .{ embers, Color.rgba(1.0, 0.65, 0.3, 0.75), Color.rgba(1.0, 0.6, 0.27, 0.4), Color.rgba(1.0, 0.5, 0.2, 0.0) },
                },
            },
        });
        mn.loadSettings(g);
        return mn;
    }

    fn showEmbers(mn: *Menu, o: struct { g: *Game, on: bool }) void {
        o.g.world.get(GpuParticles2D, mn.embers).?.visible = o.on;
    }

    fn place(mn: *Menu, r: Rect) void {
        mn.box = r;
    }

    pub fn showTitle(mn: *Menu, g: *Game) void {
        mn.mode = .title;
        mn.place(Rect.r(-260, 40, 520, 300));
        mn.logo = true;
        mn.showEmbers(.{ .g = g, .on = true });
        mn.dim_a = 0.25;
        mn.build(&.{ .{ .name = "Begin", .id = .start }, .{ .name = "Options", .id = .options }, .{ .name = "Quit", .id = .quit } }, "");
    }

    fn showPause(mn: *Menu, g: *Game) void {
        mn.mode = .pause;
        mn.place(Rect.r(-260, -150, 520, 360));
        g.screen().area_a = 0;
        mn.logo = false;
        mn.showEmbers(.{ .g = g, .on = false });
        mn.dim_a = 0.6;
        g.paused = true;
        mn.build(&.{ .{ .name = "Resume", .id = .resume_ }, .{ .name = "Options", .id = .options }, .{ .name = "Return to title", .id = .to_title } }, "Paused");
    }

    fn showOptions(mn: *Menu, from: MenuMode) void {
        mn.back_to = from;
        mn.mode = .options;
        mn.logo = false;
        mn.place(Rect.r(-260, -200, 520, 420));
        mn.build(&.{ .{ .name = "Music", .id = .music }, .{ .name = "Effects", .id = .sfx }, .{ .name = "Fullscreen", .id = .fullscreen }, .{ .name = "Screen shake", .id = .shake }, .{ .name = "Back", .id = .back } }, "Options");
    }

    pub fn hide(mn: *Menu, g: *Game) void {
        mn.mode = .hidden;
        mn.showEmbers(.{ .g = g, .on = false });
        g.paused = false;
    }

    fn build(mn: *Menu, list: []const Item, heading: []const u8) void {
        mn.n = list.len;
        @memcpy(mn.items[0..list.len], list);
        mn.heading = heading;
        mn.sel = 0;
    }

    /// Menu input, run every tick even while the world is paused.
    pub fn tick(mn: *Menu, g: *Game) void {
        if (mn.mode == .hidden) {
            if (g.controls.justPressed(.pause) and (g.state == .play or g.state == .dialog)) mn.showPause(g);
            return;
        }
        if (g.controls.justPressedAny(&.{ .ui_down, .move_down })) {
            mn.sel = (mn.sel + 1) % mn.n;
            g.sfx("blip", 0);
        } else if (g.controls.justPressedAny(&.{ .ui_up, .move_up })) {
            mn.sel = (mn.sel + mn.n - 1) % mn.n;
            g.sfx("blip", 0);
        } else if (g.controls.justPressedAnyOrRepeat(&.{ .ui_left, .move_left })) {
            mn.adjust(g, -1);
        } else if (g.controls.justPressedAnyOrRepeat(&.{ .ui_right, .move_right })) {
            mn.adjust(g, 1);
        } else if (g.controls.justPressedAny(&.{ .ui_accept, .confirm })) {
            mn.activate(g, mn.items[mn.sel].id);
        } else if (g.controls.justPressedAny(&.{ .ui_cancel, .pause })) {
            if (mn.mode == .options) mn.back(g) else if (mn.mode == .pause) mn.hide(g);
        }
    }

    fn adjust(mn: *Menu, g: *Game, d: i32) void {
        if (mn.mode != .options) return;
        const s = &mn.settings;
        switch (mn.items[mn.sel].id) {
            .music => {
                s.music = std.math.clamp(s.music + d, 0, 10);
                g.sfx("blip", 0);
            },
            .sfx => {
                s.sfx = std.math.clamp(s.sfx + d, 0, 10);
                g.sfx("blip", 0);
            },
            .fullscreen => s.fullscreen = !s.fullscreen,
            .shake => s.shake = !s.shake,
            else => return,
        }
        mn.applySettings(g);
        mn.saveSettings(g);
    }

    fn activate(mn: *Menu, g: *Game, id: ItemId) void {
        g.sfx("slash", -6.0);
        switch (id) {
            .start => {
                mn.hide(g);
                g.startGame();
            },
            .options => mn.showOptions(mn.mode),
            .quit => g.quit_requested = true,
            .resume_ => mn.hide(g),
            .to_title => {
                g.paused = false;
                g.reload_requested = true;
            },
            .back => mn.back(g),
            .music, .sfx, .fullscreen, .shake => mn.adjust(g, 1),
        }
    }

    fn back(mn: *Menu, g: *Game) void {
        if (mn.back_to == .pause) mn.showPause(g) else mn.showTitle(g);
    }

    pub fn applySettings(mn: *Menu, g: *Game) void {
        const s = mn.settings;
        g.session.ctx.audio.setBusDb(.music, -5.0 + m.linearToDb(@max(@as(f32, @floatFromInt(s.music)) / 10.0, 0.0001)));
        g.session.ctx.audio.setBusDb(.sfx, -3.0 + m.linearToDb(@max(@as(f32, @floatFromInt(s.sfx)) / 10.0, 0.0001)));
        g.session.ctx.audio.setBusDb(.ambience, -9.0 + m.linearToDb(@max(@as(f32, @floatFromInt(s.sfx)) / 10.0, 0.0001)));
        g.session.ctx.run.setFullscreen(s.fullscreen);
        e.camera2d.setShakeScale(&g.world, if (s.shake) 1.0 else 0.0);
    }

    fn loadSettings(mn: *Menu, g: *Game) void {
        if (g.session.ctx.gfx.headless) return;
        var buf: [600]u8 = undefined;
        const data = e.fileio.readFile(e.fileio.userPath(.{ .buf = &buf, .app = g.session.ctx.run.app_name, .name = "settings.cfg" })) orelse return;
        defer alloc.free(data);
        var lines = std.mem.splitScalar(u8, data, '\n');
        while (lines.next()) |ln| {
            const eq = std.mem.findScalar(u8, ln, '=') orelse continue;
            const k = ln[0..eq];
            const val = std.fmt.parseInt(i32, std.mem.trim(u8, ln[eq + 1 ..], " \r"), 10) catch continue;
            if (std.mem.eql(u8, k, "music")) mn.settings.music = val;
            if (std.mem.eql(u8, k, "sfx")) mn.settings.sfx = val;
            if (std.mem.eql(u8, k, "fullscreen")) mn.settings.fullscreen = val != 0;
            if (std.mem.eql(u8, k, "shake")) mn.settings.shake = val != 0;
        }
    }

    fn saveSettings(mn: *Menu, g: *Game) void {
        if (g.session.ctx.gfx.headless) return;
        var buf: [600]u8 = undefined;
        var out: [200]u8 = undefined;
        const s = mn.settings;
        const txt = std.mem.print(&out, "music={d}\nsfx={d}\nfullscreen={d}\nshake={d}\n", .{ s.music, s.sfx, @intFromBool(s.fullscreen), @intFromBool(s.shake) }) catch return;
        _ = e.fileio.writeFile(e.fileio.userPath(.{ .buf = &buf, .app = g.session.ctx.run.app_name, .name = "settings.cfg" }), txt);
    }

    fn valueText(mn: *const Menu, id: ItemId, buf: []u8) []const u8 {
        const s = mn.settings;
        return switch (id) {
            .music => std.mem.print(buf, "     ‹  {d}  ›", .{s.music}) catch "",
            .sfx => std.mem.print(buf, "     ‹  {d}  ›", .{s.sfx}) catch "",
            .fullscreen => if (s.fullscreen) "  On" else "  Off",
            .shake => if (s.shake) "  On" else "  Off",
            .start, .options, .quit, .resume_, .to_title, .back => "",
        };
    }

    pub fn draw(mn: *Menu, g: *Game, cv: *gfx.Canvas) void {
        const assets = g.session.ctx.assets;
        if (mn.mode == .hidden) return;
        const u = &g.ui;
        const view_w = g.session.ctx.canvasSize().x;
        const view_h = g.session.ctx.canvasSize().y;
        cv.z = -1;
        cv.rect(.{ .size = v2(view_w, view_h) }, Color.rgba(0.02, 0.02, 0.035, mn.dim_a));
        cv.z = 0;
        if (mn.mode == .title and mn.logo) {
            const k = 0.5 + 0.5 * @sin(g.real_t * 1000.0 / 900.0);
            var big = u.style(132, Color.hex("f28d4a"), &u.font_title);
            big.outline_size = 16;
            big.shadow_color = Color.rgba(1.0, 0.45, 0.15, 0.2 + 0.25 * k);
            big.shadow_outline = 22;
            big.shadow_offset = v2(1, 0);
            const sub = u.style(30, Color.hex("d9d0bf"), &u.font_italic);
            const total = text.lineHeight(big.font, 132) + 560.0 * 40.0 / 348.0 + text.lineHeight(sub.font, 30) + 8;
            var y = 90 + @max(0, (280 - total) * 0.5);
            const x0 = view_w * 0.5 - 450;
            y += text.label(.{ .cv = cv, .st = big, .pos = v2(x0, y), .width = 900, .al = .center, .s = "COURIER" }) + 4;
            y += divider(.{ .assets = assets, .cv = cv, .center_x = view_w * 0.5, .y = y, .width = 560, .a = 1 }) + 4;
            _ = text.label(.{ .cv = cv, .st = sub, .pos = v2(x0, y), .width = 900, .al = .center, .s = "Chapter I  —  The Seal of Veyra" });
        }
        // Radial shade behind the items.
        {
            const c = v2(view_w * 0.5, view_h * 0.5 - 40 + 230);
            const rad = v2(520, 230);
            const c0 = Color.rgba(0.01, 0.01, 0.02, 0.85);
            const c1 = Color.rgba(0.01, 0.01, 0.02, 0.6);
            const c2 = Color.rgba(0.01, 0.01, 0.02, 0.0);
            const segs = 40;
            for (0..segs) |i| {
                const a0 = @as(f32, @floatFromInt(i)) / segs * m.tau;
                const a1 = @as(f32, @floatFromInt(i + 1)) / segs * m.tau;
                const d0 = Vec2.fromAngle(a0).mul(rad);
                const d1 = Vec2.fromAngle(a1).mul(rad);
                cv.tri(.{ .tex = null, .repeat = false, .p = .{ c, c.add(d0.scale(0.55)), c.add(d1.scale(0.55)) }, .uv = .{ .{}, .{}, .{} }, .col = .{ c0, c1, c1 } });
                cv.quad(.{ .tex = null, .repeat = false, .p = .{ c.add(d0.scale(0.55)), c.add(d0), c.add(d1), c.add(d1.scale(0.55)) }, .uv = .{ .{}, .{}, .{}, .{} }, .col = .{ c1, c2, c2, c1 } });
            }
        }
        // Items.
        const box = Rect{ .pos = v2(view_w * 0.5 + mn.box.pos.x, view_h * 0.5 + mn.box.pos.y), .size = mn.box.size };
        var y = box.pos.y;
        if (mn.heading.len > 0) {
            const h = u.style(44, Color.hex("efe3cb"), &u.font_title);
            y += text.label(.{ .cv = cv, .st = h, .pos = v2(box.pos.x, y), .width = box.size.x, .al = .center, .s = mn.heading }) + 10;
            y += divider(.{ .assets = assets, .cv = cv, .center_x = box.center().x, .y = y, .width = 320, .a = 1 }) + 10;
        }
        for (mn.items[0..mn.n], 0..) |it, i| {
            const on = i == mn.sel;
            var st = u.style(38, if (on) Color.hex("ffc98f") else Color.rgba(0.86, 0.83, 0.78, 0.92), &u.font_text);
            st.outline_size = 10;
            st.outline_color = Color.rgba(0.02, 0.02, 0.03, 0.95);
            var vb: [48]u8 = undefined;
            var lb: [96]u8 = undefined;
            const label = std.mem.print(&lb, "{s}{s}", .{ it.name, mn.valueText(it.id, &vb) }) catch it.name;
            const lh = text.lineHeight(st.font, 38);
            const sc: f32 = if (on) 1.06 else 1.0;
            const pivot = v2(box.pos.x + 260, y + 22);
            const saved = cv.xf;
            cv.xf = saved.mul(gfx.Xform.make(pivot, 0, v2(sc, sc))).mul(gfx.Xform.make(pivot.neg(), 0, Vec2.one));
            _ = text.label(.{ .cv = cv, .st = st, .pos = v2(box.pos.x, y), .width = box.size.x, .al = .center, .s = label });
            cv.xf = saved;
            if (on) {
                const w = (st.font).measure(38, label) * sc;
                const c = v2(box.center().x, y + lh * 0.5);
                const pulse = 0.5 + 0.5 * @sin(g.real_t * 1000.0 / 220.0);
                for ([2]f32{ -1, 1 }) |side| {
                    const pp = c.add(v2(side * (w * 0.5 + 34.0 + pulse * 4.0), 2));
                    const d = [4]Vec2{ pp.add(v2(0, -9)), pp.add(v2(7, 0)), pp.add(v2(0, 9)), pp.add(v2(-7, 0)) };
                    cv.polygon(&d, Color.rgba(1.0, 0.55, 0.2, 0.9), null, 0);
                    cv.polyline(&.{ d[0], d[1], d[2], d[3], d[0] }, Color.rgb(0.15, 0.07, 0.03), 1.5);
                    cv.line(pp.add(v2(side * 12, 0)), pp.add(v2(side * 46, 0)), Color.rgba(0.85, 0.75, 0.6, 0.5), 1.5);
                }
            }
            y += lh + 10;
        }
    }
};
