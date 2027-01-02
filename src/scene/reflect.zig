//! Compile-time reflection over component types: one description drives reading a `.zon` value into
//! a struct, writing it back, comparing two values and the inspector table the editor shows.
//!
//! Supported field types: bool, ints, floats, enums, `Vec2`, `Vec3`, `Quat`, `Color`, `Rect`, `Entity` (stored as the
//! stable scene id), strings (`[]const u8`, owned by the scene's arena), fixed arrays, slices
//! (`[]const T`, arena), bounded lists (`BoundedList`, held inline), optionals, nested structs, tagged unions,
//! `void` payloads and dynamic values.
//!
//! A struct with `pub const scene_dynamic: DynamicOps` is a dynamic value: it points at a value of a type
//! picked at run time from a list that can grow, such as the audio effects a game registered. A file
//! writes it as `.{ .TypeName = value }`, or `null` when it holds none; its value lives in the scene's arena.
//! A file that names a type the list lacks fails to load, unless the value can keep what the file has
//! (`DynamicOps.keep`): it then holds the name and the text, and a save writes them back.
//!
//! A struct lists the fields that are runtime state with `pub const scene_skip = .{ "rt", "cache" };`.
//! Skipped fields are never written or read and keep their default (or zero). Any other field of an
//! unsupported type (a pointer, a function, ...) is a compile error that names the field.
//!
//! Angles in files are degrees. A struct keeps an angle the code uses in radians, or a `Quat`, in a field
//! named in `scene_runtime`, and the file holds its twin `<name>_deg` (an `f32`, or a `Vec3` of pitch, yaw
//! and roll for a `Quat` or a `Vec3`). Reading a file sets the runtime field from the twin; writing
//! keeps the twin as authored while it still agrees with the runtime field, so 450 stays 450, and
//! otherwise derives it from the runtime field.
//!
//! Optional declarations on a component:
//!
//!     pub const scene_name = "Enemy";                  // name in files (default: short type name)
//!     pub const scene_skip = .{ "rt" };                // runtime-only fields
//!     pub const scene_runtime = .{ "rot" };            // angles in radians or quaternions; the file holds `rot_deg`
//!     pub const scene_derives = .{ Body2D, Collider }; // components built from this one at load and by `World.spawn`
//!     pub fn sceneDerive(world: *ecs.World, ents: []const ecs.Entity) void // fills them for the entities of a load, an instance or a spawn
//!     pub fn sceneSync(self: *T, world: *ecs.World, e: ecs.Entity) void // writes the saved fields from state the world keeps, before a save
//!     pub const scene_needs = .{ .install = physics, .call = "physics.install", .partners = .{"Collider"} }; // the Inspector notes what the game lacks
//!     pub const scene_hints = .{                       // inspector hints per field
//!         .patrol_range = .{ .min = 0, .max = 2000, .step = 8 },
//!         .art = .{ .asset = .texture },
//!         .next_level = .{ .asset = .scene },          // a scene or prefab below the source folder
//!         .state = .{ .hidden = true },                // saved, never listed by the editor
//!         .joint = .{ .pick = .{ .joint = .{ .model_of = "target" } } }, // picked from a list (`Pick`)
//!         .mesh = .{ .asset = .model, .ext = .{ ".glb", ".gltf" } },
//!         .light_mask = .{ .bits = "light2d" },            // a checkbox per named bit (`pick.Table.nameBits`)
//!         .camera_mask = .{ .layers_of = "Collider3D" },   // a checkbox per layer of the game's collider type
//!         .specular_color = .{ .group = "Lighting" },      // fields in a row with one group sit under a closed header
//!         .pivot = .{ .pivot_of = .{ .rect = "region", .texture = "texture" } }, // buttons for the corners, edges and centre
//!     };
//!
//! A tagged union declares `scene_hints` the same way, by variant, for the values its variants carry.
const ecs = @import("../ecs/ecs.zig");
const m = @import("../math.zig");
const m3 = @import("../math3d.zig");
const std = @import("std");

const Allocator = std.mem.Allocator;
const Zoir = std.zig.Zoir;
const Ast = std.zig.Ast;
const Writer = std.Io.Writer;

pub const Entity = ecs.Entity;

/// What a string field names. `data` is a data file (`data.zig`) that the editor can open in place.
/// What a file field names. `.scene` is a scene or prefab file below the game's source folder, and `.material` a
/// `.material` file below the render graph's folder, by its path from that folder; every other kind is a file below
/// the asset root. `.model` is a model file below the asset root or one of the engine's `builtin:` meshes, which the
/// picker lists first.
pub const AssetKind = enum { texture, sound, font, data, other, panorama, scene, material, model };

/// How a field is shown and edited.
pub const Kind = enum { bool, int, float, @"enum", vec2, vec3, quat, color, rect, entity, string, array, slice, list, optional, @"struct", @"union", void, dynamic };

pub const Hint = struct {
    min: ?f32 = null,
    max: ?f32 = null,
    step: ?f32 = null,
    /// A string field that names a file of this kind.
    asset: ?AssetKind = null,
    /// With `asset`: the file name ends in one of these (".navmesh"). The picker lists only such files and
    /// the inspector marks another name. `.ext = ".navmesh"` or `.ext = .{ ".glb", ".gltf" }`.
    exts: []const []const u8 = &.{},
    /// The inspector shows the field only while a sibling enum or bool field has one of these values.
    when: ?When = null,
    /// The field is saved and loaded but not listed for editing: `.logic = .{ .hidden = true }`.
    hidden: bool = false,
    /// The field is in `scene_runtime`: animations address it, files hold its `_deg` twin instead.
    runtime: bool = false,
    /// A field whose values the editor can list: the inspector shows a searchable list of them and
    /// notes a value that is not in it. On an array or slice the hint is the elements'.
    pick: ?Pick = null,
    /// With `pick`: the component's `sceneNotes` says when the value is wrong, so the inspector adds
    /// no line of its own.
    reported: bool = false,
    /// An integer field that is a set of bits: the name of the group whose names the inspector puts
    /// on a checkbox per bit (`pick.Table.nameBits`). Bits without a name show their number.
    bits: ?[]const u8 = null,
    /// An integer field that is a set of collision layers: the registered name of a collider type, such as
    /// `"Collider3D"`. The inspector puts a checkbox on bit 0, 1, ... named by the tags of the collider's
    /// layer enum (`Entry.collision_layers`).
    layers_of: ?[]const u8 = null,
    /// The inspector lists consecutive fields of one component that share a group under a header of that
    /// name, closed until opened: `.normal_texture = .{ .group = "Lighting" }`.
    group: ?[]const u8 = null,
    /// A `vec2` field that is a point of a rectangle, in units from its centre, y down: the inspector adds
    /// a button for each corner, edge middle and the centre. The rectangle is the sibling `rect` field, or
    /// the size of the image the sibling `texture` field names while `rect` has no area.
    pivot_of: ?PivotOf = null,

    pub const PivotOf = struct { rect: []const u8, texture: []const u8 };

    pub fn extFits(h: *const Hint, name: []const u8) bool {
        if (h.exts.len == 0) return true;
        for (h.exts) |x| if (std.mem.endsWith(u8, name, x)) return true;
        return false;
    }
};

/// What a field with the `pick` hint is picked from. Each variant names the sibling fields (fields of
/// the same struct) its list is built from; the module that owns the values registers the function
/// that lists them (`pick.Table.register`).
///
///     .joint = .{ .pick = .{ .joint = .{ .model_of = "target" } } },
///     .clip = .{ .pick = .{ .clip = .{ .set = "sheet", .from = .{"sheet"} } } },
///     .layer = .{ .pick = .layer },
pub const Pick = union(enum) {
    field_path: FieldPath,
    joint: Joint,
    clip: Clip,
    layer,
    render_pass: RenderPass,
    entity_with: EntityWith,
    /// An integer field: an output of the camera brain.
    output,
    /// A string field: the name of a registered component, the game's own first.
    component,
    /// A string field: the name of an input action of the game, from the `input.Actions` of the world.
    action,
    /// A string field: the name of an event that the timeline, the sprite sheet or the animation graph of
    /// the entity of the component sends.
    anim_event,
    /// A string field: the name of a signal a `behaviour` `send` action sends. The list offers the names the
    /// `send` actions of the world and of the other open scenes hold, and any other name is accepted.
    signal,
    /// A string field: a layer of a collider type of the game.
    collision_layer: CollisionLayer,

    pub const Kind = std.meta.Tag(Pick);

    /// On a string field: `Component.field` of an animatable field of the entity the sibling `target`
    /// holds (of any registered component while it holds none). Picking one writes the field's value
    /// into the sibling union `value`. On a union field: the variants the field named by the sibling
    /// string `path` takes. `who` names a sibling enum that says whose fields are listed: at `self` those
    /// of the entity of the component and no others, at `entity` those of the sibling `target`, and at any
    /// other value those of every registered component.
    pub const FieldPath = struct { target: []const u8 = "", value: []const u8 = "", path: []const u8 = "", who: []const u8 = "" };
    /// A joint of the model of the entity the sibling `model_of` holds; empty is the entity itself.
    pub const Joint = struct { model_of: []const u8 = "" };
    /// A clip of the clip set `set` (the name its module registered), which reads the siblings `from`.
    /// With `variant_of` the values are the variants of the clip that sibling names.
    pub const Clip = struct { set: []const u8, from: []const []const u8 = &.{}, variant_of: []const u8 = "" };
    pub const RenderPass = struct { effect: []const u8 = "" };
    /// An entity field: entities that have the component registered as `component`, or the one the
    /// text of the sibling string `named_by` starts with (`Transform2D.pos`). With neither, or while
    /// `named_by` names none, entities that have a registered component.
    pub const EntityWith = struct { component: []const u8 = "", named_by: []const u8 = "" };
    /// A tag of the layer enum of the collider type registered as `collider`, such as `"Collider2D"`.
    /// With `none`, the list starts with a None row that gives the empty name, for a field whose empty
    /// value means no collider.
    pub const CollisionLayer = struct { collider: []const u8, none: bool = false };

    pub fn siblings(p: Pick, buf: *[8][]const u8) []const []const u8 {
        var n: usize = 0;
        const add = struct {
            fn f(b: *[8][]const u8, k: *usize, name: []const u8) void {
                if (name.len == 0 or k.* == b.len) return;
                b[k.*] = name;
                k.* += 1;
            }
        }.f;
        switch (p) {
            .field_path => |a| {
                add(buf, &n, a.target);
                add(buf, &n, a.value);
                add(buf, &n, a.path);
                add(buf, &n, a.who);
            },
            .joint => |a| add(buf, &n, a.model_of),
            .clip => |a| {
                for (a.from) |s| add(buf, &n, s);
                add(buf, &n, a.variant_of);
            },
            .entity_with => |a| add(buf, &n, a.named_by),
            .layer, .render_pass, .output, .component, .action, .anim_event, .signal, .collision_layer => {},
        }
        return buf[0..n];
    }
};

