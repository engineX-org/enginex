//! TTF text through one shared signed-distance-field atlas (stb_truetype).
//! SDF glyphs scale to any size and give outlines, shadows and synthetic weight (stb_truetype
//! cannot select variable-font weights).
const Assets = @import("Assets.zig");
const c = @import("cdeps");
const fileio = @import("fileio.zig");
const gfx = @import("gfx.zig");
const log = @import("log.zig");
const m = @import("math.zig");
const std = @import("std");
const Vec2 = m.Vec2;
const Color = m.Color;
const v2 = m.v2;
const alloc = fileio.alloc;

const base: f32 = 48.0; // atlas glyph em size in pixels
const pad: c_int = 10;
const onedge: u8 = 128;
const dist_scale: f32 = 128.0 / 10.0;
const atlas_size: c_int = 2048;
const sdf_unit: f32 = base * dist_scale / 255.0;

const Glyph = struct {
    uv0: Vec2,
    uv1: Vec2,
    off: Vec2, // top-left offset from the pen at base size
    size: Vec2, // quad size at base size
    advance: f32, // at base size
};

pub const Font = struct {
    atlas: *Atlas,
    info: c.stbtt_fontinfo = undefined,
    data: []u8 = &.{},
    scale: f32 = 1, // font units -> base pixels
    ascent: f32 = 0, // base pixels
    descent: f32 = 0,
    glyphs: std.AutoHashMapUnmanaged(u21, Glyph) = .empty,

    fn bake(f: *Font, cp: u21) void {
        var w: c_int = 0;
        var h: c_int = 0;
        var xo: c_int = 0;
        var yo: c_int = 0;
        var adv: c_int = 0;
        var lsb: c_int = 0;
        c.stbtt_GetCodepointHMetrics(&f.info, cp, &adv, &lsb);
        const sdf = c.stbtt_GetCodepointSDF(&f.info, f.scale, cp, pad, onedge, dist_scale, &w, &h, &xo, &yo);
        var g = Glyph{ .uv0 = .{}, .uv1 = .{}, .off = .{}, .size = .{}, .advance = @as(f32, @floatFromInt(adv)) * f.scale };
        if (sdf != null) {
            defer c.stbtt_FreeSDF(sdf, null);
            const at = f.atlas;
            if (at.pen_x + w + 1 >= atlas_size) {
                at.pen_x = 1;
                at.pen_y += at.row_h + 1;
                at.row_h = 0;
            }
            if (at.pen_y + h + 1 >= atlas_size) {
                log.err("text: atlas full\n", .{});
                return;
            }
            for (0..@intCast(h)) |row| {
                const dst = @as(usize, @intCast(at.pen_y)) * @as(usize, @intCast(atlas_size)) + row * @as(usize, @intCast(atlas_size)) + @as(usize, @intCast(at.pen_x));
                @memcpy(at.px[dst .. dst + @as(usize, @intCast(w))], sdf[row * @as(usize, @intCast(w)) ..][0..@intCast(w)]);
            }
            const af: f32 = @floatFromInt(atlas_size);
            g.uv0 = v2(@as(f32, @floatFromInt(at.pen_x)) / af, @as(f32, @floatFromInt(at.pen_y)) / af);
            g.uv1 = v2(@as(f32, @floatFromInt(at.pen_x + w)) / af, @as(f32, @floatFromInt(at.pen_y + h)) / af);
            g.off = v2(@floatFromInt(xo), @floatFromInt(yo));
            g.size = v2(@floatFromInt(w), @floatFromInt(h));
            at.pen_x += w + 1;
            at.row_h = @max(at.row_h, h);
        }
        f.glyphs.put(alloc, cp, g) catch @panic("oom");
    }
};

