const app = @import("app.zig");
const audio = @import("audio.zig");
const ecs = @import("ecs/ecs.zig");
const fileio = @import("fileio.zig");
const scene = @import("scene/scene.zig");
const std = @import("std");

const alloc = std.testing.allocator;

fn wavBytes(comptime frames: usize) [44 + frames * 2]u8 {
    var b: [44 + frames * 2]u8 = @splat(0);
    @memcpy(b[0..4], "RIFF");
    std.mem.writeInt(u32, b[4..8], 36 + frames * 2, .little);
    @memcpy(b[8..16], "WAVEfmt ");
    std.mem.writeInt(u32, b[16..20], 16, .little);
    std.mem.writeInt(u16, b[20..22], 1, .little);
    std.mem.writeInt(u16, b[22..24], 1, .little);
    std.mem.writeInt(u32, b[24..28], audio.rate, .little);
    std.mem.writeInt(u32, b[28..32], audio.rate * 2, .little);
    std.mem.writeInt(u16, b[32..34], 2, .little);
    std.mem.writeInt(u16, b[34..36], 16, .little);
    @memcpy(b[36..40], "data");
    std.mem.writeInt(u32, b[40..44], frames * 2, .little);
    return b;
}

const short_wav = wavBytes(4410);
const stream_bytes = "not decoded: the mixer has no device in these tests";

fn readFake(_: ?*anyopaque, rel: []const u8) ?[]u8 {
    const bytes: []const u8 = if (std.mem.endsWith(u8, rel, ".wav")) &short_wav else if (std.mem.endsWith(u8, rel, ".mp3")) stream_bytes else return null;
    return fileio.alloc.dupe(u8, bytes) catch null;
}

fn sizeFake(_: ?*anyopaque, _: []const u8) ?u64 {
    return null;
}

const Silent = struct {
    saved: fileio.AssetIo,

    fn begin() Silent {
        const saved = fileio.asset_io;
        fileio.asset_io = .{ .read = readFake, .size = sizeFake };
        return .{ .saved = saved };
    }

    fn end(s: Silent) void {
        fileio.asset_io = s.saved;
    }
};

test "audio: two callers that stream at once get two voices and stopping one leaves the other" {
    const s = Silent.begin();
    defer s.end();
    const mx = try audio.Mixer.create(.{ .gpa = alloc });
    defer mx.destroy();
    const data = audio.loadStream("music/a.mp3").?;
    const first = mx.stream(data, .{}).?;
    const second = mx.stream(data, .{ .bus = .ambience }).?;
    try std.testing.expect(first.slot != second.slot);
    try std.testing.expectEqual(@as(usize, 2), mx.activeStreams());
    mx.stop(first);
    try std.testing.expect(!mx.isPlaying(first));
    try std.testing.expect(mx.isPlaying(second));
    try std.testing.expectEqual(@as(usize, 1), mx.activeStreams());
}

test "audio: a stale handle does nothing, even after its voice is reused" {
    const s = Silent.begin();
    defer s.end();
    const mx = try audio.Mixer.create(.{ .gpa = alloc });
    defer mx.destroy();
    const snd = audio.loadWav("sfx/a.wav").?;
    const old = mx.play(snd, .{}).?;
    mx.stop(old);
    const reused = mx.play(snd, .{ .loop = true }).?;
    try std.testing.expectEqual(old.slot, reused.slot);
    mx.stop(old);
    mx.setVolumeDb(old, -40);
    mx.fadeOut(old, 0.1);
    mx.advance(1.0);
    try std.testing.expect(mx.isPlaying(reused));
    try std.testing.expect(!mx.isPlaying(old));
    try std.testing.expect(!mx.isPlaying(audio.Handle.none));
    try std.testing.expectEqual(@as(usize, 1), mx.activeVoices());
}

test "audio: a fade out ends the voice, a sound ends when it is over, a loop does not" {
    const s = Silent.begin();
    defer s.end();
    const mx = try audio.Mixer.create(.{ .gpa = alloc });
    defer mx.destroy();
    const snd = audio.loadWav("sfx/a.wav").?;
    const faded = mx.play(snd, .{ .loop = true }).?;
    const looped = mx.play(snd, .{ .loop = true }).?;
    const once = mx.play(snd, .{}).?;
    mx.fadeOut(faded, 0.5);
    mx.advance(0.25);
    try std.testing.expect(mx.isPlaying(faded));
    mx.advance(0.25);
    try std.testing.expect(!mx.isPlaying(faded));
    try std.testing.expect(!mx.isPlaying(once));
    try std.testing.expect(mx.isPlaying(looped));
}

