//! Software mixer on sokol_audio: WAV sounds, MP3 streams (dr_mp3) and three buses (music, ambience, sfx)
//! that feed the master output. Each voice and each bus runs its sound through an ordered chain of effects.
//!
//! The runner owns the `Mixer` of a run and a game reaches it as `ctx.audio`. `play` and `stream` return a `Handle`.
//! Stopping, volume and fades take it; a handle whose voice ended does nothing. Two callers that both stream get two voices.
//!
//!     const h = ctx.audio.stream(music, .{ .bus = .music, .volume_db = -6 }) orelse return;
//!     ctx.audio.fadeOut(h, 2.0);
//!
//! A scene starts a sound from an `AudioSource` component; `Mixer.install` adds its system to a world.
const log = @import("log.zig");
const sokol = @import("sokol");
const std = @import("std");
const saudio = sokol.audio;
const Assets = @import("Assets.zig");
const c = @import("cdeps");
const ecs = @import("ecs/ecs.zig");
const fileio = @import("fileio.zig");
const m = @import("math.zig");
const reflect = @import("scene/reflect.zig");
const sync = @import("platform/sync.zig");
const alloc = fileio.alloc;

pub const rate = 44100;

pub const Bus = enum(u2) { music, ambience, sfx };

pub const Sound = struct {
    pcm: []i16 = &.{},
    channels: u32 = 1,
    frames: usize = 0,

    /// Reads the 16-bit `.wav` file `rel` of `files`. Null when it cannot be read.
    pub fn load(files: *const fileio.AssetFiles, rel: []const u8) ?*Sound {
        const data = files.read(rel) orelse return null;
        defer alloc.free(data);
        if (data.len < 12 or !std.mem.eql(u8, data[0..4], "RIFF") or !std.mem.eql(u8, data[8..12], "WAVE")) return null;
        var i: usize = 12;
        var channels: u32 = 1;
        var bits: u32 = 16;
        while (i + 8 <= data.len) {
            const id = data[i .. i + 4];
            const size = std.mem.readInt(u32, data[i + 4 ..][0..4], .little);
            const body = data[i + 8 .. @min(data.len, i + 8 + size)];
            if (std.mem.eql(u8, id, "fmt ")) {
                channels = std.mem.readInt(u16, body[2..4], .little);
                bits = std.mem.readInt(u16, body[14..16], .little);
            } else if (std.mem.eql(u8, id, "data")) {
                if (bits != 16) return null;
                const n = body.len / 2;
                const pcm = alloc.alloc(i16, n) catch return null;
                for (0..n) |k| pcm[k] = std.mem.readInt(i16, body[k * 2 ..][0..2], .little);
                const s = alloc.create(Sound) catch return null;
                s.* = .{ .pcm = pcm, .channels = channels, .frames = n / channels };
                return s;
            }
            i += 8 + size + (size & 1);
        }
        return null;
    }
};

pub const StreamData = struct {
    bytes: []u8 = &.{},

    /// Reads the `.mp3` file `rel` of `files`, which a stream decodes as it plays. Null when it
    /// cannot be read.
    pub fn load(files: *const fileio.AssetFiles, rel: []const u8) ?*StreamData {
        const data = files.read(rel) orelse return null;
        const s = alloc.create(StreamData) catch return null;
        s.* = .{ .bytes = data };
        return s;
    }

    /// Frees the file. No voice may still be playing it: stop its streams first.
    pub fn destroy(s: *StreamData) void {
        alloc.free(s.bytes);
        alloc.destroy(s);
    }
};

pub const Reverb = struct {
    on: bool = true,
    /// 0 to 1: the tail grows longer with it.
    room: f32 = 0.55,
    /// 0 to 1: how fast the tail loses its highs.
    damping: f32 = 0.6,
    /// The level of the tail: the output adds the filters' sum times `3 * wet`, so the default 0.08 is a quiet room.
    wet: f32 = 0.08,
    dry: f32 = 1.0,

    pub const scene_hints = .{
        .room = .{ .min = 0, .max = 1, .step = 0.01 },
        .damping = .{ .min = 0, .max = 1, .step = 0.01 },
        .wet = .{ .min = 0, .max = 1, .step = 0.01 },
        .dry = .{ .min = 0, .max = 1, .step = 0.01 },
    };
};

/// Lowers the level of both channels while an envelope of their peak is above `threshold_db`.
pub const Compressor = struct {
    on: bool = true,
    threshold_db: f32 = -12,
    /// How many dB over the threshold go in for each dB that comes out.
    ratio: f32 = 3,
    /// Milliseconds for the envelope to cover 63% of a rise in the peak.
    attack_ms: f32 = 20,
    /// Milliseconds for the envelope to cover 63% of a fall in the peak.
    release_ms: f32 = 250,

    pub const scene_hints = .{
        .threshold_db = .{ .min = -60, .max = 0, .step = 0.5 },
        .ratio = .{ .min = 1, .max = 20, .step = 0.1 },
        .attack_ms = .{ .min = 0.1, .max = 1000, .step = 0.5 },
        .release_ms = .{ .min = 1, .max = 5000, .step = 5 },
    };
};

pub const Custom = struct {
    on: bool = true,
    effect: Registered = .{},
};

pub const Effect = union(enum) {
    none,
    reverb: Reverb,
    compressor: Compressor,
    custom: Custom,

    /// The custom effect `T` with the parameters `params`, for a call that copies them before it returns:
    /// `play`, `stream`, `setBusEffects` and `AudioSource.setEffect`. Registers `T`.
    pub fn of(T: type, params: *const T) Effect {
        registerEffect(T);
        return .{ .custom = .{ .effect = .{ .kind = EffectType.of(T), .params = params, .borrowed = true } } };
    }

    fn sameKind(a: *const Effect, b: *const Effect) bool {
        if (std.meta.activeTag(a.*) != std.meta.activeTag(b.*)) return false;
        return a.* != .custom or a.custom.effect.kind == b.custom.effect.kind;
    }
};

pub const max_effects = 4;

/// The effects a sound goes through, in order. Each `.none` slot passes the sound on unchanged.
pub const Chain = struct {
    effects: [max_effects]Effect = @splat(.none),
};

/// Registers the effect type `T`, so scene files and the editor know it by its name (`scene_name`, or the short
/// type name). Registering a type twice does nothing. `T` is a struct with
/// `pub fn process(e: *T, block: []f32, channels: u32) void`, which changes `block`, interleaved samples of
/// `channels` channels, in place. Its fields are its parameters and scene files save them; fields named in
/// `scene_skip` are the state it keeps between blocks. Every voice or bus that runs it has its own `T`.
/// `process` gets `channels = 2`. Registering a different type with the same name panics.
pub fn registerEffect(T: type) void {
    const ty = EffectType.of(T);
    effect_types.lock.lock();
    defer effect_types.lock.unlock();
    for (effect_types.list.items) |have| {
        if (have == ty) return;
        if (std.mem.eql(u8, have.name, ty.name)) std.debug.panic("audio: two effect types are called {s}", .{ty.name});
    }
    effect_types.list.append(alloc, ty) catch @panic("oom");
}

