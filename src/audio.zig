//! Software mixer on sokol_audio: WAV, MP3 (dr_mp3) and OGG Vorbis (stb_vorbis) sounds and streams, and three buses (music, ambience, sfx)
//! that feed the master output. Each voice and each bus runs its sound through an ordered chain of effects.
//! A file at any sample rate plays at the right speed: the mixer resamples it by linear interpolation to the
//! sample rate of the audio device, which `Mixer.sample_rate` holds.
//!
//! The runner owns the `Mixer` of a run and a game reaches it as `ctx.audio`. `play` and `stream` return a `Handle`.
//! Stopping, volume and fades take it; a handle whose voice ended does nothing. Two callers that both stream get two voices.
//!
//!     const h = ctx.audio.stream(music, .{ .bus = .music, .volume_db = -6 }) orelse return;
//!     ctx.audio.fadeOut(h, 2.0);
//!
//! A scene starts a sound from an `AudioSource` component; `Mixer.install` adds its system to a world. A positional
//! source is heard from where its entity is, by the `AudioListener` or the live camera.
const log = @import("log.zig");
const sokol = @import("sokol");
const std = @import("std");
const saudio = sokol.audio;
const Assets = @import("Assets.zig");
const camera3d = if (profile.has3d) @import("camera3d.zig") else struct {};
const CameraBrain2D = @import("camera2d/brain.zig").CameraBrain2D;
const decoder = @import("audio_decoder.zig");
const ecs = @import("ecs/ecs.zig");
const fileio = @import("fileio.zig");
const m = @import("math.zig");
const m3 = @import("math3d.zig");
const profile = @import("profile.zig");
const reflect = @import("scene/reflect.zig");
const report = @import("report.zig");
const sync = @import("platform/sync.zig");
const tr = @import("transform.zig");
const alloc = fileio.alloc;

/// The sample rate the mixer asks the audio device for, and the one a mixer without a device runs at unless `open` says
/// otherwise. A device may run at another rate: the mixer follows it.
pub const default_sample_rate = 44100;

pub const Bus = enum(u2) { music, ambience, sfx };

pub const LoadError = decoder.Error || error{ FileNotFound, OutOfMemory };

/// A file longer than this many bytes is played as a stream by an `AudioSource`: 1 MiB, about 12 seconds of
/// 16-bit mono WAV at 44.1 kHz or 44 seconds of 192 kbps MP3. Smaller files decode whole into a `Sound`.
pub const stream_threshold_bytes = 1 << 20;

/// A sound decoded whole to 16-bit PCM at the file's own sample rate. The mixer resamples it, by linear
/// interpolation, to the rate of the mixer, so it plays at the right speed and pitch.
pub const Sound = struct {
    pcm: []i16 = &.{},
    channels: u32 = 1,
    frames: usize = 0,
    sample_rate: u32 = default_sample_rate,

    /// Decodes the `.wav`, `.mp3` or `.ogg` file `rel` of `files`. A WAV may be 8, 16, 24 or 32-bit integer or
    /// 32 or 64-bit float; every file has one or two channels.
    pub fn load(files: *const fileio.AssetFiles, rel: []const u8) LoadError!*Sound {
        const format = decoder.Format.ofPath(rel) orelse return error.UnsupportedFormat;
        var dec: decoder.Decoder = .{};
        try dec.open(.{ .files = files, .path = rel, .format = format });
        defer dec.deinit();
        const ch: usize = dec.channels;
        var pcm: std.ArrayList(i16) = .empty;
        errdefer pcm.deinit(alloc);
        var chunk: [4096 * 2]f32 = undefined;
        while (true) {
            const got = dec.read(&chunk, chunk.len / ch);
            if (got == 0) break;
            try pcm.ensureUnusedCapacity(alloc, got * ch);
            for (chunk[0 .. got * ch]) |x| pcm.appendAssumeCapacity(@intFromFloat(std.math.clamp(@round(x * 32768.0), -32768.0, 32767.0)));
        }
        const s = try alloc.create(Sound);
        errdefer alloc.destroy(s);
        const owned = try pcm.toOwnedSlice(alloc);
        s.* = .{ .pcm = owned, .channels = dec.channels, .frames = owned.len / ch, .sample_rate = dec.sample_rate };
        return s;
    }
};

/// A file that a stream decodes in chunks as it plays, so a long track never sits decoded whole in memory. A WAV and
/// an MP3 are read from `files` a chunk at a time too, through `fileio.File.readAt`; an OGG holds its compressed
/// file while it plays. `files` must outlive the data and every voice that plays it.
pub const StreamData = struct {
    files: *const fileio.AssetFiles,
    path: []u8,
    format: decoder.Format,

    /// Opens the `.wav`, `.mp3` or `.ogg` file `rel` of `files` once, to check that it decodes.
    pub fn load(files: *const fileio.AssetFiles, rel: []const u8) LoadError!*StreamData {
        const format = decoder.Format.ofPath(rel) orelse return error.UnsupportedFormat;
        var probe: decoder.Decoder = .{};
        try probe.open(.{ .files = files, .path = rel, .format = format });
        probe.deinit();
        const s = try alloc.create(StreamData);
        errdefer alloc.destroy(s);
        s.* = .{ .files = files, .path = try alloc.dupe(u8, rel), .format = format };
        return s;
    }

    /// Frees the data. No voice may still be playing it: stop its streams first.
    pub fn destroy(s: *StreamData) void {
        alloc.free(s.path);
        alloc.destroy(s);
    }
};

/// A room of eight comb filters and four all-pass filters whose delays are tuned in seconds: they scale with the
/// mixer's sample rate, up to 96 kHz, so the room sounds the same on any device.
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
/// `pub fn process(e: *T, block: []f32, o: audio.ProcessOptions) void`, which changes `block`, interleaved samples of
/// `o.channels` channels at the mixer's `o.sample_rate`, in place. An effect that goes on sounding after its input
/// falls silent, such as an echo, also has `pub fn tailFrames(e: *const T, o: audio.ProcessOptions) usize`: the
/// most frames it stays silent before it sounds again. A voice with such an effect lives until its output
/// has been silent that long. Without it the effect gets one block, 1024 frames. Its fields are its parameters and scene files save them; fields named in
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

