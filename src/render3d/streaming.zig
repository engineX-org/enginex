//! Asset streaming: models load when the camera comes near and unload when it goes away, on a worker thread, under a
//! memory budget, and their textures start small and gain mips as the camera nears.
//!
//! With `enabled` false (the default) nothing here runs and models load as they always did.
//!
//! The streamed things are the `Mesh3D`s whose `mesh` is a file (not `builtin:`). Each model path is one
//! unit. Its distance is the distance from the camera to the nearest entity that uses it, less the entity's
//! bounding radius, and:
//!
//! - Within `load_radius` the model is read and its images decoded on a pool worker (`jobs.Pool.spawnBackground`,
//!   so a frame never waits for one), then made on the GPU by the main thread, a few megabytes a frame
//!   (`upload_mb_per_frame`). Until then its entities are not drawn: pick a `load_radius` that is larger than the
//!   camera's far plane plus the biggest model, plus what the camera travels while a model loads, and nothing
//!   pops into the view.
//! - Beyond `unload_radius` it is freed with its textures. The gap between the radii is the hysteresis: a camera
//!   that hovers at the border loads and frees nothing.
//! - The memory the streamed models hold (`Asset.bytes`, plus what is decoded and waiting for its upload, plus
//!   the estimate for jobs that run) stays under `memory_budget_mb`. A load that would not fit first frees the
//!   models farthest from the camera that are outside `load_radius`; when nothing is left to free it waits, and
//!   `stats.starved` counts it.
//! - Textures (`streaming_mipmaps`): a model loads with its textures scaled to `initial_texture_size` and gets a
//!   bigger version, made in the background and swapped in, when the nearest entity needs it: a texture is kept
//!   at least `mip_margin` times larger than the object looks on the screen, so the levels the GPU samples are
//!   in it and the swap changes no pixel. Textures never shrink while the model stays.
//!
//! Models that something else loaded (`Models.load`, a collider) stay where they are and are not counted.
const builtin = @import("builtin");
const clock = @import("../clock.zig");
const log = @import("../log.zig");
const sokol = @import("sokol");
const std = @import("std");
const stm = sokol.time;
const assets = @import("assets.zig");
const Assets = @import("../Assets.zig");
const cam3d = @import("../camera3d.zig");
const comps = @import("components.zig");
const ecs = @import("../ecs/ecs.zig");
const fileio = @import("../fileio.zig");
const jobs = @import("../ecs/jobs.zig");
const m3 = @import("../math3d.zig");
const model_import = @import("model_import.zig");
const profiler = @import("../profiler.zig");
const tr = @import("../transform.zig");

const Mesh3D = comps.Mesh3D;
const Vec3 = m3.Vec3;
const alloc = fileio.alloc;

pub const Settings = struct {
    enabled: bool = false,
    /// What the streamed models may hold: their CPU data, buffers and textures, and what waits for its upload.
    memory_budget_mb: f32 = 512,
    /// A model loads when the nearest entity that uses it is this close (metres, from its surface).
    load_radius: f32 = 150,
    /// A model unloads when the nearest entity is farther than this. At least `load_radius`.
    unload_radius: f32 = 200,
    /// Models and texture upgrades that read or decode at the same time.
    max_jobs: u32 = 2,
    /// Textures start at `initial_texture_size` and grow with the camera.
    streaming_mipmaps: bool = true,
    initial_texture_size: u32 = 256,
    min_texture_size: u32 = 64,
    /// A texture is kept this many times larger than the object looks on the screen (a power of two works best).
    mip_margin: f32 = 2,
    /// The most the main thread uploads to the GPU in one update; one model or image always goes through.
    upload_mb_per_frame: f32 = 8,
};

pub const Stats = struct {
    /// Streamed models on the GPU and what they hold.
    loaded: u32 = 0,
    resident_bytes: usize = 0,
    /// Decoded in the background, waiting for the main thread.
    staged_bytes: usize = 0,
    /// The estimate for jobs that still run.
    reserved_bytes: usize = 0,
    /// The most `resident_bytes + staged_bytes` was.
    peak_bytes: usize = 0,
    /// Jobs running or waiting for their upload.
    in_flight: u32 = 0,
    loads: u32 = 0,
    unloads: u32 = 0,
    upgrades: u32 = 0,
    failed: u32 = 0,
    /// Times a wanted model or upgrade did not fit in the budget.
    starved: u32 = 0,
    /// Jobs that ran on the main thread because the pool has no workers.
    inline_jobs: u32 = 0,
    /// Wall milliseconds of the last update of the main thread, and the largest.
    update_ms: f32 = 0,
    update_ms_max: f32 = 0,
    /// The same in milliseconds of CPU time of the main thread: a machine that is busy with other things
    /// stretches the wall time of an update, not this.
    update_cpu_ms: f32 = 0,
    update_cpu_ms_max: f32 = 0,
    /// The longest a job spent reading and decoding, on its worker.
    job_ms_max: f32 = 0,
    /// The longest the main thread spent putting one model on the GPU.
    finish_ms_max: f32 = 0,
};

