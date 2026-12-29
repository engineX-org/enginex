//! The result of one sokol-shdc run, as a runtime shader. Editor builds only (shader hot reload).
//!
//! sokol-shdc with `--format=bare_yaml` writes, for each program of a `.glsl` file and each
//! requested shader language, the vertex and fragment source in its own file plus one YAML file
//! with the reflection: entry points, uniform blocks, textures, samplers and the register numbers
//! of the target API. `Dyn.build` reads that YAML and the source files and fills the same
//! `sg.ShaderDesc` the generated Zig module would, for the backend the program runs on, so a
//! recompiled shader needs no recompiled Zig.
//!
//! The YAML has no names for the members of a uniform block (only vec4 arrays); those come from
//! `reflect.zig`, which reads the GLSL file itself.
const sokol = @import("sokol");
const std = @import("std");
const sg = sokol.gfx;
const fileio = @import("../fileio.zig");
const fx = @import("../rendergraph/effects.zig");
const reflect = @import("reflect.zig");
const test_scratch = @import("../test_scratch.zig");

pub const Diag = reflect.Diag;

/// The shader language of a backend, as sokol-shdc spells it. Null for a backend without one here.
pub fn slangFor(backend: sg.Backend) ?[]const u8 {
    return switch (backend) {
        .GLCORE => "glsl410",
        .GLES3 => "glsl300es",
        .D3D11 => "hlsl5",
        .METAL_MACOS => "metal_macos",
        .METAL_IOS => "metal_ios",
        .METAL_SIMULATOR => "metal_sim",
        .VULKAN => "spirv_vk",
        else => null,
    };
}

// ------------------------------------------------------------------------------ YAML subset

/// A line of the reflection file as a node: `key: value`, or `-` for a list item. Children are
/// the lines below it with a deeper indent.
pub const Node = struct {
    key: []const u8,
    val: []const u8,
    kids: []Node = &.{},

    pub fn get(n: *const Node, key: []const u8) ?*const Node {
        for (n.kids) |*k| if (std.mem.eql(u8, k.key, key)) return k;
        return null;
    }

    pub fn str(n: *const Node, key: []const u8) ?[]const u8 {
        return (n.get(key) orelse return null).val;
    }

    pub fn int(n: *const Node, key: []const u8) ?u32 {
        // sokol-shdc writes the SPIR-V binding numbers as `0;`.
        const v = std.mem.trimEnd(u8, n.str(key) orelse return null, ";");
        return std.fmt.parseInt(u32, v, 10) catch null;
    }

    /// The list items below `key`.
    pub fn items(n: *const Node, key: []const u8) []const Node {
        const l = n.get(key) orelse return &.{};
        return l.kids;
    }
};

/// Parses the reflection file. Only what sokol-shdc writes: indentation, `key: value` and `-`.
pub fn parseYaml(a: std.mem.Allocator, text: []const u8) std.mem.Allocator.Error!Node {
    const Line = struct { indent: usize, key: []const u8, val: []const u8 };
    var lines: std.ArrayList(Line) = .empty;
    defer lines.deinit(a);
    var it = std.mem.splitScalar(u8, text, '\n');
    while (it.next()) |raw| {
        const l = std.mem.trimEnd(u8, raw, "\r ");
        const t = std.mem.trimStart(u8, l, " ");
        if (t.len == 0 or t[0] == '#') continue;
        const indent = l.len - t.len;
        if (t[0] == '-') {
            try lines.append(a, .{ .indent = indent, .key = "-", .val = std.mem.trim(u8, t[1..], " ") });
            continue;
        }
        const colon = std.mem.findScalar(u8, t, ':') orelse {
            try lines.append(a, .{ .indent = indent, .key = t, .val = "" });
            continue;
        };
        try lines.append(a, .{ .indent = indent, .key = t[0..colon], .val = std.mem.trim(u8, t[colon + 1 ..], " ") });
    }
    const P = struct {
        fn level(al: std.mem.Allocator, ls: []const Line, idx: *usize, indent: usize) std.mem.Allocator.Error![]Node {
            var out: std.ArrayList(Node) = .empty;
            while (idx.* < ls.len and ls[idx.*].indent == indent) {
                const l = ls[idx.*];
                idx.* += 1;
                var node = Node{ .key = try al.dupe(u8, l.key), .val = try al.dupe(u8, l.val) };
                if (idx.* < ls.len and ls[idx.*].indent > indent) {
                    node.kids = try level(al, ls, idx, ls[idx.*].indent);
                }
                try out.append(al, node);
            }
            return out.toOwnedSlice(al);
        }
    };
    var idx: usize = 0;
    const kids = try P.level(a, lines.items, &idx, if (lines.items.len > 0) lines.items[0].indent else 0);
    return .{ .key = "", .val = "", .kids = kids };
}

