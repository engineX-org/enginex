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
        audio.init(.{ .on = false });
        return .{ .saved = saved };
    }

    fn end(s: Silent) void {
        audio.init(.{ .on = false });
        fileio.asset_io = s.saved;
    }
};

test "audio: two callers that stream at once get two voices and stopping one leaves the other" {
    const s = Silent.begin();
    defer s.end();
    const data = audio.loadStream("music/a.mp3").?;
    const first = audio.stream(data, .{}).?;
    const second = audio.stream(data, .{ .bus = .ambience }).?;
    try std.testing.expect(first.slot != second.slot);
    try std.testing.expectEqual(@as(usize, 2), audio.activeStreams());
    audio.stop(first);
    try std.testing.expect(!audio.isPlaying(first));
    try std.testing.expect(audio.isPlaying(second));
    try std.testing.expectEqual(@as(usize, 1), audio.activeStreams());
}

test "audio: a stale handle does nothing, even after its voice is reused" {
    const s = Silent.begin();
    defer s.end();
    const snd = audio.loadWav("sfx/a.wav").?;
    const old = audio.play(snd, .{}).?;
    audio.stop(old);
    const reused = audio.play(snd, .{ .loop = true }).?;
    try std.testing.expectEqual(old.slot, reused.slot);
    audio.stop(old);
    audio.setVolumeDb(old, -40);
    audio.fadeOut(old, 0.1);
    audio.advance(1.0);
    try std.testing.expect(audio.isPlaying(reused));
    try std.testing.expect(!audio.isPlaying(old));
    try std.testing.expect(!audio.isPlaying(audio.Handle.none));
    try std.testing.expectEqual(@as(usize, 1), audio.activeVoices());
}

test "audio: a fade out ends the voice, a sound ends when it is over, a loop does not" {
    const s = Silent.begin();
    defer s.end();
    const snd = audio.loadWav("sfx/a.wav").?;
    const faded = audio.play(snd, .{ .loop = true }).?;
    const looped = audio.play(snd, .{ .loop = true }).?;
    const once = audio.play(snd, .{}).?;
    audio.fadeOut(faded, 0.5);
    audio.advance(0.25);
    try std.testing.expect(audio.isPlaying(faded));
    audio.advance(0.25);
    try std.testing.expect(!audio.isPlaying(faded));
    try std.testing.expect(!audio.isPlaying(once));
    try std.testing.expect(audio.isPlaying(looped));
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
    try std.testing.expectEqual(@as(usize, 0), audio.activeVoices());
    h.tick(1);
    try std.testing.expectEqual(@as(usize, 2), audio.activeVoices());
    try std.testing.expectEqual(@as(usize, 1), audio.activeStreams());

    const quiet = h.ctx.world.get(audio.AudioSource, find(&h, "quiet")).?;
    quiet.playing = true;
    h.tick(1);
    try std.testing.expectEqual(@as(usize, 3), audio.activeVoices());
    audio.advance(1.0);
    h.tick(1);
    try std.testing.expect(!quiet.playing);
    try std.testing.expectEqual(@as(usize, 2), audio.activeVoices());

    const looping = h.ctx.world.get(audio.AudioSource, find(&h, "loop")).?;
    looping.playing = false;
    h.tick(1);
    try std.testing.expectEqual(@as(usize, 1), audio.activeVoices());
    looping.playing = true;
    h.tick(1);
    try std.testing.expectEqual(@as(usize, 2), audio.activeVoices());

    h.ctx.world.destroy(find(&h, "loop"));
    try std.testing.expectEqual(@as(usize, 1), audio.activeVoices());
    h.ctx.world.remove(find(&h, "music"), audio.AudioSource);
    try std.testing.expectEqual(@as(usize, 0), audio.activeVoices());
}

test "audio: ctx.reloadScene stops the voices of the old world and the new world plays its own" {
    const s = Silent.begin();
    defer s.end();
    var h = try sceneGame();
    defer h.deinit();
    h.tick(1);
    try std.testing.expectEqual(@as(usize, 2), audio.activeVoices());
    h.ctx.reloadScene();
    h.tick(1);
    try std.testing.expectEqual(@as(usize, 0), audio.activeVoices());
    h.tick(1);
    try std.testing.expectEqual(@as(usize, 2), audio.activeVoices());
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
