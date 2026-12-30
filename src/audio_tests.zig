const app = @import("app.zig");
const audio = @import("audio.zig");
const camera2d = @import("camera2d/camera2d.zig");
const ecs = @import("ecs/ecs.zig");
const fileio = @import("fileio.zig");
const log = @import("log.zig");
const profile = @import("profile.zig");
const report = @import("report.zig");
const scene = @import("scene/scene.zig");
const std = @import("std");
const tr = @import("transform.zig");
const camera3d = if (profile.has3d) @import("camera3d.zig") else struct {};

const alloc = std.testing.allocator;

fn wavBytes(comptime frames: usize) [44 + frames * 2]u8 {
    var b: [44 + frames * 2]u8 = @splat(0);
    @memcpy(b[0..4], "RIFF");
    std.mem.writeInt(u32, b[4..8], 36 + frames * 2, .little);
    @memcpy(b[8..16], "WAVEfmt ");
    std.mem.writeInt(u32, b[16..20], 16, .little);
    std.mem.writeInt(u16, b[20..22], 1, .little);
    std.mem.writeInt(u16, b[22..24], 1, .little);
    std.mem.writeInt(u32, b[24..28], audio.default_sample_rate, .little);
    std.mem.writeInt(u32, b[28..32], audio.default_sample_rate * 2, .little);
    std.mem.writeInt(u16, b[32..34], 2, .little);
    std.mem.writeInt(u16, b[34..36], 16, .little);
    @memcpy(b[36..40], "data");
    std.mem.writeInt(u32, b[40..44], frames * 2, .little);
    return b;
}

const short_wav = wavBytes(4410);
const tone_mp3 = @embedFile("testdata/audio/tone_48000.mp3");

const padded_mp3_len = tone_mp3.len + audio.stream_threshold_bytes;

fn readFake(_: ?*anyopaque, rel: []const u8) ?[]u8 {
    if (std.mem.endsWith(u8, rel, ".mp3")) {
        const bytes = fileio.alloc.alloc(u8, padded_mp3_len) catch return null;
        @memcpy(bytes[0..tone_mp3.len], tone_mp3);
        @memset(bytes[tone_mp3.len..], 0);
        return bytes;
    }
    if (!std.mem.endsWith(u8, rel, ".wav")) return null;
    return fileio.alloc.dupe(u8, &short_wav) catch null;
}

fn sizeFake(_: ?*anyopaque, rel: []const u8) ?u64 {
    if (std.mem.endsWith(u8, rel, ".mp3")) return padded_mp3_len;
    return if (std.mem.endsWith(u8, rel, ".wav")) short_wav.len else null;
}

const mp3_handle: u8 = 1;
const wav_handle: u8 = 2;

fn openFake(_: ?*anyopaque, rel: []const u8) ?*anyopaque {
    if (std.mem.endsWith(u8, rel, ".mp3")) return @constCast(&mp3_handle);
    return if (std.mem.endsWith(u8, rel, ".wav")) @constCast(&wav_handle) else null;
}

fn readAtFake(_: ?*anyopaque, file: *anyopaque, offset: u64, out: []u8) usize {
    if (file == @as(*anyopaque, @constCast(&mp3_handle))) {
        const n = @min(out.len, if (offset < padded_mp3_len) padded_mp3_len - @as(usize, @intCast(offset)) else 0);
        for (out[0..n], 0..) |*b, i| b.* = if (offset + i < tone_mp3.len) tone_mp3[@intCast(offset + i)] else 0;
        return n;
    }
    return fileio.copyAt(&short_wav, offset, out);
}

const fake_files: fileio.AssetFiles = .{ .io = .{ .read = readFake, .size = sizeFake, .open = openFake, .readAt = readAtFake } };

test "audio: two callers that stream at once get two voices and stopping one leaves the other" {
    const mx = try audio.Mixer.create(.{ .gpa = alloc });
    defer mx.destroy();
    const data = try audio.StreamData.load(&fake_files, "music/a.mp3");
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
    const mx = try audio.Mixer.create(.{ .gpa = alloc });
    defer mx.destroy();
    const snd = try audio.Sound.load(&fake_files, "sfx/a.wav");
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
    const mx = try audio.Mixer.create(.{ .gpa = alloc });
    defer mx.destroy();
    const snd = try audio.Sound.load(&fake_files, "sfx/a.wav");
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
    const a = try audio.Mixer.create(.{ .gpa = alloc });
    defer a.destroy();
    const b = try audio.Mixer.create(.{ .gpa = alloc });
    defer b.destroy();
    a.open(.{ .on = true, .device = false });
    const snd = try audio.Sound.load(&fake_files, "sfx/a.wav");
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
        .asset_io = fake_files.io,
        .audio = false,
        .files = &.{ .{ .path = "project.zon", .bytes = ".{ .version = 1, .start_scene = \"main.scene\" }" }, .{ .path = "main.scene", .bytes = scene_text } },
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
    var h = try sceneGame();
    defer h.deinit();
    h.tick(1);
    const text = try h.saveScene(alloc);
    defer alloc.free(text);
    try std.testing.expect(std.mem.find(u8, text, ".AudioSource = .{ .asset = \"sfx/a.wav\", .loop = true }") != null);
    try std.testing.expect(std.mem.find(u8, text, "playing") == null);
    try std.testing.expect(std.mem.find(u8, text, ".play_on_start = false") != null);
}

fn toneBytes(comptime frames: usize) [44 + frames * 2]u8 {
    @setEvalBranchQuota(100_000);
    var b = wavBytes(frames);
    for (0..frames) |i| {
        const v: i16 = @intFromFloat(@sin(@as(f32, @floatFromInt(i)) * 0.05) * 12000);
        std.mem.writeInt(i16, b[44 + i * 2 ..][0..2], v, .little);
    }
    return b;
}

const tone_wav = toneBytes(2048);

fn loadTone() !*audio.Sound {
    const files: fileio.AssetFiles = .{ .io = tone_io };
    return audio.Sound.load(&files, "sfx/tone.wav");
}

fn freeSound(s: *audio.Sound) void {
    fileio.alloc.free(s.pcm);
    fileio.alloc.destroy(s);
}

const Gain = struct {
    gain: f32 = 1,
    blocks: u32 = 0,

    pub const scene_skip = .{"blocks"};

    pub fn process(g: *Gain, block: []f32, o: audio.ProcessOptions) void {
        std.debug.assert(o.channels == 2);
        for (block) |*x| x.* *= g.gain;
        g.blocks += 1;
    }
};

fn mixAll(mx: *audio.Mixer, out: []f32) void {
    @memset(out, 0);
    var at: usize = 0;
    while (at < out.len) : (at += 1024) mx.mix(out[at..@min(out.len, at + 1024)], 2);
}

test "audio: a one-shot takes its bus and its chain and rings out its reverb; the mixer allocates nothing while it mixes, and frees the chain on the game thread once the voice ends" {
    var counting = std.testing.FailingAllocator.init(alloc, .{});
    const mx = try audio.Mixer.create(.{ .gpa = counting.allocator() });
    defer mx.destroy();
    mx.open(.{ .on = true, .device = false });
    const snd = try loadTone();
    defer freeSound(snd);

    var plain: [4096 * 2]f32 = undefined;
    _ = mx.play(snd, .{ .bus = .ambience }).?;
    mixAll(mx, &plain);
    mx.advance(0);

    const made = counting.allocations;
    const live = counting.allocated_bytes - counting.freed_bytes;
    const h = mx.play(snd, .{ .bus = .ambience, .effects = &.{ audio.Effect.of(Gain, &.{ .gain = 0.5 }), .{ .reverb = .{ .wet = 0.5 } } } }).?;
    try std.testing.expect(counting.allocations > made);
    const before_mix = .{ counting.allocations, counting.deallocations };
    var wet: [4096 * 2]f32 = undefined;
    mixAll(mx, &wet);
    try std.testing.expect(mx.isPlaying(h));
    var tail: [1024 * 2]f32 = undefined;
    var blocks: usize = 0;
    while (mx.isPlaying(h) and blocks < 50 * audio.default_sample_rate / 1024) : (blocks += 1) mx.mix(&tail, 2);
    try std.testing.expect(!mx.isPlaying(h));
    try std.testing.expectEqual(before_mix, .{ counting.allocations, counting.deallocations });
    mx.advance(0);
    try std.testing.expect(counting.deallocations > before_mix[1]);
    try std.testing.expectEqual(live, counting.allocated_bytes - counting.freed_bytes);

    var differs = false;
    for (plain[0..4000], wet[0..4000]) |a, b| differs = differs or a != b;
    try std.testing.expect(differs);
    var rings = false;
    for (wet[2048 * 2 ..]) |x| rings = rings or x != 0;
    try std.testing.expect(rings);
}