// ------------------------------------------------------------------------------ a program

/// One program compiled for the current backend. Owns the shader sources.
pub const Dyn = struct {
    arena: std.heap.ArenaAllocator,
    name: []const u8,
    /// The `.glsl` file it came from.
    file: []const u8,
    info: reflect.Program,
    /// Pointers inside refer to `arena`.
    desc: sg.ShaderDesc,
    /// Made by the renderer once the GPU accepted the sources.
    shader: sg.Shader = .{},

    pub fn deinit(d: *Dyn) void {
        d.arena.deinit();
    }
};

pub const BuildError = error{ InvalidShader, OutOfMemory };

fn stage(s: []const u8) sg.ShaderStage {
    return if (std.mem.eql(u8, s, "vertex")) .VERTEX else if (std.mem.eql(u8, s, "fragment")) .FRAGMENT else .NONE;
}

fn uniformType(s: []const u8) sg.UniformType {
    const names = [_][]const u8{ "invalid", "float", "vec2", "vec3", "vec4", "int", "ivec2", "ivec3", "ivec4", "mat4" };
    for (names, 0..) |n, i| if (std.mem.eql(u8, n, s)) return @fromBackingInt(@intCast(i));
    return .INVALID;
}

fn imageType(s: []const u8) sg.ImageType {
    if (std.mem.eql(u8, s, "cube")) return .CUBE;
    if (std.mem.eql(u8, s, "3d")) return ._3D;
    if (std.mem.eql(u8, s, "array")) return .ARRAY;
    return ._2D;
}

fn sampleType(s: []const u8) sg.ImageSampleType {
    if (std.mem.eql(u8, s, "depth")) return .DEPTH;
    if (std.mem.eql(u8, s, "sint")) return .SINT;
    if (std.mem.eql(u8, s, "uint")) return .UINT;
    if (std.mem.eql(u8, s, "unfilterable_float")) return .UNFILTERABLE_FLOAT;
    return .FLOAT;
}

fn samplerType(s: []const u8) sg.SamplerType {
    if (std.mem.eql(u8, s, "nonfiltering")) return .NONFILTERING;
    if (std.mem.eql(u8, s, "comparison")) return .COMPARISON;
    return .FILTERING;
}

fn u8of(n: *const Node, key: []const u8) u8 {
    return @intCast(@min(n.int(key) orelse 0, 255));
}

/// Reads the source file of a function node (`vertex_func`) into the arena, null terminated.
fn funcSource(a: std.mem.Allocator, f: *const Node, file: []const u8, what: []const u8, d: *Diag) BuildError!sg.ShaderFunction {
    const path = f.str("path") orelse {
        d.print("{s}: shdc wrote no {s} source path\n", .{ file, what });
        return error.InvalidShader;
    };
    const pz = try a.dupeSentinel(u8, path, 0);
    const data = fileio.readFile(pz) orelse {
        d.print("{s}: cannot read the {s} source {s}\n", .{ file, what, path });
        return error.InvalidShader;
    };
    defer fileio.alloc.free(data);
    var out = sg.ShaderFunction{};
    if (std.mem.eql(u8, f.str("is_binary") orelse "false", "true")) {
        const bytes = try a.dupe(u8, data);
        out.bytecode = .{ .ptr = bytes.ptr, .size = bytes.len };
    } else {
        out.source = (try a.dupeSentinel(u8, data, 0)).ptr;
    }
    out.entry = (try a.dupeSentinel(u8, f.str("entry_point") orelse "main", 0)).ptr;
    if (f.str("d3d11_target")) |t| out.d3d11_target = (try a.dupeSentinel(u8, t, 0)).ptr;
    return out;
}

