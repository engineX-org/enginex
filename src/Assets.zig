const build_options = @import("build_options");
const c = @import("cdeps");
const ecs = @import("ecs/ecs.zig");
const fileio = @import("fileio.zig");
const gfx = @import("gfx.zig");
const log = @import("log.zig");
const profile = @import("profile.zig");
const startup = @import("startup.zig");
const std = @import("std");
const text = @import("text.zig");

const Assets = @This();

pub const Hot = if (build_options.editor) @import("material/hot.zig").Watch else struct {
    pub fn reloadEngineFile(_: *@This(), _: *gfx.Gfx, _: []const u8) bool {
        return false;
    }
};
pub const Models = if (profile.has3d) @import("render3d/assets.zig").Models else struct {};
pub const Clips = if (profile.has3d) @import("render3d/clip_library.zig").Clips else struct {};
pub const Streamer = if (profile.has3d) @import("render3d/streaming.zig").Streamer else struct {};
pub const Decals = if (profile.has3d) @import("render3d/decal.zig").Layers else struct {};
pub const Sky = if (profile.has3d) @import("render3d/ibl.zig").Baked else struct {};

gpa: std.mem.Allocator,
files: fileio.AssetFiles = .{},
/// True while the run has a graphics device, which the app loop sets. Without one a texture keeps its size and no
/// pixels, a font bakes no glyphs and a model has no buffers.
device: bool = false,
load_times: ?*startup.Table = null,
textures: std.StringHashMapUnmanaged(*gfx.Texture) = .empty,
forgotten: std.ArrayList(*gfx.Texture) = .empty,
fonts: text.Fonts,
hot: Hot = .{},
models: Models,
clips: Clips,
streaming: Streamer,
decals: Decals,
sky: Sky = .{},

/// `io` reads the asset files of a platform with its own file system; null reads them below the asset root. A
/// texture of a model larger than `max_texture_size` is halved until it fits. `decal_size` is the side of a decal
/// texture, a power of two.
pub fn create(o: struct { gpa: std.mem.Allocator, io: ?fileio.AssetIo = null, max_texture_size: u32 = 2048, decal_size: u32 = 512 }) !*Assets {
    const self = try o.gpa.create(Assets);
    self.* = .{
        .gpa = o.gpa,
        .files = .{ .io = o.io },
        .fonts = .init(self),
        .models = if (profile.has3d) .{ .owner = self, .max_texture_size = o.max_texture_size } else .{},
        .clips = if (profile.has3d) .{ .owner = self } else .{},
        .streaming = if (profile.has3d) .{ .owner = self } else .{},
        .decals = if (profile.has3d) .init(.{ .owner = self, .size = o.decal_size }) else .{},
    };
    return self;
}

pub fn destroy(self: *Assets) void {
    self.unload();
    if (comptime build_options.editor) self.hot.deinit();
    self.gpa.destroy(self);
}

pub fn of(w: *const ecs.World) ?*Assets {
    return (w.link orelse return null).assets;
}

/// Frees everything that was loaded: the next use loads it again. The app loop calls it before the graphics device
/// goes, since textures and model buffers live on it.
pub fn unload(self: *Assets) void {
    if (comptime profile.has3d) {
        self.streaming.deinit();
        self.models.deinit();
        self.clips.deinit();
        self.decals.deinit();
        self.sky.deinit();
    }
    self.fonts.deinit();
    var it = self.textures.iterator();
    while (it.next()) |e| {
        if (self.device and e.value_ptr.*.img.id != 0) gfx.destroyTexture(e.value_ptr.*);
        self.gpa.destroy(e.value_ptr.*);
        self.gpa.free(e.key_ptr.*);
    }
    self.textures.clearAndFree(self.gpa);
    for (self.forgotten.items) |t| {
        if (self.device and t.img.id != 0) gfx.destroyTexture(t);
        self.gpa.destroy(t);
    }
    self.forgotten.clearAndFree(self.gpa);
}

/// Drops the textures, fonts, models, clip libraries, decal layers and sky loaded from the file `rel`,
/// or from the files below the folder `rel`, so the next use reads the disk again. Call it when the
/// file was moved, replaced or deleted. A texture or font that something still holds stays valid
/// until `unload`.
pub fn forget(self: *Assets, rel: []const u8) void {
    while (true) {
        var it = self.textures.keyIterator();
        const key = while (it.next()) |k| {
            if (fileio.isOrBelow(k.*, rel)) break k.*;
        } else break;
        const gone = self.textures.fetchRemove(key).?;
        self.gpa.free(gone.key);
        self.forgotten.append(self.gpa, gone.value) catch @panic("oom");
    }
    self.fonts.forget(rel);
    if (comptime profile.has3d) {
        self.models.forget(rel);
        self.streaming.forget(rel);
        self.clips.forget(rel);
        self.decals.forget(rel);
        self.sky.forget(rel);
    }
}

/// Loads a PNG or JPEG image relative to the asset root, cached by path. A missing file, or one that does not
/// decode, gives a white texel.
pub fn texture(self: *Assets, rel: []const u8) *gfx.Texture {
    if (self.textures.get(rel)) |t| return t;
    const t = self.gpa.create(gfx.Texture) catch @panic("oom");
    const data = self.files.read(rel);
    defer if (data) |d| fileio.alloc.free(d);
    var w: c_int = 1;
    var h: c_int = 1;
    var comp: c_int = 0;
    if (data == null) log.err("gfx: missing {s}\n", .{rel});
    if (!self.device) {
        if (data) |d| _ = c.stbi_info_from_memory(d.ptr, @intCast(d.len), &w, &h, &comp);
        t.* = .{ .w = @floatFromInt(w), .h = @floatFromInt(h) };
    } else if (data) |d| {
        const px = c.stbi_load_from_memory(d.ptr, @intCast(d.len), &w, &h, &comp, 4);
        if (px == null) {
            log.err("gfx: cannot decode {s}\n", .{rel});
            t.* = gfx.textureFromPixels(1, 1, &gfx.white_pixel, .RGBA8);
        } else {
            defer c.stbi_image_free(px);
            const n: usize = @intCast(w * h * 4);
            t.* = gfx.textureFromPixels(w, h, px[0..n], .RGBA8);
        }
    } else {
        t.* = gfx.textureFromPixels(1, 1, &gfx.white_pixel, .RGBA8);
    }
    const key = self.gpa.dupe(u8, rel) catch @panic("oom");
    self.textures.put(self.gpa, key, t) catch @panic("oom");
    return t;
}

/// Names a texture made in code (`gfx.textureFromPixels`) so that `texture(name)`, and the `art` field of a
/// component, find it. A name that is taken is replaced.
pub fn registerTexture(self: *Assets, rel: []const u8, tex: gfx.Texture) void {
    if (self.textures.get(rel)) |t| {
        t.* = tex;
        return;
    }
    const t = self.gpa.create(gfx.Texture) catch @panic("oom");
    t.* = tex;
    const key = self.gpa.dupe(u8, rel) catch @panic("oom");
    self.textures.put(self.gpa, key, t) catch @panic("oom");
}
