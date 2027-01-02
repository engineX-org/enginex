//! A 3D model on the CPU, read from a glTF 2.0 file (`.glb` or `.gltf`) with cgltf: meshes with
//! tangents, skins, animation clips, PBR metal-roughness materials and the encoded images. Image
//! pixels stay encoded until the renderer uploads them, so loading a file costs milliseconds and
//! tests need no GPU. The skins of a file merge into one skeleton: a node that two skins name is
//! one joint, and skins with no joint in common sit side by side in it.
//!
//! Limits, all checked at load with an error that names the file: triangle lists only, at most
//! `max_joints` joints over all skins (a vertex names its joints with one byte), at most
//! `max_nodes` nodes in a skinned file. A vertex has up to `max_influences` joint weights: `JOINTS_0` and `JOINTS_1`; a file
//! with more sets keeps the 8 largest weights of each vertex.
const anim_clip = @import("../anim/clip.zig");
const anim_pose = @import("../anim/pose.zig");
const c = @import("cgltf");
const fileio = @import("../fileio.zig");
const gltf_file = @import("gltf_file.zig");
const lod = @import("lod.zig");
const log = @import("../log.zig");
const m3 = @import("../math3d.zig");
const model_import = @import("model_import.zig");
const std = @import("std");

pub const Vec3 = m3.Vec3;
pub const Quat = m3.Quat;
pub const Mat4 = m3.Mat4;
pub const Aabb = m3.Aabb;

pub const max_joints = anim_pose.max_joints;
pub const max_nodes = 1024;

pub const anim_margin: f32 = 0.1;

pub const runtime_prefix = "runtime:";

/// Static mesh vertex, 64 bytes. `tangent.w` is the bitangent sign. `uv1` is the second set of texture
/// coordinates (`TEXCOORD_1`), and `color` the vertex colour (`COLOR_0`, linear, multiplies the base colour).
pub const Vertex = extern struct {
    pos: [3]f32,
    normal: [3]f32,
    tangent: [4]f32,
    uv: [2]f32,
    uv1: [2]f32 = .{ 0, 0 },
    color: [4]u16 = @splat(65535),
};

comptime {
    std.debug.assert(@sizeOf(Vertex) == 64);
}

/// Second stream of a skinned mesh, 8 bytes: joint indices and weights (normalised, sum to 255).
pub const SkinVertex = extern struct {
    joints: [4]u8,
    weights: [4]u8,
};

/// Influences a vertex can have: two sets of four (`JOINTS_0`/`WEIGHTS_0` and `JOINTS_1`/`WEIGHTS_1`).
pub const max_influences = 8;

/// A range of a mesh's index buffer.
pub const LodRange = struct {
    first_index: u32,
    index_count: u32,
};

/// A draw range of a mesh with one material.
pub const Primitive = struct {
    first_index: u32,
    index_count: u32,
    material: u32,
    /// Coarser versions of the range, finest first: `lods[0]` is level 1 (see `lod.zig`). Empty when the
    /// mesh has no levels. A primitive with fewer ranges than the mesh has levels repeats its last one.
    lods: []const LodRange = &.{},

    /// The index range of level `level`.
    pub fn range(p: *const Primitive, level: u8) LodRange {
        if (level == 0 or p.lods.len == 0) return .{ .first_index = p.first_index, .index_count = p.index_count };
        return p.lods[@min(level - 1, p.lods.len - 1)];
    }
};

pub const MorphEntry = extern struct {
    dpos: [3]f32,
    target: u32,
    dnor: [3]f32,
    pad: f32 = 0,
};

comptime {
    std.debug.assert(@sizeOf(MorphEntry) == 32);
}

/// The morph targets of a mesh, per vertex: `entries[offsets[v]..offsets[v + 1]]` are the targets that move
/// vertex `v`, in target order. A vertex a target leaves alone has no entry for it, so a sparse target costs
/// what it moves, and any number of targets blends in one pass over the vertices.
pub const Morph = struct {
    targets: u32,
    defaults: []const f32,
    offsets: []const u32,
    entries: []const MorphEntry,
    /// The longest position delta of each target: at weight w the target moves a vertex by at most `|w|` times it.
    target_reach: []const f32,
};

pub const Mesh = struct {
    name: []const u8,
    vertices: []Vertex,
    /// Same length as `vertices` for a skinned mesh, else empty.
    skin_vertices: []SkinVertex,
    /// The influences 5 to 8 of each vertex: the length of `vertices` for a mesh that has a `JOINTS_1`, else empty.
    /// The weights of both sets together sum to 255.
    skin_vertices1: []SkinVertex = &.{},
    indices: []u32,
    primitives: []Primitive,
    /// Bounds of the bind pose, in mesh space.
    bounds: Aabb,
    /// Levels of detail, level 0 included (1 is none), and the error of each in mesh units: how far
    /// the level's surface strays from level 0. `lod.zig` makes them.
    lod_levels: u8 = 1,
    lod_error: [lod.max_levels]f32 = @splat(0),
    lod_base: []u32 = &.{},
    lod_heap_indices: []u32 = &.{},
    lod_heap_ranges: []LodRange = &.{},
    morph: ?Morph = null,

    pub fn skinned(mesh: *const Mesh) bool {
        return mesh.skin_vertices.len != 0;
    }

    /// Joints a vertex of a skinned mesh can be weighted to: 4, or 8 when the mesh has a second set.
    pub fn influences(mesh: *const Mesh) u8 {
        return if (mesh.skin_vertices1.len != 0) 8 else 4;
    }
};

pub const AlphaMode = enum { opaque_, mask, blend };

/// A glTF sampler. The default, for a texture without one, repeats and filters linearly with linear mips.
pub const TexSampler = struct {
    wrap_u: Wrap = .repeat,
    wrap_v: Wrap = .repeat,
    mag: Filter = .linear,
    min: Filter = .linear,
    /// How the mips blend, null to read the full-size image alone.
    mip: ?Filter = .linear,

    pub const Wrap = enum { repeat, clamp, mirror };
    pub const Filter = enum { nearest, linear };
};

/// How a material reads one of its textures: the set of texture coordinates (0 is `uv`, 1 is `uv1`), the
/// transform of `KHR_texture_transform`, as the two rows of a 2x3 matrix that takes the coordinates to the
/// texture's, and the file's sampler.
pub const TexMap = struct {
    set: u8 = 0,
    rows: [2][3]f32 = .{ .{ 1, 0, 0 }, .{ 0, 1, 0 } },
    sampler: TexSampler = .{},

    /// The two rows as the shaders take them (`enginex/uv.glsl`): the matrix rows, the set in the first one's w.
    pub fn shaderRows(t: TexMap) [2][4]f32 {
        return .{ .{ t.rows[0][0], t.rows[0][1], t.rows[0][2], @floatFromInt(t.set) }, .{ t.rows[1][0], t.rows[1][1], t.rows[1][2], 0 } };
    }
};

/// Index into `Model.images`, or `none`.
pub const none: u32 = std.math.maxInt(u32);

/// The look of a surface drawn without a material of its own.
pub const Bare = struct {
    base_color: [4]f32,
    metallic: f32,
    roughness: f32,
};

pub const Material = struct {
    name: []const u8 = "",
    base_color: [4]f32 = .{ 1, 1, 1, 1 },
    metallic: f32 = 1,
    roughness: f32 = 1,
    emissive: [3]f32 = .{ 0, 0, 0 },
    emissive_strength: f32 = 1,
    normal_scale: f32 = 1,
    alpha_mode: AlphaMode = .opaque_,
    alpha_cutoff: f32 = 0.5,
    double_sided: bool = false,
    base_color_image: u32 = none,
    /// Occlusion (R), roughness (G), metalness (B).
    orm_image: u32 = none,
    normal_image: u32 = none,
    emissive_image: u32 = none,
    base_color_map: TexMap = .{},
    orm_map: TexMap = .{},
    normal_map: TexMap = .{},
    emissive_map: TexMap = .{},
    /// The base colour, metallic and roughness a draw without a material of its own takes in place of
    /// the factors above, and a sign that those factors are neutral: a material's parameters then are
    /// the surface's own, and a missing emissive texture is white, so that `emissive` shows. Null for
    /// a file's materials, whose factors are used as they are.
    bare: ?Bare = null,
};

/// Where the pixels of an image come from: embedded bytes (`.glb`), or a file next to the model.
pub const Image = struct {
    name: []const u8,
    /// Encoded PNG or JPEG bytes inside the model's buffers, when embedded.
    bytes: []const u8 = &.{},
    /// Path relative to the asset root, when the file references a sibling.
    path: []const u8 = "",
    /// Decoded RGBA8 pixels, for images the engine makes itself (`raw_w` x `raw_h`).
    raw: []const u8 = &.{},
    raw_w: usize = 0,
    raw_h: usize = 0,
};

/// A node of the file's scene graph, in the order of `Model.order` parents come first.
pub const Node = struct {
    name: []const u8,
    parent: i32,
    t: Vec3,
    r: Quat,
    s: Vec3,
    mesh: i32,
    skin: i32,
};

/// The joints of every skin of the file, in the order the skins first name them. A node is one joint, or one
/// joint for each pose that skins bind it in: the first is the one its animation drives, and each other one is
/// a child of the first that follows it.
pub const Skin = struct {
    /// The name of the file's first skin.
    name: []const u8,
    /// Node index of each joint.
    joints: []u32,
    inverse_bind: []Mat4,
};

pub const Path = enum { translation, rotation, scale };
pub const Interp = enum { linear, step, cubic };

pub const Channel = struct {
    node: u32,
    path: Path,
    interp: Interp,
    times: []f32,
    /// 3 floats per key (translation, scale) or 4 (rotation x y z w). Cubic splines store
    /// in-tangent, value, out-tangent per key.
    values: []f32,
};

pub const MorphTrack = struct {
    interp: Interp,
    times: []const f32,
    /// `targets` floats per key; a cubic spline stores in-tangent, value and out-tangent per key.
    values: []const f32,
    targets: u32,
};

pub const Clip = struct {
    name: []const u8,
    duration: f32,
    /// The clip baked for the sampler (`anim/clip.zig`); joint groups follow the skin's joint order.
    baked: anim_clip.Clip,
    raw: []Channel = &.{},
    /// The first `weights` channel of the clip, or null. The weights apply to every morph mesh of the model.
    morph: ?MorphTrack = null,
};

pub const Diag = @import("../scene/reflect.zig").Diag;

fn problem(diag: ?*Diag, comptime fmt: []const u8, args: anytype) void {
    if (diag) |d| return d.print(fmt, args);
    log.err(fmt, args);
}

pub const RootBounds = struct {
    joint: u16,
    box: Aabb,
};

const SkinMap = struct {
    joints: []u16,
    bind: ?Mat4,
};

fn nearMat(a: Mat4, b: Mat4) bool {
    var scale: f32 = 1;
    for (a.m) |x| scale = @max(scale, @abs(x));
    return a.approx(b, 1e-4 * scale);
}

/// A mesh node of the scene: draw `mesh` at `offset` (the node's world matrix in the rest pose;
/// identity for a skinned mesh, whose joints carry the transform).
pub const Instance = struct {
    mesh: u32,
    node: u32,
    offset: Mat4,
    /// The box of the instance in the model's space: a skinned one's in the rest pose.
    bounds: Aabb = .{},
};

pub const LoadError = error{ NotFound, Invalid, Unsupported, OutOfMemory };