pub const ProcessOptions = struct { channels: u32, sample_rate: u32 };

pub const EffectType = struct {
    name: []const u8,
    size: usize,
    alignment: std.mem.Alignment,
    fields: reflect.Field,
    process: *const fn (state: *anyopaque, block: []f32, o: ProcessOptions) void,
    tailFrames: *const fn (state: *const anyopaque, o: ProcessOptions) usize,
    initDefault: *const fn (bytes: []u8) void,
    copyParams: *const fn (dst: *anyopaque, src: *const anyopaque) void,
    read: *const fn (ctx: *reflect.ReadCtx, node: std.zig.Zoir.Node.Index, bytes: []u8) reflect.ReadError!void,
    write: *const fn (w: *std.Io.Writer, names: reflect.EntityNames, bytes: []const u8) reflect.WriteError!void,
    eql: *const fn (a: []const u8, b: []const u8) bool,

    fn of(T: type) *const EffectType {
        if (@typeInfo(T) != .@"struct") @compileError("audio: an effect type is a struct: " ++ @typeName(T));
        if (!@hasDecl(T, "process") or @TypeOf(T.process) != fn (*T, []f32, ProcessOptions) void) {
            @compileError("audio: " ++ @typeName(T) ++ " needs `pub fn process(e: *" ++ @typeName(T) ++ ", block: []f32, o: audio.ProcessOptions) void`");
        }
        if (@hasDecl(T, "tailFrames") and @TypeOf(T.tailFrames) != fn (*const T, ProcessOptions) usize) {
            @compileError("audio: " ++ @typeName(T) ++ ".tailFrames must be `pub fn tailFrames(e: *const " ++ @typeName(T) ++ ", o: audio.ProcessOptions) usize`");
        }
        const name = comptime if (@hasDecl(T, "scene_name")) T.scene_name else reflect.shortTypeName(T);
        comptime reflect.validate(T, name);
        const S = struct {
            fn process(state: *anyopaque, block: []f32, o: ProcessOptions) void {
                T.process(@ptrCast(@alignCast(state)), block, o);
            }
            fn tailFrames(state: *const anyopaque, o: ProcessOptions) usize {
                if (!@hasDecl(T, "tailFrames")) return block_frames;
                return T.tailFrames(@ptrCast(@alignCast(state)), o);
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
                .tailFrames = tailFrames,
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
    const tuned_rate = 44100;
    const max_rate = 96000;
    block: []f32,
    comb: [2][4][]f32,
    comb_n: [2][4]usize = @splat(@splat(1)),
    comb_i: [2][4]usize = @splat(@splat(0)),
    comb_lp: [2][4]f32 = @splat(@splat(0)),
    ap: [2][2][]f32,
    ap_n: [2][2]usize = @splat(@splat(1)),
    ap_i: [2][2]usize = @splat(@splat(0)),
    rate: u32 = 0,

    fn capacity(n: usize) usize {
        return (n * max_rate + tuned_rate - 1) / tuned_rate;
    }

    fn scaled(n: usize, sample_rate: u32) usize {
        return @max(1, @min(capacity(n), (n * sample_rate + tuned_rate / 2) / tuned_rate));
    }

    fn silenceGap(sample_rate: u32) usize {
        var longest: usize = 0;
        for (comb_len) |n| longest = @max(longest, scaled(n + 23, sample_rate));
        return longest + scaled(ap_len[0] + 23, sample_rate) + scaled(ap_len[1] + 23, sample_rate);
    }

    fn init(gpa: std.mem.Allocator) ReverbState {
        var total: usize = 0;
        for (0..2) |ch| {
            for (comb_len) |n| total += capacity(n + ch * 23);
            for (ap_len) |n| total += capacity(n + ch * 23);
        }
        const block = gpa.alloc(f32, total) catch @panic("oom");
        @memset(block, 0);
        var r: ReverbState = .{ .block = block, .comb = @splat(@splat(&.{})), .ap = @splat(@splat(&.{})) };
        var at: usize = 0;
        for (0..2) |ch| {
            for (0..4) |k| {
                r.comb[ch][k] = block[at..][0..capacity(comb_len[k] + ch * 23)];
                at += r.comb[ch][k].len;
            }
            for (0..2) |k| {
                r.ap[ch][k] = block[at..][0..capacity(ap_len[k] + ch * 23)];
                at += r.ap[ch][k].len;
            }
        }
        return r;
    }

    fn retune(r: *ReverbState, sample_rate: u32) void {
        @memset(r.block, 0);
        for (0..2) |ch| {
            for (0..4) |k| r.comb_n[ch][k] = scaled(comb_len[k] + ch * 23, sample_rate);
            for (0..2) |k| r.ap_n[ch][k] = scaled(ap_len[k] + ch * 23, sample_rate);
        }
        r.comb_i = @splat(@splat(0));
        r.comb_lp = @splat(@splat(0));
        r.ap_i = @splat(@splat(0));
        r.rate = sample_rate;
    }

    fn process(r: *ReverbState, p: *const Reverb, block: []f32, sample_rate: u32) void {
        if (r.rate != sample_rate) r.retune(sample_rate);
        const fb = 0.7 + 0.28 * p.room;
        const damping = p.damping;
        const wet = p.wet;
        const dry = p.dry;
        inline for (0..2) |ch| {
            const comb = r.comb[ch];
            const comb_n = r.comb_n[ch];
            const ap = r.ap[ch];
            const ap_n = r.ap_n[ch];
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
                    comb_i[k] = if (comb_i[k] + 1 == comb_n[k]) 0 else comb_i[k] + 1;
                    out += y;
                }
                inline for (0..2) |k| {
                    const b = ap[k][ap_i[k]];
                    ap[k][ap_i[k]] = out + b * 0.5;
                    out = b - out;
                    ap_i[k] = if (ap_i[k] + 1 == ap_n[k]) 0 else ap_i[k] + 1;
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

    fn silenceGap(cs: *const ChainState, sample_rate: u32) usize {
        var gap: usize = 0;
        for (&cs.effects, &cs.states) |*e, *state| switch (e.*) {
            .none, .compressor => {},
            .reverb => |p| if (p.on) {
                gap = @max(gap, ReverbState.silenceGap(sample_rate));
            },
            .custom => |cu| if (cu.on) {
                const frames = if (state.* == .custom) cu.effect.kind.?.tailFrames(state.custom, .{ .channels = 2, .sample_rate = sample_rate }) else block_frames;
                gap = @max(gap, frames);
            },
        };
        return gap;
    }

    fn tailEnded(cs: *const ChainState, o: struct { silent: *usize, rendered: []const f32, sample_rate: u32 }) bool {
        var f: usize = 0;
        while (f + 1 < o.rendered.len) : (f += 2) {
            o.silent.* = if (@max(@abs(o.rendered[f]), @abs(o.rendered[f + 1])) > silent_peak) 0 else o.silent.* + 1;
        }
        return o.silent.* >= cs.silenceGap(o.sample_rate);
    }

    fn rings(cs: *const ChainState) bool {
        for (&cs.effects) |*e| switch (e.*) {
            .none, .compressor => {},
            .reverb => |p| if (p.on) return true,
            .custom => |cu| if (cu.on) return true,
        };
        return false;
    }

    fn run(cs: *ChainState, block: []f32, sample_rate: u32) void {
        for (&cs.effects, &cs.states) |*e, *s| {
            switch (e.*) {
                .none => {},
                .reverb => |*p| if (p.on) s.reverb.process(p, block, sample_rate),
                .compressor => |*p| {
                    if (!p.on) continue;
                    const attack: f32 = @floatCast(1.0 - @exp(-1000.0 / (@as(f64, p.attack_ms) * @as(f64, @floatFromInt(sample_rate)))));
                    const release: f32 = @floatCast(1.0 - @exp(-1000.0 / (@as(f64, p.release_ms) * @as(f64, @floatFromInt(sample_rate)))));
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
                .custom => |*cu| if (cu.on and s.* == .custom) cu.effect.kind.?.process(s.custom, block, .{ .channels = 2, .sample_rate = sample_rate }),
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
/// reverb or a custom effect plays on after its sound ends, until its output has been silent for longer than the
/// effects can stay quiet: a reverb's longest delay path, a custom effect's `tailFrames` or one block.
pub const PlayOptions = struct {
    volume_db: f32 = 0,
    pitch: f32 = 1,
    /// -1 is all left, 0 centre, 1 all right. See `Mixer.setPan`.
    pan: f32 = 0,
    loop: bool = false,
    bus: Bus = .sfx,
    /// At most `max_effects`; more panics.
    effects: []const Effect = &.{},
};

/// What `stream` takes. A stream that does not loop ends at the end of the file. `effects` work as in `play`.
pub const StreamOptions = struct {
    volume_db: f32 = 0,
    pitch: f32 = 1,
    pan: f32 = 0,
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

const Ramp = struct {
    cur: f32,
    target: f32,
    step: f32 = 0,

    fn init(v: f32) Ramp {
        return .{ .cur = v, .target = v };
    }

    const Target = struct { to: f32, frames: u32 };

    fn retarget(r: *Ramp, o: Target) void {
        if (o.to == r.target) return;
        r.target = o.to;
        r.step = (o.to - r.cur) / @as(f32, @floatFromInt(@max(o.frames, 1)));
    }

    fn next(r: *Ramp) f32 {
        if (r.cur == r.target) return r.cur;
        r.cur += r.step;
        if ((r.step > 0 and r.cur >= r.target) or (r.step < 0 and r.cur <= r.target)) r.cur = r.target;
        return r.cur;
    }
};

/// How long a change of pitch, pan or volume takes to arrive, in milliseconds.
pub const control_ramp_ms = 20;

const Controls = struct {
    pitch: Ramp,
    gain: Ramp,
    pan: Ramp,

    const Frame = struct { pitch: f32, left: f32, right: f32, gain: f32 };

    fn init(o: struct { pitch: f32, volume_db: f32, pan: f32 }) Controls {
        return .{ .pitch = .init(clampPitch(o.pitch)), .gain = .init(m.dbToLinear(o.volume_db)), .pan = .init(clampPan(o.pan)) };
    }

    fn clampPitch(p: f32) f32 {
        return std.math.clamp(p, 0.01, 16);
    }

    fn clampPan(p: f32) f32 {
        return std.math.clamp(p, -1, 1);
    }

    fn next(c: *Controls) Frame {
        const pan = c.pan.next();
        return .{ .pitch = c.pitch.next(), .gain = c.gain.next(), .left = @min(1, 1 - pan), .right = @min(1, 1 + pan) };
    }
};

const Voice = struct {
    snd: ?*const Sound = null,
    pos: f64 = 0,
    controls: Controls = .init(.{ .pitch = 1, .volume_db = 0, .pan = 0 }),
    volume_db: f32 = 0,
    loop: bool = false,
    bus: Bus = .sfx,
    generation: u32 = 0,
    fade: Fade = .{},
    chain: ?*ChainState = null,
    owns_chain: bool = false,
    ringing: bool = false,
    silent_run: usize = 0,
};

const stream_chunk_frames = 2048;

const StreamVoice = struct {
    fn closeDecoder(sv: *StreamVoice) void {
        if (!sv.decoding) return;
        sv.dec.deinit();
        sv.decoding = false;
    }

    data: ?*const StreamData = null,
    dec: decoder.Decoder = .{},
    decoding: bool = false,
    src: [stream_chunk_frames * 2]f32 = undefined,
    src_len: usize = 0,
    src_pos: f64 = 0,
    active: bool = false,
    loop: bool = true,
    bus: Bus = .music,
    controls: Controls = .init(.{ .pitch = 1, .volume_db = -80, .pan = 0 }),
    volume_db: f32 = -80,
    generation: u32 = 0,
    fade: Fade = .{},
    chain: ?*ChainState = null,
    owns_chain: bool = false,
    ringing: bool = false,
    silent_run: usize = 0,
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
    /// The rate the mixer renders at: the audio device's, once `open` has started one.
    sample_rate: u32 = default_sample_rate,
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
            sv.closeDecoder();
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
    /// `sample_rate` is the rate of a mixer with no device; with a device the mixer runs at the rate the device gives.
    /// Every voice ends and every handle goes stale.
    pub fn open(mx: *Mixer, o: struct { on: bool, device: bool = true, sample_rate: u32 = default_sample_rate }) void {
        var ended: Ended = .{};
        mx.acquire();
        for (&mx.streams) |*sv| {
            sv.closeDecoder();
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
        mx.sample_rate = o.sample_rate;
        if (!o.on or !o.device) return;
        mx.sample_rate = default_sample_rate;
        saudio.setup(.{ .stream_userdata_cb = deviceCb, .user_data = mx, .num_channels = 2, .sample_rate = default_sample_rate, .buffer_frames = 1024, .logger = .{ .func = sokol.log.func } });
        mx.device = true;
        mx.acquire();
        mx.sample_rate = @intCast(saudio.sampleRate());
        mx.release();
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
                vc.* = .{ .snd = a.snd, .controls = .init(.{ .pitch = a.o.pitch, .volume_db = a.o.volume_db, .pan = a.o.pan }), .volume_db = a.o.volume_db, .loop = a.o.loop, .bus = a.o.bus, .generation = vc.generation +% 1, .chain = a.chain, .owns_chain = a.owns_chain };
                if (vc.generation == 0) vc.generation = 1;
                return .{ .slot = @intCast(i), .generation = vc.generation };
            }
        }
        return null;
    }

    /// Starts `data` on a free stream voice. Two streams get two voices. Null when all `max_streams` are busy or the
    /// file does not open.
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
            sv.closeDecoder();
            sv.data = null;
            if (mx.enabled) {
                sv.dec.open(.{ .files = a.data.files, .path = a.data.path, .format = a.data.format }) catch |err| {
                    log.err("audio: cannot play the stream: {s}\n", .{@errorName(err)});
                    return null;
                };
                sv.decoding = true;
            }
            sv.src_len = 0;
            sv.src_pos = 0;
            sv.data = a.data;
            sv.active = true;
            sv.loop = a.o.loop;
            sv.bus = a.o.bus;
            sv.volume_db = a.o.volume_db;
            sv.controls = .init(.{ .pitch = a.o.pitch, .volume_db = a.o.volume_db, .pan = a.o.pan });
            sv.fade = .{};
            sv.chain = a.chain;
            sv.owns_chain = a.owns_chain;
            sv.ringing = false;
            sv.silent_run = 0;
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
            sv.closeDecoder();
            ended.take(&sv.chain, &sv.owns_chain);
        }
    }

    pub fn isPlaying(mx: *Mixer, h: Handle) bool {
        mx.acquire();
        defer mx.release();
        return mx.voiceAt(h) != null or mx.streamAt(h) != null;
    }

    /// Sets the voice's own volume, ends a fade that was running, and moves to the new level over
    /// `control_ramp_ms`, so the change has no click.
    pub fn setVolumeDb(mx: *Mixer, h: Handle, db: f32) void {
        mx.acquire();
        defer mx.release();
        const frames = mx.rampFrames();
        if (mx.voiceAt(h)) |vc| {
            vc.volume_db = db;
            vc.controls.gain.retarget(.{ .to = m.dbToLinear(db), .frames = frames });
            vc.fade = .{};
        }
        if (mx.streamAt(h)) |sv| {
            sv.volume_db = db;
            sv.controls.gain.retarget(.{ .to = m.dbToLinear(db), .frames = frames });
            sv.fade = .{};
        }
    }

    /// Sets the speed of the voice's sound while it plays: 1 is the file's own, 2 is an octave up and twice as
    /// fast. It is kept between 0.01 and 16, and reaches the new value over `control_ramp_ms`.
    pub fn setPitch(mx: *Mixer, h: Handle, pitch: f32) void {
        mx.acquire();
        defer mx.release();
        const o: Ramp.Target = .{ .to = Controls.clampPitch(pitch), .frames = mx.rampFrames() };
        if (mx.voiceAt(h)) |vc| vc.controls.pitch.retarget(o);
        if (mx.streamAt(h)) |sv| sv.controls.pitch.retarget(o);
    }

    /// Sets the balance of the voice while it plays: -1 is all left, 0 is centre and 1 is all right. The side the
    /// sound moves away from falls to silence, and the other keeps its level, so a centred sound is unchanged. A
    /// mono sound goes to one side, a stereo one is balanced. It reaches the new value over `control_ramp_ms`.
    pub fn setPan(mx: *Mixer, h: Handle, pan: f32) void {
        mx.acquire();
        defer mx.release();
        const o: Ramp.Target = .{ .to = Controls.clampPan(pan), .frames = mx.rampFrames() };
        if (mx.voiceAt(h)) |vc| vc.controls.pan.retarget(o);
        if (mx.streamAt(h)) |sv| sv.controls.pan.retarget(o);
    }

    fn rampFrames(mx: *const Mixer) u32 {
        return mx.sample_rate * control_ramp_ms / 1000;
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
        if (mx.voiceAt(o.h)) |vc| vc.fade = .{ .from = @max(vc.volume_db, -80), .to = o.db, .dur = @max(o.seconds, 0.0001), .stop = o.stop_when_done };
        if (mx.streamAt(o.h)) |sv| sv.fade = .{ .from = @max(sv.volume_db, -80), .to = o.db, .dur = @max(o.seconds, 0.0001), .stop = o.stop_when_done };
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
                if (stepFade(&vc.fade, &vc.volume_db, dt)) vc.snd = null else vc.controls.gain.retarget(.{ .to = m.dbToLinear(vc.volume_db), .frames = mx.rampFrames() });
                if (!mx.enabled and vc.snd != null) {
                    vc.pos += vc.controls.pitch.target * @as(f64, @floatFromInt(s.sample_rate)) * dt;
                    if (vc.loop and s.frames > 1) {
                        vc.pos = @mod(vc.pos, @as(f64, @floatFromInt(s.frames)));
                    } else if (@as(usize, @intFromFloat(vc.pos)) + 1 >= s.frames) vc.snd = null;
                }
            }
            if (vc.snd == null) ended.take(&vc.chain, &vc.owns_chain);
        }
        for (&mx.streams) |*sv| {
            if (sv.active and stepFade(&sv.fade, &sv.volume_db, dt)) sv.active = false else sv.controls.gain.retarget(.{ .to = m.dbToLinear(sv.volume_db), .frames = mx.rampFrames() });
            if (!sv.active) {
                sv.closeDecoder();
                ended.take(&sv.chain, &sv.owns_chain);
            }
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
                const step = @as(f64, @floatFromInt(s.sample_rate)) / @as(f64, @floatFromInt(mx.sample_rate));
                const wraps = vc.loop and s.frames > 1;
                const ch: usize = s.channels;
                var pos = vc.pos;
                var k: usize = 0;
                inline for (.{ true, false }) |into_bus| if (into_bus == (effects == null)) {
                    const dst = if (into_bus) bus else &mx.block;
                    while (k < n and !vc.ringing) : (k += 1) {
                        var ip: usize = @intFromFloat(pos);
                        if (wraps) {
                            if (ip >= s.frames) {
                                pos = @mod(pos, @as(f64, @floatFromInt(s.frames)));
                                ip = @intFromFloat(pos);
                            }
                        } else if (ip + 1 >= s.frames) {
                            if (effects != null and effects.?.rings()) vc.ringing = true else vc.snd = null;
                            break;
                        }
                        const next = if (ip + 1 == s.frames) 0 else ip + 1;
                        const t: f32 = @floatCast(pos - @as(f64, @floatFromInt(ip)));
                        const a0 = @as(f32, @floatFromInt(pcm[ip * ch])) / 32768.0;
                        const a1 = @as(f32, @floatFromInt(pcm[next * ch])) / 32768.0;
                        const c = vc.controls.next();
                        const mid = (a0 + (a1 - a0) * t) * c.gain;
                        const right_in = if (ch == 1) mid else blk: {
                            const b0 = @as(f32, @floatFromInt(pcm[ip * 2 + 1])) / 32768.0;
                            const b1 = @as(f32, @floatFromInt(pcm[next * 2 + 1])) / 32768.0;
                            break :blk (b0 + (b1 - b0) * t) * c.gain;
                        };
                        const left = mid * c.left;
                        const right = right_in * c.right;
                        if (into_bus) {
                            dst[k * 2] += left;
                            dst[k * 2 + 1] += right;
                        } else {
                            dst[k * 2] = left;
                            dst[k * 2 + 1] = right;
                        }
                        pos += step * c.pitch;
                    }
                };
                vc.pos = pos;
                const cs = effects orelse continue;
                const frames = if (vc.ringing) n else k;
                @memset(mx.block[k * 2 .. frames * 2], 0);
                const rendered = mx.block[0 .. frames * 2];
                cs.run(rendered, mx.sample_rate);
                if (vc.ringing and cs.tailEnded(.{ .silent = &vc.silent_run, .rendered = rendered, .sample_rate = mx.sample_rate })) vc.snd = null;
                for (rendered, bus[0..rendered.len]) |x, *y| y.* += x;
            }
            for (&mx.streams) |*sv| {
                if (!sv.active or !sv.decoding) continue;
                const bus = &mx.bus_blocks[@backingInt(sv.bus)];
                const effects: ?*ChainState = if (sv.chain) |cs| (if (cs.idle()) null else cs) else null;
                const ch: usize = sv.dec.channels;
                const step = @as(f64, @floatFromInt(sv.dec.sample_rate)) / @as(f64, @floatFromInt(mx.sample_rate));
                var done: usize = 0;
                var empty_reads: usize = 0;
                inline for (.{ true, false }) |into_bus| if (into_bus == (effects == null)) {
                    const dst = if (into_bus) bus else &mx.block;
                    while (done < n and !sv.ringing and sv.active) {
                        var ip: usize = @intFromFloat(sv.src_pos);
                        if (ip + 1 >= sv.src_len) {
                            ip = @min(ip, sv.src_len);
                            const keep = sv.src_len - ip;
                            std.mem.copyForwards(f32, sv.src[0 .. keep * 2], sv.src[ip * 2 .. sv.src_len * 2]);
                            sv.src_len = keep;
                            sv.src_pos -= @floatFromInt(ip);
                            const want = @min(stream_chunk_frames - keep, mx.mix_tmp.len / ch);
                            const got = sv.dec.read(&mx.mix_tmp, want);
                            for (0..got) |k| {
                                const l = mx.mix_tmp[k * ch];
                                sv.src[(keep + k) * 2] = l;
                                sv.src[(keep + k) * 2 + 1] = if (ch > 1) mx.mix_tmp[k * ch + 1] else l;
                            }
                            sv.src_len += got;
                            if (got > 0) {
                                empty_reads = 0;
                                continue;
                            }
                            empty_reads += 1;
                            if (sv.loop and empty_reads < 2 and sv.dec.rewind()) continue;
                            if (!sv.loop and effects != null and effects.?.rings()) sv.ringing = true else sv.active = false;
                            break;
                        }
                        const t: f32 = @floatCast(sv.src_pos - @as(f64, @floatFromInt(ip)));
                        const c = sv.controls.next();
                        const sl = (sv.src[ip * 2] + (sv.src[ip * 2 + 2] - sv.src[ip * 2]) * t) * c.gain * c.left;
                        const sr = (sv.src[ip * 2 + 1] + (sv.src[ip * 2 + 3] - sv.src[ip * 2 + 1]) * t) * c.gain * c.right;
                        if (into_bus) {
                            dst[done * 2] += sl;
                            dst[done * 2 + 1] += sr;
                        } else {
                            dst[done * 2] = sl;
                            dst[done * 2 + 1] = sr;
                        }
                        done += 1;
                        sv.src_pos += step * c.pitch;
                    }
                };
                const cs = effects orelse continue;
                const frames = if (sv.ringing) n else done;
                @memset(mx.block[done * 2 .. frames * 2], 0);
                const rendered = mx.block[0 .. frames * 2];
                cs.run(rendered, mx.sample_rate);
                if (sv.ringing and cs.tailEnded(.{ .silent = &sv.silent_run, .rendered = rendered, .sample_rate = mx.sample_rate })) sv.active = false;
                for (rendered, bus[0..rendered.len]) |x, *y| y.* += x;
            }
            for (&mx.bus_blocks, mx.bus_chains, mx.bus_db) |*b, cs, db| {
                const g = m.dbToLinear(db);
                if (g != 1) {
                    for (b[0 .. n * 2]) |*x| x.* *= g;
                }
                cs.run(b[0 .. n * 2], mx.sample_rate);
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
        const found = Sound.load(files, path) catch |err| blk: {
            log.err("audio: cannot load the sound {s}: {s}\n", .{ path, @errorName(err) });
            break :blk null;
        };
        mx.sounds.put(mx.gpa, mx.gpa.dupe(u8, path) catch return found, found) catch @panic("oom");
        return found;
    }

    fn cachedStream(mx: *Mixer, files: *const fileio.AssetFiles, path: []const u8) ?*StreamData {
        if (mx.stream_files.get(path)) |hit| return hit;
        const found = StreamData.load(files, path) catch |err| blk: {
            log.err("audio: cannot load the stream {s}: {s}\n", .{ path, @errorName(err) });
            break :blk null;
        };
        mx.stream_files.put(mx.gpa, mx.gpa.dupe(u8, path) catch return found, found) catch @panic("oom");
        return found;
    }

    fn startFile(mx: *Mixer, o: struct { files: *const fileio.AssetFiles, asset: []const u8, play: PlayOptions, chain: ?*ChainState }) OnceError!Handle {
        if ((o.files.size(o.asset) orelse 0) > stream_threshold_bytes) {
            const data = mx.cachedStream(o.files, o.asset) orelse return error.NotLoaded;
            return mx.streamWith(.{ .data = data, .o = .{ .volume_db = o.play.volume_db, .pitch = o.play.pitch, .pan = o.play.pan, .loop = o.play.loop, .bus = o.play.bus }, .chain = o.chain, .owns_chain = false }) orelse error.NoVoice;
        }
        const snd = mx.cachedSound(o.files, o.asset) orelse return error.NotLoaded;
        return mx.playWith(.{ .snd = snd, .o = o.play, .chain = o.chain, .owns_chain = false }) orelse error.NoVoice;
    }

    /// Why `playOnce` played nothing. `NotInstalled`: the world has no mixer (`install`) or no assets. `NotLoaded`:
    /// the file is missing or the mixer cannot read it. `NoVoice`: every voice is busy.
    pub const OnceError = error{ NotInstalled, NotLoaded, NoVoice };

    /// Plays the sound file `asset` once through the mixer of `w`, with no `AudioSource` to hold it: the sound
    /// plays to its end whatever happens to the entities of the world. A file over `stream_threshold_bytes`
    /// streams. With `at`, the sound is heard from where that entity is, by the listener and the distances a
    /// positional `AudioSource` uses; its level and pan are worked out when it starts and stay as they are.
    pub fn playOnce(w: *ecs.World, o: struct {
        asset: []const u8,
        at: ?ecs.Entity = null,
        volume_db: f32 = 0,
        pitch: f32 = 1,
        pan: f32 = 0,
        bus: Bus = .sfx,
        min_distance: ?f32 = null,
        max_distance: ?f32 = null,
        rolloff: Rolloff = .inverse,
    }) OnceError!Handle {
        const out = w.resource(Output) orelse return error.NotInstalled;
        const files = &(Assets.of(w) orelse return error.NotInstalled).files;
        const src: AudioSource = .{ .asset = o.asset, .volume_db = o.volume_db, .pitch = o.pitch, .pan = o.pan, .bus = o.bus, .positional = o.at != null, .min_distance = o.min_distance, .max_distance = o.max_distance, .rolloff = o.rolloff };
        const heard: Heard = if (o.at) |e| Ears.find(w, out).hear(.{ .w = w, .e = e, .src = &src }) else .{ .volume_db = o.volume_db, .pan = o.pan };
        return out.mixer.startFile(.{ .files = files, .asset = o.asset, .play = .{ .volume_db = heard.volume_db, .pitch = o.pitch, .pan = heard.pan, .bus = o.bus }, .chain = null });
    }

    /// Adds the system that plays `AudioSource` components through this mixer. It runs in `.post_update`, in the set
    /// `.view`, after the transforms and the cameras, so a positional source is heard from where things are at the
    /// end of the tick. The game runner does it for the world it makes (`project.zon` names a start scene); a game that
    /// makes its own world calls it. Calling it twice adds one system.
    pub fn install(mx: *Mixer, w: *ecs.World) void {
        if (!w.firstInstall(Mixer)) return;
        w.insertResource(Output{ .mixer = mx });
        w.configureSet(.post_update, .view, .{ .after = &.{.transform} });
        w.addSystemIn(.post_update, .view, "audio.sources", sourceSystem);
    }
};

const Output = struct { mixer: *Mixer, warned_listeners: bool = false };

/// Where positional `AudioSource` components are heard from. An entity with `AudioListener` and a `Transform2D`
/// hears the sources that have a `Transform2D`; one with a `Transform3D` hears those with a `Transform3D`. Without
/// a listener of the kind, the live camera of the main view listens: the 2D camera brain's output 0, or the 3D
/// camera brain. With two or more listeners of a kind the one with the lowest entity index listens, and the world's
/// `report` gets one line about it. A 2D listener hears sideways along world x, whatever its turn; a 3D listener along its right, +x
/// turned by its rotation.
pub const AudioListener = struct {
    pub const scene_group = "Audio";
};

/// The distances a positional `AudioSource` uses when it leaves `min_distance` or `max_distance` null.
pub const Distances = struct { min: f32, max: f32 };

/// Metres: full level within a metre, silent from 50 on.
pub const distances_3d: Distances = .{ .min = 1, .max = 50 };

/// World pixels: full level within 128, silent from 1280 on, the width of the default canvas. A source at the edge of
/// that canvas, 640 from its centre, plays at about -19 dB with `.inverse`.
pub const distances_2d: Distances = .{ .min = 128, .max = 1280 };

/// How the level of a positional `AudioSource` falls with its distance `d` from the listener. Both play at full
/// level up to `min_distance` and are silent from `max_distance` on.
pub const Rolloff = enum {
    /// In a straight line: `1 - (d - min) / (max - min)`.
    linear,
    /// As `min / d`, the way sound falls in the open, lowered and scaled to reach silence at `max`:
    /// `(min / d - min / max) / (1 - min / max)`.
    inverse,
};

const Heard = struct { volume_db: f32, pan: f32 };

const Ears = struct {
    flat: ?m.Vec2 = null,
    space: ?struct { pos: m3.Vec3, right: m3.Vec3 } = null,

    fn find(w: *ecs.World, out: *Output) Ears {
        var ears: Ears = .{};
        var counts: [2]usize = .{ 0, 0 };
        inline for (.{ tr.GlobalTransform2D, tr.GlobalTransform3D }, &counts) |G, *count| {
            var best: ?ecs.Entity = null;
            var it = w.query(.{ G, ecs.With(AudioListener) }).chunks();
            while (it.next()) |ch| for (ch.entities(), ch.slice(G)) |e, g| {
                count.* += 1;
                if (best != null and best.?.index < e.index) continue;
                best = e;
                if (comptime G == tr.GlobalTransform2D) ears.flat = g.pos else ears.space = .{ .pos = g.pos, .right = g.rot.rotate(m3.Vec3.right) };
            };
        }
        if ((counts[0] > 1 or counts[1] > 1) and !out.warned_listeners) {
            out.warned_listeners = true;
            report.add(w, "audio: the world has {d} 2D and {d} 3D AudioListener entities; the one with the lowest entity index of each kind listens", .{ counts[0], counts[1] });
        }
        if (ears.flat == null) if (w.resource(CameraBrain2D)) |b| if (b.outputs[0].valid) {
            ears.flat = b.outputs[0].cur.center;
        };
        if (comptime profile.has3d) if (ears.space == null) if (w.resource(camera3d.CameraBrain3D)) |b| if (b.valid) {
            ears.space = .{ .pos = b.cur.pos, .right = b.cur.rot.rotate(m3.Vec3.right) };
        };
        return ears;
    }

    fn hear(ears: *const Ears, o: struct { w: *ecs.World, e: ecs.Entity, src: *const AudioSource }) Heard {
        const plain: Heard = .{ .volume_db = o.src.volume_db, .pan = o.src.pan };
        if (!o.src.positional) return plain;
        if (o.w.get(tr.GlobalTransform3D, o.e)) |g| {
            const l = ears.space orelse return plain;
            const d = g.pos.sub(l.pos);
            return o.src.placed(.{ .distance = d.length(), .side = d.dot(l.right), .defaults = distances_3d });
        }
        if (o.w.get(tr.GlobalTransform2D, o.e)) |g| {
            const l = ears.flat orelse return plain;
            const d = g.pos.sub(l);
            return o.src.placed(.{ .distance = d.length(), .side = d.x, .defaults = distances_2d });
        }
        return plain;
    }
};

/// A sound or a stream that a scene file starts. The size of the file decides which: a file over
/// `stream_threshold_bytes` streams and a smaller one plays as a sound. A source that is not `positional` is heard
/// the same everywhere.
///
/// A game starts and stops it through `playing`: set it to true to play (a sound that ended plays again),
/// to false to stop. It starts as `play_on_start` (or true, when the game set it before the first tick), and goes false by itself when a sound that does not loop
/// ends. The system that applies it runs in the `.post_update` phase of a world that `Mixer.install` was called on.
/// Changing `volume_db`, `pitch`, `pan`, the distances or the parameters of `mixer` while it plays takes effect in
/// the same tick; `asset`, `loop` and `bus` apply when the voice starts. Destroying the entity or removing the
/// component stops the voice.
///
/// A `positional` source on an entity with a `Transform2D` or a `Transform3D` is heard from there, by the
/// `AudioListener`: each tick its level falls with its distance from the listener by `rolloff`, and it pans to the
/// side it is on, through the ramps of `Mixer.setVolumeDb` and `Mixer.setPan`, so a moving source never clicks.
/// The pan is the source's offset along the listener's right divided by its distance, or by `min_distance` when it
/// is nearer, so a source near the listener moves towards the centre. The source's own `pan` adds to it. A stereo source keeps both
/// channels and is balanced as `Mixer.setPan` does. Beyond `max_distance` it is silent and its voice plays on, so a
/// loop keeps its place. A positional source with no transform, or with no listener and no live camera of its
/// kind, plays as one that is not positional.
pub const AudioSource = struct {
    pub const scene_group = "Audio";
    /// A `.wav`, `.mp3` or `.ogg` file below the asset root.
    asset: []const u8 = "",
    /// Volume in dB. 0 plays the file at its own level and negative values are quieter. The Inspector
    /// allows -80 to 12.
    volume_db: f32 = 0,
    /// Speed of the sound: 1 plays the file as it is, 2 is an octave up and twice as fast. The Inspector allows
    /// 0.01 to 16.
    pitch: f32 = 1,
    /// Balance: -1 is all left, 0 centre, 1 all right. See `Mixer.setPan`.
    pan: f32 = 0,
    /// Play again from the start when the file ends. A looping source keeps `playing` true.
    loop: bool = false,
    /// Start playing on the first tick. False waits for the game to set `playing`.
    play_on_start: bool = true,
    bus: Bus = .sfx,
    /// Heard from where the entity is, by the `AudioListener`. See above.
    positional: bool = false,
    /// A positional source this near the listener, or nearer, plays at its full level: metres in 3D, pixels in 2D.
    /// Null takes `distances_3d.min` or `distances_2d.min`.
    min_distance: ?f32 = null,
    /// A positional source this far from the listener, or farther, is silent: metres in 3D, pixels in 2D. Null
    /// takes `distances_3d.max` or `distances_2d.max`.
    max_distance: ?f32 = null,
    /// How the level falls between `min_distance` and `max_distance`.
    rolloff: Rolloff = .inverse,
    /// The effects the sound goes through before its bus, in order. Their state is the source's own: it is made
    /// on the first tick and when an effect is added, and freed with the component.
    mixer: Chain = .{},
    /// The control: see above. Not saved.
    playing: bool = false,
    started: bool = false,
    voice: Handle = .none,
    applied_db: f32 = 0,
    applied_pitch: f32 = 1,
    applied_pan: f32 = 0,
    output: ?*Mixer = null,
    chain: ?*ChainState = null,
    owned: [max_effects]?OwnedParams = @splat(null),

    pub const scene_skip = .{ "playing", "started", "voice", "applied_db", "applied_pitch", "applied_pan", "output", "chain", "owned" };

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
        .asset = .{ .asset = .sound, .ext = .{ ".wav", ".mp3", ".ogg" } },
        .volume_db = .{ .min = -80, .max = 12, .step = 0.5 },
        .pitch = .{ .min = 0.01, .max = 16, .step = 0.01 },
        .pan = .{ .min = -1, .max = 1, .step = 0.05 },
        .min_distance = .{ .min = 0, .step = 0.1 },
        .max_distance = .{ .min = 0, .step = 0.5 },
    };

    fn placed(self: *const AudioSource, o: struct { distance: f32, side: f32, defaults: Distances }) Heard {
        const near = @max(self.min_distance orelse o.defaults.min, 1e-4);
        const far = @max(self.max_distance orelse o.defaults.max, near);
        const level: f32 = if (o.distance <= near) 1 else if (o.distance >= far) 0 else switch (self.rolloff) {
            .linear => 1 - (o.distance - near) / (far - near),
            .inverse => (near / o.distance - near / far) / (1 - near / far),
        };
        return .{ .volume_db = self.volume_db + m.linearToDb(level), .pan = std.math.clamp(self.pan + o.side / @max(o.distance, near), -1, 1) };
    }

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

    fn startVoice(self: *AudioSource, o: Tick) ?Handle {
        if (self.asset.len == 0) return null;
        self.applied_db = o.heard.volume_db;
        self.applied_pitch = self.pitch;
        self.applied_pan = o.heard.pan;
        return o.mx.startFile(.{ .files = o.files, .asset = self.asset, .play = .{ .volume_db = o.heard.volume_db, .pitch = self.pitch, .pan = o.heard.pan, .loop = self.loop, .bus = self.bus }, .chain = self.chain }) catch null;
    }

    const Tick = struct { mx: *Mixer, files: *const fileio.AssetFiles, heard: Heard };

    fn tick(self: *AudioSource, o: Tick) void {
        const mx = o.mx;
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
            self.voice = self.startVoice(o) orelse blk: {
                self.playing = false;
                break :blk .none;
            };
        } else if (!self.playing and !self.voice.isNone()) {
            mx.stop(self.voice);
            self.voice = .none;
        } else if (!self.voice.isNone()) {
            if (o.heard.volume_db != self.applied_db) {
                self.applied_db = o.heard.volume_db;
                mx.setVolumeDb(self.voice, o.heard.volume_db);
            }
            if (self.pitch != self.applied_pitch) {
                self.applied_pitch = self.pitch;
                mx.setPitch(self.voice, self.pitch);
            }
            if (o.heard.pan != self.applied_pan) {
                self.applied_pan = o.heard.pan;
                mx.setPan(self.voice, o.heard.pan);
            }
        }
    }
};

fn sourceSystem(w: *ecs.World) void {
    const out = w.resource(Output).?;
    const files = &(Assets.of(w) orelse return).files;
    const ears: Ears = .find(w, out);
    var it = w.query(.{*AudioSource}).chunks();
    while (it.next()) |ch| {
        for (ch.entities(), ch.slice(AudioSource)) |e, *src| src.tick(.{ .mx = out.mixer, .files = files, .heard = ears.hear(.{ .w = w, .e = e, .src = src }) });
    }
}

/// The components a scene file can hold; `scene.builtin_components` registers them for every game.
pub const components = .{ AudioSource, AudioListener };