/// `.when = .{ .kind = .{ .rock, .plank } }` in `scene_hints`: show the field only while the sibling
/// field `kind` is `.rock` or `.plank`. For a bool sibling write `.{ true }`. The values are the
/// names the enum variants have (`true` and `false` for a bool).
pub const When = struct {
    field: []const u8,
    values: []const []const u8,
};

/// The inspector description of a type or field. `offset` is the byte offset in the parent struct.
pub const Field = struct {
    name: []const u8,
    kind: Kind,
    type_name: []const u8,
    /// `@typeName` of a struct, which the editor finds the doc comments of its fields by. Empty for other kinds.
    struct_name: []const u8 = "",
    offset: u32 = 0,
    size: u32 = 0,
    /// The field has no default, so a file must give it.
    required: bool = false,
    hint: Hint = .{},
    /// Variant names of an enum or union.
    names: []const []const u8 = &.{},
    /// The fields of a struct, or the payload description of each union variant (same order as `names`).
    fields: []const Field = &.{},
    /// Element of an array, slice, list or optional.
    elem: ?*const Field = null,
    /// Array length, or the most items a list holds.
    len: u32 = 0,
    /// Integers: width and sign.
    bits: u16 = 0,
    signed: bool = false,
    /// Enums: the value of each name in `names`, so a sparse enum is shown right.
    values: []const i64 = &.{},
    /// Optionals: how to read and change one without knowing how the compiler lays it out.
    opt: ?*const OptionalOps = null,
    /// Tagged unions: the same for the active variant.
    un: ?*const UnionOps = null,
    dyn: ?*const DynamicOps = null,
    list: ?*const ListOps = null,
    /// Structs: writes a value with every field at its declared default into `bytes`, the memory of the struct.
    fresh: ?*const fn (bytes: []u8) void = null,

    /// How many items an array, slice or list holds in `bytes`, the memory of the field. 0 for other kinds.
    pub fn itemCount(f: *const Field, bytes: []const u8) usize {
        return switch (f.kind) {
            .array => f.len,
            .list => f.list.?.len(bytes),
            .slice => std.mem.bytesToValue([]const u8, bytes[0..@sizeOf([]const u8)]).len,
            .bool, .int, .float, .@"enum", .vec2, .vec3, .quat, .color, .rect, .entity, .string, .optional, .@"struct", .@"union", .void, .dynamic => 0,
        };
    }

    /// The memory of the items of an array, slice or list in `bytes`, the memory of the field. Empty for other kinds.
    pub fn itemBytes(f: *const Field, bytes: []u8) []u8 {
        return switch (f.kind) {
            .array => bytes,
            .list => f.list.?.items(bytes),
            .slice => blk: {
                const s = std.mem.bytesToValue([]u8, bytes[0..@sizeOf([]u8)]);
                break :blk s.ptr[0 .. s.len * f.elem.?.size];
            },
            .bool, .int, .float, .@"enum", .vec2, .vec3, .quat, .color, .rect, .entity, .string, .optional, .@"struct", .@"union", .void, .dynamic => bytes[0..0],
        };
    }
};

/// Accessors for a `BoundedList`. `bytes` is the memory of the whole list (`Field.size`).
pub const ListOps = struct {
    len: *const fn (bytes: []const u8) usize,
    /// The memory of the first `len` items.
    items: *const fn (bytes: []u8) []u8,
    /// Sets how many items the list holds, at most its capacity. Items it gains keep what their memory held.
    setLen: *const fn (bytes: []u8, n: usize) void,
};

/// At most `capacity` values of `T`, held inline, so a component with one owns its items and a caller
/// keeps nothing alive. A file writes it as a list, like a slice; a file with more than `capacity` items
/// fails to load.
pub fn BoundedList(T: type, capacity: usize) type {
    return struct {
        const Self = @This();
        pub const scene_list = capacity;

        buf: [capacity]T = @splat(switch (@typeInfo(T)) {
            .@"union" => |u| @unionInit(T, u.field_names[0], std.mem.zeroes(u.field_types[0])),
            .@"struct" => std.mem.zeroInit(T, .{}),
            else => std.mem.zeroes(T),
        }),
        len: usize = 0,

        /// Copies `items`. Panics with more than `capacity`.
        pub fn init(values: []const T) Self {
            var l: Self = .{};
            if (values.len > capacity) std.debug.panic("BoundedList: {d} items, at most {d}", .{ values.len, capacity });
            @memcpy(l.buf[0..values.len], values);
            l.len = values.len;
            return l;
        }

        pub fn slice(l: *const Self) []const T {
            return l.buf[0..l.len];
        }
    };
}

/// Accessors for an optional value. `bytes` is the memory of the whole optional (`Field.size`).
pub const OptionalOps = struct {
    isSet: *const fn (bytes: []const u8) bool,
    setNull: *const fn (bytes: []u8) void,
    /// The memory of the payload. A null optional becomes set, with the payload's defaults, first.
    payload: *const fn (bytes: []u8) []u8,
};

/// Accessors for a tagged union. `bytes` is the memory of the whole union. Variants are numbered in
/// declaration order, as `Field.names` and `Field.fields` list them.
pub const UnionOps = struct {
    tag: *const fn (bytes: []const u8) usize,
    /// Makes variant `index` active, with its payload's defaults.
    setTag: *const fn (bytes: []u8, index: usize) void,
    /// The memory of the active variant's payload (empty for a `void` payload).
    payload: *const fn (bytes: []u8) []u8,
};

/// Accessors for a dynamic value. `bytes` is the memory of the whole value; types are numbered in the
/// order of the list, which only grows.
pub const DynamicOps = struct {
    /// What a type of the list is, for messages: "effect type".
    what: []const u8,
    /// How a type gets into the list, for the message about a name a file gives that it lacks.
    missing: []const u8,
    count: *const fn () usize,
    name: *const fn (index: usize) []const u8,
    /// The description of type `index`, a struct; its `size` is the size of the value.
    field: *const fn (index: usize) *const Field,
    alignment: *const fn (index: usize) std.mem.Alignment,
    initDefault: *const fn (index: usize, payload: []u8) void,
    read: *const fn (index: usize, ctx: *ReadCtx, node: Zoir.Node.Index, payload: []u8) ReadError!void,
    write: *const fn (index: usize, w: *Writer, names: EntityNames, payload: []const u8) WriteError!void,
    eql: *const fn (index: usize, a: []const u8, b: []const u8) bool,
    /// The type of the value held, or null when it holds none.
    index: *const fn (bytes: []const u8) ?usize,
    /// The memory of the value held; empty when it holds none.
    payload: *const fn (bytes: []const u8) []const u8,
    /// Makes it hold `payload`, memory of type `index` that outlives it, or nothing when `index` is null.
    set: *const fn (bytes: []u8, index: ?usize, payload: []u8) void,
    /// Makes it hold `kept`, which outlives it: what a file has for a type the list lacks. Null: such a file
    /// fails to load.
    keep: ?*const fn (bytes: []u8, kept: *const Kept) void = null,
    /// What `keep` made it hold, or null.
    kept: ?*const fn (bytes: []const u8) ?*const Kept = null,

    /// A value of a type the list lacks, as its file has it.
    pub const Kept = struct {
        name: []const u8,
        /// The ZON text of the value.
        text: []const u8,
    };

    pub fn find(ops: *const DynamicOps, name_: []const u8) ?usize {
        for (0..ops.count()) |i| if (std.mem.eql(u8, ops.name(i), name_)) return i;
        return null;
    }
};

pub const Located = struct { field: *const Field, offset: usize };

/// The field at dotted `path` below `root` ("" is `root` itself). Only structs are entered. A path
/// with an empty name in it (`a.`, `a..b`) names nothing.
pub fn locate(root: *const Field, path: []const u8) ?Located {
    var f = root;
    var offset: usize = 0;
    var rest = path;
    if (std.mem.endsWith(u8, path, ".")) return null;
    while (rest.len > 0) {
        const dot = std.mem.findScalar(u8, rest, '.') orelse rest.len;
        const head = rest[0..dot];
        rest = if (dot < rest.len) rest[dot + 1 ..] else "";
        if (f.kind != .@"struct") return null;
        var found: ?*const Field = null;
        for (f.fields) |*sf| {
            if (std.mem.eql(u8, sf.name, head)) {
                found = sf;
                break;
            }
        }
        const sf = found orelse return null;
        offset += sf.offset;
        f = sf;
    }
    return .{ .field = f, .offset = offset };
}

// ---------------------------------------------------------------------------- diagnostics