test "audio: two mixers keep their own voices, and a mixer with no device mixes what the caller pulls" {
    const s = Silent.begin();
    defer s.end();
    const a = try audio.Mixer.create(.{ .gpa = alloc });
    defer a.destroy();
    const b = try audio.Mixer.create(.{ .gpa = alloc });
    defer b.destroy();
    a.open(.{ .on = true, .device = false });
    const snd = audio.loadWav("sfx/a.wav").?;
    const h = a.play(snd, .{}).?;
    try std.testing.expectEqual(@as(usize, 1), a.activeVoices());
    try std.testing.expectEqual(@as(usize, 0), b.activeVoices());
    try std.testing.expect(!b.isPlaying(h));
    var out: [4410 * 2]f32 = undefined;
    a.mix(&out, 2);
    try std.testing.expect(!a.isPlaying(h));
    for (out) |x| try std.testing.expectEqual(@as(f32, 0), x);
}

const Game = struct {};

const scene_text: [:0]const u8 =
    \\.{ .version = 1, .entities = .{
    \\    .{ .id = 1, .name = "loop", .components = .{ .AudioSource = .{ .asset = "sfx/a.wav", .loop = true } } },
    \\    .{ .id = 2, .name = "music", .components = .{ .AudioSource = .{ .asset = "music/a.mp3", .bus = .music } } },
    \\    .{ .id = 3, .name = "quiet", .components = .{ .AudioSource = .{ .asset = "sfx/a.wav", .play_on_start = false } } },
    \\} }
;

fn sceneGame() !app.Harness(Game) {
    return app.Harness(Game).init(alloc, .{
        .name = "audio-test",
        .assets = false,
        .audio = false,
        .scene = "main.scene",
        .files = &.{.{ .path = "main.scene", .bytes = scene_text }},
    });
}

fn find(h: *app.Harness(Game), name: []const u8) ecs.Entity {
    var it = h.ctx.world.query(.{scene.Name}).chunks();
    while (it.next()) |ch| {
        for (ch.entities(), ch.slice(scene.Name)) |ent, n| if (std.mem.eql(u8, n.str, name)) return ent;
    }
    unreachable;
}

test "audio: a scene with AudioSource plays it, the game controls it, and removing the entity stops it" {
    const s = Silent.begin();
    defer s.end();
    var h = try sceneGame();
    defer h.deinit();
    try std.testing.expectEqual(@as(usize, 0), h.ctx.audio.activeVoices());
    h.tick(1);
    try std.testing.expectEqual(@as(usize, 2), h.ctx.audio.activeVoices());
    try std.testing.expectEqual(@as(usize, 1), h.ctx.audio.activeStreams());

    const quiet = h.ctx.world.get(audio.AudioSource, find(&h, "quiet")).?;
    quiet.playing = true;
    h.tick(1);
    try std.testing.expectEqual(@as(usize, 3), h.ctx.audio.activeVoices());
    h.ctx.audio.advance(1.0);
    h.tick(1);
    try std.testing.expect(!quiet.playing);
    try std.testing.expectEqual(@as(usize, 2), h.ctx.audio.activeVoices());

    const looping = h.ctx.world.get(audio.AudioSource, find(&h, "loop")).?;
    looping.playing = false;
    h.tick(1);
    try std.testing.expectEqual(@as(usize, 1), h.ctx.audio.activeVoices());
    looping.playing = true;
    h.tick(1);
    try std.testing.expectEqual(@as(usize, 2), h.ctx.audio.activeVoices());

    h.ctx.world.destroy(find(&h, "loop"));
    try std.testing.expectEqual(@as(usize, 1), h.ctx.audio.activeVoices());
    h.ctx.world.remove(find(&h, "music"), audio.AudioSource);
    try std.testing.expectEqual(@as(usize, 0), h.ctx.audio.activeVoices());
}

test "audio: ctx.reloadScene stops the voices of the old world and the new world plays its own" {
    const s = Silent.begin();
    defer s.end();
    var h = try sceneGame();
    defer h.deinit();
    h.tick(1);
    try std.testing.expectEqual(@as(usize, 2), h.ctx.audio.activeVoices());
    h.ctx.reloadScene();
    h.tick(1);
    try std.testing.expectEqual(@as(usize, 0), h.ctx.audio.activeVoices());
    h.tick(1);
    try std.testing.expectEqual(@as(usize, 2), h.ctx.audio.activeVoices());
}

test "audio: AudioSource is saved with the scene and the voice state is not" {
    const s = Silent.begin();
    defer s.end();
    var h = try sceneGame();
    defer h.deinit();
    h.tick(1);
    const text = try h.saveScene(alloc);
    defer alloc.free(text);
    try std.testing.expect(std.mem.find(u8, text, ".AudioSource = .{ .asset = \"sfx/a.wav\", .loop = true }") != null);
    try std.testing.expect(std.mem.find(u8, text, "playing") == null);
    try std.testing.expect(std.mem.find(u8, text, ".play_on_start = false") != null);
}
