//! Data files: a small struct kept in a text file next to the scenes, such as a terrain style, and
//! read through the same `Source` as scenes and prefabs (embedded for shipping, disk in Debug builds).
//! The struct is described by the same reflection as components, so the editor shows its fields
//! (colours as pickers, texture paths with a thumbnail) and saves it back canonically.
//!
//!     const Style = struct {
//!         fill: Color = .white,
//!         art: []const u8 = "",
//!         pub const scene_hints = .{ .art = .{ .asset = .texture } };
//!     };
//!     var styles = scene.Store(Style).init(gpa, source);
//!     const s = try styles.get("styles/rock.style", &diag);   // loaded once, then the same pointer
//!
//! File format, like a scene's: `.version`, then the fields, one per line, in declaration order. A
//! field equal to its default is left out, so a new field does not touch old files:
//!
//!     .{
//!         .version = 1,
//!         .fill = "3a404d",
//!         .art = "art/rock_outpost.png",
//!     }
//!
//! A `Store` keeps every file it read, in memory, for the life of the process: the editor edits that
//! copy (the value drawn this frame), marks it dirty and writes the file on save. Pointers from `get`
//! stay valid until `deinit`.
const parse = @import("parse.zig");
const reflect = @import("reflect.zig");
const src = @import("source.zig");
const std = @import("std");

const Allocator = std.mem.Allocator;
const Writer = std.Io.Writer;
const Diag = reflect.Diag;
const Field = reflect.Field;

pub const Error = error{ InvalidData, FileNotFound, WriteFailed, OutOfMemory };

pub const Root = enum { source, assets };

/// A `Store` seen without its type, for the editor: the description of the struct, the live bytes of
/// a file, and its canonical text.
pub const DataSet = struct {
    /// What the files are called ("style").
    name: []const u8,
    /// File name extension, with the dot (".style").
    ext: []const u8,
    /// The struct's fields, for the inspector (`kind == .@"struct"`).
    fields: Field,
    /// False for a file the editor accepts and lists as an asset but does not open for editing.
    edit: bool = true,
    /// Where the files are and what their paths are relative to: the game's source folder, or the
    /// asset folder for files the game reads as assets.
    root: Root = .source,
    size: u32,
    ctx: ?*anyopaque,
    getFn: *const fn (ctx: ?*anyopaque, path: []const u8, diag: *Diag) Error![]u8,
    reloadFn: *const fn (ctx: ?*anyopaque, path: []const u8, diag: *Diag) Error!void,
    textFn: *const fn (ctx: ?*anyopaque, path: []const u8, w: *Writer) Error!void,
    dirtyFn: *const fn (ctx: ?*anyopaque, path: []const u8) bool,
    setDirtyFn: *const fn (ctx: ?*anyopaque, path: []const u8, dirty: bool) void,
    forgetFn: *const fn (ctx: ?*anyopaque, path: []const u8) void,
    eqlFn: *const fn (a: []const u8, b: []const u8) bool,
    paths: *const fn (ctx: ?*anyopaque, gpa: Allocator, out: *std.ArrayList([]const u8)) Error!void,

    /// True when `path` is a file of this kind.
    pub fn owns(s: DataSet, path: []const u8) bool {
        return std.mem.endsWith(u8, path, s.ext);
    }

    /// The live bytes of the file's value: loaded on first use, then the same memory.
    pub fn get(s: DataSet, path: []const u8, diag: *Diag) Error![]u8 {
        return s.getFn(s.ctx, path, diag);
    }

    /// Reads the file again and replaces the live value (an unsaved edit is lost).
    pub fn reload(s: DataSet, path: []const u8, diag: *Diag) Error!void {
        return s.reloadFn(s.ctx, path, diag);
    }

    /// Writes the canonical text of the live value.
    pub fn text(s: DataSet, path: []const u8, w: *Writer) Error!void {
        return s.textFn(s.ctx, path, w);
    }

    pub fn isDirty(s: DataSet, path: []const u8) bool {
        return s.dirtyFn(s.ctx, path);
    }

    pub fn setDirty(s: DataSet, o: struct { path: []const u8, dirty: bool }) void {
        s.setDirtyFn(s.ctx, o.path, o.dirty);
    }

    /// Drops the value of the file `path`, and of the files below the folder `path`, so the next
    /// `get` reads the file again. Call it when the file was moved or deleted. Memory a caller took
    /// from the old value stays valid.
    pub fn forget(s: DataSet, path: []const u8) void {
        s.forgetFn(s.ctx, path);
    }

    /// Appends the paths of the files read so far (owned by the store).
    pub fn loaded(s: DataSet, gpa: Allocator, out: *std.ArrayList([]const u8)) Error!void {
        return s.paths(s.ctx, gpa, out);
    }
};

