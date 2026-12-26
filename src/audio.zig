//! Software mixer on sokol_audio: WAV effects, MP3 streams (dr_mp3), three buses (Music, Ambience,
//! SFX) and a reverb + compressor on SFX.
//!
//! `play` and `stream` return a `Handle`. Stopping, volume and fades take it; a handle whose voice
//! ended does nothing. Two callers that both stream get two voices.
//!
//!     const h = audio.stream(music, .{ .bus = .music, .volume_db = -6 }) orelse return;
//!     audio.fadeOut(h, 2.0);
//!
//! A scene starts a sound from an `AudioSource` component; `install` adds its system to a world.
const log = @import("log.zig");
const sokol = @import("sokol");
const std = @import("std");
const saudio = sokol.audio;
const c = @import("cdeps");
const ecs = @import("ecs/ecs.zig");
const fileio = @import("fileio.zig");
const m = @import("math.zig");
const alloc = fileio.alloc;

pub const rate = 44100;

pub const Bus = enum(u2) { music, ambience, sfx };

pub const Sound = struct {
    pcm: []i16 = &.{},
    channels: u32 = 1,
    frames: usize = 0,
};

pub const StreamData = struct {
    bytes: []u8 = &.{},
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

/// What `play` takes. The sound plays on `bus`; only `.sfx` goes through the reverb and the compressor.
pub const PlayOptions = struct {
    volume_db: f32 = 0,
    pitch: f32 = 1,
    loop: bool = false,
    bus: Bus = .sfx,
};

/// What `stream` takes. A stream that does not loop ends at the end of the file.
pub const StreamOptions = struct {
    volume_db: f32 = 0,
    loop: bool = true,
    bus: Bus = .music,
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
};

pub const max_voices = 12;
var voices: [max_voices]Voice = @splat(.{});
pub const max_streams = 8;
var streams: [max_streams]StreamVoice = @splat(.{});
var bus_db: [3]f32 = .{ 0, 0, 0 };
// zlinter-disable-next-line no_literal_args - std.atomic.Value takes its bool positionally
var lock = std.atomic.Value(bool).init(false);
var enabled = false;
var effects_ready = false;

fn acquire() void {
    // zlinter-disable-next-line no_literal_args - std.atomic.Value takes its bool positionally
    while (lock.cmpxchgWeak(false, true, .acquire, .monotonic) != null) std.atomic.spinLoopHint();
}
fn release() void {
    // zlinter-disable-next-line no_literal_args - std.atomic.Value takes its bool positionally
    lock.store(false, .release);
}

/// Starts the mixer. `on` false keeps it silent: voices still start, end and report, with no audio device.
/// Every voice ends and every handle goes stale.
pub fn init(o: struct { on: bool }) void {
    acquire();
    for (&streams) |*sv| {
        if (enabled and sv.data != null) c.drmp3_uninit(&sv.dec);
        sv.active = false;
        sv.data = null;
        sv.generation +%= 1;
    }
    for (&voices) |*vc| {
        vc.snd = null;
        vc.generation +%= 1;
    }
    release();
    enabled = o.on;
    if (!effects_ready) {
        effects_ready = true;
        reverb.setup();
    }
    if (!o.on) return;
    saudio.setup(.{ .stream_cb = streamCb, .num_channels = 2, .sample_rate = rate, .buffer_frames = 1024, .logger = .{ .func = sokol.log.func } });
}

pub fn shutdown() void {
    if (enabled) saudio.shutdown();
}

pub fn setBusDb(bus: Bus, db: f32) void {
    bus_db[@backingInt(bus)] = db;
}

// ----------------------------------------------------------------------------- loading

pub fn loadWav(rel: []const u8) ?*Sound {
    const data = fileio.readAsset(rel) orelse return null;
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

pub fn loadStream(rel: []const u8) ?*StreamData {
    const data = fileio.readAsset(rel) orelse return null;
    const s = alloc.create(StreamData) catch return null;
    s.* = .{ .bytes = data };
    return s;
}

// ----------------------------------------------------------------------------- control

fn voiceAt(h: Handle) ?*Voice {
    if (h.isNone() or h.slot >= max_voices) return null;
    const vc = &voices[h.slot];
    if (vc.snd == null or vc.generation != h.generation) return null;
    return vc;
}

fn streamAt(h: Handle) ?*StreamVoice {
    if (h.isNone() or h.slot < max_voices or h.slot >= max_voices + max_streams) return null;
    const sv = &streams[h.slot - max_voices];
    if (!sv.active or sv.generation != h.generation) return null;
    return sv;
}

/// Plays `snd` on the first free voice. Null when all `max_voices` are busy.
pub fn play(snd: *const Sound, o: PlayOptions) ?Handle {
    acquire();
    defer release();
    for (&voices, 0..) |*vc, i| {
        if (vc.snd == null) {
            vc.* = .{ .snd = snd, .pitch = o.pitch, .gain = m.dbToLinear(o.volume_db), .volume_db = o.volume_db, .loop = o.loop, .bus = o.bus, .generation = vc.generation +% 1 };
            if (vc.generation == 0) vc.generation = 1;
            return .{ .slot = @intCast(i), .generation = vc.generation };
        }
    }
    return null;
}

/// Starts `data` on a free stream voice. Two streams get two voices. Null when all `max_streams` are busy or the
/// file does not decode.
pub fn stream(data: *const StreamData, o: StreamOptions) ?Handle {
    acquire();
    defer release();
    for (&streams, 0..) |*sv, i| {
        if (sv.active) continue;
        if (enabled) {
            if (sv.data != null) c.drmp3_uninit(&sv.dec);
            sv.data = null;
            if (c.drmp3_init_memory(&sv.dec, data.bytes.ptr, data.bytes.len, null) == 0) return null;
        }
        sv.data = data;
        sv.active = true;
        sv.loop = o.loop;
        sv.bus = o.bus;
        sv.volume_db = o.volume_db;
        sv.fade = .{};
        sv.generation +%= 1;
        if (sv.generation == 0) sv.generation = 1;
        return .{ .slot = @intCast(max_voices + i), .generation = sv.generation };
    }
    return null;
}

/// Ends the voice. Does nothing for a handle whose voice already ended.
pub fn stop(h: Handle) void {
    acquire();
    defer release();
    if (voiceAt(h)) |vc| vc.snd = null;
    if (streamAt(h)) |sv| sv.active = false;
}

/// True while the voice the handle names is still running.
pub fn isPlaying(h: Handle) bool {
    acquire();
    defer release();
    return voiceAt(h) != null or streamAt(h) != null;
}

/// Sets the voice's own volume at once and ends a fade that was running.
pub fn setVolumeDb(h: Handle, db: f32) void {
    acquire();
    defer release();
    if (voiceAt(h)) |vc| {
        vc.volume_db = db;
        vc.gain = m.dbToLinear(db);
        vc.fade = .{};
    }
    if (streamAt(h)) |sv| {
        sv.volume_db = db;
        sv.fade = .{};
    }
}

/// Moves the voice's volume to `db` over `seconds` of `advance`.
pub fn fadeTo(h: Handle, db: f32, seconds: f32) void {
    startFade(.{ .h = h, .db = db, .seconds = seconds, .stop_when_done = false });
}

/// Fades the voice to silence over `seconds`, then ends it.
pub fn fadeOut(h: Handle, seconds: f32) void {
    startFade(.{ .h = h, .db = -80, .seconds = seconds, .stop_when_done = true });
}

fn startFade(o: struct { h: Handle, db: f32, seconds: f32, stop_when_done: bool }) void {
    acquire();
    defer release();
    if (voiceAt(o.h)) |vc| vc.fade = .{ .from = vc.volume_db, .to = o.db, .dur = @max(o.seconds, 0.0001), .stop = o.stop_when_done };
    if (streamAt(o.h)) |sv| sv.fade = .{ .from = sv.volume_db, .to = o.db, .dur = @max(o.seconds, 0.0001), .stop = o.stop_when_done };
}

/// How many sounds and streams are running.
pub fn activeVoices() usize {
    acquire();
    defer release();
    var n: usize = 0;
    for (&voices) |*vc| n += @intFromBool(vc.snd != null);
    for (&streams) |*sv| n += @intFromBool(sv.active);
    return n;
}

pub fn activeStreams() usize {
    acquire();
    defer release();
    var n: usize = 0;
    for (&streams) |*sv| n += @intFromBool(sv.active);
    return n;
}

/// Moves the fades by `dt` seconds. Without an audio device it also plays the sounds forward, so they end.
/// The app loop calls it once per tick.
pub fn advance(dt: f32) void {
    acquire();
    defer release();
    for (&voices) |*vc| {
        const s = vc.snd orelse continue;
        if (stepFade(&vc.fade, &vc.volume_db, dt)) vc.snd = null else vc.gain = m.dbToLinear(vc.volume_db);
        if (enabled or vc.snd == null) continue;
        vc.pos += vc.pitch * rate * dt;
        if (@as(usize, @intFromFloat(vc.pos)) + 1 >= s.frames) {
            if (vc.loop and s.frames > 1) vc.pos = 0 else vc.snd = null;
        }
    }
    for (&streams) |*sv| {
        if (!sv.active) continue;
        if (stepFade(&sv.fade, &sv.volume_db, dt)) sv.active = false;
    }
}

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

// ----------------------------------------------------------------------------- effects

/// Freeverb-style reverb (4 combs, 2 allpasses per side) with room, damping, wet and dry settings.
const Reverb = struct {
    const comb_len = [4]usize{ 1116, 1188, 1277, 1356 };
    const ap_len = [2]usize{ 556, 441 };
    comb: [2][4][]f32 = undefined,
    comb_i: [2][4]usize = @splat(@splat(0)),
    comb_lp: [2][4]f32 = @splat(@splat(0)),
    ap: [2][2][]f32 = undefined,
    ap_i: [2][2]usize = @splat(@splat(0)),
    room: f32 = 0.55,
    damping: f32 = 0.6,
    wet: f32 = 0.08,
    dry: f32 = 1.0,

    fn setup(r: *Reverb) void {
        for (0..2) |ch| {
            for (0..4) |k| {
                r.comb[ch][k] = alloc.alloc(f32, comb_len[k] + ch * 23) catch @panic("oom");
                @memset(r.comb[ch][k], 0);
            }
            for (0..2) |k| {
                r.ap[ch][k] = alloc.alloc(f32, ap_len[k] + ch * 23) catch @panic("oom");
                @memset(r.ap[ch][k], 0);
            }
        }
    }

    fn process(r: *Reverb, ch: usize, x: f32) f32 {
        const fb = 0.7 + 0.28 * r.room;
        var out: f32 = 0;
        for (0..4) |k| {
            const buf = r.comb[ch][k];
            const i = r.comb_i[ch][k];
            const y = buf[i];
            r.comb_lp[ch][k] = y * (1 - r.damping) + r.comb_lp[ch][k] * r.damping;
            buf[i] = x * 0.015 + r.comb_lp[ch][k] * fb;
            r.comb_i[ch][k] = (i + 1) % buf.len;
            out += y;
        }
        for (0..2) |k| {
            const buf = r.ap[ch][k];
            const i = r.ap_i[ch][k];
            const b = buf[i];
            buf[i] = out + b * 0.5;
            out = b - out;
            r.ap_i[ch][k] = (i + 1) % buf.len;
        }
        return x * r.dry + out * r.wet * 3.0;
    }
};
pub var reverb: Reverb = .{};

/// Feed-forward compressor, threshold -12 dB, ratio 3 (attack 20 ms, release 250 ms).
var comp_env: f32 = 0;
fn compress(l: *f32, r: *f32) void {
    const peak = @max(@abs(l.*), @abs(r.*));
    const attack: f32 = 1.0 - @exp(-1.0 / (0.02 * rate));
    const rel: f32 = 1.0 - @exp(-1.0 / (0.25 * rate));
    comp_env += (peak - comp_env) * (if (peak > comp_env) attack else rel);
    const thr = m.dbToLinear(-12);
    if (comp_env > thr) {
        const over_db = m.linearToDb(comp_env / thr);
        const g = m.dbToLinear(-over_db * (1.0 - 1.0 / 3.0));
        l.* *= g;
        r.* *= g;
    }
}

// ----------------------------------------------------------------------------- mixing

var mix_tmp: [4096 * 2]f32 = undefined;

fn streamCb(buffer: [*c]f32, num_frames: i32, num_channels: i32) callconv(.c) void {
    const nf: usize = @intCast(num_frames);
    const nc: usize = @intCast(num_channels);
    const out = buffer[0 .. nf * nc];
    @memset(out, 0);
    acquire();
    defer release();
    const g_sfx = m.dbToLinear(bus_db[@backingInt(Bus.sfx)]);
    var bus_g: [3]f32 = undefined;
    for (&bus_g, bus_db) |*g, db| g.* = m.dbToLinear(db);
    var f: usize = 0;
    while (f < nf) : (f += 1) {
        var l: f32 = 0;
        var r: f32 = 0;
        var dl: f32 = 0;
        var dr: f32 = 0;
        for (&voices) |*vc| {
            const s = vc.snd orelse continue;
            if (@as(usize, @intFromFloat(vc.pos)) + 1 >= s.frames) {
                if (vc.loop and s.frames > 1) vc.pos = 0 else {
                    vc.snd = null;
                    continue;
                }
            }
            const ip: usize = @intFromFloat(vc.pos);
            const t: f32 = @floatCast(vc.pos - @as(f64, @floatFromInt(ip)));
            var sl: f32 = 0;
            var sr: f32 = 0;
            if (s.channels == 1) {
                const a = @as(f32, @floatFromInt(s.pcm[ip])) / 32768.0;
                const b = @as(f32, @floatFromInt(s.pcm[ip + 1])) / 32768.0;
                sl = (a + (b - a) * t) * vc.gain;
                sr = sl;
            } else {
                sl = @as(f32, @floatFromInt(s.pcm[ip * 2])) / 32768.0 * vc.gain;
                sr = @as(f32, @floatFromInt(s.pcm[ip * 2 + 1])) / 32768.0 * vc.gain;
            }
            if (vc.bus == .sfx) {
                l += sl;
                r += sr;
            } else {
                const g = bus_g[@backingInt(vc.bus)];
                dl += sl * g;
                dr += sr * g;
            }
            vc.pos += vc.pitch;
        }
        l *= g_sfx;
        r *= g_sfx;
        l = reverb.process(0, l);
        r = reverb.process(1, r);
        compress(&l, &r);
        out[f * nc] = l + dl;
        if (nc > 1) out[f * nc + 1] = r + dr;
    }
    for (&streams) |*sv| {
        if (!sv.active or sv.data == null) continue;
        const g = m.dbToLinear(sv.volume_db + bus_db[@backingInt(sv.bus)]);
        // Silent players keep decoding so they stay in time.
        var done: usize = 0;
        const ch: usize = @max(sv.dec.channels, 1);
        while (done < nf) {
            const want = @min(nf - done, mix_tmp.len / ch);
            const got: usize = @intCast(c.drmp3_read_pcm_frames_f32(&sv.dec, want, &mix_tmp));
            for (0..got) |k| {
                const sl = mix_tmp[k * ch];
                const sr = if (ch > 1) mix_tmp[k * ch + 1] else sl;
                out[(done + k) * nc] += sl * g;
                if (nc > 1) out[(done + k) * nc + 1] += sr * g;
            }
            done += got;
            if (got < want) {
                if (!sv.loop) {
                    sv.active = false;
                    break;
                }
                if (c.drmp3_seek_to_pcm_frame(&sv.dec, 0) == 0) break;
            }
        }
    }
}

const SourceCache = struct {
    sounds: std.StringHashMapUnmanaged(?*Sound) = .empty,
    streams: std.StringHashMapUnmanaged(?*StreamData) = .empty,
};
var source_cache: SourceCache = .{};

fn cachedSound(path: []const u8) ?*Sound {
    if (source_cache.sounds.get(path)) |hit| return hit;
    const found = loadWav(path);
    if (found == null) log.err("audio: cannot load the sound {s}\n", .{path});
    source_cache.sounds.put(alloc, alloc.dupe(u8, path) catch return found, found) catch @panic("oom");
    return found;
}

fn cachedStream(path: []const u8) ?*StreamData {
    if (source_cache.streams.get(path)) |hit| return hit;
    const found = loadStream(path);
    if (found == null) log.err("audio: cannot load the stream {s}\n", .{path});
    source_cache.streams.put(alloc, alloc.dupe(u8, path) catch return found, found) catch @panic("oom");
    return found;
}

/// A sound or a stream that a scene file starts. The file name decides which: `.mp3` streams, `.wav` plays as a
/// sound. It has no position: the sound is heard the same everywhere.
///
/// A game starts and stops it through `playing`: set it to true to play (a sound that ended plays again),
/// to false to stop. It starts as `play_on_start` (or true, when the game set it before the first tick), and goes false by itself when a sound that does not loop
/// ends. The system that applies it runs in the `.update` phase of a world that called `install`.
/// Changing `volume_db` while it plays takes effect on the next tick; `asset`, `loop` and `bus` apply when the voice
/// starts. Destroying the entity or removing the component stops the voice.
pub const AudioSource = struct {
    /// A `.wav` or `.mp3` file below the asset root.
    asset: []const u8 = "",
    volume_db: f32 = 0,
    loop: bool = false,
    play_on_start: bool = true,
    bus: Bus = .sfx,
    /// The control: see above. Not saved.
    playing: bool = false,
    started: bool = false,
    voice: Handle = .none,
    applied_db: f32 = 0,

    pub const scene_skip = .{ "playing", "started", "voice", "applied_db" };
    pub const scene_hints = .{
        .asset = .{ .asset = .sound, .ext = .{ ".wav", ".mp3" } },
        .volume_db = .{ .min = -80, .max = 12, .step = 0.5 },
    };

    pub fn deinit(self: *AudioSource) void {
        stop(self.voice);
        self.voice = .none;
    }

    fn startVoice(self: *AudioSource) ?Handle {
        if (self.asset.len == 0) return null;
        self.applied_db = self.volume_db;
        if (std.mem.endsWith(u8, self.asset, ".mp3")) {
            const data = cachedStream(self.asset) orelse return null;
            return stream(data, .{ .volume_db = self.volume_db, .loop = self.loop, .bus = self.bus });
        }
        const snd = cachedSound(self.asset) orelse return null;
        return play(snd, .{ .volume_db = self.volume_db, .loop = self.loop, .bus = self.bus });
    }

    fn tick(self: *AudioSource) void {
        if (!self.started) {
            self.started = true;
            self.playing = self.play_on_start or self.playing;
        }
        if (!self.voice.isNone() and !isPlaying(self.voice)) {
            self.voice = .none;
            self.playing = false;
        }
        if (self.playing and self.voice.isNone()) {
            self.voice = self.startVoice() orelse blk: {
                self.playing = false;
                break :blk .none;
            };
        } else if (!self.playing and !self.voice.isNone()) {
            stop(self.voice);
            self.voice = .none;
        } else if (!self.voice.isNone() and self.volume_db != self.applied_db) {
            self.applied_db = self.volume_db;
            setVolumeDb(self.voice, self.volume_db);
        }
    }
};

fn sourceSystem(w: *ecs.World) void {
    var it = w.query(.{*AudioSource}).chunks();
    while (it.next()) |ch| {
        for (ch.slice(AudioSource)) |*src| src.tick();
    }
}

/// Adds the system that plays `AudioSource` components (`.update`). The game runner does it for a game that
/// owns no world; a game that makes its own world calls it. Calling it twice adds one system.
pub fn install(w: *ecs.World) void {
    if (!w.firstInstall(@This())) return;
    w.addSystem(.update, sourceSystem);
}

const Installed = struct { marker: u8 = 0 };

/// The components a scene file can hold; `scene.builtin_components` registers them for every game.
pub const components = .{AudioSource};