pub const EffectType = struct {
    name: []const u8,
    size: usize,
    alignment: std.mem.Alignment,
    fields: reflect.Field,
    process: *const fn (state: *anyopaque, block: []f32, channels: u32) void,
    initDefault: *const fn (bytes: []u8) void,
    copyParams: *const fn (dst: *anyopaque, src: *const anyopaque) void,
    read: *const fn (ctx: *reflect.ReadCtx, node: std.zig.Zoir.Node.Index, bytes: []u8) reflect.ReadError!void,
    write: *const fn (w: *std.Io.Writer, names: reflect.EntityNames, bytes: []const u8) reflect.WriteError!void,
    eql: *const fn (a: []const u8, b: []const u8) bool,

    fn of(T: type) *const EffectType {
        if (@typeInfo(T) != .@"struct") @compileError("audio: an effect type is a struct: " ++ @typeName(T));
        if (!@hasDecl(T, "process") or @TypeOf(T.process) != fn (*T, []f32, u32) void) {
            @compileError("audio: " ++ @typeName(T) ++ " needs `pub fn process(e: *" ++ @typeName(T) ++ ", block: []f32, channels: u32) void`");
        }
        const name = comptime if (@hasDecl(T, "scene_name")) T.scene_name else reflect.shortTypeName(T);
        comptime reflect.validate(T, name);
        const S = struct {
            fn process(state: *anyopaque, block: []f32, channels: u32) void {
                T.process(@ptrCast(@alignCast(state)), block, channels);
            }
            fn initDefault(bytes: []u8) void {
                const p: *T = @ptrCast(@alignCast(bytes.ptr));
                p.* = reflect.zeroed(T);
                reflect.applyDefaults(T, p);
            }
            fn copyParams(dst: *anyopaque, src: *const anyopaque) void {
                const d: *T = @ptrCast(@alignCast(dst));
                const s: *const T = @ptrCast(@alignCast(src));
                inline for (@typeInfo(T).@"struct".field_names) |n| {
                    if (comptime !reflect.isOmitted(T, n)) @field(d, n) = @field(s, n);
                }
            }
            fn read(ctx: *reflect.ReadCtx, node: std.zig.Zoir.Node.Index, bytes: []u8) reflect.ReadError!void {
                try reflect.readValue(T, .{ .ctx = ctx, .node = node, .out = @ptrCast(@alignCast(bytes.ptr)), .into = .fresh });
            }
            fn write(w: *std.Io.Writer, names: reflect.EntityNames, bytes: []const u8) reflect.WriteError!void {
                try reflect.writeValue(T, w, names, @ptrCast(@alignCast(bytes.ptr)));
            }
            fn eql(a: []const u8, b: []const u8) bool {
                return reflect.eql(T, @ptrCast(@alignCast(a.ptr)), @ptrCast(@alignCast(b.ptr)));
            }
            const entry: EffectType = .{
                .name = name,
                .size = @max(@sizeOf(T), 1),
                .alignment = .of(T),
                .fields = reflect.describe(T, name, .{}),
                .process = process,
                .initDefault = initDefault,
                .copyParams = copyParams,
                .read = read,
                .write = write,
                .eql = eql,
            };
        };
        return &S.entry;
    }

    fn params(ty: *const EffectType, p: *const anyopaque) []const u8 {
        return @as([*]const u8, @ptrCast(p))[0..ty.size];
    }
};

const effect_types = struct {
    // zlinter-disable-next-line no_global_vars - effect types belong to the types of the program, not to a run or a mixer
    var list: std.ArrayList(*const EffectType) = .empty;
    // zlinter-disable-next-line no_global_vars - effect types belong to the types of the program, not to a run or a mixer
    var lock: sync.Mutex = .{};

    fn at(i: usize) *const EffectType {
        lock.lock();
        defer lock.unlock();
        return list.items[i];
    }
};

/// The type and the parameters of a custom effect: a pointer to a value of the type. A scene file writes it as
/// `.{ .Echo = .{ .feedback = 0.4 } }`, by the type's name, and its parameters live as long as the scene's strings.
pub const Registered = struct {
    kind: ?*const EffectType = null,
    params: ?*const anyopaque = null,
    borrowed: bool = false,

    pub const scene_dynamic: reflect.DynamicOps = .{
        .what = "effect type",
        .missing = "register it with `audio.registerEffect` before the scene loads",
        .count = count,
        .name = name,
        .field = field,
        .alignment = alignment,
        .initDefault = initDefault,
        .read = read,
        .write = write,
        .eql = eql,
        .index = index,
        .payload = payload,
        .set = set,
    };

    fn count() usize {
        effect_types.lock.lock();
        defer effect_types.lock.unlock();
        return effect_types.list.items.len;
    }
    fn name(i: usize) []const u8 {
        return effect_types.at(i).name;
    }
    fn field(i: usize) *const reflect.Field {
        return &effect_types.at(i).fields;
    }
    fn alignment(i: usize) std.mem.Alignment {
        return effect_types.at(i).alignment;
    }
    fn initDefault(i: usize, bytes: []u8) void {
        effect_types.at(i).initDefault(bytes);
    }
    fn read(i: usize, ctx: *reflect.ReadCtx, node: std.zig.Zoir.Node.Index, bytes: []u8) reflect.ReadError!void {
        try effect_types.at(i).read(ctx, node, bytes);
    }
    fn write(i: usize, w: *std.Io.Writer, names: reflect.EntityNames, bytes: []const u8) reflect.WriteError!void {
        try effect_types.at(i).write(w, names, bytes);
    }
    fn eql(i: usize, a: []const u8, b: []const u8) bool {
        return effect_types.at(i).eql(a, b);
    }
    fn index(bytes: []const u8) ?usize {
        const r: *const Registered = @ptrCast(@alignCast(bytes.ptr));
        const ty = r.kind orelse return null;
        if (r.params == null) return null;
        effect_types.lock.lock();
        defer effect_types.lock.unlock();
        return std.mem.findScalar(*const EffectType, effect_types.list.items, ty);
    }
    fn payload(bytes: []const u8) []const u8 {
        const r: *const Registered = @ptrCast(@alignCast(bytes.ptr));
        const ty = r.kind orelse return &.{};
        return ty.params(r.params orelse return &.{});
    }
    fn set(bytes: []u8, i: ?usize, mem: []u8) void {
        const r: *Registered = @ptrCast(@alignCast(bytes.ptr));
        r.* = if (i) |k| .{ .kind = effect_types.at(k), .params = mem.ptr } else .{};
    }
};