const Timespec = extern struct { sec: c_long, nsec: c_long };

/// CPU time of the calling thread in nanoseconds; the wall clock where the platform has no thread clock here.
fn cpuNs() u64 {
    const id: c_int = switch (builtin.os.tag) {
        .macos, .ios, .tvos, .watchos => 16,
        .linux => 3,
        else => return @intFromFloat(stm.ns(stm.now())),
    };
    const C = struct {
        extern "c" fn clock_gettime(clk: c_int, ts: *Timespec) c_int;
    };
    var ts: Timespec = undefined;
    if (C.clock_gettime(id, &ts) != 0) return 0;
    return @as(u64, @intCast(ts.sec)) * 1_000_000_000 + @as(u64, @intCast(ts.nsec));
}

const Phase = enum { absent, loading, ready, failed };

const Entry = struct {
    path: []u8,
    forgotten: bool = false,
    phase: Phase = .absent,
    handle: assets.Handle = assets.invalid,
    /// Loaded by something else: never unloaded, never upgraded.
    pinned: bool = false,
    /// This update: the nearest surface distance of an entity, how big the largest looks on the screen in pixels,
    /// and how many entities use the model.
    dist: f32 = std.math.inf(f32),
    need_px: f32 = 0,
    users: u32 = 0,
    radius: f32 = 0,
    known_bytes: usize = 0,
    job: ?*Job = null,
    cooldown: u32 = 0,
    evict: bool = false,
    /// Set by the last update: an entity that uses the model is within `load_radius`.
    wanted: bool = false,
};

const Kind = enum { load, upgrade };

const Job = struct {
    models: *const assets.Models,
    kind: Kind,
    entry: *Entry,
    cap: u32,
    reserved: usize,
    /// A load: the model staged by the worker. An upgrade: the model to give bigger textures.
    asset: ?*assets.Asset = null,
    mips: []?assets.Mipped = &.{},
    next_image: u32 = 0,
    staged: usize = 0,
    ns: u64 = 0,
    diag: assets.ModelDiag = .{},
    done: std.atomic.Value(u32) = .init(0),
};

const Cand = struct { e: *Entry, dist: f32 };

const Scratch = struct {
    cands: std.ArrayList(Cand) = .empty,

    pub fn deinit(s: *Scratch) void {
        s.cands.deinit(alloc);
    }
};

const Scan = struct { streamer: *Streamer, focus: Vec3, view_scale: f32, lead: f32 };

fn isBuiltin(path: []const u8) bool {
    return std.mem.startsWith(u8, path, "builtin:");
}

/// An entity that distance culling keeps out of the picture (past `visibility_range_end`, and past its shadow
/// distance if it casts shadows) needs its model only once the camera comes within `lead` of the range, where
/// `lead` is what `load_radius` has beyond the camera's far plane. Entities with no range are always in.
fn outOfRange(sc: *const Scan, mr: *const Mesh3D, dc: f32) bool {
    if (mr.visibility_range_end <= 0) return false;
    if (dc <= mr.visibility_range_end + mr.visibility_range_end_margin + sc.lead) return false;
    if (!mr.cast_shadows) return true;
    return mr.shadow_distance > 0 and dc > mr.shadow_distance + mr.shadow_distance_margin + sc.lead;
}

fn finishScan(e: *Entry, mr: *Mesh3D, forgets: u32) void {
    switch (e.phase) {
        .ready => {
            if (mr.rt.asset != e.handle) mr.rt.asset = e.handle;
        },
        .failed => {
            mr.rt.failed = true;
            mr.rt.failed_at = forgets;
        },
        .absent, .loading => {
            if (mr.rt.asset != assets.invalid) mr.rt.asset = assets.invalid;
        },
    }
}

fn pow2Ceil(x: f32) u32 {
    const v: u32 = @intFromFloat(std.math.clamp(@ceil(x), 1, 1 << 16));
    return std.math.ceilPowerOfTwo(u32, v) catch 1 << 16;
}

fn texBytes(a: *const assets.Asset) usize {
    var n: usize = 0;
    for (a.tex_srgb) |t| n += t.bytes;
    for (a.tex_linear) |t| n += t.bytes;
    return n;
}