pub const Model = struct {
    arena: std.heap.ArenaAllocator,
    /// The whole file; images point into it.
    file: []u8,
    path: []const u8,
    meshes: []Mesh,
    materials: []Material,
    images: []Image,
    nodes: []Node,
    /// Node indices, parents before children.
    order: []u32,
    instances: []Instance,
    skin: ?Skin,
    skeleton: ?anim_pose.Skeleton = null,
    /// The palette of the skeleton's rest pose, one row set per joint: what a skinned mesh with no `Animator3D` draws
    /// with, the same as an animator that plays no clip. Empty without a skeleton.
    rest_palette: []const anim_pose.Rows = &.{},
    clips: []Clip,
    /// Union of all instances in model space, in the bind pose: a skinned mesh as `rest_palette` draws it.
    bounds: Aabb,
    /// For a skinned model: a box around every pose any of its clips makes, bind pose included, with any root
    /// joint locked or none (see `buildAnimBounds`). The bind-pose `bounds` when the model has no clips.
    anim_bounds: Aabb = .{},
    /// For each root joint of a skinned model, the box around the poses its clips make with that joint locked or
    /// none, bind pose included (see `animBounds`).
    root_bounds: []const RootBounds = &.{},
    /// Joint index of the skeleton's root joint: the root of the first skin's armature, the node above it that a
    /// clip moves when there is one. In a file without skins, the first joint without a parent joint.
    root_joint: u32 = 0,
    /// True when `root_joint` is a character's root, the root of a skin's armature, which `Animator3D` locks by
    /// default. False for a skeleton made only of nodes that clips move, such as the parts of a door.
    character_root: bool = false,
    /// The name of each joint: the name of its node, or `<root joint>/<joint>` when joints of more than one
    /// armature have that name. A node with several joints gives each the same name.
    joint_names: []const []const u8 = &.{},
    /// The warning the load printed about joint names that more than one armature has, empty when none.
    joint_name_warning: []const u8 = "",
    /// Levels of detail of the model's meshes (1 is none) and the largest error of each level over all
    /// of them, in model units.
    lod_levels: u8 = 1,
    lod_error: [lod.max_levels]f32 = @splat(0),
    lod_built: ?lod.Build = null,
    /// For each morph target, the longest delta of it over the model's meshes (the weights are one set for the entity).
    morph_reach: []const f32 = &.{},
    morph_clips: bool = false,
    /// The names of the morph targets, in order, when the file gives them (glTF `extras.targetNames`), else empty.
    morph_names: []const []const u8 = &.{},
    /// The import settings the model loaded with (`model_import.zig`), from the sidecar beside the file.
    import: model_import.Settings = .{},
    /// The correction those settings made: the matrix from the file's space to the model's. `bounds` and every
    /// mesh, joint and clip are in the model's space.
    import_matrix: Mat4 = Mat4.identity,
    /// Why the sidecar was not used, printed once when the model loaded; empty when it was, or when there is none.
    import_problem: []const u8 = "",

    pub fn deinit(md: *Model) void {
        const gpa = fileio.alloc;
        for (md.meshes) |*mesh| lod.drop(md.arena.child_allocator, mesh);
        md.arena.deinit();
        gpa.free(md.file);
    }

    /// The name of surface `i`, the material `Primitive.material` names, that `Mesh3D.materials` refers to it by: the
    /// material's name in the file, or `#<i>` for one without a name. Two materials of one name are one surface.
    pub fn surfaceName(md: *const Model, i: usize, buf: *[24]u8) []const u8 {
        if (md.materials[i].name.len > 0) return md.materials[i].name;
        buf[0] = '#';
        return buf[0 .. 1 + std.fmt.printInt(buf[1..], i, 10, .lower, .{})];
    }

    /// The name of node `i` that `Mesh3D.hidden_nodes` refers to it by: its name in the file, or `#<i>` for one without
    /// a name. Two nodes of one name hide together.
    pub fn nodeName(md: *const Model, i: usize, buf: *[24]u8) []const u8 {
        if (md.nodes[i].name.len > 0) return md.nodes[i].name;
        buf[0] = '#';
        return buf[0 .. 1 + std.fmt.printInt(buf[1..], i, 10, .lower, .{})];
    }

    /// True when node `node` or a node above it is named in `hidden`.
    pub fn hides(md: *const Model, hidden: []const []const u8, node: u32) bool {
        if (hidden.len == 0) return false;
        var at: i32 = @intCast(node);
        while (at >= 0) : (at = md.nodes[@intCast(at)].parent) {
            var nb: [24]u8 = undefined;
            const name = md.nodeName(@intCast(at), &nb);
            for (hidden) |h| if (std.mem.eql(u8, h, name)) return true;
        }
        return false;
    }

    /// The box of the instances that `hidden` leaves shown, in the model's space: `bounds` when it hides nothing.
    pub fn shownBounds(md: *const Model, hidden: []const []const u8) Aabb {
        if (hidden.len == 0) return md.bounds;
        var b: Aabb = .{};
        for (md.instances) |inst| {
            if (md.hides(hidden, inst.node) or inst.bounds.isEmpty()) continue;
            b.grow(inst.bounds.min);
            b.grow(inst.bounds.max);
        }
        return b;
    }

    fn sumLods(md: *Model) void {
        md.lod_levels = 1;
        md.lod_error = @splat(0);
        for (md.meshes) |mesh| md.lod_levels = @max(md.lod_levels, mesh.lod_levels);
        for (1..md.lod_levels) |l| {
            for (md.meshes) |mesh| md.lod_error[l] = @max(md.lod_error[l], mesh.lod_error[@min(l, mesh.lod_levels - 1)]);
            md.lod_error[l] = @max(md.lod_error[l], md.lod_error[l - 1]);
        }
    }

    pub fn syncLods(md: *Model, settings: lod.Settings) !bool {
        const want = settings.wanted();
        if (lod.Build.same(md.lod_built, want)) return false;
        const gpa = md.arena.child_allocator;
        for (md.meshes) |*mesh| lod.drop(gpa, mesh);
        md.lod_built = null;
        for (md.meshes) |*mesh| {
            if (mesh.lod_levels == 1 and mesh.morph == null) try settings.generate(gpa, mesh);
        }
        md.lod_built = want;
        md.sumLods();
        return true;
    }

    /// A model of one mesh with one primitive and one material at the origin, held by `arena`, which it takes.
    pub fn ofMesh(o: struct { arena: *std.heap.ArenaAllocator, name: []const u8, vertices: []Vertex, indices: []u32, bounds: Aabb, material: Material, images: []Image = &.{} }) LoadError!Model {
        const a = o.arena.allocator();
        const empty_file = try fileio.alloc.alloc(u8, 0);
        errdefer fileio.alloc.free(empty_file);
        const name = try a.dupe(u8, o.name);
        const meshes = try a.alloc(Mesh, 1);
        const prims = try a.alloc(Primitive, 1);
        prims[0] = .{ .first_index = 0, .index_count = @intCast(o.indices.len), .material = 0 };
        meshes[0] = .{ .name = name, .vertices = o.vertices, .skin_vertices = &.{}, .indices = o.indices, .primitives = prims, .bounds = o.bounds };
        const mats = try a.alloc(Material, 1);
        mats[0] = o.material;
        const insts = try a.alloc(Instance, 1);
        insts[0] = .{ .mesh = 0, .node = 0, .offset = Mat4.identity, .bounds = o.bounds };
        const nodes = try a.alloc(Node, 1);
        nodes[0] = .{ .name = name, .parent = -1, .t = .{}, .r = .{}, .s = Vec3.one, .mesh = 0, .skin = -1 };
        const order = try a.alloc(u32, 1);
        order[0] = 0;
        return .{
            .arena = o.arena.*,
            .file = empty_file,
            .path = name,
            .meshes = meshes,
            .materials = mats,
            .images = o.images,
            .nodes = nodes,
            .order = order,
            .instances = insts,
            .skin = null,
            .clips = &.{},
            .bounds = o.bounds,
        };
    }

    /// The joint that `name` names: one of `joint_names`, or `<root joint>/<joint>` for any joint. A node with
    /// several joints answers with its first. Null when no joint has the name, as for a name that joints of
    /// more than one armature share.
    pub fn jointIndex(md: *const Model, name: []const u8) ?usize {
        for (md.joint_names, 0..) |n, j| if (std.mem.eql(u8, n, name)) return j;
        const slash = std.mem.findScalarLast(u8, name, '/') orelse return null;
        const sk = if (md.skeleton) |*s| s else return null;
        const joints = md.skin.?.joints;
        for (joints, 0..) |nd, j| {
            if (!std.mem.eql(u8, md.nodes[nd].name, name[slash + 1 ..])) continue;
            var r = j;
            while (sk.parent[r] >= 0) r = @intCast(sk.parent[r]);
            if (std.mem.eql(u8, md.nodes[joints[r]].name, name[0..slash])) return j;
        }
        return null;
    }

    /// The box around every pose the clips make when `root` is the root joint that root motion locks, or none is:
    /// the entry of `root_bounds` for it, else (and for a null `root`) `anim_bounds`.
    pub fn animBounds(md: *const Model, root: ?usize) Aabb {
        const r = root orelse return md.anim_bounds;
        for (md.root_bounds) |rb| if (rb.joint == r) return rb.box;
        return md.anim_bounds;
    }

    pub fn clipIndex(md: *const Model, name: []const u8) ?u32 {
        for (md.clips, 0..) |cl, i| if (std.mem.eql(u8, cl.name, name)) return @intCast(i);
        return null;
    }

    /// Reads the model at `path` below the asset root of `files`, or makes the `builtin:` mesh of that name. A
    /// `runtime:` name is `error.NotFound`: only `Models.fromVertices` makes those.
    /// `lod` generates levels of detail at import. `diag` takes the reason of a failed load; null prints it.
    /// The sidecar `<path>.import` beside the file, when there is one, sets the import settings (`model_import.zig`).
    /// One that does not parse is reported in `import_problem` and printed, and the model loads as the file has it.
    pub fn load(o: struct { gpa: std.mem.Allocator, files: *const fileio.AssetFiles, path: []const u8, lod: lod.Settings = .{}, keep_raw: bool = false, diag: ?*Diag = null }) LoadError!Model {
        if (std.mem.startsWith(u8, o.path, "builtin:")) return builtin(o.gpa, o.path, o.diag);
        if (std.mem.startsWith(u8, o.path, runtime_prefix)) {
            problem(o.diag, "model: '{s}' is made by the game (`Models.fromVertices`), not read from a file\n", .{o.path});
            return error.NotFound;
        }
        const data = o.files.read(o.path) orelse {
            problem(o.diag, "model: cannot read {s}\n", .{o.path});
            return error.NotFound;
        };
        var why_buf: [512]u8 = undefined;
        var why = std.Io.Writer.fixed(&why_buf);
        const settings: ?model_import.Settings = readImport(.{ .gpa = o.gpa, .files = o.files, .path = o.path, .why = &why }) catch |err| switch (err) {
            error.OutOfMemory => {
                fileio.alloc.free(data);
                return error.OutOfMemory;
            },
            error.Invalid => null,
        };
        var md = try loadBytes(.{ .gpa = o.gpa, .files = o.files, .path = o.path, .data = data, .lod = o.lod, .keep_raw = o.keep_raw, .diag = o.diag, .import = settings orelse .{} });
        if (settings == null) {
            md.import_problem = md.arena.allocator().print("model: {s}: the import settings are not used: {s}\n", .{ o.path, why.buffered() }) catch "";
            log.err("{s}", .{md.import_problem});
        }
        return md;
    }

    fn readImport(o: struct { gpa: std.mem.Allocator, files: *const fileio.AssetFiles, path: []const u8, why: *std.Io.Writer }) model_import.Settings.ParseError!model_import.Settings {
        var buf: [1024]u8 = undefined;
        const side = model_import.pathOf(&buf, o.path) orelse return .{};
        const bytes = o.files.read(side) orelse return .{};
        defer fileio.alloc.free(bytes);
        const text = try o.gpa.dupeSentinel(u8, bytes, 0);
        defer o.gpa.free(text);
        return model_import.Settings.parse(.{ .gpa = o.gpa, .name = side, .text = text, .why = o.why });
    }

    /// `load` from the bytes of the file. Takes ownership of `data` (allocated with `fileio.alloc`). `files` is
    /// where a `.gltf` finds its buffer files; null for bytes that hold their buffers. `import` corrects the model as
    /// a sidecar does; no sidecar is read.
    pub fn loadBytes(o: struct { gpa: std.mem.Allocator, files: ?*const fileio.AssetFiles = null, path: []const u8, data: []u8, lod: lod.Settings = .{}, keep_raw: bool = false, diag: ?*Diag = null, import: model_import.Settings = .{} }) LoadError!Model {
        const gpa = o.gpa;
        const rel_path = o.path;
        var data = o.data;
        errdefer fileio.alloc.free(data);
        var opts = std.mem.zeroes(c.cgltf_options);
        var why_buf: [256]u8 = undefined;
        var why = std.Io.Writer.fixed(&why_buf);
        const parsed = gltf_file.Parsed.parse(.{ .data = data, .opts = &opts, .why = &why }) catch |err| switch (err) {
            error.OutOfMemory => return error.OutOfMemory,
            error.Invalid => {
                problem(o.diag, "model: {s}: not a valid glTF file: {s}\n", .{ rel_path, why.buffered() });
                return error.Invalid;
            },
        };
        defer c.cgltf_free(parsed.g);
        if (parsed.repaired > 0) {
            fileio.alloc.free(data);
            data = parsed.data;
            log.warn("model: {s}: repaired: {d} of its scenes listed a node that is a child of another node, and now list its top ancestor\n", .{ rel_path, parsed.repaired });
        }
        const g = parsed.g;
        var path_buf: [1024]u8 = undefined;
        const full = if (o.files) |f| f.path(&path_buf, rel_path) else fileio.pathIn(&path_buf, "", rel_path).?;
        if (c.cgltf_load_buffers(&opts, g, full.ptr) != c.cgltf_result_success) {
            problem(o.diag, "model: {s}: cannot load its buffers\n", .{rel_path});
            return error.Invalid;
        }
        if (c.cgltf_validate(g) != c.cgltf_result_success) {
            problem(o.diag, "model: {s}: glTF validation failed\n", .{rel_path});
            return error.Invalid;
        }
        var xf = o.import.matrix(.{});
        if (o.import.origin != .file) {
            var turned_arena = std.heap.ArenaAllocator.init(gpa);
            defer turned_arena.deinit();
            var turned: Model = .{ .arena = undefined, .file = data, .path = rel_path, .meshes = &.{}, .materials = &.{}, .images = &.{}, .nodes = &.{}, .order = &.{}, .instances = &.{}, .skin = null, .clips = &.{}, .bounds = .{} };
            try turned.build(.{ .a = turned_arena.allocator(), .gpa = gpa, .g = g, .rel = rel_path, .lod = .{}, .keep_raw = false, .diag = o.diag, .xf = o.import.linear() });
            xf = o.import.matrix(turned.bounds);
        }
        var arena = std.heap.ArenaAllocator.init(gpa);
        errdefer arena.deinit();
        const a = arena.allocator();
        var md: Model = .{
            .arena = undefined,
            .file = data,
            .path = try a.dupe(u8, rel_path),
            .meshes = &.{},
            .materials = &.{},
            .images = &.{},
            .nodes = &.{},
            .order = &.{},
            .instances = &.{},
            .skin = null,
            .clips = &.{},
            .bounds = .{},
            .import = o.import,
            .import_matrix = xf,
        };
        try md.build(.{ .a = a, .gpa = gpa, .g = g, .rel = rel_path, .lod = o.lod, .keep_raw = o.keep_raw, .diag = o.diag, .xf = xf });
        md.arena = arena;
        return md;
    }

    fn build(md: *Model, args: struct { a: std.mem.Allocator, gpa: std.mem.Allocator, g: *c.cgltf_data, rel: []const u8, lod: lod.Settings, keep_raw: bool, diag: ?*Diag, xf: Mat4 }) LoadError!void {
        // Images.
        md.images = try args.a.alloc(Image, args.g.images_count);
        for (md.images, 0..) |*im, i| {
            const src = &args.g.images[i];
            im.* = .{ .name = try dupeZ(args.a, src.name) };
            if (src.buffer_view != null) {
                const bv = src.buffer_view.?;
                const base: [*]const u8 = @ptrCast(bv.*.buffer.*.data.?);
                im.bytes = try args.a.dupe(u8, base[bv.*.offset..][0..bv.*.size]);
            } else if (src.uri != null) {
                const uri = std.mem.span(src.uri);
                if (std.mem.startsWith(u8, uri, "data:")) {
                    problem(args.diag, "model: {s}: data: URIs for images are not supported\n", .{args.rel});
                    return error.Unsupported;
                }
                const dir = if (std.mem.findScalarLast(u8, args.rel, '/')) |s| args.rel[0 .. s + 1] else "";
                im.path = try args.a.print("{s}{s}", .{ dir, uri });
            }
        }

        // Materials.
        md.materials = try args.a.alloc(Material, @max(args.g.materials_count, 1));
        md.materials[0] = .{};
        for (0..args.g.materials_count) |i| {
            const src = &args.g.materials[i];
            var mt = Material{ .name = try dupeZ(args.a, src.name) };
            if (src.has_pbr_metallic_roughness != 0) {
                const p = &src.pbr_metallic_roughness;
                mt.base_color = p.base_color_factor;
                mt.metallic = p.metallic_factor;
                mt.roughness = p.roughness_factor;
                mt.base_color_image = imageOf(args.g, p.base_color_texture.texture);
                mt.orm_image = imageOf(args.g, p.metallic_roughness_texture.texture);
                mt.base_color_map = texMap(args.rel, &p.base_color_texture);
                mt.orm_map = texMap(args.rel, &p.metallic_roughness_texture);
            }
            mt.normal_map = texMap(args.rel, &src.normal_texture);
            mt.emissive_map = texMap(args.rel, &src.emissive_texture);
            mt.normal_image = imageOf(args.g, src.normal_texture.texture);
            mt.normal_scale = if (src.normal_texture.texture != null) src.normal_texture.scale else 1;
            mt.emissive_image = imageOf(args.g, src.emissive_texture.texture);
            mt.emissive = src.emissive_factor;
            if (src.has_emissive_strength != 0) mt.emissive_strength = src.emissive_strength.emissive_strength;
            mt.alpha_mode = switch (src.alpha_mode) {
                c.cgltf_alpha_mode_mask => .mask,
                c.cgltf_alpha_mode_blend => .blend,
                else => .opaque_,
            };
            mt.alpha_cutoff = src.alpha_cutoff;
            mt.double_sided = src.double_sided != 0;
            md.materials[i] = mt;
        }

        // Nodes, parents first.
        if (args.g.nodes_count > max_nodes and args.g.skins_count > 0) {
            problem(args.diag, "model: {s}: {d} nodes, a skinned file may have at most {d}\n", .{ args.rel, args.g.nodes_count, max_nodes });
            return error.Unsupported;
        }
        md.nodes = try args.a.alloc(Node, args.g.nodes_count);
        for (md.nodes, 0..) |*n, i| {
            const src = &args.g.nodes[i];
            var t = Vec3{};
            var r = Quat{};
            var s = Vec3.one;
            if (src.has_matrix != 0) {
                decompose(src.matrix, &t, &r, &s);
            } else {
                if (src.has_translation != 0) t = .{ .x = src.translation[0], .y = src.translation[1], .z = src.translation[2] };
                if (src.has_rotation != 0) r = (Quat{ .x = src.rotation[0], .y = src.rotation[1], .z = src.rotation[2], .w = src.rotation[3] }).normalized();
                if (src.has_scale != 0) s = .{ .x = src.scale[0], .y = src.scale[1], .z = src.scale[2] };
            }
            n.* = .{
                .name = try dupeZ(args.a, src.name),
                .parent = if (src.parent != null) @intCast(c.cgltf_node_index(args.g, src.parent)) else -1,
                .t = t,
                .r = r,
                .s = s,
                .mesh = if (src.mesh != null) @intCast(c.cgltf_mesh_index(args.g, src.mesh)) else -1,
                .skin = if (src.skin != null) @intCast(c.cgltf_skin_index(args.g, src.skin)) else -1,
            };
        }
        md.order = try args.a.alloc(u32, md.nodes.len);
        {
            var n: usize = 0;
            const placed = try args.a.alloc(bool, md.nodes.len);
            @memset(placed, false);
            var progress = true;
            while (n < md.nodes.len and progress) {
                progress = false;
                for (md.nodes, 0..) |nd, i| {
                    if (placed[i]) continue;
                    if (nd.parent < 0 or placed[@intCast(nd.parent)]) {
                        md.order[n] = @intCast(i);
                        n += 1;
                        placed[i] = true;
                        progress = true;
                    }
                }
            }
            if (n != md.nodes.len) return error.Invalid;
        }

        const corrected = !std.meta.eql(args.xf.m, Mat4.identity.m);
        const world = try args.a.alloc(Mat4, md.nodes.len);
        for (md.order) |ni| {
            const nd = md.nodes[ni];
            const local = Mat4.compose(nd.t, nd.r, nd.s);
            world[ni] = if (nd.parent >= 0) world[@intCast(nd.parent)].mul(local) else if (corrected) args.xf.mul(local) else local;
        }

        const skins_count = args.g.skins_count;
        var maps: std.ArrayList(SkinMap) = .empty;
        try maps.resize(args.a, skins_count);
        var joints: std.ArrayList(u32) = .empty;
        var ibm: std.ArrayList(Mat4) = .empty;
        const joint_of = try args.a.alloc(i32, md.nodes.len);
        @memset(joint_of, -1);
        if (skins_count > 0) {
            for (maps.items, 0..) |*sm, si| {
                const src = &args.g.skins[si];
                const local = try args.a.alloc(Mat4, src.joints_count);
                @memset(local, Mat4.identity);
                if (src.inverse_bind_matrices != null) {
                    _ = c.cgltf_accessor_unpack_floats(src.inverse_bind_matrices, @ptrCast(local.ptr), src.joints_count * 16);
                }
                var fix: ?Mat4 = null;
                var uniform = true;
                for (local, 0..) |m, li| {
                    const j = joint_of[c.cgltf_node_index(args.g, src.joints[li])];
                    if (j < 0) continue;
                    const cj = ibm.items[@intCast(j)].inverse().mul(m);
                    if (fix) |f| {
                        uniform = uniform and nearMat(f, cj);
                    } else fix = cj;
                }
                const bind = if (!uniform) null else if (fix) |f| if (nearMat(f, Mat4.identity)) null else f else null;
                const undo = if (bind) |b| b.inverse() else Mat4.identity;
                sm.* = .{ .joints = try args.a.alloc(u16, src.joints_count), .bind = bind };
                for (local, sm.joints, 0..) |m, *out, li| {
                    const nd = c.cgltf_node_index(args.g, src.joints[li]);
                    const want = m.mul(undo);
                    const found: ?usize = for (joints.items, ibm.items, 0..) |jn, have, j| {
                        if (jn == nd and nearMat(have, want)) break j;
                    } else null;
                    out.* = @intCast(found orelse joints.items.len);
                    if (found != null) continue;
                    if (joint_of[nd] < 0) joint_of[nd] = @intCast(joints.items.len);
                    try joints.append(args.a, @intCast(nd));
                    try ibm.append(args.a, want);
                }
            }
        }

        if (corrected) {
            const undo = args.xf.inverse();
            for (maps.items) |*sm| sm.bind = args.xf.mul(sm.bind orelse Mat4.identity);
            for (ibm.items) |*m| m.* = m.mul(undo);
        }
        const skin_joints = joints.items.len;
        const map_of = try args.a.alloc(i32, md.nodes.len);
        for (md.nodes, map_of) |nd, *mo| mo.* = nd.skin;
        try md.promoteAnimatedNodes(.{ .a = args.a, .g = args.g, .world = world, .joint_of = joint_of, .joints = &joints, .ibm = &ibm, .maps = &maps, .map_of = map_of });
        if (joints.items.len > 0) {
            if (joints.items.len > max_joints) {
                problem(args.diag, "model: {s}: {d} joints, at most {d}\n", .{ args.rel, joints.items.len, max_joints });
                return error.Unsupported;
            }
            if (md.nodes.len > max_nodes) {
                problem(args.diag, "model: {s}: {d} nodes, a file with joints may have at most {d}\n", .{ args.rel, md.nodes.len, max_nodes });
                return error.Unsupported;
            }
            md.skin = .{ .name = if (skins_count > 0) try dupeZ(args.a, args.g.skins[0].name) else "", .joints = joints.items, .inverse_bind = ibm.items };
            const searched = if (skin_joints > 0) skin_joints else joints.items.len;
            for (joints.items[0..searched], 0..) |jn, ji| {
                const par = md.nodes[jn].parent;
                if (joint_of[jn] == ji and (par < 0 or joint_of[@intCast(par)] < 0)) {
                    md.root_joint = @intCast(ji);
                    break;
                }
            } else {
                for (joints.items[0..searched], 0..) |jn, ji| if (joint_of[jn] == ji) {
                    md.root_joint = @intCast(ji);
                    break;
                };
                var par = md.nodes[joints.items[md.root_joint]].parent;
                while (par >= 0) : (par = md.nodes[@intCast(par)].parent) {
                    if (joint_of[@intCast(par)] >= 0) md.root_joint = @intCast(joint_of[@intCast(par)]);
                }
            }
            md.character_root = skins_count > 0;
        }

        var mesh_src: std.ArrayList(u32) = .empty;
        var mesh_skins: std.ArrayList(i32) = .empty;
        const static_users = try args.a.alloc(u32, args.g.meshes_count);
        @memset(static_users, 0);
        for (md.nodes, map_of) |nd, mo| if (nd.mesh >= 0 and mo < 0) {
            static_users[@intCast(nd.mesh)] += 1;
        };
        for (0..args.g.meshes_count) |mi| {
            try mesh_src.append(args.a, @intCast(mi));
            try mesh_skins.append(args.a, -1);
        }
        for (md.nodes, map_of) |*nd, mo| {
            if (nd.mesh < 0 or mo < 0) continue;
            const m: usize = @intCast(nd.mesh);
            const y = maps.items[@intCast(mo)];
            const same: ?usize = for (mesh_src.items, mesh_skins.items, 0..) |src_m, ms, k| {
                if (src_m != mesh_src.items[m] or ms < 0) continue;
                const x = maps.items[@intCast(ms)];
                const same_bind = if (x.bind) |xb| (if (y.bind) |yb| nearMat(xb, yb) else false) else y.bind == null;
                if (same_bind and std.mem.eql(u16, x.joints, y.joints)) break k;
            } else null;
            if (same) |k| {
                nd.mesh = @intCast(k);
            } else if (mesh_skins.items[m] < 0 and (mo < skins_count or static_users[m] == 0)) {
                mesh_skins.items[m] = mo;
            } else {
                nd.mesh = @intCast(mesh_src.items.len);
                try mesh_src.append(args.a, mesh_src.items[m]);
                try mesh_skins.append(args.a, mo);
            }
        }
        const kept_of = try args.a.alloc(i32, mesh_src.items.len);
        @memset(kept_of, -1);
        for (md.nodes) |nd| if (nd.mesh >= 0) {
            kept_of[@intCast(nd.mesh)] = 0;
        };
        var kept: usize = 0;
        for (kept_of, 0..) |*ko, k| if (ko.* == 0) {
            ko.* = @intCast(kept);
            mesh_src.items[kept] = mesh_src.items[k];
            mesh_skins.items[kept] = mesh_skins.items[k];
            kept += 1;
        };
        mesh_src.shrinkRetainingCapacity(kept);
        mesh_skins.shrinkRetainingCapacity(kept);
        for (md.nodes) |*nd| if (nd.mesh >= 0) {
            nd.mesh = kept_of[@intCast(nd.mesh)];
        };
        md.meshes = try args.a.alloc(Mesh, mesh_src.items.len);
        var warned_influences = false;
        for (md.meshes, mesh_src.items, mesh_skins.items) |*mesh, src_m, ms| {
            const skin: ?SkinMap = if (ms >= 0) maps.items[@intCast(ms)] else if (skins_count > 0) maps.items[0] else null;
            try buildMesh(.{ .a = args.a, .src = &args.g.meshes[src_m], .g = args.g, .rel = args.rel, .skin = skin, .rigid_to_node_joint = ms >= skins_count, .out = mesh, .warned_influences = &warned_influences, .diag = args.diag });
        }

        try md.buildSkeleton(.{ .a = args.a, .world = world, .xf = if (corrected) args.xf else null });
        if (md.skeleton) |*sk| {
            const rows = try args.a.alloc(anim_pose.Rows, sk.joints);
            var arena: anim_pose.PoseArena = undefined;
            arena.reset();
            sk.palette(arena.pose(sk), rows);
            md.rest_palette = rows;
        }
        const lod_node = try args.a.alloc(bool, md.nodes.len);
        @memset(lod_node, false);
        try attachNodeLods(args.a, md, args.g, world, lod_node);
        var insts: std.ArrayList(Instance) = .empty;
        for (md.nodes, 0..) |nd, ni| {
            if (nd.mesh < 0 or lod_node[ni]) continue;
            const mesh = &md.meshes[@intCast(nd.mesh)];
            const skinned = mesh.skinned();
            if (skinned and md.skin == null) {
                problem(args.diag, "model: {s}: mesh '{s}' has joints but the file has no skin\n", .{ args.rel, mesh.name });
                return error.Invalid;
            }
            const off = if (skinned) Mat4.identity else world[ni];
            try insts.append(args.a, .{ .mesh = @intCast(nd.mesh), .node = @intCast(ni), .offset = off });
            const inst = &insts.items[insts.items.len - 1];
            if (!skinned) {
                inst.bounds = mesh.bounds.transformed(off);
                md.bounds.grow(inst.bounds.min);
                md.bounds.grow(inst.bounds.max);
                continue;
            }
            const pal = md.rest_palette;
            for (mesh.vertices, 0..) |v, vi| {
                var acc: [3]f32 = @splat(0);
                for ([_][]const SkinVertex{ mesh.skin_vertices, mesh.skin_vertices1 }) |set| {
                    if (set.len == 0) continue;
                    for (set[vi].joints, set[vi].weights) |j, wt| {
                        if (wt == 0 or j >= pal.len) continue;
                        const r = pal[j];
                        const k = @as(f32, @floatFromInt(wt)) / 255.0;
                        for (0..3) |row| acc[row] += k * (r[row * 4] * v.pos[0] + r[row * 4 + 1] * v.pos[1] + r[row * 4 + 2] * v.pos[2] + r[row * 4 + 3]);
                    }
                }
                inst.bounds.grow(.{ .x = acc[0], .y = acc[1], .z = acc[2] });
            }
            md.bounds.grow(inst.bounds.min);
            md.bounds.grow(inst.bounds.max);
        }
        md.instances = insts.items;

        errdefer for (md.meshes) |*mesh| lod.drop(args.gpa, mesh);
        for (md.meshes) |*mesh| {
            if (mesh.lod_levels == 1 and mesh.morph == null) try args.lod.generate(args.gpa, mesh);
        }
        md.lod_built = args.lod.wanted();
        md.sumLods();

        for (md.meshes) |mesh| if (mesh.morph) |m| {
            if (md.morph_reach.len != 0 and md.morph_reach.len != m.targets) {
                problem(args.diag, "model: {s}: its meshes have {d} and {d} morph targets, and an entity has one set of weights\n", .{ args.rel, md.morph_reach.len, m.targets });
                return error.Unsupported;
            }
            if (md.morph_reach.len == 0) md.morph_reach = try args.a.alloc(f32, m.targets);
        };
        if (md.morph_reach.len > 0) {
            for (0..args.g.meshes_count) |mi| {
                const gm = &args.g.meshes[mi];
                if (gm.primitives_count == 0 or gm.primitives[0].targets_count != md.morph_reach.len or gm.target_names_count != md.morph_reach.len) continue;
                const names = try args.a.alloc([]const u8, gm.target_names_count);
                for (names, 0..) |*n, i| n.* = try args.a.dupe(u8, std.mem.span(gm.target_names[i]));
                md.morph_names = names;
                break;
            }
            const reach: []f32 = @constCast(md.morph_reach);
            @memset(reach, 0);
            for (md.meshes) |mesh| if (mesh.morph) |m| for (reach, m.target_reach) |*r, x| {
                r.* = @max(r.*, x);
            };
        }

        // Animations.
        md.clips = try args.a.alloc(Clip, args.g.animations_count);
        for (md.clips, 0..) |*clip, i| try buildClip(.{ .a = args.a, .md = md, .src = &args.g.animations[i], .g = args.g, .out = clip, .keep_raw = args.keep_raw });
        const clip_names = try args.a.alloc([]const u8, md.clips.len);
        for (clip_names, md.clips) |*n, clip| n.* = clip.name;
        try nameClips(.{ .a = args.a, .path = args.rel, .names = clip_names });
        for (clip_names, md.clips) |n, *clip| clip.name = n;
        for (md.clips) |clip| md.morph_clips = md.morph_clips or clip.morph != null;
        try md.buildAnimBounds(args.a);
    }

    fn promoteAnimatedNodes(md: *const Model, o: struct { a: std.mem.Allocator, g: *c.cgltf_data, world: []const Mat4, joint_of: []i32, joints: *std.ArrayList(u32), ibm: *std.ArrayList(Mat4), maps: *std.ArrayList(SkinMap), map_of: []i32 }) LoadError!void {
        const animated = try o.a.alloc(bool, md.nodes.len);
        @memset(animated, false);
        for (0..o.g.animations_count) |ai| {
            const an = &o.g.animations[ai];
            for (0..an.channels_count) |ci| {
                const ch = &an.channels[ci];
                const node = ch.target_node orelse continue;
                switch (ch.target_path) {
                    c.cgltf_animation_path_type_translation, c.cgltf_animation_path_type_rotation, c.cgltf_animation_path_type_scale => {},
                    else => continue,
                }
                const ni = c.cgltf_node_index(o.g, node);
                if (o.joint_of[ni] < 0) animated[ni] = true;
            }
        }
        const moved = try o.a.alloc(bool, md.nodes.len);
        for (md.order) |ni| {
            const nd = md.nodes[ni];
            moved[ni] = animated[ni] or (nd.parent >= 0 and moved[@intCast(nd.parent)]);
            const rigid_mesh = moved[ni] and nd.mesh >= 0 and nd.skin < 0;
            if (!animated[ni] and !rigid_mesh) continue;
            o.joint_of[ni] = @intCast(o.joints.items.len);
            try o.joints.append(o.a, ni);
            try o.ibm.append(o.a, o.world[ni].inverseAffine());
            if (!rigid_mesh) continue;
            const table = try o.a.alloc(u16, 1);
            table[0] = @intCast(o.joint_of[ni]);
            o.map_of[ni] = @intCast(o.maps.items.len);
            try o.maps.append(o.a, .{ .joints = table, .bind = if (nearMat(o.world[ni], Mat4.identity)) null else o.world[ni] });
        }
    }

    fn buildAnimBounds(md: *Model, a: std.mem.Allocator) LoadError!void {
        md.anim_bounds = md.bounds;
        const sk = if (md.skeleton) |*s| s else return;
        const gpa = fileio.alloc;
        const nj: usize = sk.joints;
        const boxes = try gpa.alloc(Aabb, nj);
        defer gpa.free(boxes);
        @memset(boxes, .{});
        var any = false;
        for (md.meshes) |*mesh| {
            if (!mesh.skinned()) continue;
            for (mesh.vertices, 0..) |v, vi| {
                for ([_][]const SkinVertex{ mesh.skin_vertices, mesh.skin_vertices1 }) |set| {
                    if (set.len == 0) continue;
                    for (set[vi].joints, set[vi].weights) |j, wt| {
                        if (wt == 0 or j >= nj) continue;
                        boxes[j].grow(.{ .x = v.pos[0], .y = v.pos[1], .z = v.pos[2] });
                        any = true;
                    }
                }
            }
        }
        if (!any) return;
        const rows = try gpa.alloc(anim_pose.Rows, nj);
        defer gpa.free(rows);
        var arena: anim_pose.PoseArena = undefined;
        var roots: std.ArrayList(RootBounds) = .empty;
        for (sk.parent, 0..) |p, j| if (p < 0) try roots.append(a, .{ .joint = @intCast(j), .box = .{} });
        var free = Aabb{};
        for (0..roots.items.len + 1) |pass| {
            const lock: ?usize = if (pass == 0) null else roots.items[pass - 1].joint;
            const out = if (lock == null) &free else &roots.items[pass - 1].box;
            for (md.clips) |*clip| {
                const n: usize = @max(2, @as(usize, @intFromFloat(@ceil(clip.duration * 30))) + 1);
                const j0 = if (lock) |rj| clip.baked.sampleJoint(rj, 0) else null;
                for (0..n) |k| {
                    arena.reset();
                    const pose = arena.pose(sk);
                    clip.baked.sample(pose, clip.duration * @as(f32, @floatFromInt(k)) / @as(f32, @floatFromInt(n - 1)));
                    if (j0) |r0| sk.holdHorizontal(pose, lock.?, r0.t);
                    sk.palette(pose, rows);
                    for (boxes, rows) |b, r| {
                        if (b.isEmpty()) continue;
                        for (0..8) |ci| {
                            const x = if (ci & 1 != 0) b.max.x else b.min.x;
                            const y = if (ci & 2 != 0) b.max.y else b.min.y;
                            const z = if (ci & 4 != 0) b.max.z else b.min.z;
                            out.grow(.{
                                .x = r[0] * x + r[1] * y + r[2] * z + r[3],
                                .y = r[4] * x + r[5] * y + r[6] * z + r[7],
                                .z = r[8] * x + r[9] * y + r[10] * z + r[11],
                            });
                        }
                    }
                }
            }
        }
        for (roots.items) |*rb| {
            for ([_]Aabb{ md.bounds, free }) |b| if (!b.isEmpty()) {
                rb.box.grow(b.min);
                rb.box.grow(b.max);
            };
            if (rb.box.isEmpty()) continue;
            md.anim_bounds.grow(rb.box.min);
            md.anim_bounds.grow(rb.box.max);
        }
        md.root_bounds = roots.items;
    }

    fn buildSkeleton(md: *Model, args: struct { a: std.mem.Allocator, world: []const Mat4, xf: ?Mat4 }) LoadError!void {
        const a = args.a;
        const world = args.world;
        const sk = md.skin orelse return;
        const nj = sk.joints.len;
        const joint_of = try a.alloc(i32, md.nodes.len);
        @memset(joint_of, -1);
        for (sk.joints, 0..) |nd, j| {
            if (joint_of[nd] < 0) joint_of[nd] = @intCast(j);
        }
        const rank = try a.alloc(u32, md.nodes.len);
        for (md.order, 0..) |ni, r| rank[ni] = @intCast(r);
        const parent = try a.alloc(i16, nj);
        const base = try a.alloc(anim_pose.Rows, nj);
        var has_base: anim_pose.JointBits = 0;
        for (sk.joints, 0..) |nd, j| {
            base[j] = anim_pose.identity_rows;
            if (joint_of[nd] != j) {
                parent[j] = @intCast(joint_of[nd]);
                continue;
            }
            var p = md.nodes[nd].parent;
            const direct = p;
            while (p >= 0 and joint_of[@intCast(p)] < 0) p = md.nodes[@intCast(p)].parent;
            parent[j] = if (p >= 0) @intCast(joint_of[@intCast(p)]) else -1;
            if (direct >= 0 and direct != p) {
                const pw = world[@intCast(direct)];
                const rel_m = if (p >= 0) world[@intCast(p)].inverseAffine().mul(pw) else pw;
                base[j] = rel_m.rows3x4();
                has_base |= @as(anim_pose.JointBits, 1) << @intCast(j);
            } else if (direct < 0) if (args.xf) |xf| {
                base[j] = xf.rows3x4();
                has_base |= @as(anim_pose.JointBits, 1) << @intCast(j);
            };
        }
        const order = try a.alloc(u16, nj);
        for (order, 0..) |*o, i| o.* = @intCast(i);
        std.mem.sort(u16, order, RankCtx{ .rank = rank, .joints = sk.joints }, RankCtx.lt);
        const ibm = try a.alloc(anim_pose.Rows, nj);
        for (ibm, sk.inverse_bind) |*o, m| o.* = m.rows3x4();
        const ng = anim_pose.groupsFor(nj);
        const ibm_groups = try a.alloc([12]anim_pose.Vec4, ng);
        for (ibm_groups, 0..) |*gr, gi| {
            for (0..12) |k| {
                var v: anim_pose.Vec4 = @splat(0);
                for (0..4) |l| {
                    const j = gi * 4 + l;
                    const x: f32 = if (j < nj) ibm[j][k] else anim_pose.identity_rows[k];
                    anim_pose.kernel.laneSet(&v, l, x);
                }
                gr[k] = v;
            }
        }
        const rest = try a.alloc(anim_pose.Group, ng);
        @memset(rest, anim_pose.Group.identity);
        for (sk.joints, 0..) |nd, j| {
            if (joint_of[nd] != j) continue;
            const n = md.nodes[nd];
            const v = anim_pose.Pose.JointTrs{ .r = .{ n.r.x, n.r.y, n.r.z, n.r.w }, .t = .{ n.t.x, n.t.y, n.t.z }, .s = .{ n.s.x, n.s.y, n.s.z } };
            (anim_pose.Pose{ .groups = rest }).setJoint(j, v);
        }
        const names = try a.alloc([]const u8, nj);
        var repeated: std.ArrayList(u8) = .empty;
        var example: []const u8 = "";
        for (sk.joints, names, 0..) |nd, *out, j| {
            const first: usize = @intCast(joint_of[nd]);
            if (first != j) {
                out.* = names[first];
                continue;
            }
            const name = md.nodes[nd].name;
            var others: u32 = 0;
            var earlier = false;
            for (sk.joints, 0..) |other, k| {
                if (joint_of[other] != k or other == nd or !std.mem.eql(u8, md.nodes[other].name, name)) continue;
                others += 1;
                earlier = earlier or k < j;
            }
            if (others == 0 or name.len == 0) {
                out.* = name;
                continue;
            }
            var r = j;
            while (parent[r] >= 0) r = @intCast(parent[r]);
            out.* = try a.print("{s}/{s}", .{ md.nodes[sk.joints[r]].name, name });
            if (example.len == 0) example = out.*;
            if (!earlier) try repeated.print(a, "{s}'{s}'", .{ if (repeated.items.len > 0) ", " else "", name });
        }
        md.joint_names = names;
        if (repeated.items.len > 0) {
            md.joint_name_warning = try a.print("model: {s}: more than one armature has joints named {s}: name one as '<root joint>/<joint>', such as '{s}'\n", .{ md.path, repeated.items, example });
            log.warn("{s}", .{md.joint_name_warning});
        }
        md.skeleton = .{
            .joints = @intCast(nj),
            .parent = parent,
            .order = order,
            .has_base = has_base,
            .base = base,
            .inverse_bind = ibm,
            .inverse_bind_groups = ibm_groups,
            .rest = rest,
            .root_joint = @intCast(md.root_joint),
        };
    }
};

