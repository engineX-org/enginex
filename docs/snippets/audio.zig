const e = @import("enginex");
const std = @import("std");

const audio = e.audio;
const gpa = std.testing.allocator;

// ANCHOR: play
fn hitAndMusic(mixer: *audio.Mixer, files: *const e.fileio.AssetFiles) audio.Handle {
    const hit = audio.Sound.load(files, "audio/sfx/hit_0.wav").?;
    _ = mixer.play(hit, .{ .volume_db = -3, .pitch = 1.05 });

    const song = audio.StreamData.load(files, "audio/music/title.mp3").?;
    const music: audio.Handle = mixer.stream(song, .{ .bus = .music }) orelse .none;
    mixer.fadeOut(music, 2.0);
    return music;
}
// ANCHOR_END: play

// ANCHOR: buses
fn setUpBuses(mixer: *audio.Mixer) void {
    mixer.setBusDb(.music, -5);
    mixer.setBusDb(.sfx, -3);
    mixer.setBusEffects(.sfx, &.{ .{ .reverb = .{ .room = 0.7, .wet = 0.12 } }, .{ .compressor = .{} } });
}
// ANCHOR_END: buses

// ANCHOR: one_shot
fn explosion(mixer: *audio.Mixer, boom: *const audio.Sound) ?audio.Handle {
    return mixer.play(boom, .{
        .bus = .sfx,
        .effects = &.{
            .{ .reverb = .{ .room = 0.9, .wet = 0.4 } },
            .{ .compressor = .{ .threshold_db = -18, .ratio = 6 } },
        },
    });
}
// ANCHOR_END: one_shot

// ANCHOR: custom
const Tremolo = struct {
    rate_hz: f32 = 5,
    depth: f32 = 0.5,
    phase: f32 = 0,

    pub const scene_skip = .{"phase"};
    pub const scene_hints = .{ .depth = .{ .min = 0, .max = 1, .step = 0.01 } };

    pub fn process(t: *Tremolo, block: []f32, channels: u32) void {
        const step = t.rate_hz / audio.rate;
        var f: usize = 0;
        while (f + channels <= block.len) : (f += channels) {
            const g = 1 - t.depth * 0.5 * (1 - @cos(2 * std.math.pi * t.phase));
            for (block[f..][0..channels]) |*x| x.* *= g;
            t.phase = @mod(t.phase + step, 1);
        }
    }
};

const Game = struct {
    pub fn install(ctx: *e.app.Ctx) void {
        _ = ctx;
        audio.registerEffect(Tremolo);
    }
};

fn wobblyHit(mixer: *audio.Mixer, hit: *const audio.Sound) ?audio.Handle {
    return mixer.play(hit, .{ .effects = &.{audio.Effect.of(Tremolo, &.{ .rate_hz = 8, .depth = 0.8 })} });
}

fn wobble(source: *audio.AudioSource, depth: f32) void {
    const params: Tremolo = .{ .rate_hz = 3, .depth = depth };
    source.setEffect(.{ .slot = 2, .effect = audio.Effect.of(Tremolo, &params) });
}
// ANCHOR_END: custom

fn wav(frames: u16) [44 + 2 * 64]u8 {
    var b: [44 + 2 * 64]u8 = @splat(0);
    @memcpy(b[0..4], "RIFF");
    @memcpy(b[8..16], "WAVEfmt ");
    std.mem.writeInt(u32, b[16..20], 16, .little);
    std.mem.writeInt(u16, b[20..22], 1, .little);
    std.mem.writeInt(u16, b[22..24], 1, .little);
    std.mem.writeInt(u32, b[24..28], audio.rate, .little);
    std.mem.writeInt(u16, b[34..36], 16, .little);
    @memcpy(b[36..40], "data");
    std.mem.writeInt(u32, b[40..44], 2 * @as(u32, frames), .little);
    for (0..frames) |i| std.mem.writeInt(i16, b[44 + 2 * i ..][0..2], @intCast(@as(i32, @intCast(i)) * 200 - 6000), .little);
    return b;
}