test "audio: a custom effect runs once per block on its voice, and a bus chain runs on the sum of the bus" {
    const mx = try audio.Mixer.create(.{ .gpa = alloc });
    defer mx.destroy();
    mx.open(.{ .on = true, .device = false });
    const snd = try loadTone();
    defer freeSound(snd);

    var plain: [2048 * 2]f32 = undefined;
    _ = mx.play(snd, .{ .bus = .music }).?;
    mixAll(mx, &plain);
    mx.advance(0);

    var halved: [2048 * 2]f32 = undefined;
    _ = mx.play(snd, .{ .bus = .music, .effects = &.{audio.Effect.of(Gain, &.{ .gain = 0.5 })} }).?;
    mixAll(mx, &halved);
    mx.advance(0);
    for (plain, halved) |a, b| try std.testing.expectEqual(a * 0.5, b);

    var bus: [2048 * 2]f32 = undefined;
    mx.setBusEffects(.music, &.{ .none, audio.Effect.of(Gain, &.{ .gain = 0.25 }) });
    _ = mx.play(snd, .{ .bus = .music }).?;
    _ = mx.play(snd, .{ .bus = .sfx }).?;
    mixAll(mx, &bus);
    for (plain, bus) |a, b| try std.testing.expectEqual(a * 0.25 + a, b);
}

test "audio: changing the parameters of a bus chain allocates nothing; changing an effect's kind makes its state" {
    var counting = std.testing.FailingAllocator.init(alloc, .{});
    const mx = try audio.Mixer.create(.{ .gpa = counting.allocator() });
    defer mx.destroy();
    mx.setBusEffects(.sfx, &.{ .{ .reverb = .{} }, .{ .compressor = .{} } });
    const made = counting.allocations;
    for (0..10) |i| {
        const k: f32 = @floatFromInt(i);
        mx.setBusEffects(.sfx, &.{ .{ .reverb = .{ .wet = k * 0.01 } }, .{ .compressor = .{ .ratio = 2 + k } } });
    }
    try std.testing.expectEqual(made, counting.allocations);
    mx.setBusEffects(.sfx, &.{ .{ .compressor = .{} }, .{ .reverb = .{} } });
    try std.testing.expect(counting.allocations > made);
}

const chain_scene: [:0]const u8 =
    \\.{
    \\    .version = 1,
    \\    .entities = .{
    \\        .{
    \\            .id = 1,
    \\            .name = "drone",
    \\            .components = .{
    \\                .AudioSource = .{ .asset = "sfx/a.wav", .loop = true, .mixer = .{ .effects = .{ .{ .reverb = .{ .on = true, .room = 0.8, .damping = 0.6, .wet = 0.3, .dry = 1 } }, .{ .custom = .{ .on = true, .effect = .{ .Gain = .{ .gain = 0.5 } } } }, .none, .none } } },
    \\            },
    \\        },
    \\    },
    \\}
    \\
;

test "audio: an AudioSource chain with a custom effect loads from a scene, saves as it was written, and plays through its own state" {
    audio.registerEffect(Gain);
    var h = try app.Harness(Game).init(alloc, .{
        .name = "audio-test",
        .assets = false,
        .asset_io = fake_files.io,
        .audio = false,
        .files = &.{ .{ .path = "project.zon", .bytes = ".{ .version = 1, .start_scene = \"main.scene\" }" }, .{ .path = "main.scene", .bytes = chain_scene } },
    });
    defer h.deinit();
    h.tick(1);
    try std.testing.expectEqual(@as(usize, 1), h.ctx.audio.activeVoices());
    const src = h.ctx.world.get(audio.AudioSource, find(&h, "drone")).?;
    try std.testing.expectEqual(@as(f32, 0.3), src.mixer.effects[0].reverb.wet);
    const params: *const Gain = @ptrCast(@alignCast(src.mixer.effects[1].custom.effect.params.?));
    try std.testing.expectEqual(@as(f32, 0.5), params.gain);
    const text = try h.saveScene(alloc);
    defer alloc.free(text);
    try std.testing.expectEqualStrings(chain_scene, text);
}

test "audio: a scene that names an effect type nobody registered keeps the source unread and says how to register it" {
    const text: [:0]const u8 =
        \\.{ .version = 1, .entities = .{
        \\    .{ .id = 1, .name = "x", .components = .{ .AudioSource = .{ .mixer = .{ .effects = .{ .{ .custom = .{ .effect = .{ .Nobody = .{} } } }, .none, .none, .none } } } } },
        \\} }
    ;
    const reg = scene.Registry.init(scene.builtin_components);
    var world = try ecs.World.init(.{ .gpa = alloc, .threads = 0, .link = null });
    defer world.deinit();
    var prefabs = scene.Prefabs.init(.{ .gpa = alloc, .reg = &reg, .source = scene.Source.none });
    defer prefabs.deinit();
    var kept = try scene.loadBytes(&world, &prefabs, "x.scene", text, .{ .quiet = true });
    defer kept.deinit();
    try std.testing.expectEqual(@as(usize, 1), kept.problems.len);
    try std.testing.expect(std.mem.find(u8, kept.problems[0], "no effect type .Nobody") != null);
    try std.testing.expect(std.mem.find(u8, kept.problems[0], "audio.registerEffect") != null);
}

fn setGainFromStack(src: *audio.AudioSource, gain: f32) void {
    const params: Gain = .{ .gain = gain };
    src.setEffect(.{ .slot = 0, .effect = audio.Effect.of(Gain, &params) });
}

fn playGainFromStack(mx: *audio.Mixer, snd: *const audio.Sound, gain: f32) ?audio.Handle {
    const params: Gain = .{ .gain = gain };
    return mx.play(snd, .{ .bus = .music, .effects = &.{audio.Effect.of(Gain, &params)} });
}

fn clobberStack() u64 {
    var junk: [4096]u64 = undefined;
    for (&junk, 0..) |*x, i| x.* = 0xdead_beef ^ i;
    std.mem.doNotOptimizeAway(&junk);
    return junk[17];
}

test "audio: custom effect parameters set from a stack value that is gone are the chain's own: a source and a one-shot keep them" {
    const mx = try audio.Mixer.create(.{ .gpa = alloc });
    defer mx.destroy();
    mx.open(.{ .on = true, .device = false });
    const snd = try loadTone();
    defer freeSound(snd);

    var plain: [2048 * 2]f32 = undefined;
    _ = mx.play(snd, .{ .bus = .music }).?;
    mixAll(mx, &plain);
    mx.advance(0);

    _ = playGainFromStack(mx, snd, 0.5).?;
    _ = clobberStack();
    var halved: [2048 * 2]f32 = undefined;
    mixAll(mx, &halved);
    mx.advance(0);
    for (plain, halved) |a, b| try std.testing.expectEqual(a * 0.5, b);

    var src: audio.AudioSource = .{};
    defer src.deinit();
    setGainFromStack(&src, 0.25);
    _ = clobberStack();
    const own: *const Gain = @ptrCast(@alignCast(src.mixer.effects[0].custom.effect.params.?));
    try std.testing.expectEqual(@as(f32, 0.25), own.gain);
    setGainFromStack(&src, 0.75);
    _ = clobberStack();
    try std.testing.expectEqual(own, @as(*const Gain, @ptrCast(@alignCast(src.mixer.effects[0].custom.effect.params.?))));
    try std.testing.expectEqual(@as(f32, 0.75), own.gain);
}

const stack_scene: [:0]const u8 =
    \\.{ .version = 1, .entities = .{
    \\    .{ .id = 1, .name = "hum", .components = .{ .AudioSource = .{ .asset = "sfx/tone.wav", .loop = true, .bus = .music } } },
    \\} }
;

fn toneFiles(_: ?*anyopaque, rel: []const u8) ?[]u8 {
    if (!std.mem.endsWith(u8, rel, ".wav")) return null;
    return fileio.alloc.dupe(u8, &tone_wav) catch null;
}

fn toneSize(_: ?*anyopaque, rel: []const u8) ?u64 {
    return if (std.mem.endsWith(u8, rel, ".wav")) tone_wav.len else null;
}