/// Builds the programs of `yaml_text` (the reflection of one shdc run for one language) for
/// `refl`, the reflection of the same `.glsl` file. `file` names the file in messages.
pub fn build(args: struct { gpa: std.mem.Allocator, out: *std.ArrayList(Dyn), file: []const u8, refl: *const reflect.File, rel: []const u8, load_opts: *Diag }) BuildError!void {
    var tmp = std.heap.ArenaAllocator.init(args.gpa);
    defer tmp.deinit();
    const root = try parseYaml(tmp.allocator(), args.rel);
    const shaders = root.get("shaders") orelse {
        args.load_opts.print("{s}: the reflection file has no shaders\n", .{args.file});
        return error.InvalidShader;
    };
    if (shaders.kids.len == 0) {
        args.load_opts.print("{s}: the reflection file lists no shader language\n", .{args.file});
        return error.InvalidShader;
    }
    const first = shaders.kids[0];
    var ok = true;
    for (first.items("programs")) |pn| {
        const name = pn.str("name") orelse continue;
        const info = args.refl.find(name) orelse {
            args.load_opts.print("{s}: shdc made program '{s}', which the parser did not find\n", .{ args.file, name });
            ok = false;
            continue;
        };
        const dyn = buildOne(args.gpa, args.file, info, &pn, args.load_opts) catch |e| switch (e) {
            error.InvalidShader => {
                ok = false;
                continue;
            },
            error.OutOfMemory => return e,
        };
        try args.out.append(args.gpa, dyn);
    }
    if (!ok) {
        for (args.out.items) |*o| o.deinit();
        args.out.clearRetainingCapacity();
        return error.InvalidShader;
    }
    if (args.out.items.len == 0) {
        args.load_opts.print("{s}: shdc made no program\n", .{args.file});
        return error.InvalidShader;
    }
}

