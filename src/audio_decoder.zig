//! Decoders for the audio files the mixer reads: WAV, MP3 (dr_mp3) and OGG Vorbis (stb_vorbis). A `Decoder` hands
//! out interleaved `f32` frames at the file's own sample rate, one or two channels.
//!
//! A WAV and an MP3 read their file in chunks through an open `fileio.File`, so a long one never sits in memory
//! whole. stb_vorbis reads only from memory or a C `FILE`, with no read callback for a `fileio.File`, so an OGG
//! holds its compressed file for as long as the decoder is open.
const c = @import("cdeps");
const fileio = @import("fileio.zig");
const std = @import("std");
const alloc = fileio.alloc;

pub const Format = enum {
    wav,
    mp3,
    ogg,

    /// The format the extension `wav`, `mp3` or `ogg` names, in any case; null for any other extension.
    pub fn ofPath(path: []const u8) ?Format {
        const dot = std.mem.findScalarLast(u8, path, '.') orelse return null;
        const ext = path[dot + 1 ..];
        if (std.ascii.eqlIgnoreCase(ext, "wav")) return .wav;
        if (std.ascii.eqlIgnoreCase(ext, "mp3")) return .mp3;
        if (std.ascii.eqlIgnoreCase(ext, "ogg")) return .ogg;
        return null;
    }
};

pub const Error = error{
    /// The file cannot be found or read.
    FileNotFound,
    /// The extension is not `.wav`, `.mp3` or `.ogg`.
    UnsupportedFormat,
    /// A WAV that is not 8, 16, 24 or 32-bit integer PCM, or 32 or 64-bit float.
    UnsupportedWavEncoding,
    /// A file with no channels or more than two.
    UnsupportedChannels,
    /// The bytes are not a file of the format their extension names.
    Corrupt,
    OutOfMemory,
};

const WavEncoding = enum {
    u8,
    i16,
    i24,
    i32,
    f32,
    f64,

    fn bytes(e: WavEncoding) usize {
        return switch (e) {
            .u8 => 1,
            .i16 => 2,
            .i24 => 3,
            .i32, .f32 => 4,
            .f64 => 8,
        };
    }

    fn sample(e: WavEncoding, b: []const u8) f32 {
        return switch (e) {
            .u8 => (@as(f32, @floatFromInt(b[0])) - 128.0) / 128.0,
            .i16 => @as(f32, @floatFromInt(std.mem.readInt(i16, b[0..2], .little))) / 32768.0,
            .i24 => @as(f32, @floatFromInt(std.mem.readInt(i24, b[0..3], .little))) / 8388608.0,
            .i32 => @floatCast(@as(f64, @floatFromInt(std.mem.readInt(i32, b[0..4], .little))) / 2147483648.0),
            .f32 => @bitCast(std.mem.readInt(u32, b[0..4], .little)),
            .f64 => @floatCast(@as(f64, @bitCast(std.mem.readInt(u64, b[0..8], .little)))),
        };
    }
};

const Wav = struct {
    encoding: WavEncoding,
    data_at: u64,
    frames: usize,
    at: usize = 0,
};

const Ogg = struct {
    file: []u8,
    vorbis: *c.stb_vorbis,
};