/// The meshes the engine makes itself, by their names after `builtin:`. Each has one surface, `builtin`, and one
/// node, named as the mesh (`builtin:sphere`), for `Mesh3D.materials` and `Mesh3D.hidden_nodes`. All but the ground
/// are 1 m across, grey, with normals, tangents and texture coordinates:
///
/// - `cube`: a cube with its base on y = 0. Each face maps the whole texture.
/// - `sphere`: a sphere of diameter 1 with its base on y = 0. The texture wraps around y once, its top row at the top
///   pole and its left and right edges meeting at the back (-z).
/// - `cylinder`: 1 m tall and 1 m across, standing along y with its base on y = 0. The side maps the texture as the
///   sphere does; each cap maps it whole, seen from outside.
/// - `capsule`: 1 m tall and 0.5 m across, standing along y with its base on y = 0. The texture wraps as on the sphere,
///   spread along the length of its outline.
/// - `plane`: 1 x 1 m on y = 0, centred on the origin, facing up (+y). The texture's top is towards -z.
/// - `quad`: 1 x 1 m on z = 0, centred on the origin, facing +z, the way a sign or a billboard faces the camera. The
///   texture's top is up (+y).
/// - `ground`: a 2 x 2 m flagstone plane on y = 0 (scale it with `Transform3D`; the texture repeats every metre).
///
/// The sphere, the cylinder and the capsule draw one side: from inside they show nothing, as do the plane and the
/// quad from behind. Their factors are the neutral ones of glTF; the grey and the stone are what a mesh without a
/// material shows (`Material.bare`).
pub const Builtin = enum { cube, sphere, cylinder, capsule, plane, quad, ground };

