//! Software mixer on sokol_audio: one-shot WAV effects, looping MP3 streams (dr_mp3),
//! three buses (Music, Ambience, SFX) and a reverb + compressor on SFX, mirroring the
//! Godot bus layout of the original.
const std = @import("std");
const sokol = @import("sokol");
const saudio = sokol.audio;
const c = @import("cdeps");
const m = @import("math.zig");
const fileio = @import("fileio.zig");
const alloc = fileio.alloc;

pub const RATE = 44100;

pub const Bus = enum(u2) { music, ambience, sfx };

pub const Sound = struct {
    pcm: []i16 = &.{},
    channels: u32 = 1,
    frames: usize = 0,
};

pub const StreamData = struct {
    bytes: []u8 = &.{},
};

const Voice = struct {
    snd: ?*const Sound = null,
    pos: f64 = 0,
    pitch: f64 = 1,
    gain: f32 = 1,
};

const StreamVoice = struct {
    data: ?*const StreamData = null,
    dec: c.drmp3 = undefined,
    playing: bool = false,
    bus: Bus = .music,
    volume_db: f32 = -80,
};

const MAX_VOICES = 12;
var voices: [MAX_VOICES]Voice = @splat(.{});
pub const MAX_STREAMS = 4;
var streams: [MAX_STREAMS]StreamVoice = @splat(.{});
var bus_db: [3]f32 = .{ 0, 0, 0 };
var lock = std.atomic.Value(bool).init(false);
var enabled = false;

fn acquire() void {
    while (lock.cmpxchgWeak(false, true, .acquire, .monotonic) != null) std.atomic.spinLoopHint();
}
fn release() void {
    lock.store(false, .release);
}

pub fn init(on: bool) void {
    enabled = on;
    reverb.setup();
    if (!on) return;
    saudio.setup(.{ .stream_cb = streamCb, .num_channels = 2, .sample_rate = RATE, .buffer_frames = 1024, .logger = .{ .func = sokol.log.func } });
}

pub fn shutdown() void {
    if (enabled) saudio.shutdown();
}

pub fn setBusDb(bus: Bus, db: f32) void {
    bus_db[@intFromEnum(bus)] = db;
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

/// Godot AudioStreamPlayer.play() on the first free SFX player; false when all 12 are busy.
pub fn play(snd: *const Sound, vol_db: f32, pitch: f32) bool {
    if (!enabled) return true;
    acquire();
    defer release();
    for (&voices) |*vc| {
        if (vc.snd == null) {
            vc.* = .{ .snd = snd, .pos = 0, .pitch = pitch, .gain = m.dbToLinear(vol_db) };
            return true;
        }
    }
    return false;
}

pub fn streamStart(slot: usize, data: *const StreamData, bus: Bus) void {
    if (!enabled) {
        streams[slot].playing = true;
        streams[slot].data = data;
        return;
    }
    acquire();
    defer release();
    const sv = &streams[slot];
    if (sv.data != null) c.drmp3_uninit(&sv.dec);
    sv.data = data;
    sv.bus = bus;
    if (c.drmp3_init_memory(&sv.dec, data.bytes.ptr, data.bytes.len, null) == 0) {
        sv.data = null;
        sv.playing = false;
        return;
    }
    sv.playing = true;
}

pub fn streamStop(slot: usize) void {
    acquire();
    defer release();
    streams[slot].playing = false;
}

pub fn streamPlaying(slot: usize) bool {
    return streams[slot].playing;
}

pub fn streamSetDb(slot: usize, db: f32) void {
    streams[slot].volume_db = db;
}

// ----------------------------------------------------------------------------- effects

/// Freeverb-style reverb (4 combs, 2 allpasses per side) with Godot's room/damping/wet/dry.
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

/// Feed-forward compressor, threshold -12 dB, ratio 3 (Godot AudioEffectCompressor defaults otherwise).
var comp_env: f32 = 0;
fn compress(l: *f32, r: *f32) void {
    const peak = @max(@abs(l.*), @abs(r.*));
    const attack: f32 = 1.0 - @exp(-1.0 / (0.02 * RATE));
    const rel: f32 = 1.0 - @exp(-1.0 / (0.25 * RATE));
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
    const g_sfx = m.dbToLinear(bus_db[@intFromEnum(Bus.sfx)]);
    var f: usize = 0;
    while (f < nf) : (f += 1) {
        var l: f32 = 0;
        var r: f32 = 0;
        for (&voices) |*vc| {
            const s = vc.snd orelse continue;
            const ip: usize = @intFromFloat(vc.pos);
            if (ip + 1 >= s.frames) {
                vc.snd = null;
                continue;
            }
            const t: f32 = @floatCast(vc.pos - @as(f64, @floatFromInt(ip)));
            if (s.channels == 1) {
                const a = @as(f32, @floatFromInt(s.pcm[ip])) / 32768.0;
                const b = @as(f32, @floatFromInt(s.pcm[ip + 1])) / 32768.0;
                const smp = (a + (b - a) * t) * vc.gain;
                l += smp;
                r += smp;
            } else {
                const a0 = @as(f32, @floatFromInt(s.pcm[ip * 2])) / 32768.0;
                const a1 = @as(f32, @floatFromInt(s.pcm[ip * 2 + 1])) / 32768.0;
                l += a0 * vc.gain;
                r += a1 * vc.gain;
            }
            vc.pos += vc.pitch;
        }
        l *= g_sfx;
        r *= g_sfx;
        l = reverb.process(0, l);
        r = reverb.process(1, r);
        compress(&l, &r);
        out[f * nc] = l;
        if (nc > 1) out[f * nc + 1] = r;
    }
    for (&streams) |*sv| {
        if (!sv.playing or sv.data == null) continue;
        const g = m.dbToLinear(sv.volume_db + bus_db[@intFromEnum(sv.bus)]);
        // Silent players keep decoding so they stay in time, as Godot keeps playing at -80 dB.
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
                if (c.drmp3_seek_to_pcm_frame(&sv.dec, 0) == 0) break;
            }
        }
    }
}