// ------------------------------------------------------------------------------ jobs

fn jobFn(ctx: *anyopaque, _: u32, _: u32) void {
    const j: *Job = @ptrCast(@alignCast(ctx));
    const t0 = stm.now();
    switch (j.kind) {
        .load => {
            j.asset = j.models.stage(j.entry.path, j.cap, &j.diag);
            if (j.asset) |a| j.staged = assets.stagedBytes(a);
        },
        .upgrade => {
            const a = j.asset.?;
            j.models.decodeUpgrade(a, j.cap, j.mips);
            for (j.mips) |m| if (m) |mm| {
                j.staged += mm.data.len;
            };
        },
    }
    j.ns = stm.since(t0);
    j.done.store(1, .release);
}

/// A job that did not start: back to what the entry was.
fn cancelJob(j: *Job) void {
    if (j.kind == .load) j.entry.phase = .absent;
    freeJob(j);
}

fn freeJob(j: *Job) void {
    if (j.mips.len > 0) {
        assets.dropUpgrade(j.mips);
        alloc.free(j.mips);
    }
    j.entry.job = null;
    alloc.destroy(j);
}

fn byDist(_: void, a: Cand, b: Cand) bool {
    return a.dist < b.dist;
}

pub const Streamer = struct {
    owner: *Assets,
    settings: Settings = .{},
    stats: Stats = .{},
    focus_override: ?Vec3 = null,
    entries: std.ArrayList(*Entry) = .empty,
    by_path: std.StringHashMapUnmanaged(u32) = .empty,
    running: std.ArrayList(*Job) = .empty,

    /// Streams around `p` instead of the camera (a map screen, a cut scene); null goes back to the camera.
    pub fn setFocus(st: *Streamer, p: ?Vec3) void {
        st.focus_override = p;
    }

    /// True when, as of the last update, an entity that uses the model at `path` is within `load_radius`: the
    /// model is wanted, whether or not a job could start yet. For checks.
    pub fn wanted(st: *const Streamer, path: []const u8) bool {
        const idx = st.by_path.get(path) orelse return false;
        return st.entries.items[idx].wanted;
    }

    /// True while a model with an entity within `max_dist` metres is not yet there at the quality its distance
    /// asks for: not loaded, a job running or textures that are to grow. A camera that waits for this to turn false
    /// before it moves nearer cannot see a model pop in, whatever the speed of the workers. For checks.
    pub fn pending(st: *const Streamer, max_dist: f32) bool {
        for (st.entries.items) |e| {
            if (e.users == 0 or e.dist > max_dist) continue;
            switch (e.phase) {
                .absent, .loading => return true,
                .failed => {},
                .ready => {
                    if (e.job != null) return true;
                    if (st.settings.streaming_mipmaps and !e.pinned and st.wantCap(e) > st.owner.models.get(e.handle).tex_cap) return true;
                },
            }
        }
        return false;
    }

    /// Makes the next entity that uses the model file `rel`, a file below the folder `rel`, or the model whose
    /// sidecar is `rel`, load it from the disk again. What is already loaded stays for the entities that use it.
    pub fn forget(st: *Streamer, rel: []const u8) void {
        const settings_of = model_import.modelOf(rel);
        for (st.entries.items) |e| {
            const named = if (settings_of) |model| std.mem.eql(u8, e.path, model) else false;
            if (e.forgotten or !(named or fileio.isOrBelow(e.path, rel))) continue;
            e.forgotten = true;
            _ = st.by_path.remove(e.path);
        }
    }

    /// True for a mesh the streamer owns while streaming is on: the normal loader leaves it alone.
    pub fn holds(st: *const Streamer, path: []const u8) bool {
        return st.settings.enabled and !std.mem.startsWith(u8, path, "builtin:");
    }

    fn entryFor(st: *Streamer, mr: *Mesh3D) *Entry {
        if (mr.rt.stream < st.entries.items.len) {
            const e = st.entries.items[mr.rt.stream];
            if (!e.forgotten and std.mem.eql(u8, e.path, mr.mesh)) return e;
        }
        const idx: u32 = if (st.by_path.get(mr.mesh)) |i| i else blk: {
            const e = alloc.create(Entry) catch @panic("oom");
            e.* = .{ .path = alloc.dupe(u8, mr.mesh) catch @panic("oom") };
            if (st.owner.models.find(e.path)) |h| {
                if (!st.owner.models.get(h).streamed) {
                    e.phase = .ready;
                    e.handle = h;
                    e.pinned = true;
                }
            }
            st.entries.append(alloc, e) catch @panic("oom");
            st.by_path.put(alloc, e.path, @intCast(st.entries.items.len - 1)) catch @panic("oom");
            break :blk @intCast(st.entries.items.len - 1);
        };
        mr.rt.stream = idx;
        return st.entries.items[idx];
    }

    fn budgetBytes(st: *const Streamer) usize {
        return @intFromFloat(@max(st.settings.memory_budget_mb, 0) * 1024 * 1024);
    }

    fn resident(st: *const Streamer) usize {
        var n: usize = 0;
        for (st.entries.items) |e| if (e.phase == .ready and !e.pinned and st.owner.models.alive(e.handle)) {
            n += st.owner.models.get(e.handle).bytes;
        };
        return n;
    }

    fn pendingFree(st: *const Streamer) usize {
        var n: usize = 0;
        for (st.entries.items) |e| if (e.evict and e.phase == .ready) {
            n += st.owner.models.get(e.handle).bytes;
        };
        return n;
    }

    fn committed(st: *const Streamer) usize {
        var n = st.resident();
        for (st.running.items) |j| if (j.done.load(.acquire) != 0) {
            n += j.staged;
        };
        return n;
    }

    fn stagedAndReserved(st: *const Streamer) struct { staged: usize, reserved: usize } {
        var s: usize = 0;
        var r: usize = 0;
        for (st.running.items) |j| {
            if (j.done.load(.acquire) != 0) s += j.staged else r += j.reserved;
        }
        return .{ .staged = s, .reserved = r };
    }

    fn unloadEntry(st: *Streamer, e: *Entry) void {
        std.debug.assert(e.phase == .ready and !e.pinned and e.job == null);
        e.known_bytes = st.owner.models.get(e.handle).bytes;
        st.owner.models.unload(e.handle);
        e.handle = assets.invalid;
        e.phase = .absent;
        e.evict = false;
        st.stats.unloads += 1;
    }

    fn farthestVictim(st: *const Streamer, o: struct { min_dist: f32, skip_marked: bool }) ?*Entry {
        var best: ?*Entry = null;
        for (st.entries.items) |e| {
            if (e.phase != .ready or e.pinned or e.job != null or !st.owner.models.alive(e.handle)) continue;
            if (o.skip_marked and e.evict) continue;
            if (e.users > 0 and e.dist <= o.min_dist) continue;
            if (best == null or e.dist > best.?.dist) best = e;
        }
        return best;
    }

    fn wantCap(st: *const Streamer, e: *const Entry) u32 {
        const lo = @min(st.settings.min_texture_size, st.owner.models.max_texture_size);
        return std.math.clamp(pow2Ceil(e.need_px * st.settings.mip_margin), lo, st.owner.models.max_texture_size);
    }

    fn initialCap(st: *const Streamer) u32 {
        if (!st.settings.streaming_mipmaps) return st.owner.models.max_texture_size;
        return @min(st.settings.initial_texture_size, st.owner.models.max_texture_size);
    }

    fn startJob(st: *Streamer, o: struct { pool: ?*jobs.Pool, inline_ran: *bool, kind: Kind, e: *Entry, cap: u32, reserved: usize }) void {
        const j = alloc.create(Job) catch @panic("oom");
        j.* = .{ .models = &st.owner.models, .kind = o.kind, .entry = o.e, .cap = o.cap, .reserved = o.reserved };
        if (o.kind == .upgrade) {
            const a = st.owner.models.get(o.e.handle);
            j.asset = a;
            j.mips = alloc.alloc(?assets.Mipped, a.model.images.len) catch @panic("oom");
            @memset(j.mips, null);
        } else o.e.phase = .loading;
        o.e.job = j;
        const workers = if (o.pool) |p| p.n_workers else 0;
        if (workers > 0) {
            if (!o.pool.?.spawnBackground(j, jobFn)) {
                cancelJob(j);
                return;
            }
            st.running.append(alloc, j) catch @panic("oom");
        } else {
            if (o.inline_ran.*) {
                cancelJob(j);
                return;
            }
            o.inline_ran.* = true;
            st.running.append(alloc, j) catch @panic("oom");
            jobFn(j, 0, 0);
            st.stats.inline_jobs += 1;
        }
    }

    fn finishLoad(st: *Streamer, j: *Job, spent: *usize) bool {
        const e = j.entry;
        const a = j.asset orelse {
            log.err("render3d: streaming: cannot load model '{s}': {s}\n", .{ e.path, std.mem.trimEnd(u8, j.diag.message(), "\n") });
            e.phase = .failed;
            st.stats.failed += 1;
            return true;
        };
        const budget = st.budgetBytes();
        while (st.committed() > budget) {
            const v = st.farthestVictim(.{ .min_dist = st.settings.load_radius, .skip_marked = false }) orelse break;
            st.unloadEntry(v);
        }
        if (st.committed() > budget) {
            st.owner.models.discard(a);
            j.asset = null;
            e.phase = .absent;
            e.cooldown = 30;
            st.stats.starved += 1;
            return true;
        }
        const t0 = stm.now();
        defer st.stats.finish_ms_max = @max(st.stats.finish_ms_max, @as(f32, @floatCast(stm.ms(stm.since(t0)))));
        const h = st.owner.models.finish(a) orelse {
            j.asset = null;
            e.phase = .failed;
            st.stats.failed += 1;
            return true;
        };
        j.asset = null;
        const ga = st.owner.models.get(h);
        e.handle = h;
        e.phase = .ready;
        e.known_bytes = ga.bytes;
        const ext = ga.model.bounds.extents();
        e.radius = ext.length();
        st.stats.loads += 1;
        spent.* += ga.bytes;
        return true;
    }

    fn finishUpgrade(st: *Streamer, j: *Job, spent: *usize, limit: usize) bool {
        const a = st.owner.models.get(j.entry.handle);
        if (j.next_image == 0) {
            const budget = st.budgetBytes();
            while (st.committed() > budget) {
                const v = st.farthestVictim(.{ .min_dist = st.settings.load_radius, .skip_marked = false }) orelse break;
                st.unloadEntry(v);
            }
            if (st.committed() > budget) {
                assets.dropUpgrade(j.mips);
                @memset(j.mips, null);
                j.staged = 0;
                j.entry.cooldown = 30;
                st.stats.starved += 1;
                return true;
            }
        }
        var i = j.next_image;
        while (i < j.mips.len) : (i += 1) {
            const mp = j.mips[i] orelse continue;
            if (spent.* >= limit and spent.* > 0) {
                j.next_image = i;
                return false;
            }
            j.mips[i] = null;
            spent.* += mp.data.len;
            j.staged -|= mp.data.len;
            st.owner.models.swapTexture(a, @intCast(i), mp);
        }
        a.tex_cap = j.cap;
        st.stats.upgrades += 1;
        return true;
    }

    fn pump(st: *Streamer) void {
        for (st.entries.items) |e| {
            if (e.phase != .ready or e.pinned or e.job != null) continue;
            if (e.evict or (e.dist > st.settings.unload_radius)) st.unloadEntry(e);
        }
        const limit: usize = @intFromFloat(@max(st.settings.upload_mb_per_frame, 0) * 1024 * 1024);
        var spent: usize = 0;
        var i: usize = 0;
        while (i < st.running.items.len) {
            const j = st.running.items[i];
            if (j.done.load(.acquire) == 0) {
                i += 1;
                continue;
            }
            if (spent >= limit and spent > 0) break;
            st.stats.job_ms_max = @max(st.stats.job_ms_max, @as(f32, @floatCast(stm.ms(j.ns))));
            const over = switch (j.kind) {
                .load => st.finishLoad(j, &spent),
                .upgrade => st.finishUpgrade(j, &spent, limit),
            };
            if (!over) break;
            _ = st.running.swapRemove(i);
            freeJob(j);
        }
    }

    fn startJobs(st: *Streamer, w: *ecs.World) void {
        const pool = w.pool;
        var inline_ran = false;
        if (w.resource(Scratch) == null) w.insertResource(Scratch{});
        const cands = &w.resource(Scratch).?.cands;
        cands.clearRetainingCapacity();
        for (st.entries.items) |e| {
            if (e.cooldown > 0) e.cooldown -= 1;
            e.wanted = e.users > 0 and e.dist <= st.settings.load_radius;
            if (e.users == 0 or e.job != null or e.dist > st.settings.load_radius) continue;
            switch (e.phase) {
                .absent => if (e.cooldown == 0) cands.append(alloc, .{ .e = e, .dist = e.dist }) catch return,
                .ready => if (st.settings.streaming_mipmaps and !e.pinned and e.cooldown == 0) {
                    if (st.wantCap(e) > st.owner.models.get(e.handle).tex_cap) cands.append(alloc, .{ .e = e, .dist = e.dist }) catch return;
                },
                else => {},
            }
        }
        std.mem.sort(Cand, cands.items, {}, byDist);
        for (cands.items) |c| {
            if (st.running.items.len >= @max(st.settings.max_jobs, 1)) break;
            const e = c.e;
            const budget = st.budgetBytes();
            var need: usize = 0;
            var cap: u32 = 0;
            if (e.phase == .absent) {
                need = if (e.known_bytes > 0) e.known_bytes else (st.owner.files.size(e.path) orelse 0) * 2;
                cap = st.initialCap();
            } else {
                const a = st.owner.models.get(e.handle);
                cap = st.wantCap(e);
                const grow = @as(f32, @floatFromInt(cap)) / @as(f32, @floatFromInt(@max(a.tex_cap, 1)));
                need = @intFromFloat(@as(f32, @floatFromInt(texBytes(a))) * @min(grow * grow, 16));
            }
            const sr = st.stagedAndReserved();
            const used = st.resident() + sr.staged + sr.reserved;
            var free_after = used -| st.pendingFree();
            while (free_after + need > budget) {
                const v = st.farthestVictim(.{ .min_dist = st.settings.load_radius, .skip_marked = true }) orelse break;
                v.evict = true;
                free_after -|= st.owner.models.get(v.handle).bytes;
            }
            if (free_after + need > budget) {
                st.stats.starved += 1;
                continue;
            }
            st.startJob(.{ .pool = pool, .inline_ran = &inline_ran, .kind = if (e.phase == .absent) .load else .upgrade, .e = e, .cap = cap, .reserved = need });
        }
    }

    fn sumUp(st: *Streamer) void {
        var res: usize = 0;
        var n: u32 = 0;
        for (st.entries.items) |e| if (e.phase == .ready and !e.pinned and st.owner.models.alive(e.handle)) {
            res += st.owner.models.get(e.handle).bytes;
            n += 1;
        };
        const sr = st.stagedAndReserved();
        st.stats.loaded = n;
        st.stats.resident_bytes = res;
        st.stats.staged_bytes = sr.staged;
        st.stats.reserved_bytes = sr.reserved;
        st.stats.in_flight = @intCast(st.running.items.len);
        st.stats.peak_bytes = @max(st.stats.peak_bytes, res + sr.staged);
    }

    /// One streaming step, from the renderer's resolve system, before the models of this update resolve. `view_h` is the
    /// height of the canvas the world is drawn on (`Gfx.frame.canvas.y`); null for a world nothing draws, whose textures stay
    /// at their smallest size.
    pub fn update(st: *Streamer, w: *ecs.World, view_h: ?f32) void {
        if (!st.settings.enabled) return;
        const t0 = stm.now();
        const c0 = cpuNs();
        const z = profiler.zone("render3d.streaming");
        defer z.end();
        for (st.entries.items) |e| {
            if (e.phase == .ready and !st.owner.models.alive(e.handle)) {
                e.phase = .absent;
                e.handle = assets.invalid;
                e.evict = false;
            }
        }
        st.pump();
        const view = cam3d.current(w);
        const half_tan = @tan(@max(view.fov, 0.01) * 0.5);
        var sc: Scan = .{ .streamer = st, .focus = st.focus_override orelse view.pos, .view_scale = if (view_h) |h| h / (2 * half_tan) else 0, .lead = @max(st.settings.load_radius - view.far, 0) };
        for (st.entries.items) |e| {
            e.dist = std.math.inf(f32);
            e.need_px = 0;
            e.users = 0;
        }
        w.query(.{ *Mesh3D, tr.GlobalTransform3D }).eachCtx(&sc, scanOne);
        st.startJobs(w);
        st.sumUp();
        const ms: f32 = @floatCast(stm.ms(stm.since(t0)));
        st.stats.update_ms = ms;
        st.stats.update_ms_max = @max(st.stats.update_ms_max, ms);
        st.stats.update_cpu_ms = @as(f32, @floatFromInt(cpuNs() -| c0)) / 1e6;
        st.stats.update_cpu_ms_max = @max(st.stats.update_cpu_ms_max, st.stats.update_cpu_ms);
        if (profiler.enabled) {
            profiler.counter("stream.resident_mb", @as(f32, @floatFromInt(st.stats.resident_bytes)) / (1024 * 1024));
            profiler.counter("stream.in_flight", st.stats.in_flight);
        }
    }

    /// Waits for the jobs, frees the table and the models that were staged. Call before the models unload.
    pub fn deinit(st: *Streamer) void {
        for (st.running.items) |j| {
            while (j.done.load(.acquire) == 0) std.atomic.spinLoopHint();
            if (j.kind == .load) {
                if (j.asset) |a| st.owner.models.discard(a);
                j.asset = null;
            }
            freeJob(j);
        }
        st.running.deinit(alloc);
        st.running = .empty;
        for (st.entries.items) |e| {
            alloc.free(e.path);
            alloc.destroy(e);
        }
        st.entries.deinit(alloc);
        st.entries = .empty;
        st.by_path.deinit(alloc);
        st.by_path = .empty;
        st.stats = .{};
        st.focus_override = null;
    }
};