pub const builtin_names = blk: {
    const tags = @typeInfo(Builtin).@"enum".field_names;
    var names: [tags.len][]const u8 = undefined;
    for (&names, tags) |*n, t| n.* = "builtin:" ++ t;
    break :blk names;
};

const builtin_list = blk: {
    var list: []const u8 = "";
    for (builtin_names, 0..) |n, i| list = list ++ (if (i > 0) " " else "") ++ n;
    break :blk list;
};

const Ring = struct { r: f32, y: f32, nr: f32, ny: f32, v: f32 };

const around = 32;

fn lathe(o: struct { a: std.mem.Allocator, verts: *std.ArrayList(Vertex), idx: *std.ArrayList(u32), rings: []const Ring }) !void {
    const base: u32 = @intCast(o.verts.items.len);
    for (o.rings) |rg| {
        for (0..around + 1) |j| {
            const fj: f32 = @floatFromInt(j);
            const u = if (rg.r == 0) (fj + 0.5) / around else fj / around;
            const phi = u * 2 * std.math.pi;
            const dx = -@sin(phi);
            const dz = -@cos(phi);
            try o.verts.append(o.a, .{ .pos = .{ rg.r * dx, rg.y, rg.r * dz }, .normal = .{ rg.nr * dx, rg.ny, rg.nr * dz }, .tangent = .{ 1, 0, 0, 1 }, .uv = .{ u, rg.v } });
        }
    }
    const w = around + 1;
    for (0..o.rings.len - 1) |i| {
        for (0..around) |j| {
            const p: u32 = @intCast(i * w + j);
            const q: u32 = p + w;
            if (o.rings[i].r > 0) try o.idx.appendSlice(o.a, &.{ base + p, base + q + 1, base + p + 1 });
            if (o.rings[i + 1].r > 0) try o.idx.appendSlice(o.a, &.{ base + p, base + q, base + q + 1 });
        }
    }
}

fn disc(o: struct { a: std.mem.Allocator, verts: *std.ArrayList(Vertex), idx: *std.ArrayList(u32), y: f32, up: bool }) !void {
    const base: u32 = @intCast(o.verts.items.len);
    const ny: f32 = if (o.up) 1 else -1;
    try o.verts.append(o.a, .{ .pos = .{ 0, o.y, 0 }, .normal = .{ 0, ny, 0 }, .tangent = .{ 1, 0, 0, 1 }, .uv = .{ 0.5, 0.5 } });
    for (0..around) |j| {
        const phi = @as(f32, @floatFromInt(j)) / around * 2 * std.math.pi;
        const x = -0.5 * @sin(phi);
        const z = -0.5 * @cos(phi);
        try o.verts.append(o.a, .{ .pos = .{ x, o.y, z }, .normal = .{ 0, ny, 0 }, .tangent = .{ 1, 0, 0, 1 }, .uv = .{ x + 0.5, if (o.up) 0.5 + z else 0.5 - z } });
    }
    for (0..around) |j| {
        const p: u32 = base + 1 + @as(u32, @intCast(j));
        const q: u32 = base + 1 + @as(u32, @intCast((j + 1) % around));
        try o.idx.appendSlice(o.a, if (o.up) &.{ base, p, q } else &.{ base, q, p });
    }
}

fn builtin(gpa: std.mem.Allocator, name: []const u8, diag: ?*Diag) LoadError!Model {
    const kind = std.meta.stringToEnum(Builtin, name["builtin:".len..]) orelse {
        problem(diag, "model: unknown builtin '{s}' (the builtins: {s})\n", .{ name, builtin_list });
        return error.NotFound;
    };
    var arena = std.heap.ArenaAllocator.init(gpa);
    errdefer arena.deinit();
    const a = arena.allocator();
    var verts: std.ArrayList(Vertex) = .empty;
    var idx: std.ArrayList(u32) = .empty;
    switch (kind) {
        .ground => {
            const uvs: f32 = 12;
            const corners = [4][2]f32{ .{ -1, -1 }, .{ 1, -1 }, .{ 1, 1 }, .{ -1, 1 } };
            for (corners) |c2| try verts.append(a, .{ .pos = .{ c2[0], 0, c2[1] }, .normal = .{ 0, 1, 0 }, .tangent = .{ 1, 0, 0, -1 }, .uv = .{ c2[0] * uvs, c2[1] * uvs } });
            try idx.appendSlice(a, &.{ 0, 2, 1, 0, 3, 2 });
        },
        .cube => {
            const faces = [6][3]Vec3{
                .{ Vec3.up, Vec3.right, .{ .z = -1 } },
                .{ .{ .y = -1 }, Vec3.right, .{ .z = 1 } },
                .{ Vec3.right, .{ .z = -1 }, Vec3.up },
                .{ .{ .x = -1 }, .{ .z = 1 }, Vec3.up },
                .{ .{ .z = 1 }, Vec3.right, Vec3.up },
                .{ .{ .z = -1 }, .{ .x = -1 }, Vec3.up },
            };
            for (faces) |f| {
                const n = f[0];
                const u = f[1];
                const v = f[2];
                const base: u32 = @intCast(verts.items.len);
                for ([4][2]f32{ .{ -1, -1 }, .{ 1, -1 }, .{ 1, 1 }, .{ -1, 1 } }) |c2| {
                    const p = n.scale(0.5).add(u.scale(c2[0] * 0.5)).add(v.scale(c2[1] * 0.5)).add(Vec3.v(0, 0.5, 0));
                    try verts.append(a, .{ .pos = .{ p.x, p.y, p.z }, .normal = .{ n.x, n.y, n.z }, .tangent = .{ u.x, u.y, u.z, 1 }, .uv = .{ c2[0] * 0.5 + 0.5, c2[1] * 0.5 + 0.5 } });
                }
                try idx.appendSlice(a, &.{ base, base + 1, base + 2, base, base + 2, base + 3 });
            }
        },
        .plane, .quad => {
            for ([4][2]f32{ .{ -0.5, -0.5 }, .{ 0.5, -0.5 }, .{ 0.5, 0.5 }, .{ -0.5, 0.5 } }) |c2| {
                const uv = [2]f32{ c2[0] + 0.5, 0.5 - c2[1] };
                try verts.append(a, if (kind == .plane)
                    .{ .pos = .{ c2[0], 0, -c2[1] }, .normal = .{ 0, 1, 0 }, .tangent = .{ 1, 0, 0, 1 }, .uv = uv }
                else
                    .{ .pos = .{ c2[0], c2[1], 0 }, .normal = .{ 0, 0, 1 }, .tangent = .{ 1, 0, 0, 1 }, .uv = uv });
            }
            try idx.appendSlice(a, &.{ 0, 1, 2, 0, 2, 3 });
        },
        .sphere => {
            const rows = 16;
            var rings: [rows + 1]Ring = undefined;
            for (&rings, 0..) |*rg, i| {
                const t = @as(f32, @floatFromInt(i)) / rows;
                const th = t * std.math.pi;
                rg.* = .{ .r = if (i == 0 or i == rows) 0 else 0.5 * @sin(th), .y = 0.5 + 0.5 * @cos(th), .nr = @sin(th), .ny = @cos(th), .v = t };
            }
            try lathe(.{ .a = a, .verts = &verts, .idx = &idx, .rings = &rings });
        },
        .cylinder => {
            try lathe(.{ .a = a, .verts = &verts, .idx = &idx, .rings = &.{ .{ .r = 0.5, .y = 1, .nr = 1, .ny = 0, .v = 0 }, .{ .r = 0.5, .y = 0, .nr = 1, .ny = 0, .v = 1 } } });
            try disc(.{ .a = a, .verts = &verts, .idx = &idx, .y = 1, .up = true });
            try disc(.{ .a = a, .verts = &verts, .idx = &idx, .y = 0, .up = false });
        },
        .capsule => {
            const cap = 8;
            const r: f32 = 0.25;
            const length = std.math.pi * r + (1 - 2 * r);
            var rings: [2 * (cap + 1)]Ring = undefined;
            for (0..2) |half| for (0..cap + 1) |i| {
                const t = @as(f32, @floatFromInt(half * cap + i)) / (2 * cap);
                const th = t * std.math.pi;
                const mid: f32 = if (half == 0) 1 - r else r;
                const arc = if (half == 0) th * r else th * r + (1 - 2 * r);
                const pole = (half == 0 and i == 0) or (half == 1 and i == cap);
                rings[half * (cap + 1) + i] = .{ .r = if (pole) 0 else r * @sin(th), .y = mid + r * @cos(th), .nr = @sin(th), .ny = @cos(th), .v = arc / length };
            };
            try lathe(.{ .a = a, .verts = &verts, .idx = &idx, .rings = &rings });
        },
    }
    switch (kind) {
        .ground, .cube => {},
        else => computeTangents(verts.items, idx.items, 0),
    }
    var bounds = Aabb{};
    for (verts.items) |v| bounds.grow(.{ .x = v.pos[0], .y = v.pos[1], .z = v.pos[2] });
    const is_ground = kind == .ground;
    var mat: Material = .{ .name = "builtin", .bare = .{ .base_color = if (is_ground) .{ 1, 1, 1, 1 } else .{ 0.3, 0.29, 0.28, 1 }, .metallic = 0, .roughness = 0.8 } };
    var images: []Image = &.{};
    if (is_ground) {
        const size = 1024;
        const px = try a.alloc(u8, size * size * 4);
        flagstones(px, size);
        images = try a.alloc(Image, 1);
        images[0] = .{ .name = "flagstones", .raw = px, .raw_w = size, .raw_h = size };
        mat.base_color_image = 0;
        mat.bare.?.roughness = 0.9;
    }
    return Model.ofMesh(.{ .arena = &arena, .name = name, .vertices = verts.items, .indices = idx.items, .bounds = bounds, .material = mat, .images = images });
}

/// Smooth value noise on a lattice of `period` texels (tileable over `size`).
fn vnoise(x: usize, y: usize, period: usize, size: usize) f32 {
    const n = size / period;
    const fx = @as(f32, @floatFromInt(x % period)) / @as(f32, @floatFromInt(period));
    const fy = @as(f32, @floatFromInt(y % period)) / @as(f32, @floatFromInt(period));
    const x0: u32 = @intCast((x / period) % n);
    const y0: u32 = @intCast((y / period) % n);
    const x1: u32 = @intCast((x / period + 1) % n);
    const y1: u32 = @intCast((y / period + 1) % n);
    const sx = fx * fx * (3 - 2 * fx);
    const sy = fy * fy * (3 - 2 * fy);
    const a = hash2(x0, y0) * (1 - sx) + hash2(x1, y0) * sx;
    const b = hash2(x0, y1) * (1 - sx) + hash2(x1, y1) * sx;
    return a * (1 - sy) + b * sy;
}