/// A base font with weight (as SDF embolden) and extra glyph spacing.
pub const FontVar = struct {
    font: *Font,
    embolden: f32 = 0,
    spacing: f32 = 0,

    pub fn measure(fv: *const FontVar, size: f32, s: []const u8) f32 {
        if (fv.font.glyphs.count() == 0) return @as(f32, @floatFromInt(s.len)) * size * 0.5;
        var w: f32 = 0;
        const k = size / base;
        var it = (std.unicode.Utf8View.init(s) catch return 0).iterator();
        var prev: u21 = 0;
        while (it.nextCodepoint()) |cp| {
            if (glyphOf(fv.font, cp)) |g| w += g.advance * k + fv.spacing;
            if (prev != 0) w += @as(f32, @floatFromInt(c.stbtt_GetCodepointKernAdvance(&fv.font.info, prev, cp))) * fv.font.scale * k;
            prev = cp;
        }
        return w;
    }
};

pub const Style = struct {
    font: *const FontVar,
    size: f32,
    color: Color = Color.hex("e8e3d6"),
    outline_size: f32 = 0,
    outline_color: Color = Color.black,
    shadow_color: Color = Color.transparent,
    shadow_offset: Vec2 = v2(1, 1),
    shadow_outline: f32 = 1,
};

pub const Atlas = struct {
    px: []u8 = &.{},
    tex: gfx.Texture = .{},
    pen_x: c_int = 1,
    pen_y: c_int = 1,
    row_h: c_int = 0,
    dirty: bool = false,
    device: *const bool,

    fn upload(at: *Atlas) void {
        if (at.tex.img.id != 0) gfx.destroyTexture(&at.tex);
        at.tex = gfx.textureFromPixels(atlas_size, atlas_size, at.px, .R8);
        at.dirty = false;
    }
};

const extra_cps = [_]u21{ 0x2014, 0x2013, 0x2039, 0x203A, 0x2026, 0x2018, 0x2019, 0x201C, 0x201D, 0x2022 };

pub const Fonts = struct {
    owner: *Assets,
    atlas: Atlas,
    by_path: std.StringHashMapUnmanaged(*Font) = .empty,
    forgotten: std.ArrayList(*Font) = .empty,

    pub fn init(owner: *Assets) Fonts {
        return .{ .owner = owner, .atlas = .{ .device = &owner.device } };
    }

    pub fn deinit(fs: *Fonts) void {
        var it = fs.by_path.iterator();
        while (it.next()) |e| {
            fs.forgotten.append(alloc, e.value_ptr.*) catch @panic("oom");
            alloc.free(e.key_ptr.*);
        }
        fs.by_path.deinit(alloc);
        for (fs.forgotten.items) |f| {
            f.glyphs.deinit(alloc);
            if (f.data.len > 0) alloc.free(f.data);
            alloc.destroy(f);
        }
        fs.forgotten.deinit(alloc);
        if (fs.atlas.tex.img.id != 0 and fs.owner.device) gfx.destroyTexture(&fs.atlas.tex);
        if (fs.atlas.px.len > 0) alloc.free(fs.atlas.px);
        fs.* = init(fs.owner);
    }

    /// Drops the fonts loaded from the file `rel`, or from the files below the folder `rel`, so the
    /// next `load` reads the disk again. A font that something still holds stays valid until `deinit`.
    pub fn forget(fs: *Fonts, rel: []const u8) void {
        while (true) {
            var it = fs.by_path.keyIterator();
            const key = while (it.next()) |k| {
                if (fileio.isOrBelow(k.*, rel)) break k.*;
            } else break;
            const gone = fs.by_path.fetchRemove(key).?;
            alloc.free(gone.key);
            fs.forgotten.append(alloc, gone.value) catch @panic("oom");
        }
    }

    /// Bakes a font's glyphs. Works at any time, `init` included: the atlas reaches the GPU by itself
    /// before the first line that draws.
    pub fn load(fs: *Fonts, rel: []const u8) *Font {
        return fs.loadUpTo(rel, 255);
    }

    /// Like `load`, baking only the code points up to `last` (126 for ASCII text): every glyph is a signed
    /// distance field made on the CPU at load, about 1 ms each. A font loaded before is returned as it is. A run with
    /// no graphics device bakes nothing. It never draws, and `FontVar.measure` then gives half the size for each byte.
    pub fn loadUpTo(fs: *Fonts, rel: []const u8, last: u21) *Font {
        return fs.loadWith(.{ .rel = rel, .last = last, .bake = fs.owner.device });
    }

    fn loadWith(fs: *Fonts, o: struct { rel: []const u8, last: u21, bake: bool }) *Font {
        const rel = o.rel;
        const last = o.last;
        if (fs.by_path.get(rel)) |cached| return cached;
        const f = alloc.create(Font) catch @panic("oom");
        f.* = .{ .atlas = &fs.atlas };
        fs.by_path.put(alloc, alloc.dupe(u8, rel) catch @panic("oom"), f) catch @panic("oom");
        if (!o.bake) return f;
        f.data = fs.owner.files.read(rel) orelse {
            log.err("text: missing font {s}\n", .{rel});
            return f;
        };
        if (fs.atlas.px.len == 0) {
            fs.atlas.px = alloc.alloc(u8, @intCast(atlas_size * atlas_size)) catch @panic("oom");
            @memset(fs.atlas.px, 0);
        }
        _ = c.stbtt_InitFont(&f.info, f.data.ptr, c.stbtt_GetFontOffsetForIndex(f.data.ptr, 0));
        f.scale = c.stbtt_ScaleForMappingEmToPixels(&f.info, base);
        var asc: c_int = 0;
        var desc: c_int = 0;
        var gap: c_int = 0;
        c.stbtt_GetFontVMetrics(&f.info, &asc, &desc, &gap);
        f.ascent = @as(f32, @floatFromInt(asc)) * f.scale;
        f.descent = @as(f32, @floatFromInt(desc)) * f.scale;
        var cp: u21 = 32;
        while (cp <= last) : (cp += 1) {
            if (cp >= 127 and cp < 160) continue;
            (f).bake(cp);
        }
        if (last >= 255) for (extra_cps) |e| (f).bake(e);
        fs.atlas.dirty = true;
        return f;
    }
};