fn toneOpen(_: ?*anyopaque, rel: []const u8) ?*anyopaque {
    return if (std.mem.endsWith(u8, rel, ".wav")) @constCast(&wav_handle) else null;
}

fn toneReadAt(_: ?*anyopaque, _: *anyopaque, offset: u64, out: []u8) usize {
    return fileio.copyAt(&tone_wav, offset, out);
}

const tone_io: fileio.AssetIo = .{ .read = toneFiles, .size = toneSize, .open = toneOpen, .readAt = toneReadAt };

test "audio: an AudioSource plays a custom effect a game set from a stack value that went out of scope" {
    var h = try app.Harness(Game).init(alloc, .{
        .name = "audio-test",
        .assets = false,
        .asset_io = tone_io,
        .audio = false,
        .files = &.{ .{ .path = "project.zon", .bytes = ".{ .version = 1, .start_scene = \"main.scene\" }" }, .{ .path = "main.scene", .bytes = stack_scene } },
    });
    defer h.deinit();
    const src = h.ctx.world.get(audio.AudioSource, find(&h, "hum")).?;
    setGainFromStack(src, 0.5);
    _ = clobberStack();
    h.ctx.audio.open(.{ .on = true, .device = false });
    h.tick(1);
    try std.testing.expectEqual(@as(usize, 1), h.ctx.audio.activeVoices());
    var out: [1024 * 2]f32 = undefined;
    h.ctx.audio.mix(&out, 2);
    const own: *const Gain = @ptrCast(@alignCast(src.mixer.effects[0].custom.effect.params.?));
    try std.testing.expectEqual(@as(f32, 0.5), own.gain);

    const plain_mx = try audio.Mixer.create(.{ .gpa = alloc });
    defer plain_mx.destroy();
    plain_mx.open(.{ .on = true, .device = false });
    const snd = try loadTone();
    defer freeSound(snd);
    _ = plain_mx.play(snd, .{ .bus = .music, .loop = true }).?;
    var plain: [1024 * 2]f32 = undefined;
    plain_mx.mix(&plain, 2);
    for (plain, out) |a, b| try std.testing.expectEqual(a * 0.5, b);
}

const Wave = struct {
    rate: u32,
    frames: usize,
    channels: u16 = 1,
    bits: u16 = 16,
    tag: u16 = 1,
    hz: f64 = 440,
    dc: ?f64 = null,
};

fn makeWav(w: Wave) ![]u8 {
    const width: usize = w.bits / 8;
    const data_len = w.frames * w.channels * width;
    const b = try alloc.alloc(u8, 44 + data_len);
    @memset(b[0..44], 0);
    @memcpy(b[0..4], "RIFF");
    std.mem.writeInt(u32, b[4..8], @intCast(36 + data_len), .little);
    @memcpy(b[8..16], "WAVEfmt ");
    std.mem.writeInt(u32, b[16..20], 16, .little);
    std.mem.writeInt(u16, b[20..22], w.tag, .little);
    std.mem.writeInt(u16, b[22..24], w.channels, .little);
    std.mem.writeInt(u32, b[24..28], w.rate, .little);
    std.mem.writeInt(u32, b[28..32], @intCast(w.rate * w.channels * width), .little);
    std.mem.writeInt(u16, b[32..34], @intCast(w.channels * width), .little);
    std.mem.writeInt(u16, b[34..36], w.bits, .little);
    @memcpy(b[36..40], "data");
    std.mem.writeInt(u32, b[40..44], @intCast(data_len), .little);
    for (0..w.frames) |i| {
        const t = @as(f64, @floatFromInt(i)) / @as(f64, @floatFromInt(w.rate));
        const left = w.dc orelse 0.5 * @sin(2 * std.math.pi * w.hz * t);
        for (0..w.channels) |ch| {
            const v = if (ch == 0) left else left * 0.5;
            const at = b[44 + (i * w.channels + ch) * width ..];
            switch (w.tag * 100 + w.bits) {
                108 => at[0] = @intFromFloat(@round(128 + v * 127)),
                116 => std.mem.writeInt(i16, at[0..2], @intFromFloat(@round(v * 32767)), .little),
                124 => std.mem.writeInt(i24, at[0..3], @intFromFloat(@round(v * 8388607)), .little),
                132 => std.mem.writeInt(i32, at[0..4], @intFromFloat(@round(v * 2147483647)), .little),
                332 => std.mem.writeInt(u32, at[0..4], @bitCast(@as(f32, @floatCast(v))), .little),
                364 => std.mem.writeInt(u64, at[0..8], @bitCast(v), .little),
                else => {},
            }
        }
    }
    return b;
}

const Files = struct {
    names: std.ArrayList([]const u8) = .empty,
    bytes: std.ArrayList([]u8) = .empty,
    whole_reads: u32 = 0,
    opens: u32 = 0,
    closes: u32 = 0,
    ranged_reads: u64 = 0,
    ranged_bytes: u64 = 0,
    largest_range: usize = 0,

    fn put(f: *Files, name: []const u8, bytes: []u8) !void {
        try f.names.append(alloc, name);
        try f.bytes.append(alloc, bytes);
    }

    fn putCopy(f: *Files, name: []const u8, bytes: []const u8) !void {
        try f.put(name, try alloc.dupe(u8, bytes));
    }

    fn deinit(f: *Files) void {
        for (f.bytes.items) |b| alloc.free(b);
        f.names.deinit(alloc);
        f.bytes.deinit(alloc);
    }

    fn find(f: *const Files, rel: []const u8) ?[]u8 {
        for (f.names.items, f.bytes.items) |n, b| if (std.mem.eql(u8, n, rel)) return b;
        return null;
    }

    fn read(ctx: ?*anyopaque, rel: []const u8) ?[]u8 {
        const f: *Files = @ptrCast(@alignCast(ctx));
        f.whole_reads += 1;
        return fileio.alloc.dupe(u8, f.find(rel) orelse return null) catch null;
    }

    fn size(ctx: ?*anyopaque, rel: []const u8) ?u64 {
        const f: *const Files = @ptrCast(@alignCast(ctx));
        return (f.find(rel) orelse return null).len;
    }

    fn open(ctx: ?*anyopaque, rel: []const u8) ?*anyopaque {
        const f: *Files = @ptrCast(@alignCast(ctx));
        for (f.names.items, f.bytes.items) |n, *b| if (std.mem.eql(u8, n, rel)) {
            f.opens += 1;
            return @ptrCast(b);
        };
        return null;
    }

    fn close(ctx: ?*anyopaque, _: *anyopaque) void {
        const f: *Files = @ptrCast(@alignCast(ctx));
        f.closes += 1;
    }

    fn readAt(ctx: ?*anyopaque, file: *anyopaque, offset: u64, out: []u8) usize {
        const f: *Files = @ptrCast(@alignCast(ctx));
        const bytes: *const []u8 = @ptrCast(@alignCast(file));
        const got = fileio.copyAt(bytes.*, offset, out);
        f.ranged_reads += 1;
        f.ranged_bytes += got;
        f.largest_range = @max(f.largest_range, out.len);
        return got;
    }

    fn assets(f: *Files) fileio.AssetFiles {
        return .{ .io = .{ .ctx = f, .read = read, .size = size, .open = open, .readAt = readAt, .close = close } };
    }
};

fn pullOneShot(mx: *audio.Mixer, h: audio.Handle, left: *std.ArrayList(f32)) !void {
    var block: [1024 * 2]f32 = undefined;
    while (mx.isPlaying(h) and left.items.len < 4 * mx.sample_rate) {
        mx.mix(&block, 2);
        for (0..1024) |k| try left.append(alloc, block[k * 2]);
    }
}

fn crossings(samples: []const f32) usize {
    var n: usize = 0;
    var side: f32 = 0;
    for (samples) |x| {
        if (@abs(x) < 0.1) continue;
        if (side != 0 and (x < 0) != (side < 0)) n += 1;
        side = x;
    }
    return n;
}

const tone_ogg_22k = @embedFile("testdata/audio/tone_22050.ogg");
const tone_ogg_48k = @embedFile("testdata/audio/tone_48000.ogg");
const tone_mp3_22k = @embedFile("testdata/audio/tone_22050.mp3");

