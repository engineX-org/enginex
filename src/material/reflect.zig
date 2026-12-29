//! Reflection of an annotated GLSL file (the input of sokol-shdc): the programs in it, and for each
//! program its uniform blocks with every member (name, type, byte offset, hints), its textures,
//! samplers and vertex inputs. The parser needs no allocator and runs at comptime, so the built-in
//! shaders are described in the binary without shipping a compiler, and at runtime for a shader the
//! editor just recompiled.
//!
//! sokol-shdc's own reflection (the YAML file) lists uniform blocks as arrays of vec4 and drops the
//! member names, so the names come from here. Offsets follow the std140 rules sokol-shdc uses.
//! `Program.size` checks agree with shdc's block sizes when a shader is loaded at runtime.
//!
//! What the parser reads (everything else in the file is shdc's business):
//!
//!     @vs vs
//!     layout(binding=0) uniform vs_params { float sys_flip; };
//!     in vec2 pos;
//!     @end
//!     @fs fs
//!     layout(binding=1) uniform fs_params {
//!         vec3 tint;      // @color
//!         float amount;   // @range 0 2
//!     };
//!     layout(binding=0) uniform texture2D screen;
//!     layout(binding=0) uniform sampler smp;
//!     @end
//!     @program name vs fs
//!
//! A `@block name` section (shdc's shared code) holds declarations too, and a fragment or vertex section that has
//! `@include_block name` takes them as its own, so two shaders can share one body.
//!
//! Hints are a trailing comment on the member's line: `// @color` (vec3 or vec4, drawn as a colour
//! picker) and `// @range <min> <max>` (a slider). A member named `sys_*` is filled by the engine
//! and is not a material parameter (see `material.zig`). A texture or sampler named `sys_*` is the
//! engine's too and is not listed, except `sys_history`, which a fullscreen material has.
const schema = @import("../rendergraph/schema.zig");
const std = @import("std");

pub const Diag = schema.Diag;

pub const max_programs = 8;
pub const max_blocks = 3;
pub const max_members = 16;
pub const max_images = 8;
pub const max_samplers = 2;
pub const max_attrs = 12;

pub const Stage = enum { vs, fs };

pub const Ty = enum {
    float,
    vec2,
    vec3,
    vec4,
    int,
    mat4,

    /// Floats a value of this type holds; 0 for types a material cannot set.
    pub fn floats(t: Ty) u8 {
        return switch (t) {
            .float => 1,
            .vec2 => 2,
            .vec3 => 3,
            .vec4 => 4,
            .int, .mat4 => 0,
        };
    }

    fn sizeBytes(t: Ty) u16 {
        return switch (t) {
            .float, .int => 4,
            .vec2 => 8,
            .vec3 => 12,
            .vec4 => 16,
            .mat4 => 64,
        };
    }

    fn alignBytes(t: Ty) u16 {
        return switch (t) {
            .float, .int => 4,
            .vec2 => 8,
            .vec3, .vec4, .mat4 => 16,
        };
    }

    fn parse(s: []const u8) ?Ty {
        return std.meta.stringToEnum(Ty, s);
    }
};

pub const Member = struct {
    name: []const u8 = "",
    ty: Ty = .float,
    /// Byte offset in the block.
    offset: u16 = 0,
    array_len: u16 = 1,
    /// `// @color`
    color: bool = false,
    /// `// @range min max`
    has_range: bool = false,
    min: f32 = 0,
    max: f32 = 1,
    line: u32 = 0,

    /// An engine-filled member (`sys_time`, `sys_flip`, ...).
    pub fn isSys(m: Member) bool {
        return std.mem.startsWith(u8, m.name, "sys_");
    }
};