fn buildOne(gpa: std.mem.Allocator, file: []const u8, info: *const reflect.Program, pn: *const Node, d: *Diag) BuildError!Dyn {
    const name = pn.str("name").?;
    var dyn = Dyn{
        .arena = std.heap.ArenaAllocator.init(gpa),
        .name = undefined,
        .file = undefined,
        .info = undefined,
        .desc = .{},
    };
    errdefer dyn.arena.deinit();
    const a = dyn.arena.allocator();
    dyn.name = try a.dupe(u8, name);
    dyn.file = try a.dupe(u8, file);
    dyn.info = try info.dupe(a);
    dyn.info.name = dyn.name;
    var desc = sg.ShaderDesc{};
    desc.label = (try a.dupeSentinel(u8, name, 0)).ptr;

    const vf = pn.get("vertex_func") orelse {
        d.print("{s}: program '{s}' has no vertex function\n", .{ file, name });
        return error.InvalidShader;
    };
    const ff = pn.get("fragment_func") orelse {
        d.print("{s}: program '{s}' has no fragment function\n", .{ file, name });
        return error.InvalidShader;
    };
    desc.vertex_func = try funcSource(a, vf, file, "vertex", d);
    desc.fragment_func = try funcSource(a, ff, file, "fragment", d);

    var ok = true;
    for (pn.items("uniform_blocks")) |ub| {
        const slot = u8of(&ub, "slot");
        if (slot >= desc.uniform_blocks.len) continue;
        const size = ub.int("size") orelse 0;
        const blk = &desc.uniform_blocks[slot];
        blk.stage = stage(ub.str("stage") orelse "");
        blk.layout = .STD140;
        blk.size = size;
        blk.hlsl_register_b_n = u8of(&ub, "hlsl_register_b_n");
        blk.msl_buffer_n = u8of(&ub, "msl_buffer_n");
        blk.spirv_set0_binding_n = u8of(&ub, "spirv_set0_binding_n");
        for (ub.items("glsl_uniforms"), 0..) |gu, j| {
            if (j >= blk.glsl_uniforms.len) break;
            blk.glsl_uniforms[j].type = uniformType(gu.str("type") orelse "");
            blk.glsl_uniforms[j].array_count = @intCast(gu.int("array_count") orelse 0);
            blk.glsl_uniforms[j].glsl_name = (try a.dupeSentinel(u8, gu.str("glsl_name") orelse "", 0)).ptr;
        }
        // The parser and shdc must agree on the block size, or a material writes garbage.
        for (info.blocks) |rb| if (rb.slot == slot and rb.size != size) {
            d.print("{s}:{d}: uniform block '{s}' is {d} bytes for shdc but {d} for the engine's parser (std140 rules differ)\n", .{ file, rb.line, rb.name, size, rb.size });
            ok = false;
        };
    }
    if (!ok) return error.InvalidShader;
    for (pn.items("views")) |vw| {
        const t = vw.get("texture") orelse continue;
        const slot = u8of(t, "slot");
        if (slot >= desc.views.len) continue;
        const v = &desc.views[slot].texture;
        v.stage = stage(t.str("stage") orelse "");
        v.image_type = imageType(t.str("type") orelse "");
        v.sample_type = sampleType(t.str("sample_type") orelse "");
        v.multisampled = std.mem.eql(u8, t.str("multisampled") orelse "false", "true");
        v.hlsl_register_t_n = u8of(t, "hlsl_register_t_n");
        v.msl_texture_n = u8of(t, "msl_texture_n");
        v.spirv_set1_binding_n = u8of(t, "spirv_set1_binding_n");
    }
    for (pn.items("views")) |vw| {
        const t = vw.get("storage_buffer") orelse continue;
        const slot = u8of(t, "slot");
        if (slot >= desc.views.len) continue;
        const v = &desc.views[slot].storage_buffer;
        v.stage = stage(t.str("stage") orelse "");
        v.readonly = std.mem.eql(u8, t.str("readonly") orelse "false", "true");
        v.hlsl_register_t_n = u8of(t, "hlsl_register_t_n");
        v.hlsl_register_u_n = u8of(t, "hlsl_register_u_n");
        v.msl_buffer_n = u8of(t, "msl_buffer_n");
        v.spirv_set1_binding_n = u8of(t, "spirv_set1_binding_n");
        v.glsl_binding_n = u8of(t, "glsl_binding_n");
    }
    for (pn.items("samplers")) |sm| {
        const slot = u8of(&sm, "slot");
        if (slot >= desc.samplers.len) continue;
        const s = &desc.samplers[slot];
        s.stage = stage(sm.str("stage") orelse "");
        s.sampler_type = samplerType(sm.str("sampler_type") orelse "");
        s.hlsl_register_s_n = u8of(&sm, "hlsl_register_s_n");
        s.msl_sampler_n = u8of(&sm, "msl_sampler_n");
        s.spirv_set1_binding_n = u8of(&sm, "spirv_set1_binding_n");
    }
    for (pn.items("texture_sampler_pairs"), 0..) |tp, j| {
        if (j >= desc.texture_sampler_pairs.len) break;
        const p = &desc.texture_sampler_pairs[j];
        p.stage = stage(tp.str("stage") orelse "");
        p.view_slot = u8of(&tp, "view_slot");
        p.sampler_slot = u8of(&tp, "sampler_slot");
        if (tp.str("glsl_name")) |g| p.glsl_name = (try a.dupeSentinel(u8, g, 0)).ptr;
    }
    for (pn.items("attrs")) |an| {
        const i = an.int("slot") orelse continue;
        if (i >= desc.attrs.len) continue;
        const at = for (info.attrs) |at| {
            if (at.location != null and at.location.? == i) break at;
        } else continue;
        desc.attrs[i].base_type = .FLOAT;
        desc.attrs[i].glsl_name = (try a.dupeSentinel(u8, at.name, 0)).ptr;
        desc.attrs[i].hlsl_sem_name = "TEXCOORD";
        desc.attrs[i].hlsl_sem_index = @intCast(i);
    }
    for (pn.items("uniform_blocks")) |ub| try checkMeshSlot(.{ .table = fx.mesh_blocks, .name = ub.str("struct_name") orelse "", .slot = u8of(&ub, "slot"), .file = file, .program = name, .d = d });
    for (pn.items("views")) |vw| if (vw.get("texture")) |t| try checkMeshSlot(.{ .table = fx.mesh_views, .name = t.str("name") orelse "", .slot = u8of(t, "slot"), .file = file, .program = name, .d = d });
    for (pn.items("samplers")) |sm| try checkMeshSlot(.{ .table = fx.mesh_samplers, .name = sm.str("name") orelse "", .slot = u8of(&sm, "slot"), .file = file, .program = name, .d = d });
    dyn.desc = desc;
    return dyn;
}