fn scanOne(sc: *Scan, mr: *Mesh3D, g: tr.GlobalTransform3D) void {
    if (mr.mesh.len == 0 or mr.rt.failed or isBuiltin(mr.mesh)) return;
    const e = sc.streamer.entryFor(mr);
    e.users += 1;
    const sx = @max(@abs(g.scale.x), @max(@abs(g.scale.y), @abs(g.scale.z)));
    const r = e.radius * sx;
    const dc = g.pos.sub(sc.focus).length();
    const ds = @max(dc - r, 0);
    if (outOfRange(sc, mr, dc)) return finishScan(e, mr, sc.streamer.owner.models.forgets);
    e.dist = @min(e.dist, ds);
    if (r > 0) e.need_px = @max(e.need_px, 2 * r * sc.view_scale / @max(ds, 0.25));
    finishScan(e, mr, sc.streamer.owner.models.forgets);
}

// ------------------------------------------------------------------------------ tests

const testing = std.testing;
const render = @import("render.zig");

extern "c" fn usleep(us: c_uint) c_int;

/// A file system that has a slow copy of one model under every name `m<n>.glb`.
const FakeIo = struct {
    rig: []u8,
    reads: std.atomic.Value(u32) = .init(0),

    fn holds(rel: []const u8) bool {
        return std.mem.startsWith(u8, rel, "m") and std.mem.endsWith(u8, rel, ".glb");
    }

    fn read(ctx: ?*anyopaque, rel: []const u8) ?[]u8 {
        const self: *FakeIo = @ptrCast(@alignCast(ctx.?));
        if (!holds(rel)) return null;
        _ = self.reads.fetchAdd(1, .monotonic);
        _ = usleep(4000);
        return alloc.dupe(u8, self.rig) catch null;
    }

    fn size(ctx: ?*anyopaque, rel: []const u8) ?u64 {
        const self: *FakeIo = @ptrCast(@alignCast(ctx.?));
        if (!holds(rel)) return null;
        return self.rig.len;
    }

    fn open(ctx: ?*anyopaque, rel: []const u8) ?*anyopaque {
        const self: *FakeIo = @ptrCast(@alignCast(ctx.?));
        return if (holds(rel)) self else null;
    }

    fn readAt(_: ?*anyopaque, file: *anyopaque, offset: u64, out: []u8) usize {
        const self: *FakeIo = @ptrCast(@alignCast(file));
        return fileio.copyAt(self.rig, offset, out);
    }
};