pub const Block = struct {
    name: []const u8 = "",
    stage: Stage = .vs,
    /// Bind slot (`layout(binding=N)`); the slot of `UB_<name>` in the generated module.
    slot: u8 = 0,
    /// Bytes, a multiple of 16.
    size: u16 = 0,
    n: u8 = 0,
    members: [max_members]Member = @splat(.{}),
    line: u32 = 0,

    pub fn list(b: *const Block) []const Member {
        return b.members[0..b.n];
    }

    fn member(b: *Block, o: struct { cursor: *u16, decl: []const u8, comment: []const u8, file: []const u8, line: u32, d: *Diag }) bool {
        var it = std.mem.tokenizeAny(u8, o.decl, " \t");
        const ty_s = it.next() orelse return true;
        const name_full = it.next() orelse {
            o.d.print("{s}:{d}: uniform member '{s}' has no name\n", .{ o.file, o.line, ty_s });
            return false;
        };
        const ty = Ty.parse(ty_s) orelse {
            o.d.print("{s}:{d}: uniform member '{s}' has type '{s}': use float, vec2, vec3, vec4, int or mat4\n", .{ o.file, o.line, name_full, ty_s });
            return false;
        };
        var name = name_full;
        var alen: u16 = 1;
        if (std.mem.findScalar(u8, name_full, '[')) |bi| {
            name = name_full[0..bi];
            const close = std.mem.findScalar(u8, name_full, ']') orelse bi;
            alen = std.fmt.parseInt(u16, name_full[bi + 1 .. close], 10) catch 0;
            if (alen == 0) {
                o.d.print("{s}:{d}: uniform member '{s}': the array size must be a number\n", .{ o.file, o.line, name });
                return false;
            }
        }
        if (b.n == max_members) {
            o.d.print("{s}:{d}: uniform block '{s}' has more than {d} members\n", .{ o.file, o.line, b.name, max_members });
            return false;
        }
        var m = Member{ .name = name, .ty = ty, .array_len = alen, .line = o.line };
        const al: u16 = if (alen > 1) 16 else ty.alignBytes();
        m.offset = alignUp(o.cursor.*, al);
        const stride: u16 = if (alen > 1) alignUp(ty.sizeBytes(), 16) else ty.sizeBytes();
        o.cursor.* = m.offset + stride * alen;
        if (alen > 1) {
            // The last element of an array takes only its own size, but the next member starts on 16.
            o.cursor.* = alignUp(o.cursor.*, 16);
        }
        hints(&m, o.comment, o.file, o.line, o.d) catch return false;
        b.members[b.n] = m;
        b.n += 1;
        return true;
    }
};

pub const Image = struct {
    name: []const u8 = "",
    slot: u8 = 0,
    /// `texture2D`, `textureCube`, ...
    kind: []const u8 = "",
    line: u32 = 0,
};

pub const Sampler = struct {
    name: []const u8 = "",
    slot: u8 = 0,
};

pub const Attr = struct {
    name: []const u8 = "",
    ty: []const u8 = "",
    /// `layout(location=N)`, else its place among the program's vertex inputs, as sokol-shdc numbers them.
    location: ?u8 = null,
};

