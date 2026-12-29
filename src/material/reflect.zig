//! Reflection of an annotated GLSL file (the input of sokol-shdc): the programs in it, and for each
//! program its uniform blocks with every member (name, type, byte offset, hints), its textures,
//! samplers and vertex inputs. The parser runs at comptime, so the built-in shaders are described in
//! the binary without shipping a compiler, and at runtime for a shader the editor just recompiled.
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
const Allocator = std.mem.Allocator;

pub const Diag = schema.Diag;

pub const Stage = enum { vs, fs };

pub const Ty = enum {
    float,
    vec2,
    vec3,
    vec4,
    int,
    mat4,

    /// Floats a value of this type holds; 0 for `int`, which a material cannot set.
    pub fn floats(t: Ty) u8 {
        return switch (t) {
            .float => 1,
            .vec2 => 2,
            .vec3 => 3,
            .vec4 => 4,
            .mat4 => 16,
            .int => 0,
        };
    }

    fn sizeBytes(t: Ty) u32 {
        return switch (t) {
            .float, .int => 4,
            .vec2 => 8,
            .vec3 => 12,
            .vec4 => 16,
            .mat4 => 64,
        };
    }

    fn alignBytes(t: Ty) u32 {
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
    offset: u32 = 0,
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

    fn read(o: struct { cursor: *u32, decl: []const u8, comment: []const u8, file: []const u8, line: u32, d: *Diag }) ?Member {
        var it = std.mem.tokenizeAny(u8, o.decl, " \t");
        const ty_s = it.next().?;
        const name_full = it.next() orelse {
            o.d.print("{s}:{d}: uniform member '{s}' has no name\n", .{ o.file, o.line, ty_s });
            return null;
        };
        const ty = Ty.parse(ty_s) orelse {
            o.d.print("{s}:{d}: uniform member '{s}' has type '{s}': use float, vec2, vec3, vec4, int or mat4\n", .{ o.file, o.line, name_full, ty_s });
            return null;
        };
        var name = name_full;
        var alen: u16 = 1;
        if (std.mem.findScalar(u8, name_full, '[')) |bi| {
            name = name_full[0..bi];
            const close = std.mem.findScalar(u8, name_full, ']') orelse bi;
            alen = std.fmt.parseInt(u16, name_full[bi + 1 .. close], 10) catch 0;
            if (alen == 0) {
                o.d.print("{s}:{d}: uniform member '{s}': the array size must be a number\n", .{ o.file, o.line, name });
                return null;
            }
        }
        var m = Member{ .name = name, .ty = ty, .array_len = alen, .line = o.line };
        const al: u32 = if (alen > 1) 16 else ty.alignBytes();
        m.offset = alignUp(o.cursor.*, al);
        const stride: u32 = if (alen > 1) alignUp(ty.sizeBytes(), 16) else ty.sizeBytes();
        o.cursor.* = m.offset + stride * alen;
        if (alen > 1) {
            // The last element of an array takes only its own size, but the next member starts on 16.
            o.cursor.* = alignUp(o.cursor.*, 16);
        }
        hints(&m, o.comment, o.file, o.line, o.d) catch return null;
        return m;
    }
};

pub const Block = struct {
    name: []const u8 = "",
    stage: Stage = .vs,
    /// Bind slot (`layout(binding=N)`); the slot of `UB_<name>` in the generated module.
    slot: u8 = 0,
    /// Bytes, a multiple of 16.
    size: u32 = 0,
    members: []const Member = &.{},
    line: u32 = 0,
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
    /// From `@sampler_type <name> <kind>`; `filtering` without one, as sokol-shdc takes it.
    kind: Kind = .filtering,

    pub const Kind = enum { filtering, nonfiltering, comparison };
};

/// A texture the program samples with a sampler, `sampler2D(<image>, <sampler>)` or another combined
/// sampler type in its code. Only the program's own textures and samplers are listed.
pub const Pair = struct {
    image: []const u8 = "",
    sampler: []const u8 = "",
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
    blocks: []const Block = &.{},
    /// The uniform blocks named `sys_*`, which the engine fills (a mesh pass's camera, lights, bones): not part of
    /// what a material sees, but they take room of the stage's uniforms.
    sys_blocks: []const Block = &.{},
    images: []const Image = &.{},
    samplers: []const Sampler = &.{},
    pairs: []const Pair = &.{},
    attrs: []const Attr = &.{},

    pub fn findImage(p: *const Program, name: []const u8) ?Image {
        for (p.images) |im| if (std.mem.eql(u8, im.name, name)) return im;
        return null;
    }

    pub fn blockNamed(p: *const Program, name: []const u8) ?*const Block {
        for (p.blocks) |*b| if (std.mem.eql(u8, b.name, name)) return b;
        return null;
    }

    pub fn hasAttr(p: *const Program, name: []const u8) bool {
        for (p.attrs) |a| if (std.mem.eql(u8, a.name, name)) return true;
        return false;
    }

    /// A copy of `p` whose slices and strings are in `a`.
    pub fn dupe(p: *const Program, a: Allocator) Allocator.Error!Program {
        var lists: [2][]const Block = undefined;
        for (&lists, [_][]const Block{ p.blocks, p.sys_blocks }) |*to, from| {
            const blocks = try a.alloc(Block, from.len);
            for (blocks, from) |*b, fb| {
                const members = try a.dupe(Member, fb.members);
                for (members) |*m| m.name = try a.dupe(u8, m.name);
                b.* = fb;
                b.name = try a.dupe(u8, fb.name);
                b.members = members;
            }
            to.* = blocks;
        }
        const images = try a.dupe(Image, p.images);
        for (images) |*im| {
            im.name = try a.dupe(u8, im.name);
            im.kind = try a.dupe(u8, im.kind);
        }
        const samplers = try a.dupe(Sampler, p.samplers);
        for (samplers) |*sm| sm.name = try a.dupe(u8, sm.name);
        const pairs = try a.dupe(Pair, p.pairs);
        for (pairs) |*pr| {
            pr.image = try a.dupe(u8, pr.image);
            pr.sampler = try a.dupe(u8, pr.sampler);
        }
        const attrs = try a.dupe(Attr, p.attrs);
        for (attrs) |*at| {
            at.name = try a.dupe(u8, at.name);
            at.ty = try a.dupe(u8, at.ty);
        }
        return .{
            .name = try a.dupe(u8, p.name),
            .vs_section = try a.dupe(u8, p.vs_section),
            .blocks = lists[0],
            .sys_blocks = lists[1],
            .images = images,
            .samplers = samplers,
            .pairs = pairs,
            .attrs = attrs,
        };
    }

    fn join(o: struct { a: Allocator, name: []const u8, secs: []const Section, vs: *const Section, fs: *const Section, file: []const u8, line: u32, d: *Diag }) ParseError!?Program {
        var parts: Grow(Part) = .{};
        for ([_]*const Section{ o.vs, o.fs }, [_]Stage{ .vs, .fs }) |s, st| {
            if (!try s.gather(.{ .a = o.a, .parts = &parts, .secs = o.secs, .stage = st, .depth = 0, .program = o.name, .file = o.file, .line = o.line, .d = o.d })) return null;
        }
        var blocks: Grow(Block) = .{};
        var sys_blocks: Grow(Block) = .{};
        var images: Grow(Image) = .{};
        var samplers: Grow(Sampler) = .{};
        var pairs: Grow(Pair) = .{};
        var attrs: Grow(Attr) = .{};
        for (parts.items) |part| {
            for (part.sec.blocks.items) |sb| {
                var b = sb;
                b.stage = part.stage;
                for (blocks.items) |other| if (other.slot == b.slot) {
                    o.d.print("{s}:{d}: @program {s}: uniform blocks '{s}' and '{s}' share binding {d}\n", .{ o.file, o.line, o.name, other.name, b.name, b.slot });
                    return null;
                };
                try blocks.add(o.a, b);
            }
            for (part.sec.sys_blocks.items) |sb| {
                var b = sb;
                b.stage = part.stage;
                try sys_blocks.add(o.a, b);
            }
            for (part.sec.images.items) |im| try images.add(o.a, im);
            for (part.sec.samplers.items) |sm| {
                var v = sm;
                for (parts.items) |kp| for (kp.sec.sampler_kinds.items) |k| if (std.mem.eql(u8, k.name, sm.name)) {
                    v.kind = k.kind;
                };
                try samplers.add(o.a, v);
            }
            if (part.stage == .vs) for (part.sec.attrs.items) |at| {
                var v = at;
                if (v.location == null) v.location = std.math.cast(u8, attrs.items.len) orelse {
                    o.d.print("{s}:{d}: @program {s}: more than 256 vertex inputs\n", .{ o.file, o.line, o.name });
                    return null;
                };
                try attrs.add(o.a, v);
            };
        }
        for (parts.items) |part| for (part.sec.pairs.items) |pr| {
            const own_image = for (images.items) |im| {
                if (std.mem.eql(u8, im.name, pr.image)) break true;
            } else false;
            const own_sampler = for (samplers.items) |sm| {
                if (std.mem.eql(u8, sm.name, pr.sampler)) break true;
            } else false;
            const known = for (pairs.items) |q| {
                if (std.mem.eql(u8, q.image, pr.image) and std.mem.eql(u8, q.sampler, pr.sampler)) break true;
            } else false;
            if (own_image and own_sampler and !known) try pairs.add(o.a, pr);
        };
        return .{
            .name = o.name,
            .vs_section = o.vs.name,
            .blocks = blocks.items,
            .sys_blocks = sys_blocks.items,
            .images = images.items,
            .samplers = samplers.items,
            .pairs = pairs.items,
            .attrs = attrs.items,
        };
    }
};

/// The programs of one `.glsl` file.
pub const File = struct {
    programs: []const Program = &.{},

    pub fn find(f: *const File, name: []const u8) ?*const Program {
        for (f.programs) |*p| if (std.mem.eql(u8, p.name, name)) return p;
        return null;
    }
};

fn Grow(T: type) type {
    return struct {
        items: []const T = &.{},
        cap: usize = 0,

        fn add(g: *@This(), a: Allocator, v: T) Allocator.Error!void {
            if (@inComptime()) {
                g.items = g.items ++ &[1]T{v};
                return;
            }
            if (g.items.len == g.cap) {
                const bigger = try a.alloc(T, @max(8, 2 * g.cap));
                @memcpy(bigger[0..g.items.len], g.items);
                a.free(@constCast(g.items.ptr)[0..g.cap]);
                g.items = bigger[0..g.items.len];
                g.cap = bigger.len;
            }
            const buf: [*]T = @constCast(g.items.ptr);
            buf[g.items.len] = v;
            g.items = buf[0 .. g.items.len + 1];
        }
    };
}

const Section = struct {
    name: []const u8 = "",
    stage: Stage = .vs,
    /// A `@block`: only found by an `@include_block`, never by a `@program`.
    block: bool = false,
    blocks: Grow(Block) = .{},
    sys_blocks: Grow(Block) = .{},
    images: Grow(Image) = .{},
    samplers: Grow(Sampler) = .{},
    sampler_kinds: Grow(struct { name: []const u8, kind: Sampler.Kind }) = .{},
    pairs: Grow(Pair) = .{},
    attrs: Grow(Attr) = .{},
    /// The `@block`s this section includes.
    inc: Grow([]const u8) = .{},

    fn gather(s: *const Section, o: struct { a: Allocator, parts: *Grow(Part), secs: []const Section, stage: Stage, depth: usize, program: []const u8, file: []const u8, line: u32, d: *Diag }) ParseError!bool {
        try o.parts.add(o.a, .{ .sec = s, .stage = o.stage });
        for (s.inc.items) |bn| {
            const b = findBlock(o.secs, bn) orelse {
                o.d.print("{s}:{d}: @program {s}: no @block '{s}'\n", .{ o.file, o.line, o.program, bn });
                return false;
            };
            if (o.depth == o.secs.len) {
                o.d.print("{s}:{d}: @program {s}: @block '{s}' includes itself\n", .{ o.file, o.line, o.program, bn });
                return false;
            }
            var next = o;
            next.depth += 1;
            if (!try b.gather(next)) return false;
        }
        return true;
    }
};

const Part = struct {
    sec: *const Section,
    stage: Stage,
};

pub const ParseError = error{ InvalidShader, OutOfMemory };

/// Parses `src`, with `included`, the text of the files it `@include`s, read before it, so that their `@block`s are
/// known to its programs. `file` names it in messages ("file:line: ..."); line numbers count from the start of the
/// part they are in. The result's slices are in `arena` and its strings point into the texts.
pub fn parse(o: struct { arena: Allocator, file: []const u8, included: []const u8 = "", src: []const u8, d: *Diag }) ParseError!File {
    const a = o.arena;
    const file = o.file;
    const d = o.d;
    var secs: Grow(Section) = .{};
    var cur: ?Section = null;
    var programs: Grow(Program) = .{};
    var ok = true;

    var line_no: u32 = 0;
    var in_included = o.included.len > 0;
    var lines = std.mem.splitScalar(u8, if (in_included) o.included else o.src, '\n');
    // A block spans lines; `open` is set while inside its braces.
    var open: ?Block = null;
    var members: Grow(Member) = .{};
    var cursor: u32 = 0;
    while (true) {
        const raw = lines.next() orelse {
            if (!in_included) break;
            in_included = false;
            lines = std.mem.splitScalar(u8, o.src, '\n');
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

        if (t[0] == '@') {
            var it = std.mem.tokenizeAny(u8, t, " \t");
            const tag = it.next().?;
            const starts = std.mem.eql(u8, tag, "@vs") or std.mem.eql(u8, tag, "@fs") or std.mem.eql(u8, tag, "@block");
            if (starts or std.mem.eql(u8, tag, "@end") or std.mem.eql(u8, tag, "@program")) {
                if (cur) |s| try secs.add(a, s);
                cur = null;
            }
            if (starts) {
                cur = .{ .name = it.next() orelse "", .stage = if (tag[1] == 'v') .vs else .fs, .block = tag[1] == 'b' };
            } else if (std.mem.eql(u8, tag, "@include_block")) {
                if (cur) |*s| try s.inc.add(a, it.next() orelse "");
            } else if (std.mem.eql(u8, tag, "@sampler_type")) {
                const sname = it.next() orelse "";
                const kname = it.next() orelse "";
                const kind = std.meta.stringToEnum(Sampler.Kind, kname) orelse {
                    d.print("{s}:{d}: @sampler_type {s}: unknown kind '{s}' (filtering, nonfiltering, comparison)\n", .{ file, line_no, sname, kname });
                    ok = false;
                    continue;
                };
                if (cur) |*s| try s.sampler_kinds.add(a, .{ .name = sname, .kind = kind });
            } else if (std.mem.eql(u8, tag, "@program")) {
                const pname = it.next() orelse "";
                const vs_name = it.next() orelse "";
                const fs_name = it.next() orelse "";
                const vs = findSection(secs.items, vs_name, .vs);
                const fs = findSection(secs.items, fs_name, .fs);
                if (vs == null or fs == null) {
                    d.print("{s}:{d}: @program {s}: no @vs '{s}' or @fs '{s}' above it\n", .{ file, line_no, pname, vs_name, fs_name });
                    ok = false;
                    continue;
                }
                const p = try Program.join(.{ .a = a, .name = pname, .secs = secs.items, .vs = vs.?, .fs = fs.?, .file = file, .line = line_no, .d = d }) orelse {
                    ok = false;
                    continue;
                };
                try programs.add(a, p);
            }
            continue;
        }
        const sec = if (cur) |*s| s else continue;

        var rest = t;
        if (open == null) {
            const ui = std.mem.find(u8, t, "uniform") orelse {
                if ((sec.stage == .vs or sec.block) and (std.mem.startsWith(u8, t, "in ") or std.mem.find(u8, t, ") in ") != null)) {
                    const at = std.mem.findLast(u8, t, "in ").?;
                    var it = std.mem.tokenizeAny(u8, t[at + 3 ..], " \t;");
                    const ty = it.next() orelse continue;
                    const name = it.next() orelse continue;
                    try sec.attrs.add(a, .{ .name = name, .ty = ty, .location = layoutValue(t[0..at], "location") });
                }
                try addPairs(a, &sec.pairs, t);
                continue;
            };
            const binding = bindingOf(t[0..ui]) orelse {
                d.print("{s}:{d}: a uniform needs layout(binding=N)\n", .{ file, line_no });
                ok = false;
                continue;
            };
            var it = std.mem.tokenizeAny(u8, t[ui + "uniform".len ..], " \t;{");
            const first = it.next() orelse "";
            const second = it.next() orelse "";
            if (!std.mem.eql(u8, second, "sys_history") and std.mem.startsWith(u8, second, "sys_") and (std.mem.startsWith(u8, first, "texture") or std.mem.startsWith(u8, first, "utexture") or std.mem.eql(u8, first, "sampler"))) continue;
            if (std.mem.startsWith(u8, first, "texture") or std.mem.startsWith(u8, first, "utexture")) {
                try sec.images.add(a, .{ .name = second, .slot = binding, .kind = first, .line = line_no });
                continue;
            }
            if (std.mem.eql(u8, first, "sampler")) {
                try sec.samplers.add(a, .{ .name = second, .slot = binding });
                continue;
            }
            const brace = std.mem.findScalar(u8, t, '{') orelse {
                d.print("{s}:{d}: expected '{{' after the block name\n", .{ file, line_no });
                return error.InvalidShader;
            };
            open = .{ .name = first, .stage = sec.stage, .slot = binding, .line = line_no };
            members = .{};
            cursor = 0;
            rest = std.mem.trim(u8, t[brace + 1 ..], " \t");
        }
        while (rest.len > 0) {
            if (rest[0] == '}') {
                var b = open.?;
                b.members = members.items;
                b.size = alignUp(cursor, 16);
                try (if (std.mem.startsWith(u8, b.name, "sys_")) &sec.sys_blocks else &sec.blocks).add(a, b);
                open = null;
                break;
            }
            const semi = std.mem.findScalar(u8, rest, ';') orelse {
                d.print("{s}:{d}: expected ';' after the uniform member\n", .{ file, line_no });
                return error.InvalidShader;
            };
            const decl = std.mem.trim(u8, rest[0..semi], " \t");
            rest = std.mem.trim(u8, rest[semi + 1 ..], " \t");
            if (decl.len == 0) continue;
            const m = Member.read(.{ .cursor = &cursor, .decl = decl, .comment = comment, .file = file, .line = line_no, .d = d }) orelse {
                ok = false;
                continue;
            };
            try members.add(a, m);
        }
    }
    if (open != null) {
        d.print("{s}: a uniform block is not closed\n", .{file});
        return error.InvalidShader;
    }
    if (programs.items.len == 0) {
        d.print("{s}: no @program\n", .{file});
        return error.InvalidShader;
    }
    if (!ok) return error.InvalidShader;
    return .{ .programs = programs.items };
}

fn addPairs(a: Allocator, pairs: *Grow(Pair), t: []const u8) Allocator.Error!void {
    var from: usize = 0;
    while (std.mem.findPos(u8, t, from, "sampler")) |at| {
        from = at + "sampler".len;
        var start = at;
        if (start > 0 and (t[start - 1] == 'u' or t[start - 1] == 'i')) start -= 1;
        if (start > 0 and isIdent(t[start - 1])) continue;
        var end = from;
        while (end < t.len and isIdent(t[end])) end += 1;
        if (end == from) continue;
        while (end < t.len and t[end] == ' ') end += 1;
        if (end >= t.len or t[end] != '(') continue;
        const close = std.mem.findScalarPos(u8, t, end, ')') orelse continue;
        var args = std.mem.splitScalar(u8, t[end + 1 .. close], ',');
        const image = std.mem.trim(u8, args.next() orelse continue, " \t");
        const sampler = std.mem.trim(u8, args.next() orelse continue, " \t");
        if (args.next() != null or image.len == 0 or sampler.len == 0) continue;
        try pairs.add(a, .{ .image = image, .sampler = sampler });
    }
}

fn isIdent(ch: u8) bool {
    return std.ascii.isAlphanumeric(ch) or ch == '_';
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

fn alignUp(v: u32, a: u32) u32 {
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

/// `parse` at comptime, where a mistake in the file is a compile error.
pub fn comptimeFile(comptime o: struct { file: []const u8, included: []const u8 = "", src: []const u8 }) File {
    return comptime blk: {
        @setEvalBranchQuota(2_000_000);
        var d: Diag = .{};
        break :blk parse(.{ .arena = .failing, .file = o.file, .included = o.included, .src = o.src, .d = &d }) catch @compileError(d.message());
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
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    var d: Diag = .{};
    const f = try parse(.{ .arena = arena.allocator(), .file = "t.glsl", .src = src, .d = &d });
    const p = f.find("look").?;
    try std.testing.expectEqual(@as(usize, 2), p.blocks.len);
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
    try std.testing.expectEqual(@as(usize, 1), p.images.len);
    try std.testing.expectEqualStrings("screen", p.images[0].name);
    try std.testing.expect(p.hasAttr("uv0"));
}

test "reflect: errors name the file and line" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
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
    try std.testing.expectError(error.InvalidShader, parse(.{ .arena = arena.allocator(), .file = "bad.glsl", .src = src, .d = &d }));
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
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    var d: Diag = .{};
    const f = try parse(.{ .arena = arena.allocator(), .file = "t.glsl", .src = src, .d = &d });
    for ([_][]const u8{ "a", "b" }) |n| {
        const p = f.find(n).?;
        try std.testing.expectEqual(@as(usize, 2), p.blocks.len);
        try std.testing.expectEqual(@as(u16, 16), p.blockNamed("fs_params").?.size);
        try std.testing.expectEqual(@as(usize, 1), p.images.len);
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
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    var d: Diag = .{};
    const f = try parse(.{ .arena = arena.allocator(), .file = "t.glsl", .src = src, .d = &d });
    const a = f.find("a").?;
    try std.testing.expectEqualStrings("vs", a.vs_section);
    const want = [_]struct { []const u8, u8 }{ .{ "later", 2 }, .{ "earlier", 1 }, .{ "extra", 3 } };
    for (a.attrs, want) |at, w| {
        try std.testing.expectEqualStrings(w[0], at.name);
        try std.testing.expectEqual(@as(?u8, w[1]), at.location);
    }
    const b = f.find("b").?;
    try std.testing.expectEqual(@as(?u8, 0), b.attrs[0].location);
    try std.testing.expectEqual(@as(?u8, 1), b.attrs[1].location);
}

const big_shader = blk: {
    @setEvalBranchQuota(1_000_000);
    var s: []const u8 = "@vs vs\nlayout(binding=0) uniform vs_params {\n";
    for (0..20) |i| s = s ++ std.fmt.comptimePrint("    float m{d};\n", .{i});
    s = s ++ "};\n";
    for (0..13) |i| s = s ++ std.fmt.comptimePrint("in vec4 a{d};\n", .{i});
    s = s ++ "@end\n@block deep\nlayout(binding=5) uniform deep_params { float depth; };\n@end\n";
    for (0..4) |i| {
        s = s ++ std.fmt.comptimePrint("@block inc{d}\nlayout(binding={d}) uniform texture2D inc_tex{d};\n", .{ i, 9 + i, i });
        if (i == 3) s = s ++ "@include_block deep\n";
        s = s ++ "@end\n";
    }
    for (0..10) |p| {
        s = s ++ std.fmt.comptimePrint("@fs f{d}\n", .{p});
        for (0..4) |i| s = s ++ std.fmt.comptimePrint("@include_block inc{d}\n", .{i});
        for (1..5) |i| s = s ++ std.fmt.comptimePrint("layout(binding={d}) uniform fs{d} {{ vec4 v{d}; }};\n", .{ i, i, i });
        for (0..9) |i| s = s ++ std.fmt.comptimePrint("layout(binding={d}) uniform texture2D t{d};\n", .{ i, i });
        for (0..3) |i| s = s ++ std.fmt.comptimePrint("layout(binding={d}) uniform sampler s{d};\n", .{ i, i });
        s = s ++ "@end\n";
    }
    for (0..10) |p| s = s ++ std.fmt.comptimePrint("@program p{d} vs f{d}\n", .{ p, p });
    break :blk s;
};

fn expectBig(f: File) !void {
    try std.testing.expectEqual(@as(usize, 10), f.programs.len);
    try std.testing.expectEqualStrings("p9", f.programs[9].name);
    for (f.programs) |*p| {
        try std.testing.expectEqual(@as(usize, 6), p.blocks.len);
        const vs = p.blockNamed("vs_params").?;
        try std.testing.expectEqual(@as(usize, 20), vs.members.len);
        try std.testing.expectEqual(@as(u16, 76), vs.members[19].offset);
        try std.testing.expectEqual(@as(u16, 80), vs.size);
        try std.testing.expectEqual(Stage.fs, p.blockNamed("deep_params").?.stage);
        try std.testing.expectEqual(@as(usize, 13), p.images.len);
        try std.testing.expect(p.findImage("inc_tex3") != null);
        try std.testing.expectEqual(@as(usize, 3), p.samplers.len);
        try std.testing.expectEqual(@as(usize, 13), p.attrs.len);
        try std.testing.expectEqual(@as(?u8, 12), p.attrs[12].location);
    }
}

test "reflect: a shader past the old limits, at runtime and at comptime (parser input space)" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    var d: Diag = .{};
    try expectBig(try parse(.{ .arena = arena.allocator(), .file = "big.glsl", .src = big_shader, .d = &d }));
    try expectBig(comptimeFile(.{ .file = "big.glsl", .src = big_shader }));
}

test "reflect: a @block that includes itself is an error" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    var d: Diag = .{};
    const src =
        \\@vs vs
        \\@end
        \\@block loop
        \\@include_block loop
        \\@end
        \\@fs fs
        \\@include_block loop
        \\@end
        \\@program x vs fs
    ;
    try std.testing.expectError(error.InvalidShader, parse(.{ .arena = arena.allocator(), .file = "loop.glsl", .src = src, .d = &d }));
    try std.testing.expect(std.mem.find(u8, d.message(), "loop.glsl:9: @program x: @block 'loop' includes itself") != null);
}
