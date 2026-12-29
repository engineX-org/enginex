//! Bone map paths are relative to the asset folder, where the game reads them. A model without a file
//! has an empty map that is all guess; saving makes the file.
const fileio = @import("../fileio.zig");
const hum = @import("../anim/humanoid.zig");
const reflect = @import("../scene/reflect.zig");
const scene = @import("../scene/scene.zig");
const std = @import("std");

const Allocator = std.mem.Allocator;
const Diag = scene.Diag;
const Error = scene.data.Error;

pub const ext = ".bonemap";

const Item = struct { value: hum.File, dirty: bool = false, on_disk: bool = false };

pub const Store = struct {
    gpa: Allocator,
    arena: std.heap.ArenaAllocator,
    items: std.StringHashMapUnmanaged(*Item) = .empty,
    /// The asset folder the maps are read from. Null reads none, so every map starts empty.
    files: ?*const fileio.AssetFiles,

    pub fn init(gpa: Allocator, files: ?*const fileio.AssetFiles) Store {
        return .{ .gpa = gpa, .arena = .init(gpa), .files = files };
    }

    pub fn deinit(s: *Store) void {
        s.items.deinit(s.gpa);
        s.arena.deinit();
    }

    fn read(s: *Store, path: []const u8, diag: *Diag) Error!Item {
        const data = (s.files orelse return .{ .value = .{} }).read(path) orelse return .{ .value = .{} };
        defer fileio.alloc.free(data);
        const a = s.arena.allocator();
        const src = try a.allocSentinel(u8, data.len, 0);
        @memcpy(src, data);
        var message: [400]u8 = undefined;
        var n: usize = 0;
        const file = hum.parse(a, path, src, &message, &n) catch |err| switch (err) {
            error.OutOfMemory => return error.OutOfMemory,
            error.InvalidBoneMap => {
                diag.print("{s}", .{message[0..n]});
                return error.InvalidData;
            },
        };
        return .{ .value = file, .on_disk = true };
    }

    /// The map at `path`, read on first use. A file that does not parse is an error with the reason in `diag`.
    pub fn get(s: *Store, path: []const u8, diag: *Diag) Error!*hum.File {
        if (s.items.get(path)) |it| return &it.value;
        const a = s.arena.allocator();
        const it = try a.create(Item);
        it.* = try s.read(path, diag);
        try s.items.put(s.gpa, try a.dupe(u8, path), it);
        return &it.value;
    }

    pub fn find(s: *Store, path: []const u8) ?*hum.File {
        return if (s.items.get(path)) |it| &it.value else null;
    }

    /// Reads the file again over the live value, which keeps its address. Clears the unsaved mark.
    pub fn reload(s: *Store, path: []const u8, diag: *Diag) Error!void {
        const it = s.items.get(path) orelse {
            _ = try s.get(path, diag);
            return;
        };
        it.* = try s.read(path, diag);
    }

    /// Puts an empty map, all guess, in place of a file that does not parse, and marks it unsaved.
    pub fn replace(s: *Store, path: []const u8) Error!void {
        if (s.items.get(path)) |it| {
            it.* = .{ .value = .{}, .dirty = true };
            return;
        }
        const a = s.arena.allocator();
        const it = try a.create(Item);
        it.* = .{ .value = .{}, .dirty = true };
        try s.items.put(s.gpa, try a.dupe(u8, path), it);
    }

    pub fn onDisk(s: *Store, path: []const u8) bool {
        return if (s.items.get(path)) |it| it.on_disk else false;
    }

    /// Says whether the file of a map that was read is there, after something else wrote or removed it.
    pub fn setOnDisk(s: *Store, path: []const u8, on: bool) void {
        if (s.items.get(path)) |it| it.on_disk = on;
    }

    pub fn dataSet(s: *Store) scene.DataSet {
        const Thunks = struct {
            fn cast(ctx: ?*anyopaque) *Store {
                return @ptrCast(@alignCast(ctx.?));
            }
            fn get(ctx: ?*anyopaque, path: []const u8, diag: *Diag) Error![]u8 {
                return std.mem.asBytes(try cast(ctx).get(path, diag));
            }
            fn reload(ctx: ?*anyopaque, path: []const u8, diag: *Diag) Error!void {
                return cast(ctx).reload(path, diag);
            }
            fn text(ctx: ?*anyopaque, path: []const u8, w: *std.Io.Writer) Error!void {
                const v = cast(ctx).find(path) orelse return error.FileNotFound;
                hum.write(w, v.*) catch return error.WriteFailed;
            }
            fn dirty(ctx: ?*anyopaque, path: []const u8) bool {
                return if (cast(ctx).items.get(path)) |it| it.dirty else false;
            }
            fn setDirty(ctx: ?*anyopaque, path: []const u8, d: bool) void {
                const it = cast(ctx).items.get(path) orelse return;
                it.dirty = d;
                if (!d) it.on_disk = true;
            }
            fn forget(ctx: ?*anyopaque, path: []const u8) void {
                const store = cast(ctx);
                while (true) {
                    var it = store.items.keyIterator();
                    const key = while (it.next()) |k| {
                        if (fileio.isOrBelow(k.*, path)) break k.*;
                    } else break;
                    _ = store.items.remove(key);
                }
            }
            fn eql(a: []const u8, b: []const u8) bool {
                return reflect.eql(hum.File, @ptrCast(@alignCast(a.ptr)), @ptrCast(@alignCast(b.ptr)));
            }
            fn paths(ctx: ?*anyopaque, gpa: Allocator, out: *std.ArrayList([]const u8)) Error!void {
                var it = cast(ctx).items.keyIterator();
                while (it.next()) |k| try out.append(gpa, k.*);
            }
        };
        return .{
            .name = "bonemap",
            .ext = ext,
            .fields = comptime reflect.describe(hum.File, "bonemap", .{}),
            .edit = false,
            .root = .assets,
            .size = @sizeOf(hum.File),
            .ctx = s,
            .getFn = Thunks.get,
            .reloadFn = Thunks.reload,
            .textFn = Thunks.text,
            .dirtyFn = Thunks.dirty,
            .setDirtyFn = Thunks.setDirty,
            .forgetFn = Thunks.forget,
            .eqlFn = Thunks.eql,
            .paths = Thunks.paths,
        };
    }
};