/// Readable error text. Fixed size, so reporting a failure never needs memory.
pub const Diag = struct {
    buf: [4096]u8 = undefined,
    len: usize = 0,

    pub fn message(d: *const Diag) []const u8 {
        return d.buf[0..d.len];
    }

    pub fn reset(d: *Diag) void {
        d.len = 0;
    }

    /// Appends. Only the first error of a run is kept.
    pub fn print(d: *Diag, comptime fmt: []const u8, args: anytype) void {
        if (d.len != 0) return;
        const s = std.mem.print(&d.buf, fmt, args) catch {
            d.len = d.buf.len;
            return;
        };
        d.len = s.len;
    }
};

/// A parsed `.zon` file.
pub const Doc = struct {
    name: []const u8,
    ast: *const Ast,
    zoir: *const Zoir,

    pub fn loc(doc: Doc, node: Zoir.Node.Index) Ast.Location {
        const an = node.getAstNode(doc.zoir);
        return doc.ast.tokenLocation(0, doc.ast.firstToken(an));
    }

    /// Location of the `.name` in front of a field value.
    pub fn nameLoc(doc: Doc, value: Zoir.Node.Index) Ast.Location {
        const first = doc.ast.firstToken(value.getAstNode(doc.zoir));
        return doc.ast.tokenLocation(0, if (first >= 2) first - 2 else first);
    }

    pub fn text(doc: Doc, value: Zoir.Node.Index) []const u8 {
        const an = value.getAstNode(doc.zoir);
        const last = doc.ast.lastToken(an);
        return doc.ast.source[doc.ast.tokenStart(doc.ast.firstToken(an)) .. doc.ast.tokenStart(last) + doc.ast.tokenSlice(last).len];
    }
};

pub const ReadError = error{ InvalidScene, OutOfMemory };

/// A reference to another entity, resolved after every entity of the file exists.
pub const Fixup = struct {
    dest: *Entity,
    /// The scene id (or prefab-local id) to point at, or `null_id` for an explicit `null`.
    id: u32,
    node: Zoir.Node.Index,

    /// Marks a field the file set to `null`. A prefab merge needs to see it, to drop the value an
    /// earlier layer pointed at.
    pub const null_id = std.math.maxInt(u32);
};

pub const ReadCtx = struct {
    arena: Allocator,
    doc: Doc,
    diag: *Diag,
    /// Where entity references go. Null where they make no sense (prefabs).
    fixups: ?*std.ArrayList(Fixup) = null,
    gpa: Allocator,
    /// A scene being reloaded: `.remove` of a component and `.removed_children` of a node the prefab no
    /// longer has are dropped instead of failing.
    stale_ok: bool = false,
    unknown_removes: *std.ArrayList(Zoir.Node.Index),

    pub fn fail(ctx: *ReadCtx, loc: Ast.Location, comptime fmt: []const u8, args: anytype) error{InvalidScene} {
        ctx.diag.print("{s}:{d}:{d}: error: " ++ fmt, .{ ctx.doc.name, loc.line + 1, loc.column + 1 } ++ args);
        return error.InvalidScene;
    }

    fn failAt(ctx: *ReadCtx, node: Zoir.Node.Index, comptime fmt: []const u8, args: anytype) error{InvalidScene} {
        return ctx.fail(ctx.doc.loc(node), fmt, args);
    }

    fn numberNode(ctx: *ReadCtx, T: type, node: Zoir.Node.Index) ReadError!T {
        switch (@typeInfo(T)) {
            .int => switch (node.get(ctx.doc.zoir)) {
                .int_literal => |lit| switch (lit) {
                    .small => |v| return std.math.cast(T, v) orelse ctx.failAt(node, "integer {d} does not fit {s}", .{ v, @typeName(T) }),
                    .big => |b| return b.toInt(T) catch ctx.failAt(node, "integer does not fit {s}", .{@typeName(T)}),
                },
                .char_literal => |c| return std.math.cast(T, c) orelse ctx.failAt(node, "value does not fit {s}", .{@typeName(T)}),
                else => return ctx.failAt(node, "expected an integer", .{}),
            },
            .float => switch (node.get(ctx.doc.zoir)) {
                .int_literal => |lit| switch (lit) {
                    .small => |v| return @floatFromInt(v),
                    .big => return ctx.failAt(node, "number is too large", .{}),
                },
                .float_literal => |f| return @floatCast(f),
                .pos_inf => return std.math.inf(T),
                .neg_inf => return -std.math.inf(T),
                .nan => return std.math.nan(T),
                else => return ctx.failAt(node, "expected a number", .{}),
            },
            else => comptime unreachable,
        }
    }
};

// ---------------------------------------------------------------------------- type rules

pub fn kindOf(T: type) Kind {
    if (T == m.Vec2) return .vec2;
    if (T == m3.Vec3) return .vec3;
    if (T == m3.Quat) return .quat;
    if (T == m.Color) return .color;
    if (T == m.Rect) return .rect;
    if (T == Entity) return .entity;
    if (@typeInfo(T) == .@"struct" and @hasDecl(T, "scene_dynamic")) return .dynamic;
    if (@typeInfo(T) == .@"struct" and @hasDecl(T, "scene_list")) return .list;
    return switch (@typeInfo(T)) {
        .bool => .bool,
        .int => .int,
        .float => .float,
        .@"enum" => .@"enum",
        .void => .void,
        .optional => .optional,
        .array => .array,
        .@"struct" => .@"struct",
        .@"union" => .@"union",
        .pointer => |p| blk: {
            if (p.size != .slice) @compileError("scene: type " ++ @typeName(T) ++ " cannot be saved");
            break :blk if (p.child == u8) .string else .slice;
        },
        else => @compileError("scene: type " ++ @typeName(T) ++ " cannot be saved"),
    };
}

/// True for a field the file does not hold: in `scene_skip`, or in `scene_runtime` (its twin is in the file).
pub fn isSkipped(T: type, comptime name: []const u8) bool {
    return comptime isOmitted(T, name) or isRuntime(T, name);
}

/// True for a field in `scene_skip`: neither the file nor the inspector knows it.
pub fn isOmitted(T: type, comptime name: []const u8) bool {
    @setEvalBranchQuota(1_000_000);
    if (!@hasDecl(T, "scene_skip")) return false;
    inline for (T.scene_skip) |s| if (comptime std.mem.eql(u8, s, name)) return true;
    return false;
}

pub fn isRuntime(T: type, comptime name: []const u8) bool {
    @setEvalBranchQuota(1_000_000);
    if (!@hasDecl(T, "scene_runtime")) return false;
    inline for (T.scene_runtime) |s| if (comptime std.mem.eql(u8, s, name)) return true;
    return false;
}

pub fn hasRuntime(T: type) bool {
    return comptime @typeInfo(T) == .@"struct" and @hasDecl(T, "scene_runtime") and T.scene_runtime.len > 0;
}

const angle_rounding: f32 = 10000;
const angle_slack: f32 = 1e-5;

fn degOf(r: f32) f32 {
    return @round(std.math.radiansToDegrees(r) * angle_rounding) / angle_rounding;
}

fn eulerDeg(q: m3.Quat) m3.Vec3 {
    const e = q.toEuler();
    return .{ .x = degOf(e.x), .y = degOf(e.y), .z = degOf(e.z) };
}

fn eulerQuat(d: m3.Vec3) m3.Quat {
    return m3.Quat.fromEuler(std.math.degreesToRadians(d.x), std.math.degreesToRadians(d.y), std.math.degreesToRadians(d.z));
}

fn quatNear(a: m3.Quat, b: m3.Quat) bool {
    const same = @max(@max(@abs(a.x - b.x), @abs(a.y - b.y)), @max(@abs(a.z - b.z), @abs(a.w - b.w)));
    const flipped = @max(@max(@abs(a.x + b.x), @abs(a.y + b.y)), @max(@abs(a.z + b.z), @abs(a.w + b.w)));
    return @min(same, flipped) <= angle_slack;
}

/// Makes the `_deg` twin of every `scene_runtime` field of `v` agree with the runtime field: a twin that
/// still describes it stays as it is, any other is derived from it (rounded to 1e-4 degrees).
pub fn toFile(T: type, v: *T) void {
    inline for (T.scene_runtime) |name| {
        const twin = name ++ "_deg";
        const R = @TypeOf(@field(v.*, name));
        const cur = &@field(v.*, name);
        const deg = &@field(v.*, twin);
        if (R == f32) {
            const want = std.math.degreesToRadians(deg.*);
            if (!(@abs(cur.* - want) <= angle_slack * @max(1, @abs(cur.*)))) deg.* = degOf(cur.*);
        } else if (R == m3.Vec3) {
            const want: m3.Vec3 = .{ .x = std.math.degreesToRadians(deg.x), .y = std.math.degreesToRadians(deg.y), .z = std.math.degreesToRadians(deg.z) };
            const tol = angle_slack * @max(1, @max(@abs(cur.x), @max(@abs(cur.y), @abs(cur.z))));
            if (!(@abs(cur.x - want.x) <= tol and @abs(cur.y - want.y) <= tol and @abs(cur.z - want.z) <= tol)) {
                deg.* = .{ .x = degOf(cur.x), .y = degOf(cur.y), .z = degOf(cur.z) };
            }
        } else {
            if (!quatNear(eulerQuat(deg.*), cur.*)) deg.* = eulerDeg(cur.*);
        }
    }
}

/// Sets every `scene_runtime` field of `v` from its `_deg` twin.
pub fn fromFile(T: type, v: *T) void {
    inline for (T.scene_runtime) |name| {
        const deg = @field(v.*, name ++ "_deg");
        const R = @TypeOf(@field(v.*, name));
        if (R == f32) {
            @field(v.*, name) = std.math.degreesToRadians(deg);
        } else if (R == m3.Vec3) {
            @field(v.*, name) = .{ .x = std.math.degreesToRadians(deg.x), .y = std.math.degreesToRadians(deg.y), .z = std.math.degreesToRadians(deg.z) };
        } else {
            @field(v.*, name) = eulerQuat(deg);
        }
    }
}

fn variantName(comptime fname: []const u8, Ft: type) []const u8 {
    return if (Ft == m3.Quat) fname ++ "_deg" else fname;
}