/// A tileable pattern of mossy flagstones with dark joints, as RGBA8. Joints and noise are smooth, so the
/// stones stay clean when a screen pixel is smaller than a texel (the texture is magnified near the camera).
fn flagstones(px: []u8, size: usize) void {
    const cells = 4;
    const cell = size / cells;
    const joint: f32 = @as(f32, @floatFromInt(size)) / 100.0;
    for (0..size) |y| {
        for (0..size) |x| {
            const cy = y / cell;
            // Every other row is shifted by half a stone.
            const sx = (x + (cy % 2) * (cell / 2)) % size;
            const sc = sx / cell;
            const h = hash2(@intCast(sc), @intCast(cy));
            const lx = sx % cell;
            const ly = y % cell;
            const edge: f32 = @floatFromInt(@min(@min(lx, cell - 1 - lx), @min(ly, cell - 1 - ly)));
            var v: f32 = 0.34 + 0.16 * h;
            v += 0.10 * (vnoise(x, y, size / 32, size) - 0.5) + 0.06 * (vnoise(x, y, size / 128, size) - 0.5);
            var r = v * (0.95 + 0.1 * h);
            var g = v * (0.95 + 0.06 * (1 - h));
            var b = v * 0.9;
            // Dark joints with a soft shoulder.
            const k = 0.42 + 0.58 * smooth01(edge / joint);
            r *= k;
            g *= k;
            b *= k;
            // Moss in the joints and low spots.
            const moss = std.math.clamp(0.35 * (1 - smooth01(edge / (joint * 3))) + 0.7 * (vnoise(x, y, size / 16, size) - 0.5), 0, 0.6);
            g += moss * 0.15;
            r -= moss * 0.05;
            const o = (y * size + x) * 4;
            px[o] = @intFromFloat(std.math.clamp(r, 0, 1) * 255);
            px[o + 1] = @intFromFloat(std.math.clamp(g, 0, 1) * 255);
            px[o + 2] = @intFromFloat(std.math.clamp(b, 0, 1) * 255);
            px[o + 3] = 255;
        }
    }
}

fn smooth01(t: f32) f32 {
    const cl = std.math.clamp(t, 0, 1);
    return cl * cl * (3 - 2 * cl);
}

fn hash2(x: u32, y: u32) f32 {
    var h: u32 = x *% 0x9e3779b1 +% y *% 0x85ebca6b;
    h ^= h >> 15;
    h *%= 0x2c1b3c6d;
    h ^= h >> 12;
    h *%= 0x297a2d39;
    h ^= h >> 15;
    return @as(f32, @floatFromInt(h & 0xffffff)) / 16777215.0;
}

fn dupeZ(a: std.mem.Allocator, s: ?[*:0]const u8) ![]const u8 {
    return if (s) |p| try a.dupe(u8, std.mem.span(p)) else "";
}

fn texMap(rel: []const u8, view: *allowzero const c.cgltf_texture_view) TexMap {
    var set = view.texcoord;
    var out: TexMap = .{};
    if (view.texture != null) if (view.texture.*.sampler) |sm| {
        out.sampler = .{
            .wrap_u = gltfWrap(sm.*.wrap_s),
            .wrap_v = gltfWrap(sm.*.wrap_t),
            .mag = if (sm.*.mag_filter == c.cgltf_filter_type_nearest) .nearest else .linear,
            .min = switch (sm.*.min_filter) {
                c.cgltf_filter_type_nearest, c.cgltf_filter_type_nearest_mipmap_nearest, c.cgltf_filter_type_nearest_mipmap_linear => .nearest,
                else => .linear,
            },
            .mip = switch (sm.*.min_filter) {
                c.cgltf_filter_type_nearest, c.cgltf_filter_type_linear => null,
                c.cgltf_filter_type_nearest_mipmap_nearest, c.cgltf_filter_type_linear_mipmap_nearest => .nearest,
                else => .linear,
            },
        };
    };
    if (view.has_transform != 0) {
        const t = view.transform;
        const cr = @cos(t.rotation);
        const sr = @sin(t.rotation);
        out.rows = .{ .{ cr * t.scale[0], sr * t.scale[1], t.offset[0] }, .{ -sr * t.scale[0], cr * t.scale[1], t.offset[1] } };
        if (t.has_texcoord != 0) set = t.texcoord;
    }
    if (set > 1) {
        log.warn("model: {s}: a texture reads TEXCOORD_{d}, the engine reads TEXCOORD_0 and TEXCOORD_1: it reads TEXCOORD_0\n", .{ rel, set });
        set = 0;
    }
    out.set = @intCast(@max(set, 0));
    return out;
}

fn gltfWrap(w: c.cgltf_wrap_mode) TexSampler.Wrap {
    return switch (w) {
        c.cgltf_wrap_mode_clamp_to_edge => .clamp,
        c.cgltf_wrap_mode_mirrored_repeat => .mirror,
        else => .repeat,
    };
}

fn imageOf(g: *c.cgltf_data, tex: ?*c.cgltf_texture) u32 {
    const t = tex orelse return none;
    const im = t.image orelse return none;
    return @intCast(c.cgltf_image_index(g, im));
}

fn decompose(mat: [16]f32, t: *Vec3, r: *Quat, s: *Vec3) void {
    const m: Mat4 = .{ .m = mat };
    t.* = m.position();
    const x = m.axis(0);
    const y = m.axis(1);
    const z = m.axis(2);
    s.* = .{ .x = x.length(), .y = y.length(), .z = z.length() };
    const nx = if (s.x > 0) x.scale(1 / s.x) else Vec3.right;
    const ny = if (s.y > 0) y.scale(1 / s.y) else Vec3.up;
    const nz = if (s.z > 0) z.scale(1 / s.z) else Vec3{ .z = 1 };
    r.* = Quat.fromBasis(nx, ny, nz);
}

const max_sets = 8;

fn quantiseWeights(w: []const f32) [8]u8 {
    var wn: [8]f32 = @splat(0);
    var sum: f32 = 0;
    for (w) |x| sum += x;
    if (sum > 1e-6) {
        for (w, 0..) |x, k| wn[k] = x / sum;
    } else wn[0] = 1;
    var q: [8]u8 = @splat(0);
    var acc: i32 = 0;
    var big: usize = 0;
    for (0..w.len) |k| {
        q[k] = @intFromFloat(@round(std.math.clamp(wn[k], 0, 1) * 255));
        acc += q[k];
        if (wn[k] > wn[big]) big = k;
    }
    q[big] = @intCast(std.math.clamp(@as(i32, q[big]) + 255 - acc, 0, 255));
    return q;
}

fn buildMesh(o: struct { a: std.mem.Allocator, src: *allowzero c.cgltf_mesh, g: *c.cgltf_data, rel: []const u8, skin: ?SkinMap, rigid_to_node_joint: bool = false, out: *Mesh, warned_influences: *bool, diag: ?*Diag }) LoadError!void {
    var verts: std.ArrayList(Vertex) = .empty;
    var skin_verts: std.ArrayList(SkinVertex) = .empty;
    var skin_verts1: std.ArrayList(SkinVertex) = .empty;
    var indices: std.ArrayList(u32) = .empty;
    var prims: std.ArrayList(Primitive) = .empty;
    var any_skin = false;
    var all_skin = true;
    var bounds = Aabb{};
    var targets: u32 = 0;
    var deltas: std.ArrayList(MorphDelta) = .empty;
    defer deltas.deinit(fileio.alloc);
    for (0..o.src.primitives_count) |pi| {
        const p = &o.src.primitives[pi];
        if (p.type != c.cgltf_primitive_type_triangles) {
            log.warn("model: {s}: mesh '{s}' has a primitive that is not a triangle list (skipped)\n", .{ o.rel, if (o.src.name != null) std.mem.span(o.src.name) else "?" });
            continue;
        }
        var pos_acc: ?*c.cgltf_accessor = null;
        var nor_acc: ?*c.cgltf_accessor = null;
        var tan_acc: ?*c.cgltf_accessor = null;
        var uv_acc: ?*c.cgltf_accessor = null;
        var uv1_acc: ?*c.cgltf_accessor = null;
        var color_acc: ?*c.cgltf_accessor = null;
        var joint_accs: [max_sets]?*c.cgltf_accessor = @splat(null);
        var weight_accs: [max_sets]?*c.cgltf_accessor = @splat(null);
        for (0..p.attributes_count) |ai| {
            const at = &p.attributes[ai];
            if (at.type == c.cgltf_attribute_type_joints and at.index < max_sets) joint_accs[@intCast(at.index)] = at.data;
            if (at.type == c.cgltf_attribute_type_weights and at.index < max_sets) weight_accs[@intCast(at.index)] = at.data;
            if (at.type == c.cgltf_attribute_type_texcoord and at.index == 1) uv1_acc = at.data;
            if (at.index != 0) continue;
            switch (at.type) {
                c.cgltf_attribute_type_position => pos_acc = at.data,
                c.cgltf_attribute_type_normal => nor_acc = at.data,
                c.cgltf_attribute_type_tangent => tan_acc = at.data,
                c.cgltf_attribute_type_texcoord => uv_acc = at.data,
                c.cgltf_attribute_type_color => color_acc = at.data,
                else => {},
            }
        }
        const pa = pos_acc orelse return error.Invalid;
        const n = pa.count;
        const base: u32 = @intCast(verts.items.len);
        try verts.resize(o.a, verts.items.len + n);
        const vs = verts.items[base..];
        const tmp = try o.a.alloc(f32, n * 4);
        defer o.a.free(tmp);
        _ = c.cgltf_accessor_unpack_floats(pa, tmp.ptr, n * 3);
        for (vs, 0..) |*v, i| {
            v.* = std.mem.zeroes(Vertex);
            v.pos = .{ tmp[i * 3], tmp[i * 3 + 1], tmp[i * 3 + 2] };
            bounds.grow(.{ .x = v.pos[0], .y = v.pos[1], .z = v.pos[2] });
        }
        if (nor_acc) |na| {
            _ = c.cgltf_accessor_unpack_floats(na, tmp.ptr, n * 3);
            for (vs, 0..) |*v, i| v.normal = .{ tmp[i * 3], tmp[i * 3 + 1], tmp[i * 3 + 2] };
        }
        if (uv_acc) |ua| {
            _ = c.cgltf_accessor_unpack_floats(ua, tmp.ptr, n * 2);
            for (vs, 0..) |*v, i| v.uv = .{ tmp[i * 2], tmp[i * 2 + 1] };
        }
        for (vs) |*v| {
            v.uv1 = v.uv;
            v.color = @splat(65535);
        }
        if (uv1_acc) |ua| {
            _ = c.cgltf_accessor_unpack_floats(ua, tmp.ptr, n * 2);
            for (vs, 0..) |*v, i| v.uv1 = .{ tmp[i * 2], tmp[i * 2 + 1] };
        }
        if (color_acc) |ca| {
            const comps: usize = if (ca.type == c.cgltf_type_vec3) 3 else 4;
            _ = c.cgltf_accessor_unpack_floats(ca, tmp.ptr, n * comps);
            for (vs, 0..) |*v, i| for (0..comps) |k| {
                v.color[k] = @intFromFloat(@round(std.math.clamp(tmp[i * comps + k], 0, 1) * 65535));
            };
        }
        if (tan_acc) |ta| {
            _ = c.cgltf_accessor_unpack_floats(ta, tmp.ptr, n * 4);
            for (vs, 0..) |*v, i| v.tangent = .{ tmp[i * 4], tmp[i * 4 + 1], tmp[i * 4 + 2], tmp[i * 4 + 3] };
        }
        // Indices, offset to this primitive's vertices.
        const first_index: u32 = @intCast(indices.items.len);
        var idx_count: usize = n;
        if (p.indices) |ia| idx_count = ia.*.count;
        try indices.resize(o.a, indices.items.len + idx_count);
        const is = indices.items[first_index..];
        if (p.indices) |ia| {
            _ = c.cgltf_accessor_unpack_indices(ia, is.ptr, 4, idx_count);
        } else for (is, 0..) |*x, i| {
            x.* = @intCast(i);
        }
        for (is) |*x| {
            if (x.* >= n) return error.Invalid;
            x.* += base;
        }
        if (nor_acc == null) computeNormals(vs, is, base);
        if (tan_acc == null) computeTangents(vs, is, base);
        if (p.targets_count > 0) {
            if (targets != 0 and targets != p.targets_count) {
                problem(o.diag, "model: {s}: the primitives of mesh '{s}' have different numbers of morph targets\n", .{ o.rel, if (o.src.name != null) std.mem.span(o.src.name) else "?" });
                return error.Invalid;
            }
            targets = @intCast(p.targets_count);
            try readTargets(p, base, n, &deltas, o.diag);
        }

        var sets: usize = 0;
        while (sets < max_sets and joint_accs[sets] != null and weight_accs[sets] != null) sets += 1;
        if (sets > 0) {
            any_skin = true;
            const table: []const u16 = if (o.skin) |s| s.joints else &.{};
            const njoints: u32 = @intCast(table.len);
            try skin_verts.resize(o.a, base + n);
            const sv = skin_verts.items[base..];
            const wide = sets > 1;
            if (wide) {
                const old = skin_verts1.items.len;
                try skin_verts1.resize(o.a, base + n);
                @memset(skin_verts1.items[old..], std.mem.zeroes(SkinVertex));
            }
            const sv1 = if (wide) skin_verts1.items[base..] else sv[0..0];
            const wtmp = try o.a.alloc(f32, n * 4);
            defer o.a.free(wtmp);
            const wsets = try o.a.alloc(f32, n * sets * 4);
            defer o.a.free(wsets);
            for (0..sets) |si| {
                _ = c.cgltf_accessor_unpack_floats(weight_accs[si].?, wtmp.ptr, n * 4);
                for (0..n) |i| @memcpy(wsets[(i * sets + si) * 4 ..][0..4], wtmp[i * 4 ..][0..4]);
            }
            for (sv, 0..) |*s, i| {
                var jall: [max_sets * 4]u32 = undefined;
                var wall: [max_sets * 4]f32 = undefined;
                for (0..sets) |si| {
                    var ju: [4]c.cgltf_uint = .{ 0, 0, 0, 0 };
                    _ = c.cgltf_accessor_read_uint(joint_accs[si].?, i, &ju, 4);
                    for (0..4) |k| {
                        jall[si * 4 + k] = ju[k];
                        wall[si * 4 + k] = wsets[(i * sets + si) * 4 + k];
                    }
                }
                var total = sets * 4;
                if (sets > 2) {
                    var nonzero: usize = 0;
                    for (wall[0..total]) |x| nonzero += @intFromBool(x > 0);
                    if (nonzero > max_influences and !o.warned_influences.*) {
                        o.warned_influences.* = true;
                        log.warn("model: {s}: a vertex has {d} joint weights, the engine keeps the {d} largest of each vertex\n", .{ o.rel, nonzero, max_influences });
                    }
                    var order: [max_sets * 4]u8 = undefined;
                    for (0..total) |k| order[k] = @intCast(k);
                    const Ctx = struct {
                        w: []const f32,
                        fn gt(cx: @This(), x: u8, y: u8) bool {
                            return cx.w[x] > cx.w[y];
                        }
                    };
                    std.mem.sort(u8, order[0..total], Ctx{ .w = wall[0..total] }, Ctx.gt);
                    var j8: [8]u32 = undefined;
                    var w8: [8]f32 = undefined;
                    for (0..8) |k| {
                        j8[k] = jall[order[k]];
                        w8[k] = wall[order[k]];
                    }
                    @memcpy(jall[0..8], &j8);
                    @memcpy(wall[0..8], &w8);
                    total = 8;
                }
                const q = quantiseWeights(wall[0..total]);
                var jq: [8]u8 = @splat(0);
                for (0..total) |k| {
                    if (jall[k] < njoints) {
                        jq[k] = @intCast(table[jall[k]]);
                    } else if (q[k] > 0) {
                        problem(o.diag, "model: {s}: vertex {d} is weighted to joint {d}, the skin has {d} joints\n", .{ o.rel, i, jall[k], njoints });
                        return error.Invalid;
                    }
                }
                s.* = .{ .joints = jq[0..4].*, .weights = q[0..4].* };
                if (wide) sv1[i] = .{ .joints = jq[4..8].*, .weights = q[4..8].* };
            }
        } else if (o.rigid_to_node_joint) {
            any_skin = true;
            try skin_verts.resize(o.a, base + n);
            const j: u8 = @intCast(o.skin.?.joints[0]);
            @memset(skin_verts.items[base..], .{ .joints = .{ j, 0, 0, 0 }, .weights = .{ 255, 0, 0, 0 } });
        } else {
            all_skin = false;
        }
        const mat_idx: u32 = if (p.material != null) @intCast(c.cgltf_material_index(o.g, p.material)) else 0;
        try prims.append(o.a, .{ .first_index = first_index, .index_count = @intCast(idx_count), .material = mat_idx });
    }
    if (skin_verts1.items.len != 0 and skin_verts1.items.len < verts.items.len) {
        const old = skin_verts1.items.len;
        try skin_verts1.resize(o.a, verts.items.len);
        @memset(skin_verts1.items[old..], std.mem.zeroes(SkinVertex));
    }
    if (any_skin and !all_skin) {
        problem(o.diag, "model: {s}: mesh mixes skinned and unskinned primitives\n", .{o.rel});
        return error.Unsupported;
    }
    if (any_skin) if (o.skin) |s| if (s.bind) |b| {
        const nm = b.inverse().transposed();
        bounds = .{};
        for (verts.items) |*v| {
            const p = b.transformPoint(Vec3.v(v.pos[0], v.pos[1], v.pos[2]));
            const n = nm.transformDir(Vec3.v(v.normal[0], v.normal[1], v.normal[2])).normalized();
            const t = b.transformDir(Vec3.v(v.tangent[0], v.tangent[1], v.tangent[2])).normalized();
            v.pos = .{ p.x, p.y, p.z };
            v.normal = .{ n.x, n.y, n.z };
            v.tangent = .{ t.x, t.y, t.z, v.tangent[3] };
            bounds.grow(p);
        }
        for (deltas.items) |*d| {
            const dp = b.transformDir(Vec3.v(d.dpos[0], d.dpos[1], d.dpos[2]));
            const dn = nm.transformDir(Vec3.v(d.dnor[0], d.dnor[1], d.dnor[2]));
            d.dpos = .{ dp.x, dp.y, dp.z };
            d.dnor = .{ dn.x, dn.y, dn.z };
        }
    };
    var morph: ?Morph = null;
    if (targets > 0 and verts.items.len > 0) {
        morph = try buildMorph(o.a, o.src, targets, verts.items.len, deltas.items);
    }
    o.out.* = .{
        .name = try dupeZ(o.a, o.src.name),
        .vertices = verts.items,
        .skin_vertices = skin_verts.items,
        .skin_vertices1 = skin_verts1.items,
        .indices = indices.items,
        .primitives = prims.items,
        .bounds = if (verts.items.len > 0) bounds else .{ .min = .{}, .max = .{} },
        .morph = morph,
    };
}