pub const Decoder = struct {
    channels: u32 = 0,
    sample_rate: u32 = 0,
    file: fileio.File = undefined,
    size: u64 = 0,
    mp3_at: u64 = 0,
    body: union(Format) { wav: Wav, mp3: c.drmp3, ogg: Ogg } = undefined,

    /// Opens the file `path` of `files` as a file of `format`, and keeps it open until `deinit`. The decoder must
    /// not move once opened.
    pub fn open(d: *Decoder, o: struct { files: *const fileio.AssetFiles, path: []const u8, format: Format }) Error!void {
        d.* = .{ .size = o.files.size(o.path) orelse return error.FileNotFound };
        d.file = o.files.open(o.path) orelse return error.FileNotFound;
        errdefer d.file.close();
        switch (o.format) {
            .wav => d.body = .{ .wav = try d.parseWav() },
            .mp3 => {
                d.body = .{ .mp3 = undefined };
                if (c.drmp3_init(&d.body.mp3, mp3Read, mp3Seek, mp3Tell, null, d, null) == 0) return error.Corrupt;
                errdefer c.drmp3_uninit(&d.body.mp3);
                d.channels = d.body.mp3.channels;
                d.sample_rate = d.body.mp3.sampleRate;
                if (d.channels == 0 or d.channels > 2) return error.UnsupportedChannels;
            },
            .ogg => {
                const file = try alloc.alloc(u8, @intCast(d.size));
                errdefer alloc.free(file);
                if (d.file.readAt(0, file) != file.len) return error.FileNotFound;
                var code: c_int = 0;
                const v = c.stb_vorbis_open_memory(file.ptr, @intCast(file.len), &code, null) orelse return error.Corrupt;
                errdefer c.stb_vorbis_close(v);
                const info = c.stb_vorbis_get_info(v);
                d.channels = @intCast(info.channels);
                d.sample_rate = info.sample_rate;
                if (d.channels == 0 or d.channels > 2) return error.UnsupportedChannels;
                d.body = .{ .ogg = .{ .file = file, .vorbis = v } };
            },
        }
        if (d.sample_rate == 0) {
            d.closeBody();
            return error.Corrupt;
        }
    }

    pub fn deinit(d: *Decoder) void {
        d.closeBody();
        d.file.close();
    }

    fn closeBody(d: *Decoder) void {
        switch (d.body) {
            .wav => {},
            .mp3 => |*m| c.drmp3_uninit(m),
            .ogg => |o| {
                c.stb_vorbis_close(o.vorbis);
                alloc.free(o.file);
            },
        }
    }

    /// Decodes up to `frames` frames into `out`, which holds `channels` samples per frame. Fewer frames, down to
    /// none, mean the file ended.
    pub fn read(d: *Decoder, out: []f32, frames: usize) usize {
        std.debug.assert(out.len >= frames * d.channels);
        switch (d.body) {
            .wav => |*w| {
                const step = w.encoding.bytes();
                const per_chunk = wav_chunk_bytes / (step * d.channels);
                var raw: [wav_chunk_bytes]u8 = undefined;
                var done: usize = 0;
                while (done < frames and w.at < w.frames) {
                    const n = @min(frames - done, w.frames - w.at, per_chunk);
                    const bytes = raw[0 .. n * d.channels * step];
                    const at = w.data_at + @as(u64, w.at) * d.channels * step;
                    if (d.file.readAt(at, bytes) != bytes.len) {
                        w.at = w.frames;
                        break;
                    }
                    for (out[done * d.channels ..][0 .. n * d.channels], 0..) |*x, i| x.* = switch (w.encoding) {
                        inline else => |e| e.sample(bytes[i * step ..]),
                    };
                    w.at += n;
                    done += n;
                }
                return done;
            },
            .mp3 => |*m| return @intCast(c.drmp3_read_pcm_frames_f32(m, frames, out.ptr)),
            .ogg => |o| return @intCast(c.stb_vorbis_get_samples_float_interleaved(o.vorbis, @intCast(d.channels), out.ptr, @intCast(frames * d.channels))),
        }
    }

    /// Goes back to the first frame. False when the file cannot seek.
    pub fn rewind(d: *Decoder) bool {
        switch (d.body) {
            .wav => |*w| {
                w.at = 0;
                return true;
            },
            .mp3 => |*m| return c.drmp3_seek_to_pcm_frame(m, 0) != 0,
            .ogg => |o| return c.stb_vorbis_seek_start(o.vorbis) != 0,
        }
    }

    fn parseWav(d: *Decoder) Error!Wav {
        var head: [12]u8 = undefined;
        if (d.file.readAt(0, &head) != head.len or !std.mem.eql(u8, head[0..4], "RIFF") or !std.mem.eql(u8, head[8..12], "WAVE")) return error.Corrupt;
        var encoding: ?WavEncoding = null;
        var i: u64 = 12;
        while (i + 8 <= d.size) {
            var chunk: [8]u8 = undefined;
            if (d.file.readAt(i, &chunk) != chunk.len) return error.Corrupt;
            const size: u64 = std.mem.readInt(u32, chunk[4..8], .little);
            const body_at = i + 8;
            if (std.mem.eql(u8, chunk[0..4], "fmt ")) {
                var body: [40]u8 = @splat(0);
                const got = d.file.readAt(body_at, body[0..@min(size, body.len)]);
                if (got < 16) return error.Corrupt;
                var tag = std.mem.readInt(u16, body[0..2], .little);
                d.channels = std.mem.readInt(u16, body[2..4], .little);
                d.sample_rate = std.mem.readInt(u32, body[4..8], .little);
                const bits = std.mem.readInt(u16, body[14..16], .little);
                if (tag == 0xFFFE and got >= 26) tag = std.mem.readInt(u16, body[24..26], .little);
                encoding = switch (tag) {
                    1 => switch (bits) {
                        8 => .u8,
                        16 => .i16,
                        24 => .i24,
                        32 => .i32,
                        else => return error.UnsupportedWavEncoding,
                    },
                    3 => switch (bits) {
                        32 => .f32,
                        64 => .f64,
                        else => return error.UnsupportedWavEncoding,
                    },
                    else => return error.UnsupportedWavEncoding,
                };
            } else if (std.mem.eql(u8, chunk[0..4], "data")) {
                const e = encoding orelse return error.Corrupt;
                if (d.channels == 0 or d.channels > 2) return error.UnsupportedChannels;
                const len = @min(size, d.size - body_at);
                return .{ .encoding = e, .data_at = body_at, .frames = @intCast(len / (e.bytes() * d.channels)) };
            }
            i = body_at + size + (size & 1);
        }
        return error.Corrupt;
    }
};

const wav_chunk_bytes = 4096;

fn mp3Read(user: ?*anyopaque, out: ?*anyopaque, n: usize) callconv(.c) usize {
    const d: *Decoder = @ptrCast(@alignCast(user));
    const got = d.file.readAt(d.mp3_at, @as([*]u8, @ptrCast(out.?))[0..n]);
    d.mp3_at += got;
    return got;
}

fn mp3Seek(user: ?*anyopaque, offset: c_int, origin: c.drmp3_seek_origin) callconv(.c) c.drmp3_bool32 {
    const d: *Decoder = @ptrCast(@alignCast(user));
    const base: i64 = switch (origin) {
        c.DRMP3_SEEK_SET => 0,
        c.DRMP3_SEEK_CUR => @intCast(d.mp3_at),
        else => @intCast(d.size),
    };
    const at = base + offset;
    if (at < 0 or at > d.size) return 0;
    d.mp3_at = @intCast(at);
    return 1;
}

fn mp3Tell(user: ?*anyopaque, cursor: ?*c.drmp3_int64) callconv(.c) c.drmp3_bool32 {
    const d: *Decoder = @ptrCast(@alignCast(user));
    cursor.?.* = @intCast(d.mp3_at);
    return 1;
}