const ReverbState = struct {
    const comb_len = [4]usize{ 1116, 1188, 1277, 1356 };
    const ap_len = [2]usize{ 556, 441 };
    block: []f32,
    comb: [2][4][]f32,
    comb_i: [2][4]usize = @splat(@splat(0)),
    comb_lp: [2][4]f32 = @splat(@splat(0)),
    ap: [2][2][]f32,
    ap_i: [2][2]usize = @splat(@splat(0)),

    fn init(gpa: std.mem.Allocator) ReverbState {
        var total: usize = 0;
        for (0..2) |ch| {
            for (comb_len) |n| total += n + ch * 23;
            for (ap_len) |n| total += n + ch * 23;
        }
        const block = gpa.alloc(f32, total) catch @panic("oom");
        @memset(block, 0);
        var r: ReverbState = .{ .block = block, .comb = @splat(@splat(&.{})), .ap = @splat(@splat(&.{})) };
        var at: usize = 0;
        for (0..2) |ch| {
            for (0..4) |k| {
                r.comb[ch][k] = block[at..][0 .. comb_len[k] + ch * 23];
                at += r.comb[ch][k].len;
            }
            for (0..2) |k| {
                r.ap[ch][k] = block[at..][0 .. ap_len[k] + ch * 23];
                at += r.ap[ch][k].len;
            }
        }
        return r;
    }

    fn process(r: *ReverbState, p: *const Reverb, block: []f32) void {
        const fb = 0.7 + 0.28 * p.room;
        const damping = p.damping;
        const wet = p.wet;
        const dry = p.dry;
        inline for (0..2) |ch| {
            const comb = r.comb[ch];
            const ap = r.ap[ch];
            var comb_i = r.comb_i[ch];
            var comb_lp = r.comb_lp[ch];
            var ap_i = r.ap_i[ch];
            var f: usize = ch;
            while (f < block.len) : (f += 2) {
                const x = block[f];
                var out: f32 = 0;
                inline for (0..4) |k| {
                    const y = comb[k][comb_i[k]];
                    comb_lp[k] = y * (1 - damping) + comb_lp[k] * damping;
                    comb[k][comb_i[k]] = x * 0.015 + comb_lp[k] * fb;
                    comb_i[k] = if (comb_i[k] + 1 == comb[k].len) 0 else comb_i[k] + 1;
                    out += y;
                }
                inline for (0..2) |k| {
                    const b = ap[k][ap_i[k]];
                    ap[k][ap_i[k]] = out + b * 0.5;
                    out = b - out;
                    ap_i[k] = if (ap_i[k] + 1 == ap[k].len) 0 else ap_i[k] + 1;
                }
                block[f] = x * dry + out * wet * 3.0;
            }
            r.comb_i[ch] = comb_i;
            r.comb_lp[ch] = comb_lp;
            r.ap_i[ch] = ap_i;
        }
    }
};

const EffectState = union(enum) {
    none,
    reverb: ReverbState,
    compressor: f32,
    custom: *anyopaque,

    fn init(gpa: std.mem.Allocator, e: *const Effect) EffectState {
        return switch (e.*) {
            .none => .none,
            .reverb => .{ .reverb = .init(gpa) },
            .compressor => .{ .compressor = 0 },
            .custom => |cu| {
                const ty = cu.effect.kind orelse return .none;
                const mem = (gpa.rawAlloc(ty.size, ty.alignment, @returnAddress()) orelse @panic("oom"))[0..ty.size];
                if (cu.effect.params) |p| @memcpy(mem, ty.params(p)) else ty.initDefault(mem);
                return .{ .custom = mem.ptr };
            },
        };
    }

    fn deinit(s: *EffectState, gpa: std.mem.Allocator, kind: ?*const EffectType) void {
        switch (s.*) {
            .none, .compressor => {},
            .reverb => |r| gpa.free(r.block),
            .custom => |p| gpa.rawFree(@as([*]u8, @ptrCast(p))[0..kind.?.size], kind.?.alignment, @returnAddress()),
        }
        s.* = .none;
    }
};

const ChainState = struct {
    effects: [max_effects]Effect = @splat(.none),
    states: [max_effects]EffectState = @splat(.none),

    fn idle(cs: *const ChainState) bool {
        for (&cs.effects) |*e| switch (e.*) {
            .none => {},
            inline .reverb, .compressor, .custom => |p| if (p.on) return false,
        };
        return true;
    }

    fn rings(cs: *const ChainState) bool {
        for (&cs.effects) |*e| switch (e.*) {
            .none, .compressor => {},
            .reverb => |p| if (p.on) return true,
            .custom => |cu| if (cu.on) return true,
        };
        return false;
    }

    fn run(cs: *ChainState, block: []f32) void {
        for (&cs.effects, &cs.states) |*e, *s| {
            switch (e.*) {
                .none => {},
                .reverb => |*p| if (p.on) s.reverb.process(p, block),
                .compressor => |*p| {
                    if (!p.on) continue;
                    const attack: f32 = @floatCast(1.0 - @exp(-1000.0 / (@as(f64, p.attack_ms) * rate)));
                    const release: f32 = @floatCast(1.0 - @exp(-1000.0 / (@as(f64, p.release_ms) * rate)));
                    const slope: f32 = @floatCast(1.0 - 1.0 / @as(f64, p.ratio));
                    const thr = m.dbToLinear(p.threshold_db);
                    var env = s.compressor;
                    defer s.compressor = env;
                    var f: usize = 0;
                    while (f + 1 < block.len) : (f += 2) {
                        const peak = @max(@abs(block[f]), @abs(block[f + 1]));
                        env += (peak - env) * (if (peak > env) attack else release);
                        if (env > thr) {
                            const over_db = m.linearToDb(env / thr);
                            const g = m.dbToLinear(-over_db * slope);
                            block[f] *= g;
                            block[f + 1] *= g;
                        }
                    }
                },
                .custom => |*cu| if (cu.on and s.* == .custom) cu.effect.kind.?.process(s.custom, block, 2),
            }
        }
    }

    fn deinit(cs: *ChainState, gpa: std.mem.Allocator) void {
        for (&cs.states, &cs.effects) |*s, *e| s.deinit(gpa, if (e.* == .custom) e.custom.effect.kind else null);
    }
};

/// A running sound or stream. It is valid until the voice ends or is stopped; after that every call
/// that takes it does nothing, even when the voice slot has been reused for another sound.
pub const Handle = struct {
    slot: u8 = 0,
    generation: u32 = 0,

    pub const none: Handle = .{};

    pub fn isNone(h: Handle) bool {
        return h.generation == 0;
    }
};