fn hasDefault(T: type, comptime i: usize) bool {
    const info = @typeInfo(T).@"struct";
    return info.field_attrs[i].defaultValue(info.field_types[i]) != null;
}

/// Compile error unless `T` can be read and written. `path` names the field for the message.
pub fn validate(T: type, comptime path: []const u8) void {
    comptime {
        @setEvalBranchQuota(100_000);
        if (T == m.Vec2 or T == m3.Vec3 or T == m3.Quat or T == m.Color or T == m.Rect or T == Entity) return;
        if (kindOf(T) == .dynamic) {
            if ((T.scene_dynamic.keep == null) != (T.scene_dynamic.kept == null)) @compileError("scene: " ++ @typeName(T) ++ ".scene_dynamic sets one of `keep` and `kept`; it needs both or neither");
            return;
        }
        if (kindOf(T) == .list) return validate(@FieldType(T, "buf"), path);
        switch (@typeInfo(T)) {
            .bool, .int, .float, .void => {},
            .@"enum" => {},
            .optional => |o| validate(o.child, path),
            .array => |a| validate(a.child, path ++ "[]"),
            .pointer => |p| {
                if (p.size != .slice or !p.attrs.@"const") {
                    @compileError("scene: " ++ path ++ " has type " ++ @typeName(T) ++ ", which cannot be saved. Add it to `scene_skip` or use a `[]const` slice");
                }
                if (p.child != u8) validate(p.child, path ++ "[]");
            },
            .@"struct" => |s| {
                if (s.is_tuple) @compileError("scene: " ++ path ++ " is a tuple type, which cannot be saved");
                for (s.field_names, s.field_types, s.field_attrs) |name, ft, attrs| {
                    if (attrs.@"comptime" or isSkipped(T, name)) continue;
                    if (ft == m3.Quat) @compileError("scene: " ++ path ++ "." ++ name ++ " is a Quat; files hold angles in degrees. List it in `scene_runtime` and add `" ++ name ++ "_deg: Vec3`");
                    validate(ft, path ++ "." ++ name);
                }
                if (@hasDecl(T, "scene_runtime")) {
                    for (T.scene_runtime) |rn| {
                        var found = false;
                        for (s.field_names, s.field_types) |name, ft| {
                            if (!std.mem.eql(u8, name, rn)) continue;
                            found = true;
                            if (ft != f32 and ft != m3.Vec3 and ft != m3.Quat) @compileError("scene: " ++ @typeName(T) ++ "." ++ rn ++ " is in `scene_runtime` and must be an f32, a Vec3 or a Quat");
                            var twin = false;
                            for (s.field_names, s.field_types) |tn, tt| {
                                if (!std.mem.eql(u8, tn, rn ++ "_deg")) continue;
                                twin = true;
                                const Expected = if (ft == f32) f32 else m3.Vec3;
                                if (tt != Expected) @compileError("scene: " ++ @typeName(T) ++ "." ++ tn ++ " must be " ++ (if (ft == f32) "an f32" else "a Vec3") ++ " of degrees");
                                if (isSkipped(T, tn)) @compileError("scene: " ++ @typeName(T) ++ "." ++ tn ++ " is the file's twin of " ++ rn ++ " and cannot be skipped");
                            }
                            if (!twin) @compileError("scene: " ++ @typeName(T) ++ "." ++ rn ++ " is in `scene_runtime` and needs a field `" ++ rn ++ "_deg` for the file");
                        }
                        if (!found) @compileError("scene: " ++ @typeName(T) ++ ".scene_runtime names a field that does not exist: " ++ rn);
                    }
                }
                if (@hasDecl(T, "scene_skip")) {
                    for (T.scene_skip) |sk| {
                        var found = false;
                        for (s.field_names) |name| {
                            if (std.mem.eql(u8, name, sk)) found = true;
                        }
                        if (!found) @compileError("scene: " ++ @typeName(T) ++ ".scene_skip names a field that does not exist: " ++ sk);
                    }
                }
            },
            .@"union" => |u| {
                if (u.tag_type == null) @compileError("scene: " ++ path ++ " is an untagged union, which cannot be saved");
                for (u.field_names, u.field_types) |name, ft| validate(ft, path ++ "." ++ name);
            },
            else => @compileError("scene: " ++ path ++ " has type " ++ @typeName(T) ++ ", which cannot be saved. Add it to `scene_skip` or change its type"),
        }
    }
}

/// The components that come with `T`: its `scene_derives`, what those derive, and so on, each once and
/// without `T`. The scene loader, `World.spawn` and `World.add` all add this set.
// zlinter-disable-next-line function_naming - it returns a list of component types, not a type
pub fn derivesOf(T: type) []const type {
    comptime {
        switch (@typeInfo(T)) {
            .@"struct", .@"union", .@"enum", .@"opaque" => {},
            else => return &.{},
        }
        var Found: []const type = &.{};
        var Todo: []const type = &.{T};
        while (Todo.len > 0) {
            const cur = Todo[0];
            Todo = Todo[1..];
            if (!@hasDecl(cur, "scene_derives")) continue;
            next: for (cur.scene_derives) |D| {
                if (D == T) continue;
                for (Found) |X| if (X == D) continue :next;
                Found = Found ++ .{D};
                Todo = Todo ++ .{D};
            }
        }
        const Fin = Found;
        return Fin;
    }
}

/// A value with every byte zero, for memory that is about to be filled. (`std.mem.zeroes` refuses
/// unions.)
pub fn zeroed(T: type) T {
    var v: T = undefined;
    @memset(std.mem.asBytes(&v), 0);
    return v;
}

/// Assigns the declared defaults of every field that has one. Fields without a default are left as
/// they are (zero in freshly spawned memory).
pub fn applyDefaults(T: type, out: *T) void {
    @setEvalBranchQuota(1_000_000);
    const info = @typeInfo(T).@"struct";
    inline for (info.field_names, info.field_types, info.field_attrs) |name, ft, attrs| {
        if (comptime attrs.@"comptime") continue;
        if (comptime attrs.defaultValue(ft)) |d| @field(out, name) = d;
    }
}

/// True when every field has a default, so `T{}` is a complete value.
pub fn allDefaults(T: type) bool {
    @setEvalBranchQuota(1_000_000);
    const info = @typeInfo(T).@"struct";
    inline for (info.field_types, info.field_attrs) |ft, attrs| {
        if (attrs.@"comptime") continue;
        if (attrs.defaultValue(ft) == null) return false;
    }
    return true;
}

// ---------------------------------------------------------------------------- reading

fn arrayItems(ctx: *ReadCtx, node: Zoir.Node.Index, what: []const u8) ReadError!Zoir.Node.Index.Range {
    return switch (node.get(ctx.doc.zoir)) {
        .array_literal => |r| r,
        .empty_literal => .{ .start = node, .len = 0 },
        else => ctx.failAt(node, "expected a list for {s}", .{what}),
    };
}

fn hexNibble(c: u8) ?u32 {
    return switch (c) {
        '0'...'9' => c - '0',
        'a'...'f' => c - 'a' + 10,
        'A'...'F' => c - 'A' + 10,
        else => null,
    };
}

pub const ReadInto = enum { fresh, existing };