fn glyphOf(f: *const Font, cp: u21) ?Glyph {
    return f.glyphs.get(cp) orelse f.glyphs.get('?');
}

/// The height of one line at `size`. A font with no metrics, as in a run with no graphics device, gives `size`.
pub fn lineHeight(fv: *const FontVar, size: f32) f32 {
    if (fv.font.ascent - fv.font.descent <= 0) return size;
    return (fv.font.ascent - fv.font.descent) * size / base;
}

pub fn ascent(fv: *const FontVar, size: f32) f32 {
    return fv.font.ascent * size / base;
}

/// Draws one line with its box top-left at `pos` (line box: ascent + descent).
/// `max_chars` limits the drawn codepoints (typewriter); returns the pen advance.
pub fn drawLine(cv: *gfx.Canvas, st: Style, pos: Vec2, s: []const u8, max_chars: ?usize) f32 {
    const at = st.font.font.atlas;
    if (!at.device.* or at.px.len == 0) return 0;
    if (at.dirty) at.upload();
    const pass_count: usize = 3;
    var w: f32 = 0;
    for (0..pass_count) |pass| {
        var col: Color = undefined;
        var grow: f32 = 0;
        var off = Vec2{};
        switch (pass) {
            0 => {
                if (st.shadow_color.a <= 0) continue;
                col = st.shadow_color;
                grow = st.shadow_outline * 0.25 + st.outline_size * 0.25;
                off = st.shadow_offset;
            },
            1 => {
                if (st.outline_size <= 0 or st.outline_color.a <= 0) continue;
                col = st.outline_color;
                grow = st.outline_size * 0.25;
            },
            else => col = st.color,
        }
        if (col.a <= 0) continue;
        w = drawPass(.{ .cv = cv, .st = st, .pos = pos.add(off), .s = s, .max_chars = max_chars, .col = col, .grow = grow });
    }
    return w;
}

