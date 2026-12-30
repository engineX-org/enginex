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

const fake_files: fileio.AssetFiles = .{ .io = .{ .read = readFake, .size = sizeFake } };

test "audio: two callers that stream at once get two voices and stopping one leaves the other" {
    const mx = try audio.Mixer.create(.{ .gpa = alloc });
    defer mx.destroy();
    const data = audio.StreamData.load(&fake_files, "music/a.mp3").?;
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
    const snd = audio.Sound.load(&fake_files, "sfx/a.wav").?;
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
    const snd = audio.Sound.load(&fake_files, "sfx/a.wav").?;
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
    const snd = audio.Sound.load(&fake_files, "sfx/a.wav").?;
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
    const files: fileio.AssetFiles = .{ .io = .{ .read = struct {
        fn read(_: ?*anyopaque, _: []const u8) ?[]u8 {
            return fileio.alloc.dupe(u8, &tone_wav) catch null;
        }
    }.read, .size = sizeFake } };
    return audio.Sound.load(&files, "sfx/tone.wav") orelse error.NoSound;
}

fn freeSound(s: *audio.Sound) void {
    fileio.alloc.free(s.pcm);
    fileio.alloc.destroy(s);
}

const Gain = struct {
    gain: f32 = 1,
    blocks: u32 = 0,

    pub const scene_skip = .{"blocks"};

    pub fn process(g: *Gain, block: []f32, channels: u32) void {
        std.debug.assert(channels == 2);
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
    while (mx.isPlaying(h) and blocks < 50 * audio.rate / 1024) : (blocks += 1) mx.mix(&tail, 2);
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

test "audio: an AudioSource plays a custom effect a game set from a stack value that went out of scope" {
    var h = try app.Harness(Game).init(alloc, .{
        .name = "audio-test",
        .assets = false,
        .asset_io = .{ .read = toneFiles, .size = sizeFake },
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