/// Reads `node` into `out`. With `.into = .fresh` the memory behind `out` holds no value yet: defaults
/// are assigned and every field without one must be given. With `.existing`, `out` already holds a
/// complete value (a default or a prefab's) and only the fields named in the file change.
pub fn readValue(T: type, o: struct { ctx: *ReadCtx, node: Zoir.Node.Index, out: *T, into: ReadInto }) ReadError!void {
    switch (comptime kindOf(T)) {
        .bool => o.out.* = switch (o.node.get(o.ctx.doc.zoir)) {
            .true => true,
            .false => false,
            else => return o.ctx.failAt(o.node, "expected true or false", .{}),
        },
        .int, .float => o.out.* = try (o.ctx).numberNode(T, o.node),
        .@"enum" => {
            const name = switch (o.node.get(o.ctx.doc.zoir)) {
                .enum_literal => |s| s.get(o.ctx.doc.zoir),
                else => return o.ctx.failAt(o.node, "expected an enum value like .{s}", .{@typeInfo(T).@"enum".field_names[0]}),
            };
            o.out.* = std.meta.stringToEnum(T, name) orelse
                return o.ctx.failAt(o.node, "unknown value .{s} for {s} (expected one of: " ++ enumList(T) ++ ")", .{ name, shortTypeName(T) });
        },
        .void => {},
        .vec2 => switch (o.node.get(o.ctx.doc.zoir)) {
            .array_literal => |r| {
                if (r.len != 2) return o.ctx.failAt(o.node, "a Vec2 needs 2 numbers, found {d}", .{r.len});
                o.out.x = try (o.ctx).numberNode(f32, r.at(0));
                o.out.y = try (o.ctx).numberNode(f32, r.at(1));
            },
            else => try readStruct(T, o.ctx, o.node, o.out, o.into),
        },
        .vec3 => switch (o.node.get(o.ctx.doc.zoir)) {
            .array_literal => |r| {
                if (r.len != 3) return o.ctx.failAt(o.node, "a Vec3 needs 3 numbers, found {d}", .{r.len});
                o.out.x = try (o.ctx).numberNode(f32, r.at(0));
                o.out.y = try (o.ctx).numberNode(f32, r.at(1));
                o.out.z = try (o.ctx).numberNode(f32, r.at(2));
            },
            else => try readStruct(T, o.ctx, o.node, o.out, o.into),
        },
        .quat => switch (o.node.get(o.ctx.doc.zoir)) {
            .array_literal => |r| {
                if (r.len != 3) return o.ctx.failAt(o.node, "a rotation is 3 angles in degrees (pitch, yaw, roll), found {d} numbers", .{r.len});
                o.out.* = eulerQuat(.{
                    .x = try (o.ctx).numberNode(f32, r.at(0)),
                    .y = try (o.ctx).numberNode(f32, r.at(1)),
                    .z = try (o.ctx).numberNode(f32, r.at(2)),
                });
            },
            else => return o.ctx.failAt(o.node, "a rotation is .{{ pitch, yaw, roll }} in degrees", .{}),
        },
        .rect => switch (o.node.get(o.ctx.doc.zoir)) {
            .array_literal => |r| {
                if (r.len != 4) return o.ctx.failAt(o.node, "a Rect needs 4 numbers (x, y, w, h), found {d}", .{r.len});
                o.out.pos.x = try (o.ctx).numberNode(f32, r.at(0));
                o.out.pos.y = try (o.ctx).numberNode(f32, r.at(1));
                o.out.size.x = try (o.ctx).numberNode(f32, r.at(2));
                o.out.size.y = try (o.ctx).numberNode(f32, r.at(3));
            },
            else => try readStruct(T, o.ctx, o.node, o.out, o.into),
        },
        .color => switch (o.node.get(o.ctx.doc.zoir)) {
            .string_literal => |s| {
                if (s.len != 6 and s.len != 8) return o.ctx.failAt(o.node, "a colour string is 6 or 8 hex digits, found \"{s}\"", .{s});
                var v: u32 = 0;
                for (s) |c| v = (v << 4) | (hexNibble(c) orelse return o.ctx.failAt(o.node, "\"{s}\" is not a hex colour", .{s}));
                const a: f32 = if (s.len == 8) @as(f32, @floatFromInt(v & 0xff)) / 255.0 else 1.0;
                const rgb = if (s.len == 8) v >> 8 else v;
                o.out.* = .{
                    .r = @as(f32, @floatFromInt((rgb >> 16) & 0xff)) / 255.0,
                    .g = @as(f32, @floatFromInt((rgb >> 8) & 0xff)) / 255.0,
                    .b = @as(f32, @floatFromInt(rgb & 0xff)) / 255.0,
                    .a = a,
                };
            },
            .array_literal => |r| {
                if (r.len != 3 and r.len != 4) return o.ctx.failAt(o.node, "a Color needs 3 or 4 numbers, found {d}", .{r.len});
                o.out.r = try (o.ctx).numberNode(f32, r.at(0));
                o.out.g = try (o.ctx).numberNode(f32, r.at(1));
                o.out.b = try (o.ctx).numberNode(f32, r.at(2));
                o.out.a = if (r.len == 4) try (o.ctx).numberNode(f32, r.at(3)) else 1.0;
            },
            else => try readStruct(T, o.ctx, o.node, o.out, o.into),
        },
        .entity => switch (o.node.get(o.ctx.doc.zoir)) {
            .null => {
                o.out.* = Entity.null_entity;
                if (o.ctx.fixups) |fx| try fx.append(o.ctx.gpa, .{ .dest = o.out, .id = Fixup.null_id, .node = o.node });
            },
            .int_literal => {
                const fx = o.ctx.fixups orelse return o.ctx.failAt(o.node, "an entity reference is not allowed here", .{});
                const id = try (o.ctx).numberNode(u32, o.node);
                o.out.* = Entity.null_entity;
                try fx.append(o.ctx.gpa, .{ .dest = o.out, .id = id, .node = o.node });
            },
            else => return o.ctx.failAt(o.node, "expected an entity id or null", .{}),
        },
        .string => switch (o.node.get(o.ctx.doc.zoir)) {
            .string_literal => |s| o.out.* = try o.ctx.arena.dupe(u8, s),
            else => return o.ctx.failAt(o.node, "expected a string", .{}),
        },
        .array => {
            const info = @typeInfo(T).array;
            const r = try arrayItems(o.ctx, o.node, "an array");
            if (r.len != info.len) return o.ctx.failAt(o.node, "expected {d} items, found {d}", .{ info.len, r.len });
            for (o.out, 0..) |*item, i| try readValue(info.child, .{ .ctx = o.ctx, .node = r.at(@intCast(i)), .out = item, .into = o.into });
        },
        .slice => {
            const Child = @typeInfo(T).pointer.child;
            const r = try arrayItems(o.ctx, o.node, "a list");
            const items = try o.ctx.arena.alloc(Child, r.len);
            for (items, 0..) |*item, i| {
                if (comptime kindOf(Child) == .@"struct") item.* = zeroed(Child);
                try readValue(Child, .{ .ctx = o.ctx, .node = r.at(@intCast(i)), .out = item, .into = .fresh });
            }
            o.out.* = items;
        },
        .list => {
            const Child = @typeInfo(@FieldType(T, "buf")).array.child;
            const r = try arrayItems(o.ctx, o.node, "a list");
            if (r.len > T.scene_list) return o.ctx.failAt(o.node, "expected at most {d} items, found {d}", .{ T.scene_list, r.len });
            o.out.* = .{};
            for (o.out.buf[0..r.len], 0..) |*item, i| {
                if (comptime kindOf(Child) == .@"struct") item.* = zeroed(Child);
                try readValue(Child, .{ .ctx = o.ctx, .node = r.at(@intCast(i)), .out = item, .into = .fresh });
            }
            o.out.len = r.len;
        },
        .optional => {
            const Child = @typeInfo(T).optional.child;
            switch (o.node.get(o.ctx.doc.zoir)) {
                .null => o.out.* = null,
                else => {
                    const was_null = o.out.* == null;
                    if (was_null) {
                        o.out.* = @as(Child, undefined);
                        if (comptime kindOf(Child) == .@"struct") o.out.* = zeroed(Child);
                    }
                    try readValue(Child, .{ .ctx = o.ctx, .node = o.node, .out = &o.out.*.?, .into = if (was_null) .fresh else o.into });
                },
            }
        },
        .@"struct" => try readStruct(T, o.ctx, o.node, o.out, o.into),
        .@"union" => try readUnion(T, o.ctx, o.node, o.out),
        .dynamic => try readDynamic(&T.scene_dynamic, o.ctx, o.node, std.mem.asBytes(o.out)),
    }
}

fn readDynamic(ops: *const DynamicOps, ctx: *ReadCtx, node: Zoir.Node.Index, bytes: []u8) ReadError!void {
    switch (node.get(ctx.doc.zoir)) {
        .null => ops.set(bytes, null, &.{}),
        .struct_literal => |s| {
            if (s.names.len != 1) return ctx.failAt(node, "write one {s} as .{{ .Name = .{{ ... }} }}", .{ops.what});
            const name = s.names[0].get(ctx.doc.zoir);
            const i = ops.find(name) orelse {
                if (ops.keep) |keep| {
                    const kept = try ctx.arena.create(DynamicOps.Kept);
                    kept.* = .{ .name = try ctx.arena.dupe(u8, name), .text = try ctx.arena.dupe(u8, ctx.doc.text(s.vals.at(0))) };
                    return keep(bytes, kept);
                }
                var list: [512]u8 = undefined;
                var n: usize = 0;
                for (0..ops.count()) |k| {
                    const piece = std.mem.print(list[n..], "{s}.{s}", .{ if (k > 0) ", " else "", ops.name(k) }) catch break;
                    n += piece.len;
                }
                return ctx.fail(ctx.doc.nameLoc(s.vals.at(0)), "no {s} .{s} (known: {s}); {s}", .{ ops.what, name, if (n == 0) "none" else list[0..n], ops.missing });
            };
            const f = ops.field(i);
            const mem = (ctx.arena.rawAlloc(f.size, ops.alignment(i), @returnAddress()) orelse return error.OutOfMemory)[0..f.size];
            ops.initDefault(i, mem);
            try ops.read(i, ctx, s.vals.at(0), mem);
            ops.set(bytes, i, mem);
        },
        else => return ctx.failAt(node, "expected .{{ .Name = .{{ ... }} }} or null for a {s}", .{ops.what}),
    }
}

fn readStruct(T: type, ctx: *ReadCtx, node: Zoir.Node.Index, out: *T, into: ReadInto) ReadError!void {
    @setEvalBranchQuota(1_000_000);
    const info = @typeInfo(T).@"struct";
    const names: []const Zoir.NullTerminatedString, const vals: Zoir.Node.Index.Range = switch (node.get(ctx.doc.zoir)) {
        .struct_literal => |s| .{ s.names, s.vals },
        .empty_literal => .{ &.{}, .{ .start = node, .len = 0 } },
        else => return ctx.failAt(node, "expected .{{ ... }} with the fields of {s}", .{shortTypeName(T)}),
    };
    if (into == .fresh) applyDefaults(T, out);
    if (comptime hasRuntime(T)) {
        if (into == .existing) toFile(T, out);
    }
    var seen: [info.field_names.len]bool = @splat(false);
    for (names, 0..) |nm, i| {
        const name = nm.get(ctx.doc.zoir);
        const val = vals.at(@intCast(i));
        var matched = false;
        inline for (info.field_names, info.field_types, info.field_attrs, 0..) |fname, ft, attrs, fi| {
            if (comptime (!attrs.@"comptime" and !isSkipped(T, fname))) {
                if (std.mem.eql(u8, fname, name)) {
                    matched = true;
                    seen[fi] = true;
                    try readValue(ft, .{ .ctx = ctx, .node = val, .out = &@field(out, fname), .into = if (into == .fresh and attrs.defaultValue(ft) == null) .fresh else .existing });
                }
            }
        }
        if (!matched) {
            inline for (info.field_names) |fname| {
                if (comptime std.mem.endsWith(u8, fname, "_deg") and !isSkipped(T, fname)) {
                    if (std.mem.eql(u8, fname[0 .. fname.len - 4], name)) {
                        return ctx.fail(ctx.doc.nameLoc(val), "unknown field .{s} of {s}: angles are written in degrees, as ." ++ fname ++ (if (@FieldType(T, fname) == m3.Vec3) " = .{{ pitch, yaw, roll }}" else " = <degrees>"), .{ name, shortTypeName(T) });
                    }
                }
            }
            return ctx.fail(ctx.doc.nameLoc(val), "unknown field .{s} of {s} (fields: " ++ fieldList(T) ++ ")", .{ name, shortTypeName(T) });
        }
    }
    if (into == .fresh) {
        inline for (info.field_names, info.field_types, info.field_attrs, 0..) |fname, ft, attrs, fi| {
            if (comptime (!attrs.@"comptime" and !isSkipped(T, fname) and attrs.defaultValue(ft) == null)) {
                if (!seen[fi]) return ctx.failAt(node, "missing field .{s} of {s}", .{ fname, shortTypeName(T) });
            }
        }
    }
    if (comptime hasRuntime(T)) fromFile(T, out);
}