fn drawPass(o: struct { cv: *gfx.Canvas, st: Style, pos: Vec2, s: []const u8, max_chars: ?usize, col: Color, grow: f32 }) f32 {
    const fv = o.st.font;
    const k = o.st.size / base;
    const unit = sdf_unit / o.st.size;
    const edge = @max(0.502 - fv.embolden - o.grow * unit, 0.03);
    const soft = @max(unit * 0.55 / @max(o.cv.pixel_scale, 1.0), 0.004);
    var x = o.pos.x;
    const base_y = o.pos.y + fv.font.ascent * k;
    var it = (std.unicode.Utf8View.init(o.s) catch return 0).iterator();
    var prev: u21 = 0;
    var n: usize = 0;
    while (it.nextCodepoint()) |cp| {
        if (o.max_chars) |mc| if (n >= mc) break;
        n += 1;
        if (prev != 0) x += @as(f32, @floatFromInt(c.stbtt_GetCodepointKernAdvance(&fv.font.info, prev, cp))) * fv.font.scale * k;
        prev = cp;
        const g = glyphOf(fv.font, cp) orelse continue;
        if (g.size.x > 0) {
            const p0 = v2(x + g.off.x * k, base_y + g.off.y * k);
            o.cv.glyph(.{ .tex = &fv.font.atlas.tex, .p0 = p0, .p1 = p0.add(g.size.scale(k)), .uv0 = g.uv0, .uv1 = g.uv1, .col = o.col, .edge = edge, .soft = soft });
        }
        x += g.advance * k + fv.spacing;
    }
    return x - o.pos.x;
}

pub const Align = enum { left, center, right };

/// Single- or multi-line label ("\n" separated), aligned inside `width`. Returns the total height.
pub fn label(o: struct { cv: *gfx.Canvas, st: Style, pos: Vec2, width: f32, al: Align, s: []const u8 }) f32 {
    const lh = lineHeight(o.st.font, o.st.size);
    var y = o.pos.y;
    var lines = std.mem.splitScalar(u8, o.s, '\n');
    while (lines.next()) |ln| {
        const w = (o.st.font).measure(o.st.size, ln);
        const x = switch (o.al) {
            .left => o.pos.x,
            .center => o.pos.x + (o.width - w) * 0.5,
            .right => o.pos.x + o.width - w,
        };
        _ = drawLine(o.cv, o.st, v2(x, y), ln, null);
        y += lh;
    }
    return y - o.pos.y;
}

pub fn labelHeight(st: Style, s: []const u8) f32 {
    var n: f32 = 1;
    for (s) |ch| {
        if (ch == '\n') n += 1;
    }
    return lineHeight(st.font, st.size) * n;
}

// ----------------------------------------------------------------------------- rich text

pub const RichStyles = struct {
    normal: Style,
    italic: Style,
    bold: Style,
    line_separation: f32 = 0,
};

const Run = struct { text: []const u8, kind: u2 };

/// Number of visible codepoints once [i]/[b] tags are stripped.
pub fn richCharCount(s: []const u8) usize {
    var n: usize = 0;
    var i: usize = 0;
    while (i < s.len) {
        if (s[i] == '[') {
            if (std.mem.findScalarPos(u8, s, i, ']')) |e| {
                i = e + 1;
                continue;
            }
        }
        const l = std.unicode.utf8ByteSequenceLength(s[i]) catch 1;
        i += l;
        n += 1;
    }
    return n;
}

fn parseRuns(s: []const u8, out: *std.ArrayList(Run)) void {
    var kind: u2 = 0;
    var i: usize = 0;
    var start: usize = 0;
    while (i < s.len) {
        if (s[i] == '[') {
            if (std.mem.findScalarPos(u8, s, i, ']')) |e| {
                const tag = s[i + 1 .. e];
                if (i > start) out.append(alloc, .{ .text = s[start..i], .kind = kind }) catch @panic("oom");
                if (std.mem.eql(u8, tag, "i")) kind = 1 else if (std.mem.eql(u8, tag, "b")) kind = 2 else kind = 0;
                i = e + 1;
                start = i;
                continue;
            }
        }
        i += 1;
    }
    if (start < s.len) out.append(alloc, .{ .text = s[start..], .kind = kind }) catch @panic("oom");
}