const Files = struct {
    tmp: std.testing.TmpDir,
    dir_buf: [64]u8,
    files: e.fileio.AssetFiles,

    fn init(f: *Files) !void {
        f.tmp = std.testing.tmpDir(.{});
        const dir = try std.mem.print(&f.dir_buf, ".zig-cache/tmp/{s}", .{&f.tmp.sub_path});
        try f.tmp.dir.createDirPath(std.testing.io, "audio/sfx");
        try f.tmp.dir.createDirPath(std.testing.io, "audio/music");
        try f.tmp.dir.writeFile(std.testing.io, .{ .sub_path = "audio/sfx/hit_0.wav", .data = &wav(64) });
        try f.tmp.dir.writeFile(std.testing.io, .{ .sub_path = "audio/music/title.mp3", .data = "not decoded without a device" });
        f.files = .{};
        f.files.setRoot(dir);
    }
};

test "audio: a sound ends, a stream fades out and its handle goes stale" {
    var f: Files = undefined;
    try f.init();
    defer f.tmp.cleanup();

    const mixer = try audio.Mixer.create(.{ .gpa = gpa });
    defer mixer.destroy();
    mixer.open(.{ .on = false });
    const music = hitAndMusic(mixer, &f.files);
    try std.testing.expectEqual(@as(usize, 2), mixer.activeVoices());
    try std.testing.expectEqual(@as(usize, 1), mixer.activeStreams());

    for (0..130) |_| mixer.advance(1.0 / 60.0);
    try std.testing.expectEqual(@as(usize, 0), mixer.activeVoices());
    try std.testing.expect(!mixer.isPlaying(music));
    mixer.setVolumeDb(music, 0);
    try std.testing.expectEqual(@as(usize, 0), mixer.activeStreams());
}

test "audio: bus effects, a one-shot with its own chain and a custom effect change what the mixer puts out" {
    var f: Files = undefined;
    try f.init();
    defer f.tmp.cleanup();
    const hit = audio.Sound.load(&f.files, "audio/sfx/hit_0.wav").?;
    defer {
        e.fileio.alloc.free(hit.pcm);
        e.fileio.alloc.destroy(hit);
    }

    var outs: [4][2048 * 2]f32 = undefined;
    for (&outs, 0..) |*out, i| {
        const mixer = try audio.Mixer.create(.{ .gpa = gpa });
        defer mixer.destroy();
        mixer.open(.{ .on = true, .device = false });
        switch (i) {
            0 => _ = mixer.play(hit, .{}).?,
            1 => {
                setUpBuses(mixer);
                _ = mixer.play(hit, .{}).?;
            },
            2 => _ = explosion(mixer, hit).?,
            else => _ = wobblyHit(mixer, hit).?,
        }
        mixer.mix(out, 2);
    }
    for (outs[1..]) |*out| try std.testing.expect(!std.mem.eql(f32, &outs[0], out));
}

test "audio: an AudioSource with a chain in a scene file" {
    var h = try e.app.Harness(Game).init(gpa, .{
        .name = "audio-doc",
        .files = &.{ .{ .path = "project.zon", .bytes = ".{ .version = 1, .start_scene = \"scenes/cave.scene\" }" }, .{ .path = "scenes/cave.scene", .bytes = @embedFile("project/scenes/cave.scene") } },
        .assets = false,
        .audio = false,
    });
    defer h.deinit();
    var it = h.ctx.world.query(.{*audio.AudioSource}).chunks();
    const src = &it.next().?.slice(audio.AudioSource)[0];
    try std.testing.expectEqual(audio.Bus.ambience, src.bus);
    try std.testing.expect(!src.play_on_start);
    try std.testing.expectEqual(@as(f32, 0.3), src.mixer.effects[0].reverb.wet);
    try std.testing.expect(src.mixer.effects[1] == .custom);
    wobble(src, 0.6);
    h.tick(1);
    const set: *const Tremolo = @ptrCast(@alignCast(src.mixer.effects[2].custom.effect.params.?));
    try std.testing.expectEqual(@as(f32, 0.6), set.depth);
    src.setEffect(.{ .slot = 2, .effect = .none });

    const text = try h.saveScene(gpa);
    defer gpa.free(text);
    try std.testing.expectEqualStrings(@embedFile("project/scenes/cave.scene"), text);
}