const names = [_][]const u8{ "m0.glb", "m1.glb", "m2.glb", "m3.glb", "m4.glb", "m5.glb", "m6.glb", "m7.glb", "m8.glb", "m9.glb" };

fn walkTo(w: *ecs.World, st: *Streamer, x: f32) !void {
    st.setFocus(Vec3.v(x, 0, 0));
    var tries: u32 = 0;
    while (tries < 100_000) : (tries += 1) {
        w.update(1.0 / 60.0);
        if (st.stats.in_flight == 0 and tries > 1) break;
        _ = usleep(1000);
    }
    try testing.expect(st.stats.in_flight == 0);
}

fn expectNear(w: *ecs.World, ents: []const ecs.Entity, x: f32, radius_in: f32, radius_out: f32) !void {
    for (ents, 0..) |en, i| {
        const mr = w.get(Mesh3D, en).?;
        const d = @abs(@as(f32, @floatFromInt(i)) * 100 - x);
        if (d <= radius_in) try testing.expect(mr.rt.asset != assets.invalid);
        if (d > radius_out) try testing.expect(mr.rt.asset == assets.invalid);
    }
}

test "streaming: models load in the background, unload behind the camera and stay under the budget" {
    clock.ensure();
    var io: FakeIo = .{ .rig = fileio.readFile("src/testdata/models/rig.glb") orelse return error.SkipZigTest };
    defer alloc.free(io.rig);
    const loaded = try Assets.create(.{ .gpa = testing.allocator, .io = .{ .ctx = &io, .read = FakeIo.read, .size = FakeIo.size, .open = FakeIo.open, .readAt = FakeIo.readAt } });
    defer loaded.destroy();
    var link: ecs.RunLink = .{ .gpa = testing.allocator, .assets = loaded };
    defer link.deinit();
    const st = &loaded.streaming;
    const stats = &st.stats;

    var w = try ecs.World.init(.{ .gpa = testing.allocator, .threads = 3, .link = &link });
    defer w.deinit();
    tr.install3D(&w);
    cam3d.install(&w);
    render.install(&w);
    _ = w.spawn(.{ tr.Transform3D{}, comps.Camera3D{ .far = 100 } });
    var ents: [10]ecs.Entity = undefined;
    for (&ents, 0..) |*en, i| {
        en.* = w.spawn(.{ tr.Transform3D{ .pos = Vec3.v(@as(f32, @floatFromInt(i)) * 100, 0, 0) }, Mesh3D{ .mesh = names[i] } });
    }

    st.settings = .{ .enabled = true, .load_radius = 150, .unload_radius = 200 };
    // What a model holds depends on the platform's allocator, so the budget is counted in models: room for the
    // four that are within the load radius at once, and not for a fifth.
    try walkTo(&w, st, -100);
    try testing.expectEqual(@as(u32, 1), stats.loaded);
    st.settings.memory_budget_mb = 4.5 * @as(f32, @floatFromInt(stats.resident_bytes)) / (1024 * 1024);
    var x: f32 = 0;
    var most: u32 = 0;
    while (x <= 900) : (x += 25) {
        try walkTo(&w, st, x);
        try testing.expect(stats.resident_bytes + stats.staged_bytes <= st.budgetBytes());
        most = @max(most, stats.loaded);
        // Everything within the load radius is there, nothing beyond the unload radius is held.
        try expectNear(&w, &ents, x, 150, 200);
    }
    log.debug("streaming test: {d} loads, {d} unloads, at most {d} loaded, peak {d} bytes of {d}\n", .{ stats.loads, stats.unloads, most, stats.peak_bytes, st.budgetBytes() });
    try testing.expectEqual(@as(u32, 0), stats.starved);
    try testing.expect(stats.unloads >= 6);
    try testing.expect(stats.loads >= 10);
    try testing.expect(most >= 3 and most <= 4);
    try testing.expectEqual(stats.loads, io.reads.load(.monotonic));

    // Far from everything, everything is freed.
    st.setFocus(Vec3.v(5000, 0, 0));
    w.update(1.0 / 60.0);
    w.update(1.0 / 60.0);
    try testing.expectEqual(@as(u32, 0), stats.loaded);
    try testing.expectEqual(@as(usize, 0), stats.resident_bytes);
}