const MorphDelta = struct { vertex: u32, target: u32, dpos: [3]f32, dnor: [3]f32 };

// cgltf_accessor_unpack_floats applies a sparse accessor, so sparse and dense targets read the same way.
fn readTargets(p: *allowzero const c.cgltf_primitive, base: u32, n: usize, out: *std.ArrayList(MorphDelta), diag: ?*Diag) LoadError!void {
    const gpa = fileio.alloc;
    const dp = try gpa.alloc(f32, n * 3);
    defer gpa.free(dp);
    const dn = try gpa.alloc(f32, n * 3);
    defer gpa.free(dn);
    for (0..p.targets_count) |ti| {
        const tg = &p.targets[ti];
        @memset(dp, 0);
        @memset(dn, 0);
        for (0..tg.attributes_count) |ai| {
            const at = &tg.attributes[ai];
            if (at.index != 0) continue;
            const dst = switch (at.type) {
                c.cgltf_attribute_type_position => dp,
                c.cgltf_attribute_type_normal => dn,
                else => continue,
            };
            if (at.data.*.count != n or c.cgltf_accessor_unpack_floats(at.data, dst.ptr, n * 3) != n * 3) {
                problem(diag, "model: a morph target accessor does not hold {d} vectors that can be read (a sparse accessor with an index past its count?)\n", .{n});
                return error.Invalid;
            }
        }
        for (0..n) |i| {
            const a3 = dp[i * 3 ..][0..3];
            const b3 = dn[i * 3 ..][0..3];
            if (a3[0] == 0 and a3[1] == 0 and a3[2] == 0 and b3[0] == 0 and b3[1] == 0 and b3[2] == 0) continue;
            try out.append(gpa, .{ .vertex = base + @as(u32, @intCast(i)), .target = @intCast(ti), .dpos = a3.*, .dnor = b3.* });
        }
    }
}

fn buildMorph(a: std.mem.Allocator, src: *allowzero c.cgltf_mesh, targets: u32, nverts: usize, deltas: []const MorphDelta) LoadError!Morph {
    const offsets = try a.alloc(u32, nverts + 1);
    @memset(offsets, 0);
    for (deltas) |d| offsets[d.vertex + 1] += 1;
    for (1..offsets.len) |i| offsets[i] += offsets[i - 1];
    const entries = try a.alloc(MorphEntry, deltas.len);
    const fill = try fileio.alloc.alloc(u32, nverts);
    defer fileio.alloc.free(fill);
    @memcpy(fill, offsets[0..nverts]);
    for (deltas) |d| {
        entries[fill[d.vertex]] = .{ .dpos = d.dpos, .target = d.target, .dnor = d.dnor };
        fill[d.vertex] += 1;
    }
    const defaults = try a.alloc(f32, targets);
    @memset(defaults, 0);
    for (0..@min(src.weights_count, targets)) |i| defaults[i] = src.weights[i];
    const longest = try fileio.alloc.alloc(f32, targets);
    defer fileio.alloc.free(longest);
    @memset(longest, 0);
    for (deltas) |d| {
        const len = @sqrt(d.dpos[0] * d.dpos[0] + d.dpos[1] * d.dpos[1] + d.dpos[2] * d.dpos[2]);
        longest[d.target] = @max(longest[d.target], len);
    }
    return .{ .targets = targets, .defaults = defaults, .offsets = offsets, .entries = entries, .target_reach = try a.dupe(f32, longest) };
}

/// The nodes a node's `MSFT_lod` extension names as its coarser levels, or null without the extension.
fn lodIds(a: std.mem.Allocator, src: *allowzero const c.cgltf_node) !?[]const u32 {
    for (0..src.extensions_count) |i| {
        const ext = src.extensions[i];
        if (!std.mem.eql(u8, std.mem.span(ext.name), "MSFT_lod")) continue;
        const parsed = std.json.parseFromSlice(struct { ids: []const u32 = &.{} }, a, std.mem.span(ext.data), .{ .ignore_unknown_fields = true }) catch return null;
        return parsed.value.ids;
    }
    return null;
}

/// The screen coverage, as a fraction of the screen height, below which the file wants each level
/// (`extras.MSFT_screencoverage` of the node); halves per level when it gives none.
fn lodCoverage(a: std.mem.Allocator, src: *allowzero const c.cgltf_node, level: usize) f32 {
    if (src.extras.data != null) {
        // zlinter-disable-next-line field_naming - the glTF file format fixes the key names
        const parsed = std.json.parseFromSlice(struct { MSFT_screencoverage: []const f32 = &.{} }, a, std.mem.span(src.extras.data), .{ .ignore_unknown_fields = true }) catch null;
        if (parsed) |p| if (level - 1 < p.value.MSFT_screencoverage.len) return @max(p.value.MSFT_screencoverage[level - 1], 1e-4);
    }
    return std.math.pow(f32, 0.5, @floatFromInt(level));
}

/// Folds the levels of a file's `MSFT_lod` nodes into the meshes of the nodes that name them: the
/// vertices of a level are appended to the mesh's and each primitive gets the range of the level's
/// primitive with the same material. The level nodes are marked in `lod_node` so they are not drawn
/// on their own. A skinned mesh keeps level 0 only.
fn attachNodeLods(a: std.mem.Allocator, md: *Model, g: *c.cgltf_data, world: []const Mat4, lod_node: []bool) !void {
    for (0..g.nodes_count) |ni| {
        const src = &g.nodes[ni];
        const ids = (try lodIds(a, src)) orelse continue;
        for (ids) |id| if (id < lod_node.len) {
            lod_node[id] = true;
        };
        const nd = md.nodes[ni];
        if (nd.mesh < 0) continue;
        const mesh = &md.meshes[@intCast(nd.mesh)];
        if (mesh.skinned() or mesh.morph != null or mesh.lod_levels > 1) continue;
        const levels = @min(ids.len, lod.max_levels - 1);
        var verts: std.ArrayList(Vertex) = .empty;
        var idx: std.ArrayList(u32) = .empty;
        try verts.appendSlice(a, mesh.vertices);
        try idx.appendSlice(a, mesh.indices);
        const lods = try a.alloc(LodRange, mesh.primitives.len * levels);
        const radius = mesh.bounds.extents().length();
        var used: usize = 0;
        for (0..levels) |l| {
            const other_node: usize = ids[l];
            if (other_node >= md.nodes.len or md.nodes[other_node].mesh < 0) {
                for (mesh.primitives, 0..) |p, pi| lods[pi * levels + l] = if (l > 0) lods[pi * levels + l - 1] else .{ .first_index = p.first_index, .index_count = p.index_count };
                continue;
            }
            const lm = &md.meshes[@intCast(md.nodes[other_node].mesh)];
            if (lm.skinned()) return error.Unsupported;
            const rel = world[ni].inverseAffine().mul(world[other_node]);
            const base: u32 = @intCast(verts.items.len);
            for (lm.vertices) |v| {
                var o = v;
                const pp = rel.transformPoint(Vec3.v(v.pos[0], v.pos[1], v.pos[2]));
                o.pos = .{ pp.x, pp.y, pp.z };
                const nn = rel.transformDir(Vec3.v(v.normal[0], v.normal[1], v.normal[2])).normalized();
                o.normal = .{ nn.x, nn.y, nn.z };
                const tt = rel.transformDir(Vec3.v(v.tangent[0], v.tangent[1], v.tangent[2])).normalized();
                o.tangent = .{ tt.x, tt.y, tt.z, v.tangent[3] };
                try verts.append(a, o);
            }
            for (mesh.primitives, 0..) |p, pi| {
                var out: LodRange = if (l > 0) lods[pi * levels + l - 1] else .{ .first_index = p.first_index, .index_count = p.index_count };
                for (lm.primitives) |q| {
                    if (q.material != p.material) continue;
                    out = .{ .first_index = @intCast(idx.items.len), .index_count = q.index_count };
                    for (lm.indices[q.first_index..][0..q.index_count]) |x| try idx.append(a, x + base);
                    break;
                }
                lods[pi * levels + l] = out;
            }
            // The error that puts the switch where the file's coverage says: the level starts when the
            // bounding sphere covers `cov` of a 1080 px screen and the threshold is 1 px.
            mesh.lod_error[l + 1] = @max(radius / (540.0 * lodCoverage(a, src, l + 1)), mesh.lod_error[l]);
            used = l + 1;
        }
        if (used == 0) continue;
        mesh.vertices = verts.items;
        mesh.indices = idx.items;
        for (mesh.primitives, 0..) |*p, pi| p.lods = lods[pi * levels ..][0..levels];
        mesh.lod_levels = @intCast(levels + 1);
    }
}

fn computeNormals(vs: []Vertex, idx: []const u32, base: u32) void {
    for (vs) |*v| v.normal = .{ 0, 0, 0 };
    var i: usize = 0;
    while (i + 2 < idx.len) : (i += 3) {
        const a = &vs[idx[i] - base];
        const b = &vs[idx[i + 1] - base];
        const cc = &vs[idx[i + 2] - base];
        const e1 = Vec3.v(b.pos[0] - a.pos[0], b.pos[1] - a.pos[1], b.pos[2] - a.pos[2]);
        const e2 = Vec3.v(cc.pos[0] - a.pos[0], cc.pos[1] - a.pos[1], cc.pos[2] - a.pos[2]);
        const n = e1.cross(e2);
        for ([_]*Vertex{ a, b, cc }) |v| {
            v.normal[0] += n.x;
            v.normal[1] += n.y;
            v.normal[2] += n.z;
        }
    }
    for (vs) |*v| {
        const n = (Vec3{ .x = v.normal[0], .y = v.normal[1], .z = v.normal[2] }).normalized();
        v.normal = if (n.lengthSq() > 0.5) .{ n.x, n.y, n.z } else .{ 0, 1, 0 };
    }
}

/// Per-vertex tangents from the UVs (accumulated over faces, orthogonalised against the normal).
fn computeTangents(vs: []Vertex, idx: []const u32, base: u32) void {
    var tan_sum = fileio.uncounted.alloc(Vec3, vs.len * 2) catch {
        for (vs) |*v| v.tangent = .{ 1, 0, 0, 1 };
        return;
    };
    defer fileio.uncounted.free(tan_sum);
    @memset(tan_sum, .{});
    var i: usize = 0;
    while (i + 2 < idx.len) : (i += 3) {
        const ia = idx[i] - base;
        const ib = idx[i + 1] - base;
        const ic = idx[i + 2] - base;
        const a = vs[ia];
        const b = vs[ib];
        const cc = vs[ic];
        const e1 = Vec3.v(b.pos[0] - a.pos[0], b.pos[1] - a.pos[1], b.pos[2] - a.pos[2]);
        const e2 = Vec3.v(cc.pos[0] - a.pos[0], cc.pos[1] - a.pos[1], cc.pos[2] - a.pos[2]);
        const du1 = b.uv[0] - a.uv[0];
        const dv1 = b.uv[1] - a.uv[1];
        const du2 = cc.uv[0] - a.uv[0];
        const dv2 = cc.uv[1] - a.uv[1];
        const det = du1 * dv2 - du2 * dv1;
        if (@abs(det) < 1e-12) continue;
        const r = 1.0 / det;
        const t = e1.scale(dv2 * r).sub(e2.scale(dv1 * r));
        const bt = e2.scale(du1 * r).sub(e1.scale(du2 * r));
        for ([_]u32{ ia, ib, ic }) |k| {
            tan_sum[k * 2] = tan_sum[k * 2].add(t);
            tan_sum[k * 2 + 1] = tan_sum[k * 2 + 1].add(bt);
        }
    }
    for (vs, 0..) |*v, k| {
        const n = Vec3{ .x = v.normal[0], .y = v.normal[1], .z = v.normal[2] };
        var t = tan_sum[k * 2];
        t = t.sub(n.scale(n.dot(t)));
        if (t.lengthSq() < 1e-16) {
            // No usable UVs: any vector perpendicular to the normal.
            const ref = if (@abs(n.y) < 0.9) Vec3.up else Vec3.right;
            t = ref.cross(n);
        }
        t = t.normalized();
        const w: f32 = if (n.cross(t).dot(tan_sum[k * 2 + 1]) < 0) -1 else 1;
        v.tangent = .{ t.x, t.y, t.z, w };
    }
}

const RankCtx = struct {
    rank: []const u32,
    joints: []const u32,
    fn lt(c_: RankCtx, x: u16, y: u16) bool {
        const rx = c_.rank[c_.joints[x]];
        const ry = c_.rank[c_.joints[y]];
        return rx < ry or rx == ry and x < y;
    }
};

/// Names each empty name of `names`, the clips of the file at `path`: the file's name without its extension when it
/// has one clip, else `<name>_<index>` with the clip's index, or the next index no other clip's name takes.
pub fn nameClips(o: struct { a: std.mem.Allocator, path: []const u8, names: [][]const u8 }) !void {
    const file_name = std.Io.Dir.path.basename(o.path);
    const base = file_name[0 .. std.mem.findScalarLast(u8, file_name, '.') orelse file_name.len];
    for (o.names, 0..) |*name, i| {
        if (name.len > 0) continue;
        if (o.names.len == 1) {
            name.* = base;
            continue;
        }
        var k = i;
        while (true) : (k += 1) {
            const candidate = try o.a.print("{s}_{d}", .{ base, k });
            const taken = for (o.names) |other| {
                if (std.mem.eql(u8, other, candidate)) break true;
            } else false;
            if (taken) continue;
            name.* = candidate;
            break;
        }
    }
}

pub const ClipSource = struct {
    name: []const u8,
    duration: f32,
    channels: []Channel,
    morph: ?MorphTrack,
};