pub const Program = struct {
    name: []const u8 = "",
    vs_section: []const u8 = "",
    n_blocks: u8 = 0,
    blocks: [max_blocks]Block = @splat(.{}),
    n_images: u8 = 0,
    images: [max_images]Image = @splat(.{}),
    n_samplers: u8 = 0,
    samplers: [max_samplers]Sampler = @splat(.{}),
    n_attrs: u8 = 0,
    attrs: [max_attrs]Attr = @splat(.{}),

    pub fn blockList(p: *const Program) []const Block {
        return p.blocks[0..p.n_blocks];
    }

    pub fn imageList(p: *const Program) []const Image {
        return p.images[0..p.n_images];
    }

    pub fn attrList(p: *const Program) []const Attr {
        return p.attrs[0..p.n_attrs];
    }

    pub fn findImage(p: *const Program, name: []const u8) ?Image {
        for (p.imageList()) |im| if (std.mem.eql(u8, im.name, name)) return im;
        return null;
    }

    pub fn blockNamed(p: *const Program, name: []const u8) ?*const Block {
        for (p.blockList()) |*b| if (std.mem.eql(u8, b.name, name)) return b;
        return null;
    }

    pub fn hasAttr(p: *const Program, name: []const u8) bool {
        for (p.attrList()) |a| if (std.mem.eql(u8, a.name, name)) return true;
        return false;
    }

    fn join(p: *Program, args: struct { name: []const u8, secs: []const Section, vs: *const Section, fs: *const Section, file: []const u8, line: u32, d: *Diag }) bool {
        p.* = .{ .name = args.name };
        var parts: [2 + 2 * max_includes]*const Section = undefined;
        var part_stage: [2 + 2 * max_includes]Stage = undefined;
        var n_parts: usize = 0;
        for ([_]*const Section{ args.vs, args.fs }, [_]Stage{ .vs, .fs }) |s, st| {
            parts[n_parts] = s;
            part_stage[n_parts] = st;
            n_parts += 1;
            for (s.inc[0..s.n_inc]) |bn| {
                parts[n_parts] = findBlock(args.secs, bn) orelse {
                    args.d.print("{s}:{d}: @program {s}: no @block '{s}'\n", .{ args.file, args.line, args.name, bn });
                    return false;
                };
                part_stage[n_parts] = st;
                n_parts += 1;
            }
        }
        for (parts[0..n_parts], part_stage[0..n_parts]) |s, st| {
            for (s.blocks[0..s.n_blocks]) |sb| {
                var b = sb;
                b.stage = st;
                if (p.n_blocks == max_blocks) {
                    args.d.print("{s}:{d}: @program {s}: more than {d} uniform blocks\n", .{ args.file, args.line, args.name, max_blocks });
                    return false;
                }
                for (p.blockList()) |o| if (o.slot == b.slot) {
                    args.d.print("{s}:{d}: @program {s}: uniform blocks '{s}' and '{s}' share binding {d}\n", .{ args.file, args.line, args.name, o.name, b.name, b.slot });
                    return false;
                };
                p.blocks[p.n_blocks] = b;
                p.n_blocks += 1;
            }
            for (s.images[0..s.n_images]) |im| {
                if (p.n_images == max_images) return false;
                p.images[p.n_images] = im;
                p.n_images += 1;
            }
            for (s.samplers[0..s.n_samplers]) |sm| {
                if (p.n_samplers == max_samplers) return false;
                p.samplers[p.n_samplers] = sm;
                p.n_samplers += 1;
            }
        }
        p.vs_section = args.vs.name;
        var vs_parts: [1 + max_includes]*const Section = undefined;
        vs_parts[0] = args.vs;
        for (args.vs.inc[0..args.vs.n_inc], 1..) |bn, i| vs_parts[i] = findBlock(args.secs, bn).?;
        for (vs_parts[0 .. 1 + args.vs.n_inc]) |s| for (s.attrs[0..s.n_attrs]) |a| {
            if (p.n_attrs == max_attrs) {
                args.d.print("{s}:{d}: @program {s}: more than {d} vertex inputs\n", .{ args.file, args.line, args.name, max_attrs });
                return false;
            }
            p.attrs[p.n_attrs] = a;
            if (a.location == null) p.attrs[p.n_attrs].location = p.n_attrs;
            p.n_attrs += 1;
        };
        return true;
    }
};

/// The programs of one `.glsl` file.
pub const File = struct {
    n: u8 = 0,
    programs: [max_programs]Program = @splat(.{}),

    pub fn list(f: *const File) []const Program {
        return f.programs[0..f.n];
    }

    pub fn find(f: *const File, name: []const u8) ?*const Program {
        for (f.list()) |*p| if (std.mem.eql(u8, p.name, name)) return p;
        return null;
    }
};

const Section = struct {
    name: []const u8 = "",
    stage: Stage = .vs,
    /// A `@block`: only found by an `@include_block`, never by a `@program`.
    block: bool = false,
    n_blocks: u8 = 0,
    blocks: [max_blocks]Block = @splat(.{}),
    n_images: u8 = 0,
    images: [max_images]Image = @splat(.{}),
    n_samplers: u8 = 0,
    samplers: [max_samplers]Sampler = @splat(.{}),
    n_attrs: u8 = 0,
    attrs: [max_attrs]Attr = @splat(.{}),
    /// The `@block`s this section includes.
    n_inc: u8 = 0,
    inc: [max_includes][]const u8 = @splat(""),
};

const max_sections = 12;
const max_includes = 2;

pub const ParseError = error{InvalidShader};

/// Parses `src`. `file` names it in messages ("file:line: ..."). Fills `out`.
pub fn parse(out: *File, file: []const u8, src: []const u8, d: *Diag) ParseError!void {
    return parseWith(out, file, "", src, d);
}