test "audio: one second of a 440 Hz tone at 22.05 kHz and at 48 kHz, as WAV, OGG and MP3, lasts a second and sounds at 440 Hz in the mix" {
    var files: Files = .{};
    defer files.deinit();
    try files.put("wav_22050.wav", try makeWav(.{ .rate = 22050, .frames = 22050 }));
    try files.put("wav_48000.wav", try makeWav(.{ .rate = 48000, .frames = 48000 }));
    try files.putCopy("ogg_22050.ogg", tone_ogg_22k);
    try files.putCopy("ogg_48000.ogg", tone_ogg_48k);
    try files.putCopy("mp3_22050.mp3", tone_mp3_22k);
    try files.putCopy("mp3_48000.mp3", tone_mp3);
    const asset_files = files.assets();

    const mx = try audio.Mixer.create(.{ .gpa = alloc });
    defer mx.destroy();
    mx.open(.{ .on = true, .device = false });
    for (files.names.items) |name| {
        const snd = try audio.Sound.load(&asset_files, name);
        defer freeSound(snd);
        const want_rate: u32 = if (std.mem.find(u8, name, "22050") != null) 22050 else 48000;
        try std.testing.expectEqual(want_rate, snd.sample_rate);
        const slack: f64 = if (std.mem.endsWith(u8, name, ".mp3")) 0.12 else 0.06;
        const seconds = @as(f64, @floatFromInt(snd.frames)) / @as(f64, @floatFromInt(snd.sample_rate));
        try std.testing.expectApproxEqAbs(@as(f64, 1.0), seconds, slack);

        var left: std.ArrayList(f32) = .empty;
        defer left.deinit(alloc);
        try pullOneShot(mx, mx.play(snd, .{}).?, &left);
        const played = @as(f64, @floatFromInt(left.items.len)) / @as(f64, @floatFromInt(mx.sample_rate));
        try std.testing.expectApproxEqAbs(@as(f64, 1.0), played, slack + 0.03);
        const found = crossings(left.items);
        try std.testing.expectApproxEqAbs(@as(f64, 880), @as(f64, @floatFromInt(found)), 12);
    }
}

test "audio: a WAV of any supported bit depth decodes to the same tone, and a stereo one keeps its channels" {
    var files: Files = .{};
    defer files.deinit();
    const encodings = [_]Wave{
        .{ .rate = 22050, .frames = 2205, .bits = 16 },
        .{ .rate = 22050, .frames = 2205, .bits = 8 },
        .{ .rate = 22050, .frames = 2205, .bits = 24 },
        .{ .rate = 22050, .frames = 2205, .bits = 32 },
        .{ .rate = 22050, .frames = 2205, .bits = 32, .tag = 3 },
        .{ .rate = 22050, .frames = 2205, .bits = 64, .tag = 3 },
        .{ .rate = 22050, .frames = 2205, .bits = 16, .channels = 2 },
    };
    var names: [encodings.len][16]u8 = undefined;
    for (encodings, &names, 0..) |w, *name, i| {
        const n = try std.mem.print(name, "e{d}.wav", .{i});
        try files.put(n, try makeWav(w));
    }
    const asset_files = files.assets();
    const reference = try audio.Sound.load(&asset_files, "e0.wav");
    defer freeSound(reference);
    for (encodings, files.names.items) |w, name| {
        const snd = try audio.Sound.load(&asset_files, name);
        defer freeSound(snd);
        try std.testing.expectEqual(@as(usize, 2205), snd.frames);
        try std.testing.expectEqual(@as(u32, w.channels), snd.channels);
        const tolerance: i32 = if (w.bits == 8) 300 else 4;
        for (0..snd.frames) |i| {
            const got: i32 = snd.pcm[i * w.channels];
            const want: i32 = reference.pcm[i];
            try std.testing.expect(@abs(got - want) <= tolerance);
            if (w.channels == 2) try std.testing.expect(@abs(@as(i32, snd.pcm[i * 2 + 1]) - @divTrunc(want, 2)) <= tolerance);
        }
    }
}

test "audio: a file the mixer cannot read says why" {
    var files: Files = .{};
    defer files.deinit();
    try files.put("adpcm.wav", try makeWav(.{ .rate = 22050, .frames = 100, .tag = 2 }));
    try files.put("surround.wav", try makeWav(.{ .rate = 22050, .frames = 100, .channels = 6 }));
    try files.putCopy("garbage.ogg", "OggS not a vorbis stream at all");
    try files.putCopy("garbage.mp3", "this is not an mp3 file");
    try files.putCopy("song.flac", "fLaC");
    const asset_files = files.assets();
    const expected = [_]struct { name: []const u8, err: anyerror }{
        .{ .name = "adpcm.wav", .err = error.UnsupportedWavEncoding },
        .{ .name = "surround.wav", .err = error.UnsupportedChannels },
        .{ .name = "garbage.ogg", .err = error.Corrupt },
        .{ .name = "garbage.mp3", .err = error.Corrupt },
        .{ .name = "song.flac", .err = error.UnsupportedFormat },
        .{ .name = "missing.wav", .err = error.FileNotFound },
    };
    for (expected) |e| {
        try std.testing.expectError(e.err, audio.Sound.load(&asset_files, e.name));
        try std.testing.expectError(e.err, audio.StreamData.load(&asset_files, e.name));
    }
}

test "audio: a loop has no gap at its point, played whole or streamed" {
    var files: Files = .{};
    defer files.deinit();
    try files.put("dc.wav", try makeWav(.{ .rate = 22050, .frames = 777, .dc = 0.5 }));
    const asset_files = files.assets();
    const snd = try audio.Sound.load(&asset_files, "dc.wav");
    defer freeSound(snd);
    const data = try audio.StreamData.load(&asset_files, "dc.wav");
    defer data.destroy();

    const mx = try audio.Mixer.create(.{ .gpa = alloc });
    defer mx.destroy();
    mx.open(.{ .on = true, .device = false });
    var whole: [8192 * 2]f32 = undefined;
    const playing = mx.play(snd, .{ .loop = true }).?;
    mixAll(mx, &whole);
    var streamed: [8192 * 2]f32 = undefined;
    mx.stop(playing);
    _ = mx.stream(data, .{ .bus = .sfx }).?;
    mixAll(mx, &streamed);
    for (whole, streamed) |a, b| {
        try std.testing.expectApproxEqAbs(@as(f32, 0.5), a, 1e-4);
        try std.testing.expectApproxEqAbs(@as(f32, 0.5), b, 1e-4);
    }
}

test "audio: a long track streams in chunks: it mixes the same as the track decoded whole, across its loop, reads its file in small chunks through one open file and never whole, closes it when stopped, and the mixer allocates nothing" {
    var files: Files = .{};
    defer files.deinit();
    const seconds = 70;
    try files.put("long.wav", try makeWav(.{ .rate = 22050, .frames = seconds * 22050, .channels = 2, .hz = 261.6 }));
    const asset_files = files.assets();
    try std.testing.expect(files.find("long.wav").?.len > audio.stream_threshold_bytes);
    const snd = try audio.Sound.load(&asset_files, "long.wav");
    defer freeSound(snd);
    const data = try audio.StreamData.load(&asset_files, "long.wav");
    defer data.destroy();

    const file_len = files.find("long.wav").?.len;
    files.ranged_reads = 0;
    files.opens = 0;
    files.closes = 0;
    files.ranged_bytes = 0;
    files.largest_range = 0;
    var counting = std.testing.FailingAllocator.init(alloc, .{});
    const whole_mx = try audio.Mixer.create(.{ .gpa = alloc });
    defer whole_mx.destroy();
    const stream_mx = try audio.Mixer.create(.{ .gpa = counting.allocator() });
    defer stream_mx.destroy();
    whole_mx.open(.{ .on = true, .device = false });
    stream_mx.open(.{ .on = true, .device = false });
    _ = whole_mx.play(snd, .{ .loop = true, .volume_db = -6 }).?;
    const h = stream_mx.stream(data, .{ .volume_db = -6, .bus = .sfx }).?;
    const made = counting.allocations;

    var a: [1024 * 2]f32 = undefined;
    var b: [1024 * 2]f32 = undefined;
    const blocks = (seconds + 5) * audio.default_sample_rate / 1024;
    var loud: f32 = 0;
    for (0..blocks) |block| {
        if (block == 10 * audio.default_sample_rate / 1024) {
            try std.testing.expect(files.ranged_bytes < file_len / 4);
        }
        whole_mx.mix(&a, 2);
        stream_mx.mix(&b, 2);
        for (a, b) |x, y| {
            try std.testing.expectApproxEqAbs(x, y, 1e-4);
            loud = @max(loud, @abs(y));
        }
    }
    try std.testing.expect(stream_mx.isPlaying(h));
    try std.testing.expect(loud > 0.1);
    try std.testing.expectEqual(made, counting.allocations);
    try std.testing.expectEqual(@as(u32, 0), files.whole_reads);
    try std.testing.expect(files.largest_range <= 4096);
    try std.testing.expect(files.ranged_bytes > file_len);
    try std.testing.expect(files.ranged_bytes < file_len * 2);
    try std.testing.expect(files.ranged_reads > 1000);
    try std.testing.expectEqual(@as(u32, 1), files.opens);
    try std.testing.expectEqual(@as(u32, 0), files.closes);
    stream_mx.stop(h);
    try std.testing.expectEqual(@as(u32, 1), files.closes);
}

