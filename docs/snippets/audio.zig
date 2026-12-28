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
    return b;
}

test "audio: a sound ends, a stream fades out and its handle goes stale" {
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    var dir_buf: [64]u8 = undefined;
    const dir = try std.mem.print(&dir_buf, ".zig-cache/tmp/{s}", .{&tmp.sub_path});
    try tmp.dir.createDirPath(std.testing.io, "audio/sfx");
    try tmp.dir.createDirPath(std.testing.io, "audio/music");
    try tmp.dir.writeFile(std.testing.io, .{ .sub_path = "audio/sfx/hit_0.wav", .data = &wav(64) });
    try tmp.dir.writeFile(std.testing.io, .{ .sub_path = "audio/music/title.mp3", .data = "not decoded without a device" });
    var files: e.fileio.AssetFiles = .{};
    files.setRoot(dir);

    const mixer = try audio.Mixer.create(.{ .gpa = gpa });
    defer mixer.destroy();
    mixer.open(.{ .on = false });
    const music = hitAndMusic(mixer, &files);
    try std.testing.expectEqual(@as(usize, 2), mixer.activeVoices());
    try std.testing.expectEqual(@as(usize, 1), mixer.activeStreams());

    for (0..130) |_| mixer.advance(1.0 / 60.0);
    try std.testing.expectEqual(@as(usize, 0), mixer.activeVoices());
    try std.testing.expect(!mixer.isPlaying(music));
    mixer.setVolumeDb(music, 0);
    try std.testing.expectEqual(@as(usize, 0), mixer.activeStreams());
}

test "audio: an AudioSource in a scene file" {
    const scene = e.scene;
    const text = @embedFile("project/scenes/cave.scene");
    const reg = scene.Registry.init(scene.builtin_components);
    var world = try e.ecs.World.init(.{ .gpa = gpa, .threads = 0, .link = null });
    defer world.deinit();
    var prefabs = scene.Prefabs.init(gpa, &reg, scene.Source.none);
    defer prefabs.deinit();
    var loaded = try scene.loadBytes(&world, &prefabs, "scenes/cave.scene", text, .{});
    defer loaded.deinit();
    const src = world.get(audio.AudioSource, loaded.find(1).?).?;
    try std.testing.expectEqual(audio.Bus.ambience, src.bus);
    try std.testing.expect(!src.play_on_start);
    src.playing = true;

    var out: std.Io.Writer.Allocating = .init(gpa);
    defer out.deinit();
    try scene.save(&world, &prefabs, &out.writer, .{});
    try std.testing.expectEqualStrings(text, out.written());
}