/// `parse` of `src`, with the text of the files it `@include`s read before it, so that their `@block`s are known to its
/// programs. Line numbers in messages count from the start of the part they are in.
pub fn parseWith(out: *File, file: []const u8, included: []const u8, src: []const u8, d: *Diag) ParseError!void {
    out.* = .{};
    var secs: [max_sections]Section = @splat(.{});
    var n_secs: usize = 0;
    var cur: ?usize = null;
    var ok = true;

    var line_no: u32 = 0;
    var in_included = included.len > 0;
    var lines = std.mem.splitScalar(u8, if (in_included) included else src, '\n');
    // A block spans lines; `open` is set while inside its braces.
    var open: ?*Block = null;
    var cursor: u16 = 0;
    // Inside the braces of an engine block (`sys_*`): nothing to read until the closing brace.
    var skip_block = false;
    while (true) {
        const raw = lines.next() orelse {
            if (!in_included) break;
            in_included = false;
            lines = std.mem.splitScalar(u8, src, '\n');
            line_no = 0;
            continue;
        };
        line_no += 1;
        var line = raw;
        if (line.len > 0 and line[line.len - 1] == '\r') line = line[0 .. line.len - 1];
        var comment: []const u8 = "";
        if (std.mem.find(u8, line, "//")) |ci| {
            comment = line[ci + 2 ..];
            line = line[0..ci];
        }
        const t = std.mem.trim(u8, line, " \t");
        if (t.len == 0) continue;
        if (skip_block) {
            if (std.mem.findScalar(u8, t, '}') != null) skip_block = false;
            continue;
        }

        if (t[0] == '@') {
            var it = std.mem.tokenizeAny(u8, t, " \t");
            const tag = it.next().?;
            if (std.mem.eql(u8, tag, "@vs") or std.mem.eql(u8, tag, "@fs") or std.mem.eql(u8, tag, "@block")) {
                if (n_secs == max_sections) {
                    d.print("{s}:{d}: more than {d} @vs/@fs sections\n", .{ file, line_no, max_sections });
                    return error.InvalidShader;
                }
                secs[n_secs] = .{ .name = it.next() orelse "", .stage = if (tag[1] == 'v') .vs else .fs, .block = tag[1] == 'b' };
                cur = n_secs;
                n_secs += 1;
            } else if (std.mem.eql(u8, tag, "@include_block")) {
                if (cur) |ci| {
                    const sec = &secs[ci];
                    if (sec.n_inc == max_includes) {
                        d.print("{s}:{d}: more than {d} @include_block in one section\n", .{ file, line_no, max_includes });
                        return error.InvalidShader;
                    }
                    sec.inc[sec.n_inc] = it.next() orelse "";
                    sec.n_inc += 1;
                }
            } else if (std.mem.eql(u8, tag, "@end")) {
                cur = null;
            } else if (std.mem.eql(u8, tag, "@program")) {
                const pname = it.next() orelse "";
                const vs_name = it.next() orelse "";
                const fs_name = it.next() orelse "";
                if (out.n == max_programs) {
                    d.print("{s}:{d}: more than {d} programs in one file\n", .{ file, line_no, max_programs });
                    return error.InvalidShader;
                }
                const vs = findSection(secs[0..n_secs], vs_name, .vs);
                const fs = findSection(secs[0..n_secs], fs_name, .fs);
                if (vs == null or fs == null) {
                    d.print("{s}:{d}: @program {s}: no @vs '{s}' or @fs '{s}' above it\n", .{ file, line_no, pname, vs_name, fs_name });
                    ok = false;
                    continue;
                }
                if (!out.programs[out.n].join(.{ .name = pname, .secs = secs[0..n_secs], .vs = vs.?, .fs = fs.?, .file = file, .line = line_no, .d = d })) ok = false;
                out.n += 1;
            }
            continue;
        }
        const si = cur orelse continue;
        const sec = &secs[si];

        if (open) |b| {
            // Members, until the closing brace.
            var rest = t;
            while (rest.len > 0) {
                if (rest[0] == '}') {
                    b.size = alignUp(cursor, 16);
                    open = null;
                    rest = std.mem.trim(u8, rest[1..], " \t;");
                    break;
                }
                const semi = std.mem.findScalar(u8, rest, ';') orelse {
                    d.print("{s}:{d}: expected ';' after the uniform member\n", .{ file, line_no });
                    return error.InvalidShader;
                };
                const decl = std.mem.trim(u8, rest[0..semi], " \t");
                rest = std.mem.trim(u8, rest[semi + 1 ..], " \t");
                if (decl.len == 0) continue;
                if (!(b).member(.{ .cursor = &cursor, .decl = decl, .comment = comment, .file = file, .line = line_no, .d = d })) ok = false;
            }
            continue;
        }

        if (std.mem.find(u8, t, "uniform")) |ui| {
            const binding = bindingOf(t[0..ui]) orelse {
                d.print("{s}:{d}: a uniform needs layout(binding=N)\n", .{ file, line_no });
                ok = false;
                continue;
            };
            var it = std.mem.tokenizeAny(u8, t[ui + "uniform".len ..], " \t;{");
            const first = it.next() orelse "";
            const second = it.next() orelse "";
            if (std.mem.startsWith(u8, first, "sys_") and std.mem.findScalar(u8, t, '{') != null) {
                // A uniform block the engine fills (a mesh pass's camera, lights, bones): not part
                // of what a material sees.
                if (std.mem.findScalar(u8, t, '}') == null) skip_block = true;
                continue;
            }
            if (!std.mem.eql(u8, second, "sys_history") and std.mem.startsWith(u8, second, "sys_") and (std.mem.startsWith(u8, first, "texture") or std.mem.startsWith(u8, first, "utexture") or std.mem.eql(u8, first, "sampler"))) continue;
            if (std.mem.startsWith(u8, first, "texture") or std.mem.startsWith(u8, first, "utexture")) {
                if (sec.n_images == max_images) {
                    d.print("{s}:{d}: more than {d} textures\n", .{ file, line_no, max_images });
                    return error.InvalidShader;
                }
                sec.images[sec.n_images] = .{ .name = second, .slot = binding, .kind = first, .line = line_no };
                sec.n_images += 1;
            } else if (std.mem.eql(u8, first, "sampler")) {
                if (sec.n_samplers == max_samplers) {
                    d.print("{s}:{d}: more than {d} samplers\n", .{ file, line_no, max_samplers });
                    return error.InvalidShader;
                }
                sec.samplers[sec.n_samplers] = .{ .name = second, .slot = binding };
                sec.n_samplers += 1;
            } else {
                if (sec.n_blocks == max_blocks) {
                    d.print("{s}:{d}: more than {d} uniform blocks in one stage\n", .{ file, line_no, max_blocks });
                    return error.InvalidShader;
                }
                const b = &sec.blocks[sec.n_blocks];
                b.* = .{ .name = first, .stage = sec.stage, .slot = binding, .line = line_no };
                sec.n_blocks += 1;
                cursor = 0;
                const brace = std.mem.findScalar(u8, t, '{') orelse {
                    d.print("{s}:{d}: expected '{{' after the block name\n", .{ file, line_no });
                    return error.InvalidShader;
                };
                open = b;
                // Members on the same line as the brace.
                var rest = std.mem.trim(u8, t[brace + 1 ..], " \t");
                while (rest.len > 0) {
                    if (rest[0] == '}') {
                        b.size = alignUp(cursor, 16);
                        open = null;
                        break;
                    }
                    const semi = std.mem.findScalar(u8, rest, ';') orelse break;
                    const decl = std.mem.trim(u8, rest[0..semi], " \t");
                    rest = std.mem.trim(u8, rest[semi + 1 ..], " \t");
                    if (decl.len > 0 and !(b).member(.{ .cursor = &cursor, .decl = decl, .comment = comment, .file = file, .line = line_no, .d = d })) ok = false;
                }
            }
        } else if ((sec.stage == .vs or sec.block) and (std.mem.startsWith(u8, t, "in ") or std.mem.find(u8, t, ") in ") != null)) {
            const at = std.mem.findLast(u8, t, "in ").?;
            var it = std.mem.tokenizeAny(u8, t[at + 3 ..], " \t;");
            const ty = it.next() orelse continue;
            const name = it.next() orelse continue;
            if (sec.n_attrs == max_attrs) {
                d.print("{s}:{d}: more than {d} vertex inputs\n", .{ file, line_no, max_attrs });
                return error.InvalidShader;
            }
            sec.attrs[sec.n_attrs] = .{ .name = name, .ty = ty, .location = layoutValue(t[0..at], "location") };
            sec.n_attrs += 1;
        }
    }
    if (open != null) {
        d.print("{s}: a uniform block is not closed\n", .{file});
        return error.InvalidShader;
    }
    if (out.n == 0) {
        d.print("{s}: no @program\n", .{file});
        return error.InvalidShader;
    }
    if (!ok) return error.InvalidShader;
}