/// What `play` takes. The sound goes through `effects`, in order, then through the chain of `bus`. The mixer
/// copies the effects and frees their state on the game thread once the voice ends. A voice whose chain has a
/// reverb or a custom effect plays on after its sound ends, until the tail falls silent.
pub const PlayOptions = struct {
    volume_db: f32 = 0,
    pitch: f32 = 1,
    loop: bool = false,
    bus: Bus = .sfx,
    /// At most `max_effects`; more panics.
    effects: []const Effect = &.{},
};

/// What `stream` takes. A stream that does not loop ends at the end of the file. `effects` work as in `play`.
pub const StreamOptions = struct {
    volume_db: f32 = 0,
    loop: bool = true,
    bus: Bus = .music,
    /// At most `max_effects`; more panics.
    effects: []const Effect = &.{},
};

const Fade = struct {
    from: f32 = 0,
    to: f32 = 0,
    t: f32 = 0,
    dur: f32 = 0,
    stop: bool = false,
};

const Voice = struct {
    snd: ?*const Sound = null,
    pos: f64 = 0,
    pitch: f64 = 1,
    gain: f32 = 1,
    volume_db: f32 = 0,
    loop: bool = false,
    bus: Bus = .sfx,
    generation: u32 = 0,
    fade: Fade = .{},
    chain: ?*ChainState = null,
    owns_chain: bool = false,
    ringing: bool = false,
};

const StreamVoice = struct {
    data: ?*const StreamData = null,
    dec: c.drmp3 = undefined,
    active: bool = false,
    loop: bool = true,
    bus: Bus = .music,
    volume_db: f32 = -80,
    generation: u32 = 0,
    fade: Fade = .{},
    chain: ?*ChainState = null,
    owns_chain: bool = false,
    ringing: bool = false,
};

const silent_peak = 1e-5;

pub const max_voices = 12;
pub const max_streams = 8;
const block_frames = 1024;

fn stepFade(f: *Fade, db: *f32, dt: f32) bool {
    if (f.dur <= 0) return false;
    f.t += dt;
    const k = std.math.clamp(f.t / f.dur, 0, 1);
    db.* = f.from + (f.to - f.from) * k;
    if (k < 1) return false;
    const stop_now = f.stop;
    f.* = .{};
    return stop_now;
}

const Ended = struct {
    list: [max_voices + max_streams]*ChainState = undefined,
    len: usize = 0,

    fn take(e: *Ended, chain: *?*ChainState, owns: *bool) void {
        if (chain.*) |cs| if (owns.*) {
            e.list[e.len] = cs;
            e.len += 1;
        };
        chain.* = null;
        owns.* = false;
    }
};