test "audio: an AudioSource streams a file over the threshold and plays a smaller one whole" {
    var files: Files = .{};
    defer files.deinit();
    try files.put("big.wav", try makeWav(.{ .rate = 22050, .frames = audio.stream_threshold_bytes / 2 + 1000 }));
    try files.put("small.wav", try makeWav(.{ .rate = 22050, .frames = 1000 }));
    const text: [:0]const u8 =
        \\.{ .version = 1, .entities = .{
        \\    .{ .id = 1, .name = "a", .components = .{ .AudioSource = .{ .asset = "big.wav", .loop = true } } },
        \\    .{ .id = 2, .name = "b", .components = .{ .AudioSource = .{ .asset = "small.wav", .loop = true } } },
        \\} }
    ;
    var h = try app.Harness(Game).init(alloc, .{
        .name = "audio-test",
        .assets = false,
        .asset_io = files.assets().io,
        .audio = false,
        .files = &.{ .{ .path = "project.zon", .bytes = ".{ .version = 1, .start_scene = \"main.scene\" }" }, .{ .path = "main.scene", .bytes = text } },
    });
    defer h.deinit();
    h.tick(1);
    try std.testing.expectEqual(@as(usize, 2), h.ctx.audio.activeVoices());
    try std.testing.expectEqual(@as(usize, 1), h.ctx.audio.activeStreams());
}

test "audio: a 440 Hz tone keeps its pitch and length whatever the rate of the mixer, for a sound and a stream" {
    var files: Files = .{};
    defer files.deinit();
    try files.put("a.wav", try makeWav(.{ .rate = 22050, .frames = 22050 }));
    try files.put("b.wav", try makeWav(.{ .rate = 48000, .frames = 48000 }));
    try files.putCopy("c.ogg", tone_ogg_22k);
    try files.putCopy("d.mp3", tone_mp3);
    const asset_files = files.assets();
    for ([_]u32{ 44100, 48000 }) |mixer_rate| {
        for (files.names.items) |name| {
            const mx = try audio.Mixer.create(.{ .gpa = alloc });
            defer mx.destroy();
            mx.open(.{ .on = true, .device = false, .sample_rate = mixer_rate });
            try std.testing.expectEqual(mixer_rate, mx.sample_rate);
            const snd = try audio.Sound.load(&asset_files, name);
            defer freeSound(snd);
            const data = try audio.StreamData.load(&asset_files, name);
            defer data.destroy();
            for (0..2) |kind| {
                const h = if (kind == 0) mx.play(snd, .{}).? else mx.stream(data, .{ .loop = false, .bus = .ambience }).?;
                var left: std.ArrayList(f32) = .empty;
                defer left.deinit(alloc);
                var block: [1024 * 2]f32 = undefined;
                while (mx.isPlaying(h) and left.items.len < 4 * mixer_rate) {
                    mx.mix(&block, 2);
                    for (0..1024) |k| try left.append(alloc, block[k * 2]);
                }
                const played = @as(f64, @floatFromInt(left.items.len)) / @as(f64, @floatFromInt(mixer_rate));
                try std.testing.expectApproxEqAbs(@as(f64, 1.0), played, 0.2);
                const found = crossings(left.items);
                try std.testing.expectApproxEqAbs(@as(f64, 880), @as(f64, @floatFromInt(found)), 12);
                mx.stop(h);
            }
        }
    }
}

test "audio: a reverb's first echo arrives at the same time in seconds at 44.1 and 48 kHz" {
    var files: Files = .{};
    defer files.deinit();
    var first_echo: [2]f64 = undefined;
    for ([_]u32{ 44100, 48000 }, &first_echo) |mixer_rate, *echo| {
        const wav = try makeWav(.{ .rate = mixer_rate, .frames = 8, .dc = 0 });
        std.mem.writeInt(i16, wav[44..46], 20000, .little);
        files.deinit();
        files = .{};
        try files.put("click.wav", wav);
        const asset_files = files.assets();
        const snd = try audio.Sound.load(&asset_files, "click.wav");
        defer freeSound(snd);
        const mx = try audio.Mixer.create(.{ .gpa = alloc });
        defer mx.destroy();
        mx.open(.{ .on = true, .device = false, .sample_rate = mixer_rate });
        _ = mx.play(snd, .{ .effects = &.{.{ .reverb = .{ .dry = 0, .wet = 0.5 } }} }).?;
        var out: [4096 * 2]f32 = undefined;
        var at: usize = 0;
        while (at < 4096) : (at += 1024) mx.mix(out[at * 2 ..][0 .. 1024 * 2], 2);
        const found = for (0..4096) |k| {
            if (out[k * 2] != 0) break k;
        } else return error.NoEcho;
        echo.* = @as(f64, @floatFromInt(found)) / @as(f64, @floatFromInt(mixer_rate));
    }
    try std.testing.expectApproxEqAbs(1116.0 / 44100.0, first_echo[0], 0.0002);
    try std.testing.expectApproxEqAbs(first_echo[0], first_echo[1], 0.0002);
}

test "audio: a short sound through a wet-only reverb still echoes, and its voice ends once the tail has died" {
    var files: Files = .{};
    defer files.deinit();
    try files.put("click.wav", try makeWav(.{ .rate = 44100, .frames = 8, .dc = 0.5 }));
    const asset_files = files.assets();
    const snd = try audio.Sound.load(&asset_files, "click.wav");
    defer freeSound(snd);
    const mx = try audio.Mixer.create(.{ .gpa = alloc });
    defer mx.destroy();
    mx.open(.{ .on = true, .device = false });
    const h = mx.play(snd, .{ .effects = &.{.{ .reverb = .{ .dry = 0, .wet = 0.5 } }} }).?;
    var out: [1024 * 2]f32 = undefined;
    var blocks: usize = 0;
    var echoed = false;
    while (mx.isPlaying(h) and blocks < 30 * 44100 / 1024) : (blocks += 1) {
        mx.mix(&out, 2);
        for (out) |x| echoed = echoed or x != 0;
    }
    try std.testing.expect(echoed);
    try std.testing.expect(!mx.isPlaying(h));
    try std.testing.expectEqual(@as(usize, 0), mx.activeVoices());
}

const Repeat = struct {
    seconds: f32 = 0.1,
    line: [8192 * 2]f32 = @splat(0),
    at: usize = 0,

    pub const scene_skip = .{ "line", "at" };

    fn delay(e: *const Repeat, sample_rate: u32) usize {
        return @min(@as(usize, @intFromFloat(e.seconds * @as(f32, @floatFromInt(sample_rate)))), 8191);
    }

    pub fn process(e: *Repeat, block: []f32, o: audio.ProcessOptions) void {
        const back = 8192 - e.delay(o.sample_rate);
        var f: usize = 0;
        while (f + 2 <= block.len) : (f += 2) {
            const heard = ((e.at + back) % 8192) * 2;
            const dry = .{ block[f], block[f + 1] };
            block[f] = e.line[heard];
            block[f + 1] = e.line[heard + 1];
            e.line[e.at * 2] = dry[0];
            e.line[e.at * 2 + 1] = dry[1];
            e.at = (e.at + 1) % 8192;
        }
    }

    pub fn tailFrames(e: *const Repeat, o: audio.ProcessOptions) usize {
        return e.delay(o.sample_rate);
    }
};

const Blink = struct {
    seconds: f32 = 0.1,
    pub fn process(_: *Blink, block: []f32, _: audio.ProcessOptions) void {
        _ = block;
    }
};