pub fn readClip(a: std.mem.Allocator, src: *allowzero c.cgltf_animation, g: *c.cgltf_data) LoadError!ClipSource {
    var chans: std.ArrayList(Channel) = .empty;
    var duration: f32 = 0;
    var track: ?MorphTrack = null;
    for (0..src.channels_count) |ci| {
        const ch = &src.channels[ci];
        const node = ch.target_node orelse continue;
        const sm = ch.sampler;
        const interp: Interp = switch (sm.*.interpolation) {
            c.cgltf_interpolation_type_step => .step,
            c.cgltf_interpolation_type_cubic_spline => .cubic,
            else => .linear,
        };
        if (ch.target_path == c.cgltf_animation_path_type_weights) {
            const mesh = node.*.mesh orelse continue;
            if (track != null) continue;
            const targets: usize = if (mesh.*.primitives_count > 0) mesh.*.primitives[0].targets_count else 0;
            const nk = sm.*.input.*.count;
            const per_key: usize = if (interp == .cubic) 3 else 1;
            if (targets == 0 or nk == 0 or sm.*.output.*.count != nk * targets * per_key) continue;
            const times = try a.alloc(f32, nk);
            _ = c.cgltf_accessor_unpack_floats(sm.*.input, times.ptr, nk);
            const vals = try a.alloc(f32, nk * targets * per_key);
            _ = c.cgltf_accessor_unpack_floats(sm.*.output, vals.ptr, vals.len);
            duration = @max(duration, times[nk - 1]);
            track = .{ .interp = interp, .times = times, .values = vals, .targets = @intCast(targets) };
            continue;
        }
        const path: Path = switch (ch.target_path) {
            c.cgltf_animation_path_type_translation => .translation,
            c.cgltf_animation_path_type_rotation => .rotation,
            c.cgltf_animation_path_type_scale => .scale,
            else => continue,
        };
        const nkeys = sm.*.input.*.count;
        const comps: usize = if (path == .rotation) 4 else 3;
        const per_key: usize = if (interp == .cubic) 3 else 1;
        const times = try a.alloc(f32, nkeys);
        _ = c.cgltf_accessor_unpack_floats(sm.*.input, times.ptr, nkeys);
        const vals = try a.alloc(f32, nkeys * comps * per_key);
        _ = c.cgltf_accessor_unpack_floats(sm.*.output, vals.ptr, vals.len);
        if (nkeys > 0) duration = @max(duration, times[nkeys - 1]);
        try chans.append(a, .{ .node = @intCast(c.cgltf_node_index(g, node)), .path = path, .interp = interp, .times = times, .values = vals });
    }
    return .{ .name = try dupeZ(a, src.name), .duration = duration, .channels = chans.items, .morph = track };
}

/// Bakes the channels of `src` against `sk`. `joint_of[node]` is the joint of a node, -1 when it has none.
pub fn bakeClip(a: std.mem.Allocator, sk: *const anim_pose.Skeleton, joint_of: []const i16, src: ClipSource) LoadError!anim_clip.Clip {
    var raw: std.ArrayList(anim_clip.RawChannel) = .empty;
    defer raw.deinit(fileio.alloc);
    for (src.channels) |ch| {
        const j = joint_of[ch.node];
        if (j < 0) continue;
        try raw.append(fileio.alloc, .{
            .joint = @intCast(j),
            .path = @fromBackingInt(@intCast(@backingInt(ch.path))),
            .interp = @fromBackingInt(@intCast(@backingInt(ch.interp))),
            .times = ch.times,
            .values = ch.values,
        });
    }
    return anim_clip.bake(.{ .alloc = a, .rest = sk.rest, .joints = sk.joints, .duration = src.duration, .raw = raw.items, .tol = .{} });
}

fn buildClip(o: struct { a: std.mem.Allocator, md: *const Model, src: *allowzero c.cgltf_animation, g: *c.cgltf_data, out: *Clip, keep_raw: bool }) LoadError!void {
    const cs = try readClip(o.a, o.src, o.g);
    o.out.* = .{ .name = cs.name, .duration = cs.duration, .baked = anim_clip.empty, .raw = if (o.keep_raw) cs.channels else &.{}, .morph = cs.morph };
    const sk = o.md.skeleton orelse return;
    const sks = o.md.skin.?;
    var joint_of: [max_nodes]i16 = @splat(-1);
    for (sks.joints, 0..) |nd, j| {
        if (joint_of[nd] < 0) joint_of[nd] = @intCast(j);
    }
    o.out.baked = try bakeClip(o.a, &sk, joint_of[0..o.md.nodes.len], cs);
}

// ------------------------------------------------------------------------------ tests

const testing = std.testing;

pub const test_art = "src/testdata/models/";

/// Loads a model of `src/testdata/models` for tests; null (test skipped) when the folder is absent.
pub fn loadTestFile(name: []const u8) ?Model {
    var buf: [512]u8 = undefined;
    const p = std.mem.printSentinel(&buf, "{s}{s}", .{ test_art, name }, 0) catch return null;
    const data = fileio.readFile(p) orelse return null;
    return Model.loadBytes(.{ .gpa = testing.allocator, .path = name, .data = data }) catch |e| {
        log.err("gltf: {s}: {s}\n", .{ name, @errorName(e) });
        return null;
    };
}

test "gltf: a vertex weighted to a joint the skin does not have is refused (malformed input that a game cannot make through the API)" {
    var buf: [512]u8 = undefined;
    const p = std.mem.printSentinel(&buf, "{s}bad_joint_index.glb", .{test_art}, 0) catch unreachable;
    const data = fileio.readFile(p) orelse return error.TestUnexpectedResult;
    var d: Diag = .{};
    try testing.expectError(error.Invalid, Model.loadBytes(.{ .gpa = testing.allocator, .path = "bad_joint_index.glb", .data = data, .diag = &d }));
    try testing.expect(std.mem.find(u8, d.message(), "is weighted to joint") != null);
}

test "gltf: a vertex weighted to a joint that only JOINTS_1 names is refused when the skin lacks it (malformed input that a game cannot make through the API)" {
    var buf: [512]u8 = undefined;
    const p = std.mem.printSentinel(&buf, "{s}bad_joint_index1.glb", .{test_art}, 0) catch unreachable;
    const data = fileio.readFile(p) orelse return error.TestUnexpectedResult;
    var d: Diag = .{};
    try testing.expectError(error.Invalid, Model.loadBytes(.{ .gpa = testing.allocator, .path = "bad_joint_index1.glb", .data = data, .diag = &d }));
    try testing.expect(std.mem.find(u8, d.message(), "is weighted to joint") != null);
}

fn loadCheckModel(name: []const u8) !Model {
    var buf: [512]u8 = undefined;
    const p = std.mem.printSentinel(&buf, "assets/3d/checks/{s}", .{name}, 0) catch @panic("print buffer too small");
    const data = fileio.readFile(p) orelse return error.SkipZigTest;
    return Model.loadBytes(.{ .gpa = testing.allocator, .path = name, .data = data });
}

fn loadCheckFile(name: []const u8) !Model {
    var files: fileio.AssetFiles = .{};
    files.setRoot("assets/3d/checks");
    return Model.load(.{ .gpa = testing.allocator, .files = &files, .path = name });
}

fn materialNamed(md: *const Model, name: []const u8) !*const Material {
    for (md.materials) |*mt| if (std.mem.eql(u8, mt.name, name)) return mt;
    return error.TestUnexpectedResult;
}

fn expectRows(want: [2][3]f32, got: TexMap) !void {
    for (want, got.rows) |wr, gr| for (wr, gr) |w, g| try testing.expectApproxEqAbs(w, g, 1e-6);
}

test "gltf: TEXCOORD_1, a VEC3 COLOR_0 of normalised bytes, and textures that read the second set by texCoord or by their transform load" {
    var md = try loadCheckFile("uv1_quads.glb");
    defer md.deinit();
    try testing.expectEqual(@as(usize, 2), md.meshes.len);
    const left = &md.meshes[0];
    const want_uv1 = [4][2]f32{ .{ 0.55, 0.95 }, .{ 0.95, 0.95 }, .{ 0.95, 0.05 }, .{ 0.55, 0.05 } };
    for (left.vertices, want_uv1) |v, w| {
        try testing.expectApproxEqAbs(w[0], v.uv1[0], 1e-6);
        try testing.expectApproxEqAbs(w[1], v.uv1[1], 1e-6);
        try testing.expectEqual([4]u16{ 32896, 65535, 65535, 65535 }, v.color);
    }
    for (md.meshes[1].vertices) |v| try testing.expectEqual([4]u16{ 65535, 65535, 65535, 65535 }, v.color);
    for ([_][]const u8{ "SecondSet", "SecondSetByTransform" }) |name| {
        const mt = try materialNamed(&md, name);
        try testing.expectEqual(@as(u8, 1), mt.base_color_map.set);
        try expectRows(.{ .{ 1, 0, 0 }, .{ 0, 1, 0 } }, mt.base_color_map);
    }
}

test "gltf: the offset, rotation and scale of KHR_texture_transform become the rows of each texture's map" {
    var md = try loadCheckFile("TextureTransformTest/TextureTransformTest.gltf");
    defer md.deinit();
    try expectRows(.{ .{ 1, 0, 0.5 }, .{ 0, 1, 0 } }, (try materialNamed(&md, "Offset U")).base_color_map);
    try expectRows(.{ .{ 1, 0, 0.5 }, .{ 0, 1, 0.5 } }, (try materialNamed(&md, "Offset UV")).base_color_map);
    const r: f32 = 0.39269908169872414;
    try expectRows(.{ .{ @cos(r), @sin(r), 0 }, .{ -@sin(r), @cos(r), 0 } }, (try materialNamed(&md, "Rotation")).base_color_map);
    try expectRows(.{ .{ 1.5, 0, 0 }, .{ 0, 1.5, 0 } }, (try materialNamed(&md, "Scale")).base_color_map);
    const a: f32 = 0.3;
    try expectRows(.{ .{ 1.5 * @cos(a), 1.5 * @sin(a), -0.2 }, .{ -1.5 * @sin(a), 1.5 * @cos(a), -0.1 } }, (try materialNamed(&md, "All")).base_color_map);
    try expectRows(.{ .{ 1, 0, 0 }, .{ 0, 1, 0 } }, (try materialNamed(&md, "Correct")).base_color_map);
    for (md.materials) |mt| try testing.expectEqual(@as(u8, 0), mt.base_color_map.set);
    const arrow = (try materialNamed(&md, "Scale")).base_color_map.sampler;
    try testing.expectEqual(TexSampler{ .wrap_u = .clamp, .wrap_v = .clamp, .mag = .linear, .min = .linear, .mip = null }, arrow);
    try testing.expectEqual(TexSampler{}, (try materialNamed(&md, "Correct")).base_color_map.sampler);
}

test "gltf: the checks of VertexColorTest carry red, green and blue vertex colours" {
    var md = try loadCheckFile("VertexColorTest.glb");
    defer md.deinit();
    var seen = [3]bool{ false, false, false };
    for (md.meshes) |mesh| for (mesh.vertices) |v| {
        for (0..3) |k| {
            var only = v.color[k] == 65535;
            for (0..3) |o| if (o != k) {
                only = only and v.color[o] == 0;
            };
            seen[k] = seen[k] or only;
        }
    };
    try testing.expectEqual([3]bool{ true, true, true }, seen);
}

test "gltf: the KHR_mesh_quantization AnimatedMorphCube has the shape, morph targets and clip of the float one" {
    var q = try loadCheckFile("AnimatedMorphCubeQuantized/AnimatedMorphCube.gltf");
    defer q.deinit();
    var f = try loadCheckFile("AnimatedMorphCube.glb");
    defer f.deinit();
    const size = f.bounds.extents().length();
    try testing.expect(q.bounds.min.approx(f.bounds.min, 1e-3 * size));
    try testing.expect(q.bounds.max.approx(f.bounds.max, 1e-3 * size));
    try testing.expectEqual(f.morph_reach.len, q.morph_reach.len);
    const fc = &f.clips[f.clipIndex("Square").?];
    const qc = &q.clips[q.clipIndex("Square").?];
    try testing.expectApproxEqAbs(fc.duration, qc.duration, 1e-5);
    const ft = fc.morph.?;
    const qt = qc.morph.?;
    try testing.expectEqual(ft.values.len, qt.values.len);
    for (ft.values, qt.values) |a, b| try testing.expectApproxEqAbs(a, b, 1.0 / 255.0);
}

fn posedRange(md: *const Model, mesh: *const Mesh, t: f32) [2]Vec3 {
    const sk = &md.skeleton.?;
    var arena: anim_pose.PoseArena = undefined;
    arena.reset();
    const pose = arena.pose(sk);
    md.clips[0].baked.sample(pose, t);
    var rows: [max_joints]anim_pose.Rows = undefined;
    sk.palette(pose, rows[0..sk.joints]);
    var box = Aabb{};
    for (mesh.vertices, mesh.skin_vertices) |v, sv| {
        const r = rows[sv.joints[0]];
        box.grow(.{
            .x = r[0] * v.pos[0] + r[1] * v.pos[1] + r[2] * v.pos[2] + r[3],
            .y = r[4] * v.pos[0] + r[5] * v.pos[1] + r[6] * v.pos[2] + r[7],
            .z = r[8] * v.pos[0] + r[9] * v.pos[1] + r[10] * v.pos[2] + r[11],
        });
    }
    return .{ box.min, box.max };
}

test "gltf: a clip on nodes without a skin moves the meshes below them (BoxAnimated), and a mesh no clip moves stays as it is; the file's one unnamed clip takes the file's name" {
    var md = try loadCheckFile("BoxAnimated.glb");
    defer md.deinit();
    try testing.expectEqual(@as(u16, 2), md.skeleton.?.joints);
    try testing.expectEqual(@as(usize, 1), md.clips.len);
    try testing.expectEqualStrings("BoxAnimated", md.clips[0].name);
    try testing.expect(!md.character_root);
    try testing.expectEqual(@as(usize, 2), md.instances.len);
    var inner: ?*const Mesh = null;
    for (md.instances) |inst| {
        const mesh = &md.meshes[inst.mesh];
        if (std.mem.eql(u8, mesh.name, "inner_box")) {
            try testing.expect(mesh.skinned());
            inner = mesh;
        } else {
            try testing.expectEqualStrings("outer_box", mesh.name);
            try testing.expect(!mesh.skinned());
        }
    }
    const rest = posedRange(&md, inner.?, 0);
    try testing.expectApproxEqAbs(@as(f32, -0.5), rest[0].y, 1e-4);
    try testing.expectApproxEqAbs(@as(f32, 0.5), rest[1].y, 1e-4);
    const up = posedRange(&md, inner.?, 1.25);
    try testing.expectApproxEqAbs(@as(f32, 2.02), up[0].y, 1e-3);
    try testing.expectApproxEqAbs(@as(f32, 3.02), up[1].y, 1e-3);
    const turned = posedRange(&md, inner.?, 1.875);
    try testing.expectApproxEqAbs(@as(f32, 0.67008), turned[1].y - turned[0].y, 1e-3);
    try testing.expectApproxEqAbs(@as(f32, 1), turned[1].z - turned[0].z, 1e-3);
    try testing.expect(md.anim_bounds.max.y > 3.0);
    try testing.expectEqual(@as(usize, 0), md.joint_name_warning.len);
}

test "gltf: a file with JOINTS_1 loads with 8 influences per vertex, weights summing to 255, and the animation bounds follow all 8" {
    var md = try loadCheckModel("influence8.glb");
    defer md.deinit();
    const mesh = &md.meshes[0];
    try testing.expectEqual(@as(u8, 8), mesh.influences());
    try testing.expectEqual(mesh.vertices.len, mesh.skin_vertices1.len);
    const nj = md.skin.?.joints.len;
    for (mesh.skin_vertices, mesh.skin_vertices1) |s0, s1| {
        var sum: u32 = 0;
        var smallest0: u8 = 255;
        var largest1: u8 = 0;
        for (s0.weights, s0.joints) |w, j| {
            sum += w;
            smallest0 = @min(smallest0, w);
            try testing.expect(j < nj);
        }
        for (s1.weights, s1.joints) |w, j| {
            sum += w;
            largest1 = @max(largest1, w);
            try testing.expect(j < nj);
            try testing.expect(w > 0);
        }
        try testing.expectEqual(@as(u32, 255), sum);
        try testing.expect(smallest0 >= largest1);
    }

    const sk = &md.skeleton.?;
    const clip = &md.clips[md.clipIndex("Spread").?];
    var arena: anim_pose.PoseArena = undefined;
    arena.reset();
    const pose = arena.pose(sk);
    clip.baked.sample(pose, clip.duration);
    var rows: [8]anim_pose.Rows = undefined;
    sk.palette(pose, &rows);
    var beyond: f32 = 0;
    for (mesh.vertices, mesh.skin_vertices, mesh.skin_vertices1) |v, s0, s1| {
        var x: f32 = 0;
        var y: f32 = 0;
        for ([_]SkinVertex{ s0, s1 }) |s| for (s.joints, s.weights) |j, wt| {
            const w = @as(f32, @floatFromInt(wt)) / 255.0;
            const r = rows[j];
            x += w * (r[0] * v.pos[0] + r[1] * v.pos[1] + r[2] * v.pos[2] + r[3]);
            y += w * (r[4] * v.pos[0] + r[5] * v.pos[1] + r[6] * v.pos[2] + r[7]);
        };
        beyond = @max(beyond, md.anim_bounds.min.x - x, x - md.anim_bounds.max.x, md.anim_bounds.min.y - y, y - md.anim_bounds.max.y);
    }
    try testing.expect(beyond <= 1e-3);
    try testing.expect(md.anim_bounds.max.x - md.anim_bounds.min.x > 1.5);
}