/// The mixer of one run: its voices, streams, buses and effects. The runner owns it and a game reaches it as
/// `ctx.audio`. The audio device's thread mixes from it while the game thread starts and stops voices, so it
/// does not move after `create`, and `close` or `destroy` stops the device before the memory goes.
pub const Mixer = struct {
    gpa: std.mem.Allocator,
    voices: [max_voices]Voice = @splat(.{}),
    streams: [max_streams]StreamVoice = @splat(.{}),
    bus_db: [3]f32 = .{ 0, 0, 0 },
    bus_chains: [3]*ChainState,
    // zlinter-disable-next-line no_literal_args - std.atomic.Value takes its bool positionally
    lock: std.atomic.Value(bool) = .init(false),
    enabled: bool = false,
    device: bool = false,
    block: [block_frames * 2]f32 = undefined,
    bus_blocks: [3][block_frames * 2]f32 = undefined,
    mix_tmp: [4096 * 2]f32 = undefined,
    sounds: std.StringHashMapUnmanaged(?*Sound) = .empty,
    stream_files: std.StringHashMapUnmanaged(?*StreamData) = .empty,
    forgotten_sounds: std.ArrayList(*Sound) = .empty,
    forgotten_streams: std.ArrayList(*StreamData) = .empty,

    pub fn create(o: struct { gpa: std.mem.Allocator }) !*Mixer {
        const mx = try o.gpa.create(Mixer);
        errdefer o.gpa.destroy(mx);
        var chains: [3]*ChainState = undefined;
        for (&chains, 0..) |*cs, i| {
            errdefer for (chains[0..i]) |made| o.gpa.destroy(made);
            cs.* = try o.gpa.create(ChainState);
            cs.*.* = .{};
        }
        mx.* = .{ .gpa = o.gpa, .bus_chains = chains };
        return mx;
    }

    /// Stops the audio device, then frees the mixer and the sounds its `AudioSource` components loaded.
    pub fn destroy(mx: *Mixer) void {
        mx.close();
        var ended: Ended = .{};
        for (&mx.voices) |*vc| ended.take(&vc.chain, &vc.owns_chain);
        for (&mx.streams) |*sv| {
            if (mx.enabled and sv.data != null) c.drmp3_uninit(&sv.dec);
            ended.take(&sv.chain, &sv.owns_chain);
        }
        for (ended.list[0..ended.len]) |cs| mx.destroyChain(cs);
        for (mx.bus_chains) |cs| mx.destroyChain(cs);
        var sounds = mx.sounds.iterator();
        while (sounds.next()) |entry| {
            mx.gpa.free(entry.key_ptr.*);
            if (entry.value_ptr.*) |snd| mx.forgotten_sounds.append(mx.gpa, snd) catch @panic("oom");
        }
        mx.sounds.deinit(mx.gpa);
        for (mx.forgotten_sounds.items) |snd| {
            alloc.free(snd.pcm);
            alloc.destroy(snd);
        }
        mx.forgotten_sounds.deinit(mx.gpa);
        var files = mx.stream_files.iterator();
        while (files.next()) |entry| {
            mx.gpa.free(entry.key_ptr.*);
            if (entry.value_ptr.*) |data| mx.forgotten_streams.append(mx.gpa, data) catch @panic("oom");
        }
        mx.stream_files.deinit(mx.gpa);
        for (mx.forgotten_streams.items) |data| data.destroy();
        mx.forgotten_streams.deinit(mx.gpa);
        mx.gpa.destroy(mx);
    }

    fn acquire(mx: *Mixer) void {
        // zlinter-disable-next-line no_literal_args - std.atomic.Value takes its bool positionally
        while (mx.lock.cmpxchgWeak(false, true, .acquire, .monotonic) != null) std.atomic.spinLoopHint();
    }

    fn release(mx: *Mixer) void {
        // zlinter-disable-next-line no_literal_args - std.atomic.Value takes its bool positionally
        mx.lock.store(false, .release);
    }

    /// Starts the mixer. `on` false keeps it silent: voices still start, end and report, with no audio device.
    /// `device` false decodes and mixes with no audio device: the caller pulls the samples with `mix`.
    /// Every voice ends and every handle goes stale.
    pub fn open(mx: *Mixer, o: struct { on: bool, device: bool = true }) void {
        var ended: Ended = .{};
        mx.acquire();
        for (&mx.streams) |*sv| {
            if (mx.enabled and sv.data != null) c.drmp3_uninit(&sv.dec);
            sv.active = false;
            sv.data = null;
            sv.generation +%= 1;
            ended.take(&sv.chain, &sv.owns_chain);
        }
        for (&mx.voices) |*vc| {
            vc.snd = null;
            vc.generation +%= 1;
            ended.take(&vc.chain, &vc.owns_chain);
        }
        mx.release();
        for (ended.list[0..ended.len]) |cs| mx.destroyChain(cs);
        mx.enabled = o.on;
        if (!o.on or !o.device) return;
        saudio.setup(.{ .stream_userdata_cb = deviceCb, .user_data = mx, .num_channels = 2, .sample_rate = rate, .buffer_frames = 1024, .logger = .{ .func = sokol.log.func } });
        mx.device = true;
    }

    /// Stops the audio device, and with it the thread that calls `mix`. The voices keep their state.
    pub fn close(mx: *Mixer) void {
        if (!mx.device) return;
        saudio.shutdown();
        mx.device = false;
    }

    /// Sets the volume of a whole bus. It applies to the sum of the bus's voices, before the bus's effects.
    pub fn setBusDb(mx: *Mixer, bus: Bus, db: f32) void {
        mx.bus_db[@backingInt(bus)] = db;
    }

    /// Sets the chain of `bus`: at most `max_effects` effects that the sum of its voices goes through, in order,
    /// on its way to the master output. An effect that keeps its place and its kind keeps its state, so
    /// changing parameters every tick does not allocate; a new effect allocates its state here.
    pub fn setBusEffects(mx: *Mixer, bus: Bus, effects: []const Effect) void {
        mx.setChain(mx.bus_chains[@backingInt(bus)], effects);
    }

    fn createChain(mx: *Mixer, effects: []const Effect) *ChainState {
        const cs = mx.gpa.create(ChainState) catch @panic("oom");
        cs.* = .{};
        mx.setChain(cs, effects);
        return cs;
    }

    fn destroyChain(mx: *Mixer, cs: *ChainState) void {
        cs.deinit(mx.gpa);
        mx.gpa.destroy(cs);
    }

    fn setChain(mx: *Mixer, cs: *ChainState, effects: []const Effect) void {
        if (effects.len > max_effects) std.debug.panic("audio: a chain holds at most {d} effects, not {d}", .{ max_effects, effects.len });
        var want: [max_effects]Effect = @splat(.none);
        @memcpy(want[0..effects.len], effects);
        var fresh: [max_effects]EffectState = @splat(.none);
        var old_kind: [max_effects]?*const EffectType = @splat(null);
        var replace: [max_effects]bool = @splat(false);
        for (&want, &cs.effects, 0..) |*w, *have, i| {
            if (Effect.sameKind(w, have)) continue;
            replace[i] = true;
            fresh[i] = .init(mx.gpa, w);
            if (have.* == .custom) old_kind[i] = have.custom.effect.kind;
        }
        mx.acquire();
        for (&want, &cs.effects, &cs.states, replace, &fresh) |*w, *have, *state, swap, *made| {
            if (swap) {
                std.mem.swap(EffectState, state, made);
            } else if (w.* == .custom and state.* == .custom) {
                if (w.custom.effect.params) |p| w.custom.effect.kind.?.copyParams(state.custom, p);
            }
            have.* = w.*;
            if (have.* == .custom) have.custom.effect.params = null;
        }
        mx.release();
        for (&fresh, old_kind) |*s, kind| s.deinit(mx.gpa, kind);
    }

    fn voiceAt(mx: *Mixer, h: Handle) ?*Voice {
        if (h.isNone() or h.slot >= max_voices) return null;
        const vc = &mx.voices[h.slot];
        if (vc.snd == null or vc.generation != h.generation) return null;
        return vc;
    }

    fn streamAt(mx: *Mixer, h: Handle) ?*StreamVoice {
        if (h.isNone() or h.slot < max_voices or h.slot >= max_voices + max_streams) return null;
        const sv = &mx.streams[h.slot - max_voices];
        if (!sv.active or sv.generation != h.generation) return null;
        return sv;
    }

    /// Plays `snd` on the first free voice. Null when all `max_voices` are busy.
    pub fn play(mx: *Mixer, snd: *const Sound, o: PlayOptions) ?Handle {
        const own = if (o.effects.len > 0) mx.createChain(o.effects) else null;
        const h = mx.playWith(.{ .snd = snd, .o = o, .chain = own, .owns_chain = own != null });
        if (h == null) if (own) |cs| mx.destroyChain(cs);
        return h;
    }

    fn playWith(mx: *Mixer, a: struct { snd: *const Sound, o: PlayOptions, chain: ?*ChainState, owns_chain: bool }) ?Handle {
        var ended: Ended = .{};
        defer for (ended.list[0..ended.len]) |cs| mx.destroyChain(cs);
        mx.acquire();
        defer mx.release();
        for (&mx.voices, 0..) |*vc, i| {
            if (vc.snd == null) {
                ended.take(&vc.chain, &vc.owns_chain);
                vc.* = .{ .snd = a.snd, .pitch = a.o.pitch, .gain = m.dbToLinear(a.o.volume_db), .volume_db = a.o.volume_db, .loop = a.o.loop, .bus = a.o.bus, .generation = vc.generation +% 1, .chain = a.chain, .owns_chain = a.owns_chain };
                if (vc.generation == 0) vc.generation = 1;
                return .{ .slot = @intCast(i), .generation = vc.generation };
            }
        }
        return null;
    }

    /// Starts `data` on a free stream voice. Two streams get two voices. Null when all `max_streams` are busy or the
    /// file does not decode.
    pub fn stream(mx: *Mixer, data: *const StreamData, o: StreamOptions) ?Handle {
        const own = if (o.effects.len > 0) mx.createChain(o.effects) else null;
        const h = mx.streamWith(.{ .data = data, .o = o, .chain = own, .owns_chain = own != null });
        if (h == null) if (own) |cs| mx.destroyChain(cs);
        return h;
    }

    fn streamWith(mx: *Mixer, a: struct { data: *const StreamData, o: StreamOptions, chain: ?*ChainState, owns_chain: bool }) ?Handle {
        var ended: Ended = .{};
        defer for (ended.list[0..ended.len]) |cs| mx.destroyChain(cs);
        mx.acquire();
        defer mx.release();
        for (&mx.streams, 0..) |*sv, i| {
            if (sv.active) continue;
            ended.take(&sv.chain, &sv.owns_chain);
            if (mx.enabled) {
                if (sv.data != null) c.drmp3_uninit(&sv.dec);
                sv.data = null;
                if (c.drmp3_init_memory(&sv.dec, a.data.bytes.ptr, a.data.bytes.len, null) == 0) return null;
            }
            sv.data = a.data;
            sv.active = true;
            sv.loop = a.o.loop;
            sv.bus = a.o.bus;
            sv.volume_db = a.o.volume_db;
            sv.fade = .{};
            sv.chain = a.chain;
            sv.owns_chain = a.owns_chain;
            sv.ringing = false;
            sv.generation +%= 1;
            if (sv.generation == 0) sv.generation = 1;
            return .{ .slot = @intCast(max_voices + i), .generation = sv.generation };
        }
        return null;
    }

    /// Ends the voice. Does nothing for a handle whose voice already ended.
    pub fn stop(mx: *Mixer, h: Handle) void {
        var ended: Ended = .{};
        defer for (ended.list[0..ended.len]) |cs| mx.destroyChain(cs);
        mx.acquire();
        defer mx.release();
        if (mx.voiceAt(h)) |vc| {
            vc.snd = null;
            vc.ringing = false;
            ended.take(&vc.chain, &vc.owns_chain);
        }
        if (mx.streamAt(h)) |sv| {
            sv.active = false;
            sv.ringing = false;
            ended.take(&sv.chain, &sv.owns_chain);
        }
    }

    pub fn isPlaying(mx: *Mixer, h: Handle) bool {
        mx.acquire();
        defer mx.release();
        return mx.voiceAt(h) != null or mx.streamAt(h) != null;
    }

    /// Sets the voice's own volume at once and ends a fade that was running.
    pub fn setVolumeDb(mx: *Mixer, h: Handle, db: f32) void {
        mx.acquire();
        defer mx.release();
        if (mx.voiceAt(h)) |vc| {
            vc.volume_db = db;
            vc.gain = m.dbToLinear(db);
            vc.fade = .{};
        }
        if (mx.streamAt(h)) |sv| {
            sv.volume_db = db;
            sv.fade = .{};
        }
    }

    /// Moves the voice's volume to `db` over `seconds` of `advance`.
    pub fn fadeTo(mx: *Mixer, h: Handle, db: f32, seconds: f32) void {
        mx.startFade(.{ .h = h, .db = db, .seconds = seconds, .stop_when_done = false });
    }

    /// Fades the voice to silence over `seconds`, then ends it.
    pub fn fadeOut(mx: *Mixer, h: Handle, seconds: f32) void {
        mx.startFade(.{ .h = h, .db = -80, .seconds = seconds, .stop_when_done = true });
    }

    fn startFade(mx: *Mixer, o: struct { h: Handle, db: f32, seconds: f32, stop_when_done: bool }) void {
        mx.acquire();
        defer mx.release();
        if (mx.voiceAt(o.h)) |vc| vc.fade = .{ .from = vc.volume_db, .to = o.db, .dur = @max(o.seconds, 0.0001), .stop = o.stop_when_done };
        if (mx.streamAt(o.h)) |sv| sv.fade = .{ .from = sv.volume_db, .to = o.db, .dur = @max(o.seconds, 0.0001), .stop = o.stop_when_done };
    }

    pub fn activeVoices(mx: *Mixer) usize {
        mx.acquire();
        defer mx.release();
        var n: usize = 0;
        for (&mx.voices) |*vc| n += @intFromBool(vc.snd != null);
        for (&mx.streams) |*sv| n += @intFromBool(sv.active);
        return n;
    }

    pub fn activeStreams(mx: *Mixer) usize {
        mx.acquire();
        defer mx.release();
        var n: usize = 0;
        for (&mx.streams) |*sv| n += @intFromBool(sv.active);
        return n;
    }

    /// Moves the fades by `dt` seconds. Without an audio device it also plays the sounds forward, so they end.
    /// It frees the effects of the voices that ended. The app loop calls it once per tick.
    pub fn advance(mx: *Mixer, dt: f32) void {
        var ended: Ended = .{};
        defer for (ended.list[0..ended.len]) |cs| mx.destroyChain(cs);
        mx.acquire();
        defer mx.release();
        for (&mx.voices) |*vc| {
            if (vc.snd) |s| {
                if (stepFade(&vc.fade, &vc.volume_db, dt)) vc.snd = null else vc.gain = m.dbToLinear(vc.volume_db);
                if (!mx.enabled and vc.snd != null) {
                    vc.pos += vc.pitch * rate * dt;
                    if (@as(usize, @intFromFloat(vc.pos)) + 1 >= s.frames) {
                        if (vc.loop and s.frames > 1) vc.pos = 0 else vc.snd = null;
                    }
                }
            }
            if (vc.snd == null) ended.take(&vc.chain, &vc.owns_chain);
        }
        for (&mx.streams) |*sv| {
            if (sv.active and stepFade(&sv.fade, &sv.volume_db, dt)) sv.active = false;
            if (!sv.active) ended.take(&sv.chain, &sv.owns_chain);
        }
    }

    fn deviceCb(buffer: [*c]f32, num_frames: i32, num_channels: i32, user_data: ?*anyopaque) callconv(.c) void {
        const mx: *Mixer = @ptrCast(@alignCast(user_data));
        const nc: usize = @intCast(num_channels);
        mx.mix(buffer[0 .. @as(usize, @intCast(num_frames)) * nc], nc);
    }

    /// Mixes the next `out.len / nc` frames of every running voice into `out`, as the audio device asks for them.
    /// A mixer opened with `device = false` has no device, and the caller pulls the samples here.
    /// Each voice runs its chain, then its bus applies its volume and its chain, then the master sums the buses.
    /// It allocates nothing.
    pub fn mix(mx: *Mixer, out: []f32, nc: usize) void {
        const nf = out.len / nc;
        @memset(out, 0);
        mx.acquire();
        defer mx.release();
        var at: usize = 0;
        while (at < nf) {
            const n: usize = @min(nf - at, block_frames);
            for (&mx.bus_blocks) |*b| @memset(b[0 .. n * 2], 0);
            for (&mx.voices) |*vc| {
                const s = vc.snd orelse continue;
                const bus = &mx.bus_blocks[@backingInt(vc.bus)];
                const effects: ?*ChainState = if (vc.chain) |cs| (if (cs.idle()) null else cs) else null;
                const pcm = s.pcm;
                const gain = vc.gain;
                const pitch = vc.pitch;
                var pos = vc.pos;
                var k: usize = 0;
                inline for (.{ true, false }) |into_bus| if (into_bus == (effects == null)) {
                    const dst = if (into_bus) bus else &mx.block;
                    while (k < n and !vc.ringing) : (k += 1) {
                        if (@as(usize, @intFromFloat(pos)) + 1 >= s.frames) {
                            if (vc.loop and s.frames > 1) pos = 0 else {
                                if (effects != null and effects.?.rings()) vc.ringing = true else vc.snd = null;
                                break;
                            }
                        }
                        const ip: usize = @intFromFloat(pos);
                        const t: f32 = @floatCast(pos - @as(f64, @floatFromInt(ip)));
                        const lr: [2]f32 = if (s.channels == 1) mono: {
                            const a = @as(f32, @floatFromInt(pcm[ip])) / 32768.0;
                            const b = @as(f32, @floatFromInt(pcm[ip + 1])) / 32768.0;
                            const v = (a + (b - a) * t) * gain;
                            break :mono .{ v, v };
                        } else .{
                            @as(f32, @floatFromInt(pcm[ip * 2])) / 32768.0 * gain,
                            @as(f32, @floatFromInt(pcm[ip * 2 + 1])) / 32768.0 * gain,
                        };
                        if (into_bus) {
                            dst[k * 2] += lr[0];
                            dst[k * 2 + 1] += lr[1];
                        } else {
                            dst[k * 2] = lr[0];
                            dst[k * 2 + 1] = lr[1];
                        }
                        pos += pitch;
                    }
                };
                vc.pos = pos;
                const cs = effects orelse continue;
                const frames = if (vc.ringing) n else k;
                @memset(mx.block[k * 2 .. frames * 2], 0);
                const rendered = mx.block[0 .. frames * 2];
                cs.run(rendered);
                if (vc.ringing) {
                    for (rendered) |x| {
                        if (@abs(x) > silent_peak) break;
                    } else vc.snd = null;
                }
                for (rendered, bus[0..rendered.len]) |x, *y| y.* += x;
            }
            for (&mx.streams) |*sv| {
                if (!sv.active or sv.data == null) continue;
                const bus = &mx.bus_blocks[@backingInt(sv.bus)];
                const effects: ?*ChainState = if (sv.chain) |cs| (if (cs.idle()) null else cs) else null;
                const g = m.dbToLinear(sv.volume_db);
                const ch: usize = @max(sv.dec.channels, 1);
                var done: usize = 0;
                inline for (.{ true, false }) |into_bus| if (into_bus == (effects == null)) {
                    const dst = if (into_bus) bus else &mx.block;
                    while (done < n and !sv.ringing) {
                        const want = @min(n - done, mx.mix_tmp.len / ch);
                        const got: usize = @intCast(c.drmp3_read_pcm_frames_f32(&sv.dec, want, &mx.mix_tmp));
                        for (0..got) |k| {
                            const sl = mx.mix_tmp[k * ch] * g;
                            const sr = (if (ch > 1) mx.mix_tmp[k * ch + 1] else mx.mix_tmp[k * ch]) * g;
                            if (into_bus) {
                                dst[(done + k) * 2] += sl;
                                dst[(done + k) * 2 + 1] += sr;
                            } else {
                                dst[(done + k) * 2] = sl;
                                dst[(done + k) * 2 + 1] = sr;
                            }
                        }
                        done += got;
                        if (got < want) {
                            if (!sv.loop) {
                                if (effects != null and effects.?.rings()) sv.ringing = true else sv.active = false;
                                break;
                            }
                            if (c.drmp3_seek_to_pcm_frame(&sv.dec, 0) == 0) break;
                        }
                    }
                };
                const cs = effects orelse continue;
                const frames = if (sv.ringing) n else done;
                @memset(mx.block[done * 2 .. frames * 2], 0);
                const rendered = mx.block[0 .. frames * 2];
                cs.run(rendered);
                if (sv.ringing) {
                    for (rendered) |x| {
                        if (@abs(x) > silent_peak) break;
                    } else sv.active = false;
                }
                for (rendered, bus[0..rendered.len]) |x, *y| y.* += x;
            }
            for (&mx.bus_blocks, mx.bus_chains, mx.bus_db) |*b, cs, db| {
                const g = m.dbToLinear(db);
                if (g != 1) {
                    for (b[0 .. n * 2]) |*x| x.* *= g;
                }
                cs.run(b[0 .. n * 2]);
            }
            const sfx = &mx.bus_blocks[@backingInt(Bus.sfx)];
            const ambience = &mx.bus_blocks[@backingInt(Bus.ambience)];
            const music = &mx.bus_blocks[@backingInt(Bus.music)];
            for (0..n) |k| {
                const f = at + k;
                out[f * nc] = sfx[k * 2] + ambience[k * 2] + music[k * 2];
                if (nc > 1) out[f * nc + 1] = sfx[k * 2 + 1] + ambience[k * 2 + 1] + music[k * 2 + 1];
            }
            at += n;
        }
    }

    /// The mixer the audio systems of `w` play through, or null in a world without `install`.
    pub fn of(w: *ecs.World) ?*Mixer {
        return (w.resource(Output) orelse return null).mixer;
    }

    /// Drops the sounds and streams loaded from the file `path`, or from the files below the folder
    /// `path`, so the next play reads the disk again. A voice that plays one keeps it until `destroy`.
    pub fn forget(mx: *Mixer, path: []const u8) void {
        while (true) {
            var it = mx.sounds.keyIterator();
            const key = while (it.next()) |k| {
                if (fileio.isOrBelow(k.*, path)) break k.*;
            } else break;
            const gone = mx.sounds.fetchRemove(key).?;
            mx.gpa.free(gone.key);
            if (gone.value) |snd| mx.forgotten_sounds.append(mx.gpa, snd) catch @panic("oom");
        }
        while (true) {
            var it = mx.stream_files.keyIterator();
            const key = while (it.next()) |k| {
                if (fileio.isOrBelow(k.*, path)) break k.*;
            } else break;
            const gone = mx.stream_files.fetchRemove(key).?;
            mx.gpa.free(gone.key);
            if (gone.value) |data| mx.forgotten_streams.append(mx.gpa, data) catch @panic("oom");
        }
    }

    fn cachedSound(mx: *Mixer, files: *const fileio.AssetFiles, path: []const u8) ?*Sound {
        if (mx.sounds.get(path)) |hit| return hit;
        const found = Sound.load(files, path);
        if (found == null) log.err("audio: cannot load the sound {s}\n", .{path});
        mx.sounds.put(mx.gpa, mx.gpa.dupe(u8, path) catch return found, found) catch @panic("oom");
        return found;
    }

    fn cachedStream(mx: *Mixer, files: *const fileio.AssetFiles, path: []const u8) ?*StreamData {
        if (mx.stream_files.get(path)) |hit| return hit;
        const found = StreamData.load(files, path);
        if (found == null) log.err("audio: cannot load the stream {s}\n", .{path});
        mx.stream_files.put(mx.gpa, mx.gpa.dupe(u8, path) catch return found, found) catch @panic("oom");
        return found;
    }

    /// Adds the system that plays `AudioSource` components (`.update`) through this mixer. The game runner does it
    /// for the world it makes (`project.zon` names a start scene); a game that makes its own world calls it. Calling it twice adds one system.
    pub fn install(mx: *Mixer, w: *ecs.World) void {
        if (!w.firstInstall(Mixer)) return;
        w.insertResource(Output{ .mixer = mx });
        w.addSystem(.update, sourceSystem);
    }
};