test "streaming: a mesh that distance culling keeps out of the picture is not loaded until the camera is near its range" {
    clock.ensure();
    var io: FakeIo = .{ .rig = fileio.readFile("src/testdata/models/rig.glb") orelse return error.SkipZigTest };
    defer alloc.free(io.rig);
    const loaded = try Assets.create(.{ .gpa = testing.allocator, .io = .{ .ctx = &io, .read = FakeIo.read, .size = FakeIo.size, .open = FakeIo.open, .readAt = FakeIo.readAt } });
    defer loaded.destroy();
    var link: ecs.RunLink = .{ .gpa = testing.allocator, .assets = loaded };
    defer link.deinit();
    const st = &loaded.streaming;
    const stats = &st.stats;

    var w = try ecs.World.init(.{ .gpa = testing.allocator, .threads = 3, .link = &link });
    defer w.deinit();
    tr.install3D(&w);
    cam3d.install(&w);
    render.install(&w);
    _ = w.spawn(.{ tr.Transform3D{}, comps.Camera3D{ .far = 100 } });
    const culled = w.spawn(.{ tr.Transform3D{}, Mesh3D{ .mesh = "m0.glb", .cast_shadows = false, .visibility_range_end = 40 } });
    const plain = w.spawn(.{ tr.Transform3D{}, Mesh3D{ .mesh = "m1.glb", .cast_shadows = false } });

    // The lead is 150 - 100 m: the model of a mesh with a range of 40 m loads 90 m from it.
    st.settings = .{ .enabled = true, .memory_budget_mb = 1, .load_radius = 150, .unload_radius = 200 };
    st.setFocus(Vec3.v(120, 0, 0));
    for (0..100_000) |_| {
        w.update(1.0 / 60.0);
        _ = usleep(1000);
        if (stats.in_flight == 0 and stats.loaded >= 1) break;
    }
    for (0..3) |_| w.update(1.0 / 60.0);
    try testing.expect(w.get(Mesh3D, plain).?.rt.asset != assets.invalid);
    try testing.expect(w.get(Mesh3D, culled).?.rt.asset == assets.invalid);

    st.setFocus(Vec3.v(80, 0, 0));
    for (0..100_000) |_| {
        w.update(1.0 / 60.0);
        _ = usleep(1000);
        if (stats.in_flight == 0 and stats.loaded >= 2) break;
    }
    for (0..3) |_| w.update(1.0 / 60.0);
    try testing.expect(w.get(Mesh3D, culled).?.rt.asset != assets.invalid);
}