fn findSection(secs: []const Section, name: []const u8, stage: Stage) ?*const Section {
    for (secs) |*s| if (!s.block and s.stage == stage and std.mem.eql(u8, s.name, name)) return s;
    return null;
}

fn findBlock(secs: []const Section, name: []const u8) ?*const Section {
    for (secs) |*s| if (s.block and std.mem.eql(u8, s.name, name)) return s;
    return null;
}

fn bindingOf(prefix: []const u8) ?u8 {
    return layoutValue(prefix, "binding");
}

fn layoutValue(prefix: []const u8, key: []const u8) ?u8 {
    const li = std.mem.find(u8, prefix, key) orelse return null;
    var i = li + key.len;
    while (i < prefix.len and (prefix[i] == ' ' or prefix[i] == '=')) i += 1;
    var v: u32 = 0;
    var any = false;
    while (i < prefix.len and prefix[i] >= '0' and prefix[i] <= '9') : (i += 1) {
        v = v * 10 + (prefix[i] - '0');
        any = true;
    }
    if (!any or v > 255) return null;
    return @intCast(v);
}

fn alignUp(v: u16, a: u16) u16 {
    return (v + a - 1) / a * a;
}

fn hints(m: *Member, comment: []const u8, file: []const u8, line: u32, d: *Diag) error{Bad}!void {
    var it = std.mem.tokenizeAny(u8, comment, " \t");
    while (it.next()) |tok| {
        if (std.mem.eql(u8, tok, "@color")) {
            if (m.ty != .vec3 and m.ty != .vec4) {
                d.print("{s}:{d}: '{s}': @color needs a vec3 or vec4\n", .{ file, line, m.name });
                return error.Bad;
            }
            m.color = true;
        } else if (std.mem.eql(u8, tok, "@range")) {
            const a = it.next() orelse "";
            const b = it.next() orelse "";
            m.min = std.fmt.parseFloat(f32, a) catch {
                d.print("{s}:{d}: '{s}': @range needs two numbers\n", .{ file, line, m.name });
                return error.Bad;
            };
            m.max = std.fmt.parseFloat(f32, b) catch {
                d.print("{s}:{d}: '{s}': @range needs two numbers\n", .{ file, line, m.name });
                return error.Bad;
            };
            m.has_range = true;
        }
    }
}

