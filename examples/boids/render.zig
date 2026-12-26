//! Draws the boids as arrowheads into one canvas layer.
//!
//! `Canvas.tri` pushes one vertex at a time. For 10^5 triangles the example reserves the vertex
//! range once with `Canvas.reserveTris` and fills it from the worker pool, one slice of a chunk
//! per job.
const e = @import("enginex");
const sim = @import("sim.zig");
const std = @import("std");

const ecs = e.ecs;
const gfx = e.gfx;
const Vertex = gfx.Vertex;
const Position = sim.Position;
const Velocity = sim.Velocity;

// zlinter-disable-next-line declaration_naming - zlinter cannot resolve a type that comes from a generic call or an alias, so it reads the TitleCase type name as a constant
const Q = ecs.Query(.{ Position, Velocity });
const max_chunks = 2048;
const max_jobs = 8192;
const job_rows = 4096;
const min_len = 9.0;
const len_px = 4.0;

const Job = struct { chunk: u32, lo: u32, hi: u32, first: u32 };

pub const Fill = struct {
    chunks: [max_chunks]Q.Chunk = undefined,
    jobs: [max_jobs]Job = undefined,
    verts: []Vertex = &.{},
    /// Where a boid is drawn: its position minus the part of the last tick not yet shown.
    back: f32 = 0,
    len: f32 = 8,
    half_width: f32 = 3,

    /// Appends one arrowhead per boid to `cv`. `alpha` is the share of the tick shown so far, `dt` the
    /// tick length, `px` the size of a screen pixel in world units.
    pub fn draw(fill: *Fill, o: struct { world: *ecs.World, cv: *gfx.Canvas, alpha: f32, dt: f32, px: f32 }) void {
        const q = o.world.query(.{ Position, Velocity });
        var nchunks: u32 = 0;
        var njobs: u32 = 0;
        var total: u32 = 0;
        var it = q.chunks();
        while (it.next()) |ch| {
            if (nchunks == max_chunks) break;
            fill.chunks[nchunks] = ch;
            var lo: u32 = 0;
            while (lo < ch.n and njobs < max_jobs) {
                const hi = @min(ch.n, lo + job_rows);
                fill.jobs[njobs] = .{ .chunk = nchunks, .lo = lo, .hi = hi, .first = total + lo };
                njobs += 1;
                lo = hi;
            }
            total += ch.n;
            nchunks += 1;
        }
        if (total == 0) return;

        fill.len = @max(min_len, len_px * o.px);
        fill.half_width = fill.len * 0.36;
        fill.back = o.dt * (1.0 - o.alpha);

        fill.verts = o.cv.reserveTris(null, .clamp, total);
        o.world.pool.run(njobs, fill, fillJob);
    }

    fn fillJob(ctx: *anyopaque, idx: u32, _: u32) void {
        const f: *Fill = @ptrCast(@alignCast(ctx));
        const job = f.jobs[idx];
        const ch = f.chunks[job.chunk];
        const ps = ch.slice(Position)[job.lo..job.hi];
        const vs = ch.slice(Velocity)[job.lo..job.hi];
        var out = f.verts[@as(usize, job.first) * 3 ..][0 .. ps.len * 3];
        const len = f.len;
        const hw = f.half_width;
        const back = f.back;
        for (ps, vs) |p, v| {
            const vx = v.v.x;
            const vy = v.v.y;
            const inv = 1.0 / @sqrt(vx * vx + vy * vy + 1e-6);
            const dx = vx * inv;
            const dy = vy * inv;
            const cx = p.p.x - vx * back;
            const cy = p.p.y - vy * back;
            const r = 0.55 + 0.45 * dx;
            const g = 0.55 + 0.45 * (-0.5 * dx - 0.866 * dy);
            const b = 0.55 + 0.45 * (-0.5 * dx + 0.866 * dy);
            out[0] = vert(cx + dx * len, cy + dy * len, 0.35 + 0.65 * r, 0.35 + 0.65 * g, 0.35 + 0.65 * b);
            const tx = cx - dx * len * 0.5;
            const ty = cy - dy * len * 0.5;
            out[1] = vert(tx - dy * hw, ty + dx * hw, r * 0.55, g * 0.55, b * 0.55);
            out[2] = vert(tx + dy * hw, ty - dx * hw, r * 0.55, g * 0.55, b * 0.55);
            out = out[3..];
        }
    }

    inline fn vert(x: f32, y: f32, r: f32, g: f32, b: f32) Vertex {
        return .{ .x = x, .y = y, .u = 0, .v = 0, .r = r, .g = g, .b = b, .a = 1 };
    }
};