test "audio: a custom effect with a delay longer than a block keeps its voice until its echo has played, and one without a declared tail does not" {
    var files: Files = .{};
    defer files.deinit();
    try files.put("click.wav", try makeWav(.{ .rate = 44100, .frames = 8, .dc = 0.5 }));
    const asset_files = files.assets();
    const snd = try audio.Sound.load(&asset_files, "click.wav");
    defer freeSound(snd);
    const mx = try audio.Mixer.create(.{ .gpa = alloc });
    defer mx.destroy();
    mx.open(.{ .on = true, .device = false });
    const delay_frames = 4410;

    const h = mx.play(snd, .{ .effects = &.{audio.Effect.of(Repeat, &.{ .seconds = 0.1 })} }).?;
    var out: [1024 * 2]f32 = undefined;
    var at: usize = 0;
    var echo_at: ?usize = null;
    while (mx.isPlaying(h) and at < 44100) : (at += 1024) {
        mx.mix(&out, 2);
        for (0..1024) |k| {
            if (out[k * 2] != 0 and echo_at == null) echo_at = at + k;
        }
    }
    try std.testing.expectEqual(@as(?usize, delay_frames), echo_at);
    try std.testing.expect(!mx.isPlaying(h));
    try std.testing.expect(at > delay_frames);

    const undeclared = mx.play(snd, .{ .effects = &.{audio.Effect.of(Blink, &.{})} }).?;
    mx.mix(&out, 2);
    mx.mix(&out, 2);
    mx.mix(&out, 2);
    try std.testing.expect(!mx.isPlaying(undeclared));
}

fn column(out: []const f32, side: usize, into: []f32) void {
    for (into, 0..) |*x, i| x.* = out[i * 2 + side];
}

fn voiceTestFiles(files: *Files) !void {
    try files.put("tone.wav", try makeWav(.{ .rate = 44100, .frames = 44100 }));
    try files.put("level.wav", try makeWav(.{ .rate = 44100, .frames = 44100, .dc = 0.5 }));
}

test "audio: a voice changes pitch while it plays: a sound and a stream double their frequency from one call" {
    var files: Files = .{};
    defer files.deinit();
    try voiceTestFiles(&files);
    const asset_files = files.assets();
    const snd = try audio.Sound.load(&asset_files, "tone.wav");
    defer freeSound(snd);
    const data = try audio.StreamData.load(&asset_files, "tone.wav");
    defer data.destroy();
    for (0..2) |kind| {
        const mx = try audio.Mixer.create(.{ .gpa = alloc });
        defer mx.destroy();
        mx.open(.{ .on = true, .device = false });
        const h = if (kind == 0) mx.play(snd, .{ .loop = true }).? else mx.stream(data, .{ .bus = .sfx }).?;
        var out: [22050 * 2]f32 = undefined;
        var left: [22050]f32 = undefined;
        mixAll(mx, &out);
        column(&out, 0, &left);
        try std.testing.expectApproxEqAbs(@as(f64, 440), @as(f64, @floatFromInt(crossings(&left))), 6);
        mx.setPitch(h, 2);
        var ramp: [4410 * 2]f32 = undefined;
        mixAll(mx, &ramp);
        mixAll(mx, &out);
        column(&out, 0, &left);
        try std.testing.expectApproxEqAbs(@as(f64, 880), @as(f64, @floatFromInt(crossings(&left))), 8);
        mx.setPitch(h, 0.5);
        mixAll(mx, &ramp);
        mixAll(mx, &out);
        column(&out, 0, &left);
        try std.testing.expectApproxEqAbs(@as(f64, 220), @as(f64, @floatFromInt(crossings(&left))), 6);
    }
}

test "audio: a voice changes pan and volume while it plays, each channel reaches its level, and nothing steps" {
    var files: Files = .{};
    defer files.deinit();
    try voiceTestFiles(&files);
    const asset_files = files.assets();
    const snd = try audio.Sound.load(&asset_files, "level.wav");
    defer freeSound(snd);
    const data = try audio.StreamData.load(&asset_files, "level.wav");
    defer data.destroy();
    const Case = struct { pan: f32, db: f32, left: f32, right: f32 };
    const cases = [_]Case{
        .{ .pan = 0, .db = 0, .left = 0.5, .right = 0.5 },
        .{ .pan = 1, .db = 0, .left = 0, .right = 0.5 },
        .{ .pan = -1, .db = 0, .left = 0.5, .right = 0 },
        .{ .pan = 0.5, .db = 0, .left = 0.25, .right = 0.5 },
        .{ .pan = 0, .db = -20, .left = 0.05, .right = 0.05 },
        .{ .pan = -0.5, .db = -6.0206, .left = 0.25, .right = 0.125 },
    };
    for (0..2) |kind| {
        const mx = try audio.Mixer.create(.{ .gpa = alloc });
        defer mx.destroy();
        mx.open(.{ .on = true, .device = false });
        const h = if (kind == 0) mx.play(snd, .{ .loop = true }).? else mx.stream(data, .{ .bus = .sfx }).?;
        var out: [2205 * 2]f32 = undefined;
        mixAll(mx, &out);
        var prev: [2]f32 = .{ out[out.len - 2], out[out.len - 1] };
        for (cases) |want| {
            mx.setPan(h, want.pan);
            mx.setVolumeDb(h, want.db);
            mixAll(mx, &out);
            for (0..2205) |i| {
                for (0..2) |side| {
                    try std.testing.expect(@abs(out[i * 2 + side] - prev[side]) < 0.002);
                    prev[side] = out[i * 2 + side];
                }
            }
            try std.testing.expectApproxEqAbs(want.left, out[out.len - 2], 1e-3);
            try std.testing.expectApproxEqAbs(want.right, out[out.len - 1], 1e-3);
        }
    }
}

test "audio: a handle whose voice ended changes nothing, even when another voice took the slot" {
    var files: Files = .{};
    defer files.deinit();
    try voiceTestFiles(&files);
    const asset_files = files.assets();
    const snd = try audio.Sound.load(&asset_files, "level.wav");
    defer freeSound(snd);
    const data = try audio.StreamData.load(&asset_files, "level.wav");
    defer data.destroy();
    const mx = try audio.Mixer.create(.{ .gpa = alloc });
    defer mx.destroy();
    mx.open(.{ .on = true, .device = false });
    const old_sound = mx.play(snd, .{}).?;
    const old_stream = mx.stream(data, .{ .bus = .sfx }).?;
    mx.stop(old_sound);
    mx.stop(old_stream);
    const sound = mx.play(snd, .{ .loop = true }).?;
    const stream = mx.stream(data, .{ .bus = .ambience }).?;
    try std.testing.expectEqual(old_sound.slot, sound.slot);
    try std.testing.expectEqual(old_stream.slot, stream.slot);
    for ([_]audio.Handle{ old_sound, old_stream, audio.Handle.none }) |stale| {
        mx.setPitch(stale, 8);
        mx.setPan(stale, 1);
        mx.setVolumeDb(stale, -60);
    }
    var out: [4410 * 2]f32 = undefined;
    mixAll(mx, &out);
    try std.testing.expectEqual(@as(usize, 2), mx.activeVoices());
    for (0..4410) |i| {
        try std.testing.expectApproxEqAbs(@as(f32, 1.0), out[i * 2], 1e-3);
        try std.testing.expectApproxEqAbs(@as(f32, 1.0), out[i * 2 + 1], 1e-3);
    }
}

const pitched_scene: [:0]const u8 =
    \\.{ .version = 1, .entities = .{
    \\    .{ .id = 1, .name = "hum", .components = .{ .AudioSource = .{ .asset = "sfx/tone.wav", .pitch = 1.5, .pan = -0.5, .loop = true } } },
    \\} }
;