// ------------------------------------------------------------------------------ comptime

/// Reflection of a shader file at comptime; a mistake in the file is a compile error.
pub fn comptimeFile(comptime file: []const u8, comptime src: []const u8) File {
    return comptimeFileWith(file, "", src);
}

pub fn comptimeFileWith(comptime file: []const u8, comptime included: []const u8, comptime src: []const u8) File {
    return comptime blk: {
        @setEvalBranchQuota(2_000_000);
        var f: File = .{};
        var d: Diag = .{};
        parseWith(&f, file, included, src, &d) catch @compileError(d.message());
        break :blk f;
    };
}

// ------------------------------------------------------------------------------ tests

test "reflect: blocks, members, offsets, hints, images, attributes" {
    const src =
        \\// header
        \\@vs vs
        \\layout(binding=0) uniform vs_params { vec4 xform; float sys_flip; };
        \\in vec2 pos;
        \\in vec2 uv0;
        \\@end
        \\@fs fs
        \\layout(binding=1) uniform fs_params {
        \\    vec3 tint;      // @color
        \\    float amount;   // @range 0 2
        \\    vec2 hero_uv;
        \\    float k[3];
        \\    float after;
        \\};
        \\layout(binding=0) uniform texture2D screen;
        \\layout(binding=0) uniform sampler smp;
        \\@end
        \\@program look vs fs
    ;
    var f: File = undefined;
    var d: Diag = .{};
    try parse(&f, "t.glsl", src, &d);
    const p = f.find("look").?;
    try std.testing.expectEqual(@as(u8, 2), p.n_blocks);
    const vs = p.blockNamed("vs_params").?;
    try std.testing.expectEqual(Stage.vs, vs.stage);
    try std.testing.expectEqual(@as(u16, 32), vs.size);
    try std.testing.expectEqual(@as(u16, 16), vs.members[1].offset);
    const fs = p.blockNamed("fs_params").?;
    try std.testing.expectEqual(@as(u8, 1), fs.slot);
    try std.testing.expectEqual(@as(u16, 0), fs.members[0].offset);
    try std.testing.expect(fs.members[0].color);
    try std.testing.expectEqual(@as(u16, 12), fs.members[1].offset);
    try std.testing.expect(fs.members[1].has_range);
    try std.testing.expectEqual(@as(f32, 2), fs.members[1].max);
    try std.testing.expectEqual(@as(u16, 16), fs.members[2].offset);
    try std.testing.expectEqual(@as(u16, 32), fs.members[3].offset);
    try std.testing.expectEqual(@as(u16, 80), fs.members[4].offset);
    try std.testing.expectEqual(@as(u16, 96), fs.size);
    try std.testing.expectEqual(@as(u8, 1), p.n_images);
    try std.testing.expectEqualStrings("screen", p.imageList()[0].name);
    try std.testing.expect(p.hasAttr("uv0"));
}