const Output = struct { mixer: *Mixer };

/// A sound or a stream that a scene file starts. The file name decides which: `.mp3` streams, `.wav` plays as a
/// sound. It has no position: the sound is heard the same everywhere.
///
/// A game starts and stops it through `playing`: set it to true to play (a sound that ended plays again),
/// to false to stop. It starts as `play_on_start` (or true, when the game set it before the first tick), and goes false by itself when a sound that does not loop
/// ends. The system that applies it runs in the `.update` phase of a world that `Mixer.install` was called on.
/// Changing `volume_db` or the parameters of `mixer` while it plays takes effect on the next tick; `asset`, `loop` and `bus` apply when the voice
/// starts. Destroying the entity or removing the component stops the voice.
pub const AudioSource = struct {
    pub const scene_group = "Audio";
    /// A `.wav` or `.mp3` file below the asset root.
    asset: []const u8 = "",
    /// Volume in dB. 0 plays the file at its own level and negative values are quieter. The Inspector
    /// allows -80 to 12.
    volume_db: f32 = 0,
    /// Play again from the start when the file ends. A looping source keeps `playing` true.
    loop: bool = false,
    /// Start playing on the first tick. False waits for the game to set `playing`.
    play_on_start: bool = true,
    bus: Bus = .sfx,
    /// The effects the sound goes through before its bus, in order. Their state is the source's own: it is made
    /// on the first tick and when an effect is added, and freed with the component.
    mixer: Chain = .{},
    /// The control: see above. Not saved.
    playing: bool = false,
    started: bool = false,
    voice: Handle = .none,
    applied_db: f32 = 0,
    output: ?*Mixer = null,
    chain: ?*ChainState = null,
    owned: [max_effects]?OwnedParams = @splat(null),

    pub const scene_skip = .{ "playing", "started", "voice", "applied_db", "output", "chain", "owned" };

    const OwnedParams = struct { kind: *const EffectType, mem: []u8 };

    /// Puts `effect` in slot `slot` of `mixer.effects`. A custom effect's parameters are copied into memory the
    /// source owns, so the caller keeps nothing alive. Setting the same custom type again, or new parameters
    /// for it, allocates nothing. Assigning a custom effect made with `Effect.of` to `mixer.effects` directly
    /// panics on the next tick.
    pub fn setEffect(self: *AudioSource, o: struct { slot: usize, effect: Effect }) void {
        var e = o.effect;
        if (e == .custom) if (e.custom.effect.kind) |ty| if (e.custom.effect.params) |p| {
            const own = &self.owned[o.slot];
            if (own.* != null and own.*.?.kind != ty) {
                alloc.rawFree(own.*.?.mem, own.*.?.kind.alignment, @returnAddress());
                own.* = null;
            }
            if (own.* == null) {
                const mem = (alloc.rawAlloc(ty.size, ty.alignment, @returnAddress()) orelse @panic("oom"))[0..ty.size];
                own.* = .{ .kind = ty, .mem = mem };
            }
            @memcpy(own.*.?.mem, ty.params(p));
            e.custom.effect = .{ .kind = ty, .params = own.*.?.mem.ptr };
        };
        self.mixer.effects[o.slot] = e;
    }
    pub const scene_hints = .{
        .asset = .{ .asset = .sound, .ext = .{ ".wav", ".mp3" } },
        .volume_db = .{ .min = -80, .max = 12, .step = 0.5 },
    };

    pub fn deinit(self: *AudioSource) void {
        for (&self.owned) |*own| if (own.*) |p| {
            alloc.rawFree(p.mem, p.kind.alignment, @returnAddress());
            own.* = null;
        };
        const mx = self.output orelse return;
        mx.stop(self.voice);
        if (self.chain) |cs| mx.destroyChain(cs);
        self.voice = .none;
        self.chain = null;
    }

    fn startVoice(self: *AudioSource, mx: *Mixer, files: *const fileio.AssetFiles) ?Handle {
        if (self.asset.len == 0) return null;
        self.applied_db = self.volume_db;
        if (std.mem.endsWith(u8, self.asset, ".mp3")) {
            const data = mx.cachedStream(files, self.asset) orelse return null;
            return mx.streamWith(.{ .data = data, .o = .{ .volume_db = self.volume_db, .loop = self.loop, .bus = self.bus }, .chain = self.chain, .owns_chain = false });
        }
        const snd = mx.cachedSound(files, self.asset) orelse return null;
        return mx.playWith(.{ .snd = snd, .o = .{ .volume_db = self.volume_db, .loop = self.loop, .bus = self.bus }, .chain = self.chain, .owns_chain = false });
    }

    fn tick(self: *AudioSource, mx: *Mixer, files: *const fileio.AssetFiles) void {
        for (&self.mixer.effects) |*e| {
            if (e.* == .custom and e.custom.effect.borrowed) @panic("audio: an AudioSource holds a custom effect made with Effect.of; set it with AudioSource.setEffect, which copies its parameters");
        }
        if (!self.started) {
            self.started = true;
            self.playing = self.play_on_start or self.playing;
            self.output = mx;
            self.chain = mx.createChain(&self.mixer.effects);
        } else mx.setChain(self.chain.?, &self.mixer.effects);
        if (!self.voice.isNone() and !mx.isPlaying(self.voice)) {
            self.voice = .none;
            self.playing = false;
        }
        if (self.playing and self.voice.isNone()) {
            self.voice = self.startVoice(mx, files) orelse blk: {
                self.playing = false;
                break :blk .none;
            };
        } else if (!self.playing and !self.voice.isNone()) {
            mx.stop(self.voice);
            self.voice = .none;
        } else if (!self.voice.isNone() and self.volume_db != self.applied_db) {
            self.applied_db = self.volume_db;
            mx.setVolumeDb(self.voice, self.volume_db);
        }
    }
};

fn sourceSystem(w: *ecs.World) void {
    const mx = w.resource(Output).?.mixer;
    const files = &(Assets.of(w) orelse return).files;
    var it = w.query(.{*AudioSource}).chunks();
    while (it.next()) |ch| {
        for (ch.slice(AudioSource)) |*src| src.tick(mx, files);
    }
}

/// The components a scene file can hold; `scene.builtin_components` registers them for every game.
pub const components = .{AudioSource};
