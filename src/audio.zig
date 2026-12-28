//! Software mixer on sokol_audio: WAV effects, MP3 streams (dr_mp3), three buses (Music, Ambience,
//! SFX) and a reverb + compressor on SFX.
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
pub const max_streams = 8;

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

/// Freeverb-style reverb (4 combs, 2 allpasses per side) with room, damping, wet and dry settings.
pub const Reverb = struct {
    const comb_len = [4]usize{ 1116, 1188, 1277, 1356 };
    const ap_len = [2]usize{ 556, 441 };
    block: []f32,
    comb: [2][4][]f32,
    comb_i: [2][4]usize = @splat(@splat(0)),
    comb_lp: [2][4]f32 = @splat(@splat(0)),
    ap: [2][2][]f32,
    ap_i: [2][2]usize = @splat(@splat(0)),
    room: f32 = 0.55,
    damping: f32 = 0.6,
    wet: f32 = 0.08,
    dry: f32 = 1.0,

    fn init(gpa: std.mem.Allocator) !Reverb {
        var total: usize = 0;
        for (0..2) |ch| {
            for (comb_len) |n| total += n + ch * 23;
            for (ap_len) |n| total += n + ch * 23;
        }
        const block = try gpa.alloc(f32, total);
        @memset(block, 0);
        var r: Reverb = .{ .block = block, .comb = @splat(@splat(&.{})), .ap = @splat(@splat(&.{})) };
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

    fn deinit(r: *Reverb, gpa: std.mem.Allocator) void {
        gpa.free(r.block);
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

/// The mixer of one run: its voices, streams, buses and effects. The runner owns it and a game reaches it as
/// `ctx.audio`. The audio device's thread mixes from it while the game thread starts and stops voices, so it
/// does not move after `create`, and `close` or `destroy` stops the device before the memory goes.
pub const Mixer = struct {
    gpa: std.mem.Allocator,
    voices: [max_voices]Voice = @splat(.{}),
    streams: [max_streams]StreamVoice = @splat(.{}),
    bus_db: [3]f32 = .{ 0, 0, 0 },
    // zlinter-disable-next-line no_literal_args - std.atomic.Value takes its bool positionally
    lock: std.atomic.Value(bool) = .init(false),
    enabled: bool = false,
    device: bool = false,
    reverb: Reverb,
    comp_env: f32 = 0,
    mix_tmp: [4096 * 2]f32 = undefined,
    sounds: std.StringHashMapUnmanaged(?*Sound) = .empty,
    stream_files: std.StringHashMapUnmanaged(?*StreamData) = .empty,

    pub fn create(o: struct { gpa: std.mem.Allocator }) !*Mixer {
        const mx = try o.gpa.create(Mixer);
        errdefer o.gpa.destroy(mx);
        mx.* = .{ .gpa = o.gpa, .reverb = try Reverb.init(o.gpa) };
        return mx;
    }

    /// Stops the audio device, then frees the mixer and the sounds its `AudioSource` components loaded.
    pub fn destroy(mx: *Mixer) void {
        mx.close();
        for (&mx.streams) |*sv| {
            if (mx.enabled and sv.data != null) c.drmp3_uninit(&sv.dec);
        }
        var sounds = mx.sounds.iterator();
        while (sounds.next()) |entry| {
            mx.gpa.free(entry.key_ptr.*);
            const snd = entry.value_ptr.* orelse continue;
            alloc.free(snd.pcm);
            alloc.destroy(snd);
        }
        mx.sounds.deinit(mx.gpa);
        var files = mx.stream_files.iterator();
        while (files.next()) |entry| {
            mx.gpa.free(entry.key_ptr.*);
            const data = entry.value_ptr.* orelse continue;
            data.destroy();
        }
        mx.stream_files.deinit(mx.gpa);
        mx.reverb.deinit(mx.gpa);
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
        mx.acquire();
        for (&mx.streams) |*sv| {
            if (mx.enabled and sv.data != null) c.drmp3_uninit(&sv.dec);
            sv.active = false;
            sv.data = null;
            sv.generation +%= 1;
        }
        for (&mx.voices) |*vc| {
            vc.snd = null;
            vc.generation +%= 1;
        }
        mx.release();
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

    pub fn setBusDb(mx: *Mixer, bus: Bus, db: f32) void {
        mx.bus_db[@backingInt(bus)] = db;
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
        mx.acquire();
        defer mx.release();
        for (&mx.voices, 0..) |*vc, i| {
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
    pub fn stream(mx: *Mixer, data: *const StreamData, o: StreamOptions) ?Handle {
        mx.acquire();
        defer mx.release();
        for (&mx.streams, 0..) |*sv, i| {
            if (sv.active) continue;
            if (mx.enabled) {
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
    pub fn stop(mx: *Mixer, h: Handle) void {
        mx.acquire();
        defer mx.release();
        if (mx.voiceAt(h)) |vc| vc.snd = null;
        if (mx.streamAt(h)) |sv| sv.active = false;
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
    /// The app loop calls it once per tick.
    pub fn advance(mx: *Mixer, dt: f32) void {
        mx.acquire();
        defer mx.release();
        for (&mx.voices) |*vc| {
            const s = vc.snd orelse continue;
            if (stepFade(&vc.fade, &vc.volume_db, dt)) vc.snd = null else vc.gain = m.dbToLinear(vc.volume_db);
            if (mx.enabled or vc.snd == null) continue;
            vc.pos += vc.pitch * rate * dt;
            if (@as(usize, @intFromFloat(vc.pos)) + 1 >= s.frames) {
                if (vc.loop and s.frames > 1) vc.pos = 0 else vc.snd = null;
            }
        }
        for (&mx.streams) |*sv| {
            if (!sv.active) continue;
            if (stepFade(&sv.fade, &sv.volume_db, dt)) sv.active = false;
        }
    }

    fn compress(mx: *Mixer, l: *f32, r: *f32) void {
        const peak = @max(@abs(l.*), @abs(r.*));
        const attack: f32 = 1.0 - @exp(-1.0 / (0.02 * rate));
        const rel: f32 = 1.0 - @exp(-1.0 / (0.25 * rate));
        mx.comp_env += (peak - mx.comp_env) * (if (peak > mx.comp_env) attack else rel);
        const thr = m.dbToLinear(-12);
        if (mx.comp_env > thr) {
            const over_db = m.linearToDb(mx.comp_env / thr);
            const g = m.dbToLinear(-over_db * (1.0 - 1.0 / 3.0));
            l.* *= g;
            r.* *= g;
        }
    }

    fn deviceCb(buffer: [*c]f32, num_frames: i32, num_channels: i32, user_data: ?*anyopaque) callconv(.c) void {
        const mx: *Mixer = @ptrCast(@alignCast(user_data));
        const nc: usize = @intCast(num_channels);
        mx.mix(buffer[0 .. @as(usize, @intCast(num_frames)) * nc], nc);
    }

    /// Mixes the next `out.len / nc` frames of every running voice into `out`, as the audio device asks for them.
    /// A mixer opened with `device = false` has no device, and the caller pulls the samples here.
    pub fn mix(mx: *Mixer, out: []f32, nc: usize) void {
        const nf = out.len / nc;
        @memset(out, 0);
        mx.acquire();
        defer mx.release();
        const g_sfx = m.dbToLinear(mx.bus_db[@backingInt(Bus.sfx)]);
        var bus_g: [3]f32 = undefined;
        for (&bus_g, mx.bus_db) |*g, db| g.* = m.dbToLinear(db);
        var f: usize = 0;
        while (f < nf) : (f += 1) {
            var l: f32 = 0;
            var r: f32 = 0;
            var dl: f32 = 0;
            var dr: f32 = 0;
            for (&mx.voices) |*vc| {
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
            l = mx.reverb.process(0, l);
            r = mx.reverb.process(1, r);
            mx.compress(&l, &r);
            out[f * nc] = l + dl;
            if (nc > 1) out[f * nc + 1] = r + dr;
        }
        for (&mx.streams) |*sv| {
            if (!sv.active or sv.data == null) continue;
            const g = m.dbToLinear(sv.volume_db + mx.bus_db[@backingInt(sv.bus)]);
            var done: usize = 0;
            const ch: usize = @max(sv.dec.channels, 1);
            while (done < nf) {
                const want = @min(nf - done, mx.mix_tmp.len / ch);
                const got: usize = @intCast(c.drmp3_read_pcm_frames_f32(&sv.dec, want, &mx.mix_tmp));
                for (0..got) |k| {
                    const sl = mx.mix_tmp[k * ch];
                    const sr = if (ch > 1) mx.mix_tmp[k * ch + 1] else sl;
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
    /// for the world it makes (`Options.scene` set); a game that makes its own world calls it. Calling it twice adds one system.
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
/// Changing `volume_db` while it plays takes effect on the next tick; `asset`, `loop` and `bus` apply when the voice
/// starts. Destroying the entity or removing the component stops the voice.
pub const AudioSource = struct {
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
    /// The control: see above. Not saved.
    playing: bool = false,
    started: bool = false,
    voice: Handle = .none,
    applied_db: f32 = 0,
    mixer: ?*Mixer = null,

    pub const scene_skip = .{ "playing", "started", "voice", "applied_db", "mixer" };
    pub const scene_hints = .{
        .asset = .{ .asset = .sound, .ext = .{ ".wav", ".mp3" } },
        .volume_db = .{ .min = -80, .max = 12, .step = 0.5 },
    };

    pub fn deinit(self: *AudioSource) void {
        if (self.mixer) |mx| mx.stop(self.voice);
        self.voice = .none;
    }

    fn startVoice(self: *AudioSource, mx: *Mixer, files: *const fileio.AssetFiles) ?Handle {
        if (self.asset.len == 0) return null;
        self.applied_db = self.volume_db;
        self.mixer = mx;
        if (std.mem.endsWith(u8, self.asset, ".mp3")) {
            const data = mx.cachedStream(files, self.asset) orelse return null;
            return mx.stream(data, .{ .volume_db = self.volume_db, .loop = self.loop, .bus = self.bus });
        }
        const snd = mx.cachedSound(files, self.asset) orelse return null;
        return mx.play(snd, .{ .volume_db = self.volume_db, .loop = self.loop, .bus = self.bus });
    }

    fn tick(self: *AudioSource, mx: *Mixer, files: *const fileio.AssetFiles) void {
        if (!self.started) {
            self.started = true;
            self.playing = self.play_on_start or self.playing;
        }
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