test "reflect: errors name the file and line" {
    var f: File = undefined;
    var d: Diag = .{};
    const src =
        \\@vs vs
        \\layout(binding=0) uniform p { vec4 a; };
        \\@end
        \\@fs fs
        \\layout(binding=1) uniform q {
        \\    bool flag;
        \\};
        \\@end
        \\@program x vs fs
    ;
    try std.testing.expectError(error.InvalidShader, parse(&f, "bad.glsl", src, &d));
    try std.testing.expect(std.mem.find(u8, d.message(), "bad.glsl:6: ") != null);
}

test "reflect: two programs share the declarations of a block" {
    const src =
        \\@vs vs
        \\layout(binding=0) uniform vs_params { vec4 xform; };
        \\@end
        \\@block body
        \\layout(binding=1) uniform fs_params { float amount; };
        \\layout(binding=0) uniform texture2D screen;
        \\@end
        \\@fs plain
        \\@include_block body
        \\@end
        \\@fs variant
        \\#define VARIANT 1
        \\@include_block body
        \\@end
        \\@program a vs plain
        \\@program b vs variant
    ;
    var f: File = undefined;
    var d: Diag = .{};
    try parse(&f, "t.glsl", src, &d);
    for ([_][]const u8{ "a", "b" }) |n| {
        const p = f.find(n).?;
        try std.testing.expectEqual(@as(u8, 2), p.n_blocks);
        try std.testing.expectEqual(@as(u16, 16), p.blockNamed("fs_params").?.size);
        try std.testing.expectEqual(@as(u8, 1), p.n_images);
    }
}

test "reflect: a vertex input keeps its layout location, else its place, and a block's inputs follow the vertex stage's" {
    const src =
        \\@block more
        \\layout(location=3) in vec4 extra;
        \\@end
        \\@vs vs
        \\layout(location=2) in vec3 later;
        \\layout(location=1) in vec2 earlier;
        \\@include_block more
        \\@end
        \\@vs plain
        \\in vec2 pos;
        \\in vec2 uv0;
        \\@end
        \\@fs fs
        \\@end
        \\@program a vs fs
        \\@program b plain fs
    ;
    var f: File = undefined;
    var d: Diag = .{};
    try parse(&f, "t.glsl", src, &d);
    const a = f.find("a").?;
    try std.testing.expectEqualStrings("vs", a.vs_section);
    const want = [_]struct { []const u8, u8 }{ .{ "later", 2 }, .{ "earlier", 1 }, .{ "extra", 3 } };
    for (a.attrList(), want) |at, w| {
        try std.testing.expectEqualStrings(w[0], at.name);
        try std.testing.expectEqual(@as(?u8, w[1]), at.location);
    }
    const b = f.find("b").?;
    try std.testing.expectEqual(@as(?u8, 0), b.attrList()[0].location);
    try std.testing.expectEqual(@as(?u8, 1), b.attrList()[1].location);
}