test "audio: AudioSource pitch and pan reach a playing voice, and the scene keeps them" {
    var h = try app.Harness(Game).init(alloc, .{
        .name = "audio-test",
        .assets = false,
        .asset_io = tone_io,
        .audio = false,
        .files = &.{ .{ .path = "project.zon", .bytes = ".{ .version = 1, .start_scene = \"main.scene\" }" }, .{ .path = "main.scene", .bytes = pitched_scene } },
    });
    defer h.deinit();
    const src = h.ctx.world.get(audio.AudioSource, find(&h, "hum")).?;
    try std.testing.expectEqual(@as(f32, 1.5), src.pitch);
    try std.testing.expectEqual(@as(f32, -0.5), src.pan);
    const text = try h.saveScene(alloc);
    defer alloc.free(text);
    try std.testing.expect(std.mem.find(u8, text, ".pitch = 1.5") != null);
    try std.testing.expect(std.mem.find(u8, text, ".pan = -0.5") != null);

    src.pitch = 1;
    src.pan = 0;
    h.ctx.audio.open(.{ .on = true, .device = false });
    h.tick(1);
    var out: [4096 * 2]f32 = undefined;
    var left: [4096]f32 = undefined;
    h.ctx.audio.mix(out[0 .. 2048 * 2], 2);
    h.ctx.audio.mix(out[2048 * 2 ..], 2);
    column(&out, 0, &left);
    const slow = crossings(&left);
    var right_before: f32 = 0;
    for (0..4096) |i| right_before = @max(right_before, @abs(out[i * 2 + 1]));

    src.pitch = 2;
    src.pan = 1;
    h.tick(1);
    h.ctx.audio.mix(out[0 .. 2048 * 2], 2);
    h.ctx.audio.mix(out[2048 * 2 ..], 2);
    h.ctx.audio.mix(out[0 .. 2048 * 2], 2);
    h.ctx.audio.mix(out[2048 * 2 ..], 2);
    column(&out, 1, &left);
    const fast = crossings(&left);
    var left_after: f32 = 0;
    var right_after: f32 = 0;
    for (0..4096) |i| {
        left_after = @max(left_after, @abs(out[i * 2]));
        right_after = @max(right_after, @abs(out[i * 2 + 1]));
    }
    try std.testing.expect(slow > 20);
    try std.testing.expect(fast > slow * 18 / 10 and fast < slow * 22 / 10);
    try std.testing.expectEqual(@as(f32, 0), left_after);
    try std.testing.expect(right_after > 0.3 and right_before > 0.3);
}

const Dim = enum { flat, space };
const Ear = enum { listener, camera };

fn SpatialGame(comptime dim: Dim, comptime ear: Ear) type {
    return struct {
        pub fn install(ctx: *app.Ctx) void {
            switch (dim) {
                .flat => if (ear == .camera) camera2d.install(ctx.world, .{}) else tr.install2D(ctx.world),
                .space => {
                    tr.install3D(ctx.world);
                    if (ear == .camera) camera3d.install(ctx.world);
                },
            }
        }
    };
}

const empty_scene: [:0]const u8 = ".{ .version = 1, .entities = .{} }";

fn Spatial(comptime dim: Dim, comptime ear: Ear) type {
    return struct {
        const S = @This();
        const G = SpatialGame(dim, ear);

        h: app.Harness(G),
        ears: ecs.Entity,
        out: [2205 * 2]f32 = undefined,

        fn init(files: *Files, ears_at: [2]f32) !S {
            var h = try app.Harness(G).init(alloc, .{
                .name = "audio-test",
                .assets = false,
                .asset_io = files.assets().io,
                .audio = false,
                .files = &.{ .{ .path = "project.zon", .bytes = ".{ .version = 1, .start_scene = \"main.scene\" }" }, .{ .path = "main.scene", .bytes = empty_scene } },
            });
            errdefer h.deinit();
            h.ctx.audio.open(.{ .on = true, .device = false });
            const w = h.ctx.world;
            const ears = switch (dim) {
                .flat => if (ear == .camera) w.spawn(.{ place2(ears_at), camera2d.Camera2D{} }) else w.spawn(.{ place2(ears_at), audio.AudioListener{} }),
                .space => if (ear == .camera) w.spawn(.{ place3(ears_at), camera3d.Camera3D{} }) else w.spawn(.{ place3(ears_at), audio.AudioListener{} }),
            };
            return .{ .h = h, .ears = ears };
        }

        fn deinit(s: *S) void {
            s.h.deinit();
        }

        fn place2(at: [2]f32) tr.Transform2D {
            return .{ .pos = .{ .x = at[0], .y = -at[1] } };
        }

        fn place3(at: [2]f32) tr.Transform3D {
            return .{ .pos = .{ .x = at[0], .z = -at[1] } };
        }

        fn source(s: *S, at: [2]f32, src: audio.AudioSource) ecs.Entity {
            const w = s.h.ctx.world;
            return switch (dim) {
                .flat => w.spawn(.{ place2(at), src }),
                .space => w.spawn(.{ place3(at), src }),
            };
        }

        fn move(s: *S, e: ecs.Entity, at: [2]f32) void {
            const w = s.h.ctx.world;
            switch (dim) {
                .flat => w.get(tr.Transform2D, e).?.pos = place2(at).pos,
                .space => w.get(tr.Transform3D, e).?.pos = place3(at).pos,
            }
        }

        fn turn(s: *S, yaw_deg: f32) void {
            s.h.ctx.world.get(tr.Transform3D, s.ears).?.rot = .fromEuler(0, std.math.degreesToRadians(yaw_deg), 0);
        }

        fn settle(s: *S) [2]f32 {
            s.h.tick(1);
            mixAll(s.h.ctx.audio, &s.out);
            return .{ s.out[s.out.len - 2], s.out[s.out.len - 1] };
        }
    };
}

fn expectLevels(want: [2]f32, got: [2]f32) !void {
    try std.testing.expectApproxEqAbs(want[0], got[0], 2e-3);
    try std.testing.expectApproxEqAbs(want[1], got[1], 2e-3);
}

fn levelFallsWithDistance(comptime dim: Dim) !void {
    var files: Files = .{};
    defer files.deinit();
    try voiceTestFiles(&files);
    for ([_]audio.Rolloff{ .linear, .inverse }) |rolloff| {
        var s = try Spatial(dim, .listener).init(&files, .{ 0, 0 });
        defer s.deinit();
        const src = s.source(.{ 0, 0.5 }, .{ .asset = "level.wav", .loop = true, .positional = true, .min_distance = 1, .max_distance = 11, .rolloff = rolloff });
        for ([_]f32{ 0.5, 1, 2, 3.5, 6, 10, 11, 14 }) |d| {
            s.move(src, .{ 0, d });
            const level: f32 = if (d <= 1) 1 else if (d >= 11) 0 else switch (rolloff) {
                .linear => 1 - (d - 1) / 10,
                .inverse => (1 / d - 1.0 / 11.0) / (1 - 1.0 / 11.0),
            };
            try expectLevels(.{ 0.5 * level, 0.5 * level }, s.settle());
        }
    }
}

test "audio: a positional source in 2D gets quieter with its distance from the listener, by its rolloff, and is silent beyond max_distance" {
    try levelFallsWithDistance(.flat);
}

test "audio: a positional source in 3D gets quieter with its distance from the listener, by its rolloff, and is silent beyond max_distance" {
    try levelFallsWithDistance(.space);
}

fn panFollowsSide(comptime dim: Dim) !void {
    var files: Files = .{};
    defer files.deinit();
    try voiceTestFiles(&files);
    var s = try Spatial(dim, .listener).init(&files, .{ 10, 0 });
    defer s.deinit();
    const src = s.source(.{ 10, 2 }, .{ .asset = "level.wav", .loop = true, .positional = true, .min_distance = 1, .max_distance = 1000, .rolloff = .linear });
    const level: f32 = 0.5 * (1 - 1.0 / 999.0);
    const diagonal: f32 = 0.5 * (1 - (2 * std.math.sqrt2 - 1) / 999.0);
    const Case = struct { at: [2]f32, want: [2]f32 };
    const cases = [_]Case{
        .{ .at = .{ 10, 2 }, .want = .{ level, level } },
        .{ .at = .{ 8, 0 }, .want = .{ level, 0 } },
        .{ .at = .{ 12, 0 }, .want = .{ 0, level } },
        .{ .at = .{ 12, 2 }, .want = .{ diagonal * (1 - std.math.sqrt1_2), diagonal } },
        .{ .at = .{ 10.5, 0 }, .want = .{ 0.25, 0.5 } },
    };
    for (cases) |c| {
        s.move(src, c.at);
        try expectLevels(c.want, s.settle());
    }
    if (dim == .space) {
        s.move(src, .{ 10, 2 });
        s.turn(90);
        try expectLevels(.{ 0, level }, s.settle());
        s.turn(-90);
        try expectLevels(.{ level, 0 }, s.settle());
    }
}

test "audio: a positional source in 2D pans to the side of the listener it is on" {
    try panFollowsSide(.flat);
}

test "audio: a positional source in 3D pans by the listener's right, and turning the listener moves the sound" {
    try panFollowsSide(.space);
}

