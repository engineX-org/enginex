//! Audio mixer benchmark: mixes Courier's sounds and music with no audio device and prints the time.
//!
//!   zig build -Doptimize=ReleaseFast audio-bench
//!
//! Twelve looping sounds (ten on the SFX bus, whose chain is Courier's reverb and compressor) and two MP3 streams
//! run for `seconds` of audio in blocks of 1024 stereo frames, the size the audio device asks for. The `chains`
//! case runs the same voices again, each through its own chain: a custom low-pass effect on every sound, and a
//! reverb and a compressor of its own on the first four.
const e = @import("enginex");
const std = @import("std");

const audio = e.audio;
const stm = e.sokol.time;

const seconds = 120;
const block_frames = 1024;
const sounds = [_][]const u8{ "blip_0", "checkpoint_0", "clang_0", "cloth_0", "collapse_0", "death_0", "ember_0", "grapple_0", "heal_0", "hit_0", "hurt_0", "relic_0" };

const Tone = struct {
    cutoff_hz: f32 = 2000,
    low: [2]f32 = .{ 0, 0 },

    pub const scene_skip = .{"low"};

    pub fn process(t: *Tone, block: []f32, o: audio.ProcessOptions) void {
        const k = 1 - @exp(-2 * std.math.pi * t.cutoff_hz / @as(f32, @floatFromInt(o.sample_rate)));
        var f: usize = 0;
        while (f + o.channels <= block.len) : (f += o.channels) {
            for (0..@min(o.channels, 2)) |ch| {
                t.low[ch] += (block[f + ch] - t.low[ch]) * k;
                block[f + ch] = t.low[ch];
            }
        }
    }
};

fn run(o: struct { files: *const e.fileio.AssetFiles, name: []const u8, chains: bool }) !void {
    const mx = try audio.Mixer.create(.{ .gpa = e.fileio.alloc });
    defer mx.destroy();
    mx.open(.{ .on = true, .device = false });
    mx.setBusEffects(.sfx, &.{ .{ .reverb = .{} }, .{ .compressor = .{} } });
    const tone: Tone = .{};
    const own: []const audio.Effect = &.{ audio.Effect.of(Tone, &tone), .{ .reverb = .{} }, .{ .compressor = .{} } };
    for (sounds, 0..) |name, i| {
        var buf: [96]u8 = undefined;
        const snd = try audio.Sound.load(o.files, try std.mem.print(&buf, "audio/sfx/{s}.wav", .{name}));
        const effects: []const audio.Effect = if (!o.chains) &.{} else if (i < 4) own else own[0..1];
        _ = mx.play(snd, .{ .loop = true, .volume_db = -12, .bus = if (i < 10) .sfx else .ambience, .effects = effects }) orelse return error.NoVoice;
    }
    for ([_][]const u8{ "audio/music/title.mp3", "audio/music/amb_mine.mp3" }) |rel| {
        _ = mx.stream(try audio.StreamData.load(o.files, rel), .{ .volume_db = -6 }) orelse return error.NoVoice;
    }
    var out: [block_frames * 2]f32 = undefined;
    const blocks = seconds * audio.default_sample_rate / block_frames;
    for (0..audio.default_sample_rate / block_frames) |_| mx.mix(&out, 2);
    const t0 = stm.now();
    var peak: f32 = 0;
    for (0..blocks) |_| {
        mx.mix(&out, 2);
        for (out) |s| peak = @max(peak, @abs(s));
    }
    const ms = stm.ms(stm.since(t0));
    e.log.out("audio-bench: {s}{d} voices, {d} s of audio in {d:.3} ms, {d:.1} ns per frame, peak {d:.6}\n", .{ o.name, mx.activeVoices(), seconds, ms, ms * 1e6 / @as(f64, @floatFromInt(blocks * block_frames)), peak });
}

pub fn main() !void {
    e.clock.ensure();
    var files: e.fileio.AssetFiles = .{};
    files.setRoot("examples/courier/assets");
    try run(.{ .files = &files, .name = "", .chains = false });
    try run(.{ .files = &files, .name = "chains: ", .chains = true });
}