fn readUnion(T: type, ctx: *ReadCtx, node: Zoir.Node.Index, out: *T) ReadError!void {
    const info = @typeInfo(T).@"union";
    switch (node.get(ctx.doc.zoir)) {
        .enum_literal => |s| {
            const name = s.get(ctx.doc.zoir);
            inline for (info.field_names, info.field_types) |fname, ft| {
                if (std.mem.eql(u8, comptime variantName(fname, ft), name)) {
                    if (ft != void) return ctx.failAt(node, ".{s} of {s} carries a value: write .{{ .{s} = ... }}", .{ name, shortTypeName(T), name });
                    out.* = @unionInit(T, fname, {});
                    return;
                }
            }
            return ctx.failAt(node, "unknown variant .{s} of {s} (expected one of: " ++ unionList(T) ++ ")", .{ name, shortTypeName(T) });
        },
        .struct_literal => |s| {
            if (s.names.len != 1) return ctx.failAt(node, "a {s} value has exactly one variant", .{shortTypeName(T)});
            const name = s.names[0].get(ctx.doc.zoir);
            inline for (info.field_names, info.field_types) |fname, ft| {
                if (std.mem.eql(u8, comptime variantName(fname, ft), name)) {
                    out.* = @unionInit(T, fname, zeroed(ft));
                    try readValue(ft, .{ .ctx = ctx, .node = s.vals.at(0), .out = &@field(out.*, fname), .into = .fresh });
                    return;
                }
            }
            return ctx.fail(ctx.doc.nameLoc(s.vals.at(0)), "unknown variant .{s} of {s} (expected one of: " ++ unionList(T) ++ ")", .{ name, shortTypeName(T) });
        },
        else => return ctx.failAt(node, "expected a variant of {s}", .{shortTypeName(T)}),
    }
}

fn enumList(T: type) []const u8 {
    comptime {
        var s: []const u8 = "";
        for (@typeInfo(T).@"enum".field_names, 0..) |n, i| s = s ++ (if (i > 0) ", " else "") ++ "." ++ n;
        return s;
    }
}

fn unionList(T: type) []const u8 {
    comptime {
        var s: []const u8 = "";
        for (@typeInfo(T).@"union".field_names, @typeInfo(T).@"union".field_types, 0..) |n, ft, i| s = s ++ (if (i > 0) ", " else "") ++ "." ++ variantName(n, ft);
        return s;
    }
}

fn fieldList(T: type) []const u8 {
    comptime {
        var s: []const u8 = "";
        var first = true;
        for (@typeInfo(T).@"struct".field_names, @typeInfo(T).@"struct".field_attrs) |n, attrs| {
            if (attrs.@"comptime" or isSkipped(T, n)) continue;
            s = s ++ (if (first) "" else ", ") ++ "." ++ n;
            first = false;
        }
        return s;
    }
}

/// `components.Enemy` -> `Enemy`, `Collider2D(game.Layer)` -> `Collider2D`.
pub fn shortTypeName(T: type) []const u8 {
    return comptime shortName(@typeName(T));
}

fn shortName(comptime full: []const u8) []const u8 {
    const end = std.mem.findScalar(u8, full, '(') orelse full.len;
    const head = full[0..end];
    const dot = std.mem.findScalarLast(u8, head, '.') orelse return head;
    return head[dot + 1 ..];
}

// ---------------------------------------------------------------------------- comparing

/// Deep equality over the fields that are saved.
pub fn eql(T: type, a: *const T, b: *const T) bool {
    if (comptime hasRuntime(T)) {
        var x = a.*;
        var y = b.*;
        toFile(T, &x);
        toFile(T, &y);
        return eqlFields(T, &x, &y);
    }
    return eqlFields(T, a, b);
}

fn eqlFields(T: type, a: *const T, b: *const T) bool {
    @setEvalBranchQuota(1_000_000);
    switch (comptime kindOf(T)) {
        .bool, .int, .@"enum" => return a.* == b.*,
        .void => return true,
        .float => return a.* == b.* or (std.math.isNan(a.*) and std.math.isNan(b.*)),
        .vec2, .vec3, .quat, .rect, .color => {
            inline for (@typeInfo(T).@"struct".field_names) |n| {
                if (!eql(@FieldType(T, n), &@field(a, n), &@field(b, n))) return false;
            }
            return true;
        },
        .entity => return a.toBits() == b.toBits(),
        .string => return std.mem.eql(u8, a.*, b.*),
        .array => {
            for (a, b) |*x, *y| if (!eql(@typeInfo(T).array.child, x, y)) return false;
            return true;
        },
        .slice => {
            if (a.len != b.len) return false;
            for (a.*, b.*) |*x, *y| if (!eql(@typeInfo(T).pointer.child, x, y)) return false;
            return true;
        },
        .list => {
            if (a.len != b.len) return false;
            for (a.slice(), b.slice()) |*x, *y| if (!eql(@typeInfo(@FieldType(T, "buf")).array.child, x, y)) return false;
            return true;
        },
        .optional => {
            const Child = @typeInfo(T).optional.child;
            if (a.* == null or b.* == null) return a.* == null and b.* == null;
            return eql(Child, &a.*.?, &b.*.?);
        },
        .@"struct" => {
            const info = @typeInfo(T).@"struct";
            inline for (info.field_names, info.field_types, info.field_attrs) |n, ft, attrs| {
                if (comptime attrs.@"comptime" or isSkipped(T, n)) continue;
                if (!eql(ft, &@field(a, n), &@field(b, n))) return false;
            }
            return true;
        },
        .dynamic => {
            const ops = &T.scene_dynamic;
            const ia = ops.index(std.mem.asBytes(a));
            const ib = ops.index(std.mem.asBytes(b));
            if (ia != ib) return false;
            const i = ia orelse {
                const kept = ops.kept orelse return true;
                const ka = kept(std.mem.asBytes(a)) orelse return kept(std.mem.asBytes(b)) == null;
                const kb = kept(std.mem.asBytes(b)) orelse return false;
                return std.mem.eql(u8, ka.name, kb.name) and std.mem.eql(u8, ka.text, kb.text);
            };
            return ops.eql(i, ops.payload(std.mem.asBytes(a)), ops.payload(std.mem.asBytes(b)));
        },
        .@"union" => {
            const info = @typeInfo(T).@"union";
            // zlinter-disable-next-line declaration_naming - zlinter cannot resolve a type that comes from a generic call or an alias, so it reads the TitleCase type name as a constant
            const Tag = info.tag_type.?;
            if (@as(Tag, a.*) != @as(Tag, b.*)) return false;
            inline for (info.field_names, info.field_types) |n, ft| {
                if (std.mem.eql(u8, n, @tagName(a.*))) return eql(ft, &@field(a, n), &@field(b, n));
            }
            return true;
        },
    }
}

/// Compares the field at `path` (dotted struct field names, "" for the whole value) of two values.
/// Only struct fields are addressed: arrays, slices, optionals, unions, `Vec2`, `Vec3`, `Quat`, `Color` and `Rect`
/// are compared whole, so a path that goes into one compares that whole value. Null for a name that
/// is not a field.
pub fn eqlPath(T: type, a: *const T, b: *const T, path: []const u8) ?bool {
    if (comptime hasRuntime(T)) {
        var x = a.*;
        var y = b.*;
        toFile(T, &x);
        toFile(T, &y);
        return eqlPathFields(T, &x, &y, path);
    }
    return eqlPathFields(T, a, b, path);
}

fn eqlPathFields(T: type, a: *const T, b: *const T, path: []const u8) ?bool {
    @setEvalBranchQuota(1_000_000);
    if (path.len == 0 or comptime kindOf(T) != .@"struct") return eql(T, a, b);
    const dot = std.mem.findScalar(u8, path, '.') orelse path.len;
    const head = path[0..dot];
    const rest = if (dot < path.len) path[dot + 1 ..] else "";
    const info = @typeInfo(T).@"struct";
    inline for (info.field_names, info.field_types, info.field_attrs) |n, ft, attrs| {
        if (comptime !attrs.@"comptime" and !isSkipped(T, n)) {
            if (std.mem.eql(u8, n, head)) return eqlPath(ft, &@field(a, n), &@field(b, n), rest);
        }
    }
    return null;
}

// ---------------------------------------------------------------------------- writing

pub const WriteError = error{ WriteFailed, UnsavedReference, OutOfMemory };

/// What the writer needs to turn an entity handle into a scene id.
pub const EntityNames = struct {
    ctx: *anyopaque,
    /// Null for the null entity; `error.UnsavedReference` when the entity has no scene id.
    idOf: *const fn (ctx: *anyopaque, e: Entity) error{UnsavedReference}!?u32,
};

fn writeFloat(w: *Writer, v: anytype) Writer.Error!void {
    if (std.math.isNan(v)) return w.writeAll("nan");
    if (std.math.isInf(v)) return w.writeAll(if (v < 0) "-inf" else "inf");
    if (v == 0 and std.math.signbit(v)) return w.writeAll("-0.0");
    try w.print("{d}", .{v});
}