fn checkMeshSlot(o: struct { table: []const fx.MeshSlot, name: []const u8, slot: u8, file: []const u8, program: []const u8, d: *Diag }) BuildError!void {
    const want = fx.MeshSlot.find(o.table, o.name) orelse return;
    if (want == o.slot) return;
    o.d.print("{s}: program '{s}': {s} has binding {d}; the 3D renderer binds it at {d} (enginex/mesh.glsl)\n", .{ o.file, o.program, o.name, o.slot, want });
    return error.InvalidShader;
}

// ------------------------------------------------------------------------------ tests

test "shdc: the YAML subset parses into a tree" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const root = try parseYaml(arena.allocator(),
        \\shaders:
        \\  -
        \\    slang: glsl410
        \\    programs:
        \\      -
        \\        name: post
        \\        uniform_blocks:
        \\          -
        \\            slot: 1
        \\            size: 48
        \\          -
        \\            slot: 2
        \\            size: 16
    );
    const sh = root.get("shaders").?;
    const prog = sh.kids[0].items("programs")[0];
    try std.testing.expectEqualStrings("post", prog.str("name").?);
    const ubs = prog.items("uniform_blocks");
    try std.testing.expectEqual(@as(usize, 2), ubs.len);
    try std.testing.expectEqual(@as(u32, 48), ubs[0].int("size").?);
    try std.testing.expectEqual(@as(u32, 2), ubs[1].int("slot").?);
}

test "shdc: SPIR-V binding numbers keep their trailing semicolon out of the number" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const root = try parseYaml(arena.allocator(),
        \\samplers:
        \\  -
        \\    slot: 0
        \\    spirv_set1_binding_n: 32;
    );
    try std.testing.expectEqual(@as(u32, 32), root.items("samplers")[0].int("spirv_set1_binding_n").?);
}

test "shdc: a program keeps its reflection once the parser's arena and the shader text are gone (hot reload frees both; no public interface reaches the gap)" {
    const gpa = std.testing.allocator;
    var out = try test_scratch.Scratch.init();
    defer out.deinit();
    try out.write("look.vert", "void main() {}\n");
    try out.write("look.frag", "void main() {}\n");
    var vb: [512]u8 = undefined;
    var fb: [512]u8 = undefined;
    const yaml = try gpa.print(
        \\shaders:
        \\  -
        \\    slang: glsl410
        \\    programs:
        \\      -
        \\        name: look
        \\        vertex_func:
        \\          path: {s}
        \\        fragment_func:
        \\          path: {s}
    , .{ try out.pathOf(&vb, "look.vert"), try out.pathOf(&fb, "look.frag") });
    defer gpa.free(yaml);
    const src = try gpa.dupe(u8,
        \\@vs vs
        \\in vec2 pos;
        \\in vec2 uv0;
        \\@end
        \\@fs fs
        \\layout(binding=1) uniform fs_params { vec3 tint; float amount; };
        \\layout(binding=0) uniform texture2D screen;
        \\layout(binding=0) uniform sampler smp;
        \\@end
        \\@program look vs fs
    );
    defer gpa.free(src);
    var progs: std.ArrayList(Dyn) = .empty;
    defer {
        for (progs.items) |*p| p.deinit();
        progs.deinit(gpa);
    }
    var d: Diag = .{};
    {
        var arena = std.heap.ArenaAllocator.init(gpa);
        defer arena.deinit();
        const refl = try reflect.parse(.{ .arena = arena.allocator(), .file = "look.glsl", .src = src, .d = &d });
        try build(.{ .gpa = gpa, .out = &progs, .file = "look.glsl", .refl = &refl, .rel = yaml, .load_opts = &d });
    }
    @memset(src, 'x');
    const info = &progs.items[0].info;
    const block = info.blockNamed("fs_params").?;
    try std.testing.expectEqualStrings("tint", block.members[0].name);
    try std.testing.expectEqualStrings("amount", block.members[1].name);
    try std.testing.expectEqualStrings("screen", info.images[0].name);
    try std.testing.expectEqualStrings("texture2D", info.images[0].kind);
    try std.testing.expectEqualStrings("smp", info.samplers[0].name);
    try std.testing.expectEqualStrings("uv0", info.attrs[1].name);
    try std.testing.expectEqualStrings("vec2", info.attrs[1].ty);
    try std.testing.expectEqualStrings("vs", info.vs_section);
}
