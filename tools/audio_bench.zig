//! Audio mixer benchmark: mixes Courier's sounds and music with no audio device and prints the time.
//!
//!   zig build -Doptimize=ReleaseFast audio-bench
//!
//! Twelve looping sounds (ten on the SFX bus, through the reverb and the compressor) and two MP3 streams
//! run for `seconds` of audio in blocks of 1024 stereo frames, the size the audio device asks for.
const e = @import("enginex");
const std = @import("std");

const audio = e.audio;
const stm = e.sokol.time;

const seconds = 120;
const block_frames = 1024;
const sounds = [_][]const u8{ "blip_0", "checkpoint_0", "clang_0", "cloth_0", "collapse_0", "death_0", "ember_0", "grapple_0", "heal_0", "hit_0", "hurt_0", "relic_0" };

pub fn main() !void {
    e.clock.ensure();
    var files: e.fileio.AssetFiles = .{};
    files.setRoot("examples/courier/assets");
    const mx = try audio.Mixer.create(.{ .gpa = e.fileio.alloc });
    defer mx.destroy();
    mx.open(.{ .on = true, .device = false });
    for (sounds, 0..) |name, i| {
        var buf: [96]u8 = undefined;
        const snd = audio.Sound.load(&files, try std.mem.print(&buf, "audio/sfx/{s}.wav", .{name})) orelse return error.MissingSound;
        _ = mx.play(snd, .{ .loop = true, .volume_db = -12, .bus = if (i < 10) .sfx else .ambience }) orelse return error.NoVoice;
    }
    for ([_][]const u8{ "audio/music/title.mp3", "audio/music/amb_mine.mp3" }) |rel| {
        _ = mx.stream(audio.StreamData.load(&files, rel) orelse return error.MissingStream, .{ .volume_db = -6 }) orelse return error.NoVoice;
    }
    var out: [block_frames * 2]f32 = undefined;
    const blocks = seconds * audio.rate / block_frames;
    for (0..audio.rate / block_frames) |_| mx.mix(&out, 2);
    const t0 = stm.now();
    var peak: f32 = 0;
    for (0..blocks) |_| {
        mx.mix(&out, 2);
        for (out) |s| peak = @max(peak, @abs(s));
    }
    const ms = stm.ms(stm.since(t0));
    e.log.out("audio-bench: {d} voices, {d} s of audio in {d:.3} ms, {d:.1} ns per frame, peak {d:.6}\n", .{ mx.activeVoices(), seconds, ms, ms * 1e6 / @as(f64, @floatFromInt(blocks * block_frames)), peak });
}