/// The hex form of `c` when every channel is a multiple of 1/255 (what `Color.hex` makes).
fn colorHex(c: m.Color, buf: *[8]u8) ?[]const u8 {
    const chans = [4]f32{ c.r, c.g, c.b, c.a };
    for (chans, 0..) |ch, i| {
        const r = @round(ch * 255.0);
        if (!(r >= 0 and r <= 255) or r / 255.0 != ch) return null;
        const n: usize = @intFromFloat(r);
        buf[i * 2] = "0123456789abcdef"[n >> 4];
        buf[i * 2 + 1] = "0123456789abcdef"[n & 15];
    }
    return buf[0..if (c.a == 1.0) 6 else 8];
}

/// Writes `v` as a ZON expression (the whole value, no comparison with a base).
pub fn writeValue(T: type, w: *Writer, names: EntityNames, v: *const T) WriteError!void {
    switch (comptime kindOf(T)) {
        .bool => try w.writeAll(if (v.*) "true" else "false"),
        .int => try w.print("{d}", .{v.*}),
        .float => try writeFloat(w, v.*),
        .@"enum" => try w.print(".{f}", .{std.zig.fmtId(@tagName(v.*))}),
        .void => try w.writeAll("{}"),
        .vec2 => {
            try w.writeAll(".{ ");
            try writeFloat(w, v.x);
            try w.writeAll(", ");
            try writeFloat(w, v.y);
            try w.writeAll(" }");
        },
        .vec3 => {
            try w.writeAll(".{ ");
            try writeFloat(w, v.x);
            try w.writeAll(", ");
            try writeFloat(w, v.y);
            try w.writeAll(", ");
            try writeFloat(w, v.z);
            try w.writeAll(" }");
        },
        .quat => {
            const d = eulerDeg(v.*);
            try w.writeAll(".{ ");
            try writeFloat(w, d.x);
            try w.writeAll(", ");
            try writeFloat(w, d.y);
            try w.writeAll(", ");
            try writeFloat(w, d.z);
            try w.writeAll(" }");
        },
        .rect => {
            try w.writeAll(".{ ");
            try writeFloat(w, v.pos.x);
            try w.writeAll(", ");
            try writeFloat(w, v.pos.y);
            try w.writeAll(", ");
            try writeFloat(w, v.size.x);
            try w.writeAll(", ");
            try writeFloat(w, v.size.y);
            try w.writeAll(" }");
        },
        .color => {
            var buf: [8]u8 = undefined;
            if (colorHex(v.*, &buf)) |hex| return w.print("\"{s}\"", .{hex});
            const chans = [4]f32{ v.r, v.g, v.b, v.a };
            try w.writeAll(".{ ");
            for (chans[0..if (v.a == 1.0) 3 else 4], 0..) |ch, i| {
                if (i > 0) try w.writeAll(", ");
                try writeFloat(w, ch);
            }
            try w.writeAll(" }");
        },
        .entity => {
            if (try names.idOf(names.ctx, v.*)) |id| try w.print("{d}", .{id}) else try w.writeAll("null");
        },
        .string => try w.print("\"{f}\"", .{std.zig.fmtString(v.*)}),
        .array => {
            const Child = @typeInfo(T).array.child;
            if (v.len == 0) return w.writeAll(".{}");
            try w.writeAll(".{ ");
            for (v, 0..) |*item, i| {
                if (i > 0) try w.writeAll(", ");
                try writeValue(Child, w, names, item);
            }
            try w.writeAll(" }");
        },
        .slice => {
            const Child = @typeInfo(T).pointer.child;
            if (v.len == 0) return w.writeAll(".{}");
            try w.writeAll(".{ ");
            for (v.*, 0..) |*item, i| {
                if (i > 0) try w.writeAll(", ");
                try writeValue(Child, w, names, item);
            }
            try w.writeAll(" }");
        },
        .list => {
            const Child = @typeInfo(@FieldType(T, "buf")).array.child;
            if (v.len == 0) return w.writeAll(".{}");
            try w.writeAll(".{ ");
            for (v.slice(), 0..) |*item, i| {
                if (i > 0) try w.writeAll(", ");
                try writeValue(Child, w, names, item);
            }
            try w.writeAll(" }");
        },
        .optional => if (v.*) |*p| try writeValue(@typeInfo(T).optional.child, w, names, p) else try w.writeAll("null"),
        .dynamic => {
            const ops = &T.scene_dynamic;
            const i = ops.index(std.mem.asBytes(v)) orelse {
                const kept = if (ops.kept) |get| get(std.mem.asBytes(v)) else null;
                const k = kept orelse return w.writeAll("null");
                return w.print(".{{ .{f} = {s} }}", .{ std.zig.fmtId(k.name), k.text });
            };
            try w.print(".{{ .{f} = ", .{std.zig.fmtId(ops.name(i))});
            try ops.write(i, w, names, ops.payload(std.mem.asBytes(v)));
            try w.writeAll(" }");
        },
        .@"struct" => try writeStruct(T, .{ .w = w, .names = names, .v = v, .base = null, .meaningful = true }),
        .@"union" => {
            const info = @typeInfo(T).@"union";
            inline for (info.field_names, info.field_types) |n, ft| {
                if (std.mem.eql(u8, n, @tagName(v.*))) {
                    if (ft == void) {
                        try w.print(".{f}", .{std.zig.fmtId(n)});
                    } else {
                        try w.print(".{{ .{f} = ", .{std.zig.fmtId(comptime variantName(n, ft))});
                        try writeValue(ft, w, names, &@field(v.*, n));
                        try w.writeAll(" }");
                    }
                }
            }
        },
    }
}

/// A struct as `.{ .a = 1, .b = 2 }` with only the fields that differ from `base`. With a null
/// `base` every field is written. A field with no default is written unless `meaningful` says `base`
/// is a complete value (a prefab's, or a default the parent field carries).
pub fn writeStruct(T: type, o: struct { w: *Writer, names: EntityNames, v: *const T, base: ?*const T, meaningful: bool }) WriteError!void {
    if (comptime hasRuntime(T)) {
        var x = o.v.*;
        toFile(T, &x);
        var y: T = undefined;
        if (o.base) |b| {
            y = b.*;
            toFile(T, &y);
        }
        return writeFields(T, o.w, o.names, &x, if (o.base != null) &y else null, o.meaningful);
    }
    return writeFields(T, o.w, o.names, o.v, o.base, o.meaningful);
}

// zlinter-disable-next-line max_positional_args - the type parameter cannot move into an options struct
fn writeFields(T: type, w: *Writer, names: EntityNames, v: *const T, base: ?*const T, meaningful: bool) WriteError!void {
    @setEvalBranchQuota(1_000_000);
    const info = @typeInfo(T).@"struct";
    try w.writeAll(".{");
    var first = true;
    inline for (info.field_names, info.field_types, info.field_attrs) |n, ft, attrs| {
        if (comptime attrs.@"comptime" or isSkipped(T, n)) continue;
        const has_def = comptime attrs.defaultValue(ft) != null;
        const field_meaningful = meaningful or has_def;
        const fv = &@field(v.*, n);
        if (base) |b| {
            const same = field_meaningful and eql(ft, fv, &@field(b.*, n));
            if (!same) {
                try w.writeAll(if (first) " " else ", ");
                first = false;
                try w.print(".{f} = ", .{std.zig.fmtId(n)});
                if (comptime kindOf(ft) == .@"struct") {
                    if (field_meaningful) {
                        try writeStruct(ft, .{ .w = w, .names = names, .v = fv, .base = &@field(b.*, n), .meaningful = true });
                    } else {
                        var d: ft = zeroed(ft);
                        applyDefaults(ft, &d);
                        try writeStruct(ft, .{ .w = w, .names = names, .v = fv, .base = &d, .meaningful = false });
                    }
                } else {
                    try writeValue(ft, w, names, fv);
                }
            }
        } else {
            try w.writeAll(if (first) " " else ", ");
            first = false;
            try w.print(".{f} = ", .{std.zig.fmtId(n)});
            try writeValue(ft, w, names, fv);
        }
    }
    try w.writeAll(if (first) "}" else " }");
}

// ---------------------------------------------------------------------------- describing

fn hintOf(Parent: type, comptime name: []const u8) Hint {
    comptime {
        if (!@hasDecl(Parent, "scene_hints")) return .{};
        const hs = Parent.scene_hints;
        if (!@hasField(@TypeOf(hs), name)) return .{};
        const h = @field(hs, name);
        var out: Hint = .{};
        if (@hasField(@TypeOf(h), "min")) out.min = h.min;
        if (@hasField(@TypeOf(h), "max")) out.max = h.max;
        if (@hasField(@TypeOf(h), "step")) out.step = h.step;
        if (@hasField(@TypeOf(h), "asset")) out.asset = h.asset;
        if (@hasField(@TypeOf(h), "ext")) out.exts = strings(h.ext);
        if (@hasField(@TypeOf(h), "hidden")) out.hidden = h.hidden;
        if (@hasField(@TypeOf(h), "reported")) out.reported = h.reported;
        if (@hasField(@TypeOf(h), "bits")) out.bits = h.bits;
        if (@hasField(@TypeOf(h), "layers_of")) out.layers_of = h.layers_of;
        if (@hasField(@TypeOf(h), "group")) out.group = h.group;
        if (@hasField(@TypeOf(h), "pivot_of")) {
            const p: Hint.PivotOf = fromLiteral(Hint.PivotOf, h.pivot_of);
            if (!@hasField(Parent, p.rect)) @compileError("scene: " ++ @typeName(Parent) ++ ".scene_hints." ++ name ++ ".pivot_of names a field that does not exist: " ++ p.rect);
            if (!@hasField(Parent, p.texture)) @compileError("scene: " ++ @typeName(Parent) ++ ".scene_hints." ++ name ++ ".pivot_of names a field that does not exist: " ++ p.texture);
            out.pivot_of = p;
        }
        if (@hasField(@TypeOf(h), "pick")) {
            const p: Pick = fromLiteral(Pick, h.pick);
            var sibs: [8][]const u8 = undefined;
            for (p.siblings(&sibs)) |sib| {
                if (!@hasField(Parent, sib)) @compileError("scene: " ++ @typeName(Parent) ++ ".scene_hints." ++ name ++ ".pick names a field that does not exist: " ++ sib);
            }
            out.pick = p;
        }
        if (@hasField(@TypeOf(h), "when")) {
            const wt = @typeInfo(@TypeOf(h.when)).@"struct";
            if (wt.field_names.len != 1) @compileError("scene: " ++ @typeName(Parent) ++ ".scene_hints." ++ name ++ ".when names exactly one sibling field");
            const sib = wt.field_names[0];
            if (!@hasField(Parent, sib)) @compileError("scene: " ++ @typeName(Parent) ++ ".scene_hints." ++ name ++ ".when names a field that does not exist: " ++ sib);
            const vals = @field(h.when, sib);
            var names: [vals.len][]const u8 = undefined;
            for (0..vals.len) |i| {
                names[i] = switch (@typeInfo(@TypeOf(vals[i]))) {
                    .enum_literal => @tagName(vals[i]),
                    .bool => if (vals[i]) "true" else "false",
                    else => @compileError("scene: .when values are enum literals or bools"),
                };
            }
            const final = names;
            out.when = .{ .field = sib, .values = &final };
        }
        return out;
    }
}