test "audio: Mixer.playOnce plays a file with no AudioSource: heard from where an entity is when it starts, playing on when the entity is destroyed, and it says why it plays nothing" {
    var files: Files = .{};
    defer files.deinit();
    try voiceTestFiles(&files);
    const S = Spatial(.flat, .listener);
    var s = try S.init(&files, .{ 10, 0 });
    defer s.deinit();
    const w = s.h.ctx.world;
    const mx = s.h.ctx.audio;
    const bell = w.spawn(.{S.place2(.{ 10.5, 0 })});
    s.h.tick(1);

    const placed = try audio.Mixer.playOnce(w, .{ .asset = "level.wav", .at = bell, .min_distance = 1, .max_distance = 1000, .rolloff = .linear });
    w.destroy(bell);
    try expectLevels(.{ 0.25, 0.5 }, s.settle());
    try std.testing.expect(mx.isPlaying(placed));
    mx.stop(placed);

    const plain = try audio.Mixer.playOnce(w, .{ .asset = "level.wav", .pan = -1 });
    try expectLevels(.{ 0.5, 0 }, s.settle());
    mx.stop(plain);
    s.h.tick(1);
    try std.testing.expectEqual(@as(usize, 0), mx.activeVoices());

    log.expectErr(.{ .contains = "audio: cannot load the sound missing.wav" });
    try std.testing.expectError(error.NotLoaded, audio.Mixer.playOnce(w, .{ .asset = "missing.wav" }));
    try std.testing.expect(log.endExpectedErr());
    var bare = try ecs.World.init(.{ .gpa = alloc, .threads = 0, .link = null });
    defer bare.deinit();
    try std.testing.expectError(error.NotInstalled, audio.Mixer.playOnce(&bare, .{ .asset = "level.wav" }));
}

fn cameraListens(comptime dim: Dim) !void {
    var files: Files = .{};
    defer files.deinit();
    try voiceTestFiles(&files);
    var s = try Spatial(dim, .camera).init(&files, .{ 0, 0 });
    defer s.deinit();
    _ = s.source(.{ 300, 0 }, .{ .asset = "level.wav", .loop = true, .positional = true, .min_distance = 100, .max_distance = 1100, .rolloff = .linear });
    const level: f32 = 0.5 * 0.8;
    try expectLevels(.{ 0, level }, s.settle());
    s.move(s.ears, .{ 600, 0 });
    try expectLevels(.{ level, 0 }, s.settle());
    s.move(s.ears, .{ 300, 0 });
    try expectLevels(.{ 0.5, 0.5 }, s.settle());
    s.move(s.ears, .{ 2000, 0 });
    try expectLevels(.{ 0, 0 }, s.settle());
}

test "audio: with no AudioListener the live 2D camera listens, and the sound follows it as it moves" {
    try cameraListens(.flat);
}

test "audio: with no AudioListener the live 3D camera listens, and the sound follows it as it moves" {
    if (comptime !profile.has3d) return error.SkipZigTest;
    try cameraListens(.space);
}

test "audio: a positional source with no distances set uses the defaults of its kind: heard across a screen in 2D, across a few metres in 3D, silent far off" {
    var files: Files = .{};
    defer files.deinit();
    try voiceTestFiles(&files);
    {
        var s = try Spatial(.flat, .listener).init(&files, .{ 0, 0 });
        defer s.deinit();
        const src = s.source(.{ 0, 320 }, .{ .asset = "level.wav", .loop = true, .positional = true });
        try expectLevels(.{ 0.5 / 3.0, 0.5 / 3.0 }, s.settle());
        s.move(src, .{ 0, 640 });
        try expectLevels(.{ 0.5 / 9.0, 0.5 / 9.0 }, s.settle());
        s.move(src, .{ 0, 2000 });
        try expectLevels(.{ 0, 0 }, s.settle());
    }
    {
        var s = try Spatial(.space, .listener).init(&files, .{ 0, 0 });
        defer s.deinit();
        const src = s.source(.{ 0, 5 }, .{ .asset = "level.wav", .loop = true, .positional = true });
        const level: f32 = 0.5 * (0.2 - 0.02) / 0.98;
        try expectLevels(.{ level, level }, s.settle());
        s.move(src, .{ 0, 60 });
        try expectLevels(.{ 0, 0 }, s.settle());
    }
}

fn firstListenerWins(comptime dim: Dim) !void {
    var files: Files = .{};
    defer files.deinit();
    try voiceTestFiles(&files);
    var s = try Spatial(dim, .listener).init(&files, .{ 0, 0 });
    defer s.deinit();
    const w = s.h.ctx.world;
    _ = switch (dim) {
        .flat => w.spawn(.{ tr.Transform2D{ .pos = .{ .x = 1000 } }, audio.AudioListener{} }),
        .space => w.spawn(.{ tr.Transform3D{ .pos = .{ .x = 1000 } }, audio.AudioListener{} }),
    };
    _ = s.source(.{ 300, 0 }, .{ .asset = "level.wav", .loop = true, .positional = true, .min_distance = 100, .max_distance = 1100, .rolloff = .linear });
    try expectLevels(.{ 0, 0.4 }, s.settle());
    try expectLevels(.{ 0, 0.4 }, s.settle());
    const reports = report.of(w);
    try std.testing.expectEqual(@as(usize, 1), reports.total);
    try std.testing.expect(std.mem.find(u8, reports.last().?, "AudioListener") != null);
}

test "audio: with two 2D listeners the one with the lowest entity index listens, and the world reports it once" {
    try firstListenerWins(.flat);
}

test "audio: with two 3D listeners the one with the lowest entity index listens, and the world reports it once" {
    try firstListenerWins(.space);
}

fn silentLoopKeepsPlace(comptime dim: Dim) !void {
    var files: Files = .{};
    defer files.deinit();
    try voiceTestFiles(&files);
    var s = try Spatial(dim, .listener).init(&files, .{ 0, 0 });
    defer s.deinit();
    const src = s.source(.{ 0, 20 }, .{ .asset = "tone.wav", .loop = true, .positional = true, .min_distance = 1, .max_distance = 10 });
    s.h.tick(1);
    var far: [3000 * 2]f32 = undefined;
    mixAll(s.h.ctx.audio, &far);
    for (far) |x| try std.testing.expectEqual(@as(f32, 0), x);
    try std.testing.expect(s.h.ctx.world.get(audio.AudioSource, src).?.playing);
    s.move(src, .{ 0, 0.5 });
    _ = s.settle();
    var near: [1000 * 2]f32 = undefined;
    mixAll(s.h.ctx.audio, &near);
    for (0..1000) |i| {
        const frame: f64 = @floatFromInt(3000 + s.out.len / 2 + i);
        const want: f32 = @floatCast(0.5 * @sin(2 * std.math.pi * 440 * frame / 44100));
        try std.testing.expectApproxEqAbs(want, near[i * 2], 2e-3);
        try std.testing.expectApproxEqAbs(want, near[i * 2 + 1], 2e-3);
    }
}

test "audio: a looping positional source beyond max_distance is silent and keeps its place, in 2D and 3D" {
    try silentLoopKeepsPlace(.flat);
    try silentLoopKeepsPlace(.space);
}

const listener_scene: [:0]const u8 =
    \\.{ .version = 1, .entities = .{
    \\    .{ .id = 1, .name = "ears", .components = .{ .Transform2D = .{}, .AudioListener = .{} } },
    \\    .{ .id = 2, .name = "surf", .components = .{ .Transform2D = .{ .pos = .{ .x = -200 } }, .AudioSource = .{ .asset = "level.wav", .loop = true, .positional = true, .min_distance = 100, .max_distance = 600, .rolloff = .linear } } },
    \\} }
;

test "audio: a scene holds an AudioListener and a positional AudioSource, saves them as written, and plays the source from where it is" {
    var files: Files = .{};
    defer files.deinit();
    try voiceTestFiles(&files);
    var h = try app.Harness(SpatialGame(.flat, .listener)).init(alloc, .{
        .name = "audio-test",
        .assets = false,
        .asset_io = files.assets().io,
        .audio = false,
        .files = &.{ .{ .path = "project.zon", .bytes = ".{ .version = 1, .start_scene = \"main.scene\" }" }, .{ .path = "main.scene", .bytes = listener_scene } },
    });
    defer h.deinit();
    const text = try h.saveScene(alloc);
    defer alloc.free(text);
    for ([_][]const u8{ ".AudioListener = .{}", ".positional = true", ".min_distance = 100", ".max_distance = 600", ".rolloff = .linear" }) |want| {
        try std.testing.expect(std.mem.find(u8, text, want) != null);
    }
    h.ctx.audio.open(.{ .on = true, .device = false });
    h.tick(1);
    var out: [2205 * 2]f32 = undefined;
    mixAll(h.ctx.audio, &out);
    try expectLevels(.{ 0.5 * 0.8, 0 }, .{ out[out.len - 2], out[out.len - 1] });
}