const Word = struct { text: []const u8, kind: u2, w: f32, space_before: bool };

fn styleFor(rs: *const RichStyles, kind: u2) Style {
    return switch (kind) {
        1 => rs.italic,
        2 => rs.bold,
        else => rs.normal,
    };
}

/// Centred, word-wrapped rich text (fit to its content). Draws when `cv`
/// is set; returns the content height either way.
pub fn rich(o: struct { cv: ?*gfx.Canvas, rs: *const RichStyles, pos: Vec2, width: f32, s: []const u8, visible: ?usize }) f32 {
    var runs: std.ArrayList(Run) = .empty;
    defer runs.deinit(alloc);
    parseRuns(o.s, &runs);
    var words: std.ArrayList(Word) = .empty;
    defer words.deinit(alloc);
    for (runs.items) |r| {
        var i: usize = 0;
        var space = r.text.len > 0 and r.text[0] == ' ';
        while (i < r.text.len) {
            while (i < r.text.len and r.text[i] == ' ') : (i += 1) space = true;
            if (i >= r.text.len) break;
            const st = i;
            while (i < r.text.len and r.text[i] != ' ') : (i += 1) {}
            const st2 = styleFor(o.rs, r.kind);
            words.append(alloc, .{ .text = r.text[st..i], .kind = r.kind, .w = (st2.font).measure(st2.size, r.text[st..i]), .space_before = space and words.items.len > 0 }) catch @panic("oom");
            space = false;
        }
    }
    const lh = lineHeight(o.rs.normal.font, o.rs.normal.size) + o.rs.line_separation;
    var y = o.pos.y;
    var i: usize = 0;
    var shown: usize = 0;
    while (i < words.items.len) {
        // Gather one line.
        var j = i;
        var w: f32 = 0;
        while (j < words.items.len) : (j += 1) {
            const st = styleFor(o.rs, words.items[j].kind);
            const sp: f32 = if (words.items[j].space_before and j > i) (st.font).measure(st.size, " ") else 0;
            if (j > i and w + sp + words.items[j].w > o.width) break;
            w += sp + words.items[j].w;
        }
        if (o.cv) |canvas| {
            var x = o.pos.x + (o.width - w) * 0.5;
            for (words.items[i..j], i..) |wd, wi| {
                const st = styleFor(o.rs, wd.kind);
                if (wd.space_before and wi > i) {
                    x += (st.font).measure(st.size, " ");
                    shown += 1;
                }
                const n = std.unicode.utf8CountCodepoints(wd.text) catch wd.text.len;
                var lim: ?usize = null;
                if (o.visible) |vis| {
                    if (shown >= vis) return y + lh - o.pos.y;
                    if (shown + n > vis) lim = vis - shown;
                }
                // Align smaller (bold) runs to the shared baseline.
                const dy = ascent(o.rs.normal.font, o.rs.normal.size) - ascent(st.font, st.size);
                _ = drawLine(canvas, st, v2(x, y + dy), wd.text, lim);
                x += wd.w;
                shown += n;
            }
        }
        y += lh;
        i = j;
    }
    return y - o.pos.y;
}

test "loading a font twice reuses its glyphs instead of baking new ones" {
    // Text drawing cannot be observed headless, so this checks the atlas directly.
    const loaded = try Assets.create(.{ .gpa = std.testing.allocator });
    defer loaded.destroy();
    loaded.files.setRoot("src/testdata");
    const fs = &loaded.fonts;
    const a = fs.loadWith(.{ .rel = "fonts/Cinzel.ttf", .last = 255, .bake = true });
    const pen = .{ fs.atlas.pen_x, fs.atlas.pen_y };
    const b = fs.loadWith(.{ .rel = "fonts/Cinzel.ttf", .last = 255, .bake = true });
    try std.testing.expect(a == b);
    try std.testing.expect(a.glyphs.count() > 0);
    try std.testing.expectEqual(pen, .{ fs.atlas.pen_x, fs.atlas.pen_y });
}