fn strings(comptime v: anytype) []const []const u8 {
    comptime {
        const info = @typeInfo(@TypeOf(v));
        if (info != .@"struct" or !info.@"struct".is_tuple) {
            const one: []const u8 = v;
            return &.{one};
        }
        var out: [info.@"struct".field_names.len][]const u8 = undefined;
        for (0..out.len) |i| out[i] = v[i];
        const fin = out;
        return &fin;
    }
}

fn fromLiteral(T: type, comptime v: anytype) T {
    comptime {
        const V = @TypeOf(v);
        if (V == T) return v;
        if (T == []const u8) return if (V == type) nameOfType(v) else v;
        if (T == []const []const u8) return strings(v);
        switch (@typeInfo(T)) {
            .@"union" => |u| {
                if (@typeInfo(V) == .enum_literal) return @unionInit(T, @tagName(v), {});
                const names = @typeInfo(V).@"struct".field_names;
                if (names.len != 1) @compileError("scene: a " ++ @typeName(T) ++ " hint has exactly one variant");
                for (u.field_names, u.field_types) |n, ft| {
                    if (std.mem.eql(u8, n, names[0])) return @unionInit(T, n, fromLiteral(ft, @field(v, n)));
                }
                @compileError("scene: " ++ @typeName(T) ++ " has no variant " ++ names[0]);
            },
            .@"struct" => |st| {
                var out: T = undefined;
                for (st.field_names, st.field_types, st.field_attrs) |n, ft, attrs| {
                    if (@hasField(V, n)) {
                        @field(out, n) = fromLiteral(ft, @field(v, n));
                    } else if (attrs.defaultValue(ft)) |d| {
                        @field(out, n) = d;
                    } else @compileError("scene: a " ++ @typeName(T) ++ " hint needs ." ++ n);
                }
                for (@typeInfo(V).@"struct".field_names) |n| {
                    if (!@hasField(T, n)) @compileError("scene: " ++ @typeName(T) ++ " has no field " ++ n);
                }
                return out;
            },
            else => return v,
        }
    }
}

fn nameOfType(C: type) []const u8 {
    return if (@hasDecl(C, "scene_name")) C.scene_name else shortTypeName(C);
}

/// A value of `T` with every field at its declared default, and zero for the rest.
fn defaultValue(T: type) T {
    if (T == Entity) return Entity.null_entity;
    var v = zeroed(T);
    if (@typeInfo(T) == .@"struct") applyDefaults(T, &v);
    return v;
}

fn freshOf(T: type) *const fn (bytes: []u8) void {
    return struct {
        fn set(bytes: []u8) void {
            const v = defaultValue(T);
            @memcpy(bytes[0..@sizeOf(T)], std.mem.asBytes(&v));
        }
    }.set;
}

fn listOps(T: type) *const ListOps {
    const S = struct {
        fn len(bytes: []const u8) usize {
            const p: *const T = @ptrCast(@alignCast(bytes.ptr));
            return p.len;
        }
        fn items(bytes: []u8) []u8 {
            const p: *T = @ptrCast(@alignCast(bytes.ptr));
            return std.mem.sliceAsBytes(p.buf[0..p.len]);
        }
        fn setLen(bytes: []u8, n: usize) void {
            const p: *T = @ptrCast(@alignCast(bytes.ptr));
            p.len = @min(n, p.buf.len);
        }
        const ops: ListOps = .{ .len = len, .items = items, .setLen = setLen };
    };
    return &S.ops;
}

fn optionalOps(T: type) *const OptionalOps {
    const Child = @typeInfo(T).optional.child;
    const S = struct {
        fn isSet(bytes: []const u8) bool {
            const p: *const T = @ptrCast(@alignCast(bytes.ptr));
            return p.* != null;
        }
        fn setNull(bytes: []u8) void {
            const p: *T = @ptrCast(@alignCast(bytes.ptr));
            p.* = null;
        }
        fn payload(bytes: []u8) []u8 {
            const p: *T = @ptrCast(@alignCast(bytes.ptr));
            if (p.* == null) p.* = defaultValue(Child);
            return std.mem.asBytes(&p.*.?);
        }
        const ops: OptionalOps = .{ .isSet = isSet, .setNull = setNull, .payload = payload };
    };
    return &S.ops;
}

fn unionOps(U: type) *const UnionOps {
    const info = @typeInfo(U).@"union";
    const S = struct {
        fn tag(bytes: []const u8) usize {
            const p: *const U = @ptrCast(@alignCast(bytes.ptr));
            inline for (info.field_names, 0..) |n, i| {
                if (std.mem.eql(u8, n, @tagName(p.*))) return i;
            }
            return 0;
        }
        fn setTag(bytes: []u8, index: usize) void {
            const p: *U = @ptrCast(@alignCast(bytes.ptr));
            inline for (info.field_names, info.field_types, 0..) |n, ft, i| {
                if (i == index) p.* = @unionInit(U, n, defaultValue(ft));
            }
        }
        fn payload(bytes: []u8) []u8 {
            const p: *U = @ptrCast(@alignCast(bytes.ptr));
            switch (p.*) {
                inline else => |*v| return std.mem.asBytes(v),
            }
        }
        const ops: UnionOps = .{ .tag = tag, .setTag = setTag, .payload = payload };
    };
    return &S.ops;
}

fn staticField(comptime f: Field) *const Field {
    const S = struct {
        const v = f;
    };
    return &S.v;
}

/// The inspector description of `T`, named `name`.
pub fn describe(T: type, comptime name: []const u8, comptime hint: Hint) Field {
    comptime {
        @setEvalBranchQuota(100_000);
        const kind = kindOf(T);
        var f: Field = .{ .name = name, .kind = kind, .type_name = shortTypeName(T), .size = @sizeOf(T), .hint = hint };
        if (kind == .@"struct") f.struct_name = @typeName(T);
        switch (kind) {
            .int => {
                f.bits = @typeInfo(T).int.bits;
                f.signed = @typeInfo(T).int.signedness == .signed;
            },
            .@"enum" => {
                const info = @typeInfo(T).@"enum";
                var ns: [info.field_names.len][]const u8 = undefined;
                for (info.field_names, 0..) |n, i| ns[i] = n;
                const fin = ns;
                f.names = &fin;
                var vs: [info.field_names.len]i64 = undefined;
                for (info.field_values, 0..) |v, i| vs[i] = v;
                const fin_v = vs;
                f.values = &fin_v;
            },
            .array => {
                f.len = @typeInfo(T).array.len;
                f.elem = staticField(describe(@typeInfo(T).array.child, "", .{}));
            },
            .slice => f.elem = staticField(describe(@typeInfo(T).pointer.child, "", .{})),
            .list => {
                f.len = T.scene_list;
                f.elem = staticField(describe(@typeInfo(@FieldType(T, "buf")).array.child, "", .{}));
                f.list = listOps(T);
            },
            .optional => {
                f.elem = staticField(describe(@typeInfo(T).optional.child, "", .{}));
                f.opt = optionalOps(T);
            },
            .@"struct" => {
                const info = @typeInfo(T).@"struct";
                var n_fields: usize = 0;
                for (info.field_names, info.field_attrs) |n, attrs| {
                    if (!attrs.@"comptime" and !isOmitted(T, n)) n_fields += 1;
                }
                var fs: [n_fields]Field = undefined;
                var k: usize = 0;
                for (info.field_names, info.field_types, info.field_attrs, 0..) |n, ft, attrs, i| {
                    if (attrs.@"comptime" or isOmitted(T, n)) continue;
                    var sub = describe(ft, n, hintOf(T, n));
                    if (isRuntime(T, n)) {
                        sub.hint.hidden = true;
                        sub.hint.runtime = true;
                    }
                    sub.offset = @offsetOf(T, n);
                    sub.required = !hasDefault(T, i);
                    fs[k] = sub;
                    k += 1;
                }
                const fin = fs;
                f.fields = &fin;
                f.fresh = freshOf(T);
            },
            .@"union" => {
                const info = @typeInfo(T).@"union";
                var ns: [info.field_names.len][]const u8 = undefined;
                var fs: [info.field_names.len]Field = undefined;
                for (info.field_names, info.field_types, 0..) |n, ft, i| {
                    ns[i] = n;
                    fs[i] = describe(ft, n, hintOf(T, n));
                }
                const fin_n = ns;
                const fin_f = fs;
                f.names = &fin_n;
                f.fields = &fin_f;
                f.un = unionOps(T);
            },
            .dynamic => f.dyn = &T.scene_dynamic,
            else => {},
        }
        return f;
    }
}