fn noEntity(_: *anyopaque, _: reflect.Entity) error{UnsavedReference}!?u32 {
    return null;
}

/// The files of one struct type `T`.
pub fn Store(T: type) type {
    comptime {
        if (@typeInfo(T) != .@"struct") @compileError("scene: a data file type must be a struct");
        reflect.validate(T, reflect.shortTypeName(T));
    }
    return struct {
        const Self = @This();
        const Item = struct { value: T, dirty: bool = false };

        gpa: Allocator,
        source: src.Source,
        arena: std.heap.ArenaAllocator,
        items: std.StringHashMapUnmanaged(*Item) = .empty,

        pub fn init(gpa: Allocator, source: src.Source) Self {
            return .{ .gpa = gpa, .source = source, .arena = .init(gpa) };
        }

        pub fn deinit(s: *Self) void {
            s.items.deinit(s.gpa);
            s.arena.deinit();
        }

        /// The value of the file at `path`, read on first use. A file that is missing or wrong is an
        /// error with the message (file, line, column) in `diag`.
        pub fn get(s: *Self, path: []const u8, diag: *Diag) Error!*T {
            if (s.items.get(path)) |it| return &it.value;
            const a = s.arena.allocator();
            const bytes = s.source.read(s.gpa, path) orelse {
                diag.print("{s}: error: file not found", .{path});
                return error.FileNotFound;
            };
            defer s.gpa.free(bytes);
            const it = try a.create(Item);
            it.* = .{ .value = reflect.zeroed(T) };
            try s.parseText(path, bytes, &it.value, diag);
            const key = try a.dupe(u8, path);
            try s.items.put(s.gpa, key, it);
            return &it.value;
        }

        /// The value of a file that was read before, or null.
        pub fn find(s: *Self, path: []const u8) ?*T {
            return if (s.items.get(path)) |it| &it.value else null;
        }

        /// Reads the file again over the live value, which keeps its address. Clears the dirty flag.
        pub fn reload(s: *Self, path: []const u8, diag: *Diag) Error!void {
            const it = s.items.get(path) orelse {
                _ = try s.get(path, diag);
                return;
            };
            const bytes = s.source.read(s.gpa, path) orelse {
                diag.print("{s}: error: file not found", .{path});
                return error.FileNotFound;
            };
            defer s.gpa.free(bytes);
            var fresh: T = reflect.zeroed(T);
            try s.parseText(path, bytes, &fresh, diag);
            it.value = fresh;
            it.dirty = false;
        }

        /// Reads `.{ .version = 1, ... }` text into `out`. Strings go to the store's arena.
        pub fn parseText(s: *Self, name: []const u8, bytes: [:0]const u8, out: *T, diag: *Diag) Error!void {
            var parsed = parse.parse(s.gpa, name, bytes, diag) catch |err| switch (err) {
                error.InvalidScene => return error.InvalidData,
                error.FileNotFound => return error.FileNotFound,
                error.OutOfMemory => return error.OutOfMemory,
            };
            defer parsed.deinit(s.gpa);
            var no_removes: std.ArrayList(std.zig.Zoir.Node.Index) = .empty;
            var ctx: reflect.ReadCtx = .{ .arena = s.arena.allocator(), .doc = parsed.doc(name), .diag = diag, .gpa = s.gpa, .unknown_removes = &no_removes };
            const root = parse.Pairs.of(&ctx, .root, "the file") catch return error.InvalidData;
            parse.checkVersion(&ctx, root) catch return error.InvalidData;
            reflect.applyDefaults(T, out);
            for (root.names, 0..) |_, i| {
                const key = root.name(&ctx, i);
                if (std.mem.eql(u8, key, "version")) continue;
                readField(&ctx, key, root.val(i), out) catch return error.InvalidData;
            }
        }

        fn readField(ctx: *reflect.ReadCtx, key: []const u8, node: std.zig.Zoir.Node.Index, out: *T) error{InvalidScene}!void {
            const info = @typeInfo(T).@"struct";
            inline for (info.field_names, info.field_types, info.field_attrs) |fname, ft, attrs| {
                if (comptime (!attrs.@"comptime" and !reflect.isSkipped(T, fname))) {
                    if (std.mem.eql(u8, fname, key)) {
                        reflect.readValue(ft, .{ .ctx = ctx, .node = node, .out = &@field(out, fname), .into = .existing }) catch return error.InvalidScene;
                        return;
                    }
                }
            }
            return ctx.fail(ctx.doc.nameLoc(node), "unknown field .{s} (a {s} file has: " ++ fieldList() ++ ")", .{ key, reflect.shortTypeName(T) });
        }

        fn fieldList() []const u8 {
            comptime {
                var out: []const u8 = "";
                const info = @typeInfo(T).@"struct";
                for (info.field_names, info.field_attrs) |n, attrs| {
                    if (attrs.@"comptime" or reflect.isSkipped(T, n)) continue;
                    out = out ++ (if (out.len > 0) ", ." else ".") ++ n;
                }
                return out;
            }
        }

        /// The canonical text of `v`: `.version`, then every field that differs from its default.
        pub fn writeText(w: *Writer, v: *const T) Error!void {
            var dummy: u8 = 0;
            const names: reflect.EntityNames = .{ .ctx = &dummy, .idOf = noEntity };
            var def: T = reflect.zeroed(T);
            reflect.applyDefaults(T, &def);
            try w.writeAll(".{\n    .version = 1,\n");
            const info = @typeInfo(T).@"struct";
            inline for (info.field_names, info.field_types, info.field_attrs) |n, ft, attrs| {
                if (comptime (attrs.@"comptime" or reflect.isSkipped(T, n))) continue;
                const has_def = comptime attrs.defaultValue(ft) != null;
                if (!has_def or !reflect.eql(ft, &@field(v.*, n), &@field(def, n))) {
                    try w.print("    .{f} = ", .{std.zig.fmtId(n)});
                    reflect.writeValue(ft, w, names, &@field(v.*, n)) catch return error.WriteFailed;
                    try w.writeAll(",\n");
                }
            }
            try w.writeAll("}\n");
        }

        /// Drops the value of the file `path` and of the files below the folder `path`. The values
        /// keep their memory until `deinit`.
        pub fn forget(s: *Self, path: []const u8) void {
            while (true) {
                var it = s.items.keyIterator();
                const key = while (it.next()) |k| {
                    if (k.len >= path.len and std.mem.startsWith(u8, k.*, path) and (k.len == path.len or k.*[path.len] == '/')) break k.*;
                } else break;
                _ = s.items.remove(key);
            }
        }

        pub fn isDirty(s: *Self, path: []const u8) bool {
            return if (s.items.get(path)) |it| it.dirty else false;
        }

        pub fn setDirty(s: *Self, path: []const u8, dirty: bool) void {
            if (s.items.get(path)) |it| it.dirty = dirty;
        }

        /// The store as a `DataSet` called `name` for files ending in `ext`.
        pub fn dataSet(s: *Self, comptime name: []const u8, comptime ext: []const u8) DataSet {
            const Thunks = struct {
                fn cast(ctx: ?*anyopaque) *Self {
                    return @ptrCast(@alignCast(ctx.?));
                }
                fn get(ctx: ?*anyopaque, path: []const u8, diag: *Diag) Error![]u8 {
                    const v = try cast(ctx).get(path, diag);
                    return std.mem.asBytes(v);
                }
                fn reload(ctx: ?*anyopaque, path: []const u8, diag: *Diag) Error!void {
                    return cast(ctx).reload(path, diag);
                }
                fn text(ctx: ?*anyopaque, path: []const u8, w: *Writer) Error!void {
                    const v = cast(ctx).find(path) orelse return error.FileNotFound;
                    return writeText(w, v);
                }
                fn dirty(ctx: ?*anyopaque, path: []const u8) bool {
                    return cast(ctx).isDirty(path);
                }
                fn setDirty(ctx: ?*anyopaque, path: []const u8, d: bool) void {
                    cast(ctx).setDirty(path, d);
                }
                fn forget(ctx: ?*anyopaque, path: []const u8) void {
                    cast(ctx).forget(path);
                }
                fn eql(a: []const u8, b: []const u8) bool {
                    return reflect.eql(T, @ptrCast(@alignCast(a.ptr)), @ptrCast(@alignCast(b.ptr)));
                }
                fn paths(ctx: ?*anyopaque, gpa: Allocator, out: *std.ArrayList([]const u8)) Error!void {
                    var it = cast(ctx).items.keyIterator();
                    while (it.next()) |k| try out.append(gpa, k.*);
                }
            };
            return .{
                .name = name,
                .ext = ext,
                .fields = comptime reflect.describe(T, name, .{}),
                .size = @sizeOf(T),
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
}