test "gltf: a file with three sets of joints keeps the 8 largest weights of a vertex, and a file with one set keeps 4 influences" {
    var md = loadTestFile("three_sets.glb") orelse return error.SkipZigTest;
    defer md.deinit();
    const mesh = &md.meshes[0];
    try testing.expectEqual(@as(u8, 8), mesh.influences());
    for (mesh.skin_vertices, mesh.skin_vertices1) |s0, s1| {
        var kept: u16 = 0;
        var sum: u32 = 0;
        for ([_]SkinVertex{ s0, s1 }) |s| for (s.joints, s.weights) |j, w| {
            try testing.expect(w > 0);
            kept |= @as(u16, 1) << @intCast(j);
            sum += w;
        };
        try testing.expectEqual(@as(u16, 0xff0), kept);
        try testing.expectEqual(@as(u32, 255), sum);
    }

    var rig = loadTestFile("rig.glb") orelse return error.SkipZigTest;
    defer rig.deinit();
    try testing.expectEqual(@as(u8, 4), rig.meshes[0].influences());
    try testing.expectEqual(@as(usize, 0), rig.meshes[0].skin_vertices1.len);
}

test "gltf: a sparse morph target with an index past the vertices, and meshes with different numbers of targets, are refused (malformed input that a game cannot make through the API)" {
    for ([_]struct { file: []const u8, err: anyerror, why: []const u8 }{
        .{ .file = "bad_sparse_index.glb", .err = error.Invalid, .why = "glTF validation failed" },
        .{ .file = "two_morph_meshes.glb", .err = error.Unsupported, .why = "morph targets" },
    }) |case| {
        var buf: [512]u8 = undefined;
        const p = std.mem.printSentinel(&buf, "{s}{s}", .{ test_art, case.file }, 0) catch unreachable;
        const data = fileio.readFile(p) orelse return error.TestUnexpectedResult;
        var d: Diag = .{};
        try testing.expectError(case.err, Model.loadBytes(.{ .gpa = testing.allocator, .path = case.file, .data = data, .diag = &d }));
        try testing.expect(std.mem.find(u8, d.message(), case.why) != null);
    }
}

fn expectCounts(name: []const u8, meshes: usize, skin_joints: usize, clip_names: []const []const u8, images: usize) !void {
    var md = loadTestFile(name) orelse return error.SkipZigTest;
    defer md.deinit();
    try testing.expectEqual(meshes, md.meshes.len);
    try testing.expectEqual(skin_joints, if (md.skin) |s| s.joints.len else 0);
    try testing.expectEqual(images, md.images.len);
    for (clip_names) |cn| try testing.expect(md.clipIndex(cn) != null);
    for (md.images) |im| try testing.expect(im.bytes.len > 0);
    for (md.meshes) |mesh| {
        try testing.expect(mesh.vertices.len > 0);
        try testing.expect(mesh.indices.len % 3 == 0);
        for (mesh.indices) |i| try testing.expect(i < mesh.vertices.len);
        for (mesh.vertices) |v| {
            const n = Vec3{ .x = v.normal[0], .y = v.normal[1], .z = v.normal[2] };
            try testing.expectApproxEqAbs(@as(f32, 1), n.length(), 1e-2);
        }
        if (md.skin != null) {
            try testing.expect(mesh.skinned());
            for (mesh.skin_vertices) |sv| {
                var sum: u32 = 0;
                for (sv.weights) |w| sum += w;
                try testing.expectEqual(@as(u32, 255), sum);
                for (sv.joints) |j| try testing.expect(j < md.skin.?.joints.len);
            }
        }
    }
}

test "gltf: rig.glb has a three joint skin, three clips and a normal-mapped material" {
    try expectCounts("rig.glb", 1, 3, &.{ "Idle-loop", "Run-loop", "Land" }, 3);
    var md = loadTestFile("rig.glb") orelse return error.SkipZigTest;
    defer md.deinit();
    try testing.expectEqual(@as(usize, 1), md.instances.len);
    try testing.expect(md.clips[md.clipIndex("Idle-loop").?].duration > 0.5);
    const mt = md.materials[md.meshes[0].primitives[0].material];
    try testing.expect(mt.base_color_image != none and mt.orm_image != none and mt.normal_image != none);
    try testing.expect(!md.bounds.isEmpty());
}

test "gltf: invalid bytes are refused" {
    const data = try fileio.alloc.dupe(u8, "not a gltf file at all");
    var d: Diag = .{};
    try testing.expectError(error.Invalid, Model.loadBytes(.{ .gpa = testing.allocator, .path = "x.glb", .data = data, .diag = &d }));
    try testing.expectEqualStrings("model: x.glb: not a valid glTF file: cgltf_result_invalid_json: the JSON does not parse\n", d.message());
}

test "gltf: every builtin mesh faces out, with unit normals and a tangent frame that follows its texture on every triangle (an invariant of each vertex, which a draw cannot check)" {
    for (builtin_names) |name| {
        var md = try Model.load(.{ .gpa = testing.allocator, .files = &.{}, .path = name });
        defer md.deinit();
        try testing.expectEqual(@as(usize, 1), md.meshes.len);
        try testing.expectEqual(@as(usize, 1), md.materials.len);
        try testing.expectEqualStrings("builtin", md.materials[0].name);
        try testing.expectEqualStrings(name, md.nodes[0].name);
        const mesh = md.meshes[0];
        const vs = mesh.vertices;
        for (vs) |v| {
            const n = Vec3.v(v.normal[0], v.normal[1], v.normal[2]);
            const t = Vec3.v(v.tangent[0], v.tangent[1], v.tangent[2]);
            try testing.expectApproxEqAbs(@as(f32, 1), n.length(), 1e-4);
            try testing.expectApproxEqAbs(@as(f32, 1), t.length(), 1e-4);
            try testing.expectApproxEqAbs(@as(f32, 0), n.dot(t), 1e-4);
            try testing.expect(@abs(v.tangent[3]) == 1);
        }
        try testing.expect(mesh.indices.len % 3 == 0 and mesh.indices.len > 0);
        var i: usize = 0;
        while (i < mesh.indices.len) : (i += 3) {
            const tri = [3]Vertex{ vs[mesh.indices[i]], vs[mesh.indices[i + 1]], vs[mesh.indices[i + 2]] };
            const p0 = Vec3.v(tri[0].pos[0], tri[0].pos[1], tri[0].pos[2]);
            const e1 = Vec3.v(tri[1].pos[0], tri[1].pos[1], tri[1].pos[2]).sub(p0);
            const e2 = Vec3.v(tri[2].pos[0], tri[2].pos[1], tri[2].pos[2]).sub(p0);
            const du1 = tri[1].uv[0] - tri[0].uv[0];
            const dv1 = tri[1].uv[1] - tri[0].uv[1];
            const du2 = tri[2].uv[0] - tri[0].uv[0];
            const dv2 = tri[2].uv[1] - tri[0].uv[1];
            const det = du1 * dv2 - du2 * dv1;
            testing.expect(e1.cross(e2).length() > 1e-6 and @abs(det) > 1e-9) catch |err| {
                log.err("{s}: triangle {d} has no area on the mesh or on the texture\n", .{ name, i / 3 });
                return err;
            };
            const along_u = e1.scale(dv2 / det).sub(e2.scale(dv1 / det));
            const along_v = e2.scale(du1 / det).sub(e1.scale(du2 / det));
            for (tri) |v| {
                const n = Vec3.v(v.normal[0], v.normal[1], v.normal[2]);
                const t = Vec3.v(v.tangent[0], v.tangent[1], v.tangent[2]);
                testing.expect(e1.cross(e2).dot(n) > 0 and t.dot(along_u) > 0 and n.cross(t).scale(v.tangent[3]).dot(along_v) > 0) catch |err| {
                    log.err("{s}: triangle {d} faces in or its tangent frame does not follow its texture\n", .{ name, i / 3 });
                    return err;
                };
            }
        }
    }
    var d: Diag = .{};
    try testing.expectError(error.NotFound, Model.load(.{ .gpa = testing.allocator, .files = &.{}, .path = "builtin:nothing", .diag = &d }));
    try testing.expectEqualStrings("model: unknown builtin 'builtin:nothing' (the builtins: builtin:cube builtin:sphere builtin:cylinder builtin:capsule builtin:plane builtin:quad builtin:ground)\n", d.message());
}

/// A glTF text with one grid mesh per entry of `cells` (`n` x `n` quads in the z = 0 plane, normals +z), in
/// nodes 0, 1, ... Node 0 names the others as its `MSFT_lod` levels when `msft` is set.
fn gridGltf(alloc: std.mem.Allocator, cells: []const u32, msft: bool) ![]u8 {
    var bin: std.ArrayList(u8) = .empty;
    defer bin.deinit(alloc);
    var json: std.ArrayList(u8) = .empty;
    errdefer json.deinit(alloc);
    var views: std.ArrayList(u8) = .empty;
    defer views.deinit(alloc);
    var accessors: std.ArrayList(u8) = .empty;
    defer accessors.deinit(alloc);
    var meshes: std.ArrayList(u8) = .empty;
    defer meshes.deinit(alloc);
    var nodes: std.ArrayList(u8) = .empty;
    defer nodes.deinit(alloc);
    for (cells, 0..) |n, mi| {
        const nv = (n + 1) * (n + 1);
        const pos_at = bin.items.len;
        const s = 1.0 / @as(f32, @floatFromInt(n));
        for (0..n + 1) |y| for (0..n + 1) |x| {
            const f = [3]f32{ @as(f32, @floatFromInt(x)) * s, @as(f32, @floatFromInt(y)) * s, 0 };
            for (f) |v| try bin.appendSlice(alloc, std.mem.asBytes(&v));
        };
        const nor_at = bin.items.len;
        for (0..nv) |_| for ([3]f32{ 0, 0, 1 }) |v| try bin.appendSlice(alloc, std.mem.asBytes(&v));
        const idx_at = bin.items.len;
        for (0..n) |y| for (0..n) |x| {
            const a: u32 = @intCast(y * (n + 1) + x);
            const w: u32 = n + 1;
            const q = [6]u32{ a, a + 1, a + w, a + 1, a + w + 1, a + w };
            for (q) |v| try bin.appendSlice(alloc, std.mem.asBytes(&v));
        };
        const b0 = mi * 3;
        const sep: []const u8 = if (mi > 0) "," else "";
        try views.print(alloc, "{s}{{\"buffer\":0,\"byteOffset\":{d},\"byteLength\":{d}}},{{\"buffer\":0,\"byteOffset\":{d},\"byteLength\":{d}}},{{\"buffer\":0,\"byteOffset\":{d},\"byteLength\":{d}}}", .{ sep, pos_at, nv * 12, nor_at, nv * 12, idx_at, n * n * 24 });
        try accessors.print(alloc, "{s}{{\"bufferView\":{d},\"componentType\":5126,\"count\":{d},\"type\":\"VEC3\",\"min\":[0,0,0],\"max\":[1,1,0]}},{{\"bufferView\":{d},\"componentType\":5126,\"count\":{d},\"type\":\"VEC3\"}},{{\"bufferView\":{d},\"componentType\":5125,\"count\":{d},\"type\":\"SCALAR\"}}", .{ sep, b0, nv, b0 + 1, nv, b0 + 2, n * n * 6 });
        try meshes.print(alloc, "{s}{{\"primitives\":[{{\"attributes\":{{\"POSITION\":{d},\"NORMAL\":{d}}},\"indices\":{d},\"material\":0}}]}}", .{ sep, b0, b0 + 1, b0 + 2 });
        if (mi == 0 and msft) {
            try nodes.print(alloc, "{{\"mesh\":0,\"extensions\":{{\"MSFT_lod\":{{\"ids\":[", .{});
            for (1..cells.len) |k| try nodes.print(alloc, "{s}{d}", .{ if (k > 1) "," else "", k });
            try nodes.print(alloc, "]}}}},\"extras\":{{\"MSFT_screencoverage\":[0.5,0.2,0.05]}}}}", .{});
        } else try nodes.print(alloc, "{s}{{\"mesh\":{d}}}", .{ sep, mi });
    }
    const enc = std.base64.standard.Encoder;
    const b64 = try alloc.alloc(u8, enc.calcSize(bin.items.len));
    defer alloc.free(b64);
    _ = enc.encode(b64, bin.items);
    try json.print(alloc, "{{\"asset\":{{\"version\":\"2.0\"}},\"scene\":0,\"scenes\":[{{\"nodes\":[0]}}],\"nodes\":[{s}],\"meshes\":[{s}],\"materials\":[{{}}],\"accessors\":[{s}],\"bufferViews\":[{s}],\"buffers\":[{{\"byteLength\":{d},\"uri\":\"data:application/octet-stream;base64,{s}\"}}]}}", .{ nodes.items, meshes.items, accessors.items, views.items, bin.items.len, b64 });
    return json.toOwnedSlice(alloc);
}

test "lod: the MSFT_lod nodes of a file become the levels of the first node's mesh" {
    const data = try gridGltf(fileio.alloc, &.{ 8, 4, 2 }, true);
    var md = try Model.loadBytes(.{ .gpa = testing.allocator, .path = "lod.gltf", .data = data });
    defer md.deinit();
    try testing.expectEqual(@as(usize, 1), md.instances.len);
    try testing.expectEqual(@as(u8, 3), md.lod_levels);
    const p = &md.meshes[0].primitives[0];
    try testing.expectEqual(@as(u32, 8 * 8 * 6), p.index_count);
    try testing.expectEqual(@as(u32, 4 * 4 * 6), p.range(1).index_count);
    try testing.expectEqual(@as(u32, 2 * 2 * 6), p.range(2).index_count);
    try testing.expectEqual(@as(u32, 2 * 2 * 6), p.range(5).index_count);
    for (md.meshes[0].indices) |i| try testing.expect(i < md.meshes[0].vertices.len);
    try testing.expect(md.lod_error[1] > 0 and md.lod_error[2] > md.lod_error[1]);
}

test "lod: a file without levels is generated at import when asked, and left alone when not" {
    {
        const data = try gridGltf(fileio.alloc, &.{24}, false);
        var md = try Model.loadBytes(.{ .gpa = testing.allocator, .path = "grid.gltf", .data = data });
        defer md.deinit();
        try testing.expectEqual(@as(u8, 1), md.lod_levels);
    }
    const data = try gridGltf(fileio.alloc, &.{24}, false);
    var md = try Model.loadBytes(.{ .gpa = testing.allocator, .path = "grid.gltf", .data = data, .lod = .{ .enabled = true } });
    defer md.deinit();
    try testing.expect(md.lod_levels > 1);
    const p = &md.meshes[0].primitives[0];
    var prev: u32 = p.index_count;
    for (1..md.lod_levels) |l| {
        const r = p.range(@intCast(l));
        try testing.expect(r.index_count < prev);
        try testing.expect(r.index_count % 3 == 0);
        for (md.meshes[0].indices[r.first_index..][0..r.index_count]) |i| try testing.expect(i < md.meshes[0].vertices.len);
        prev = r.index_count;
    }
    try testing.expect(md.lod_error[md.lod_levels - 1] <= 1e-3);
}

test "lod: turning levels on and off ten times on a loaded model leaves no memory behind (the allocator cannot be reached from the public API)" {
    var settings: lod.Settings = .{};
    const data = try gridGltf(fileio.alloc, &.{24}, false);
    var md = try Model.loadBytes(.{ .gpa = testing.allocator, .path = "grid.gltf", .data = data });
    defer md.deinit();
    for (0..10) |_| {
        settings.enabled = true;
        try testing.expect(try md.syncLods(settings));
        try testing.expect(md.lod_levels > 1);
        try testing.expect(!try md.syncLods(settings));
        settings.enabled = false;
        try testing.expect(try md.syncLods(settings));
        try testing.expectEqual(@as(u8, 1), md.lod_levels);
        try testing.expectEqual(@as(usize, 24 * 24 * 6), md.meshes[0].indices.len);
    }
    settings.enabled = true;
    settings.levels = 2;
    try testing.expect(try md.syncLods(settings));
    settings.levels = 3;
    try testing.expect(try md.syncLods(settings));
}
