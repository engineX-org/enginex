//! Queries. `Query(.{ *Position, Velocity, ?*Health, With(Enemy), Without(Dead) })`
//!
//!   *T      write access          T / *const T   read access
//!   ?*T     optional write        ?T / ?*const T optional read
//!   With(T) / Without(T)  filters that carry no data
//!
//! A query is a view of a world plus a cache the world owns. In a system it arrives as a
//! parameter; elsewhere `world.query(.{ ... })` returns it. A query caches the archetypes that match, with the column offset of every data term, and only
//! looks at archetypes created since its last use. Iteration never hashes and never allocates.
const arch_mod = @import("archetype.zig");
const cfg = @import("config.zig");
const Commands = @import("commands.zig").Commands;
const prof = @import("prof.zig");
const reg = @import("registry.zig");
const std = @import("std");
const system = @import("system.zig");
const World = @import("world.zig").World;

const Entity = cfg.Entity;
const Mask = cfg.Mask;
const ChunkRef = arch_mod.ChunkRef;

pub fn With(T: type) type {
    return struct {
        pub const ecs_filter = .with;
        // zlinter-disable-next-line declaration_naming - zlinter cannot resolve a type that comes from a generic call or an alias, so it reads the TitleCase type name as a constant
        pub const Type = T;
    };
}

pub fn Without(T: type) type {
    return struct {
        pub const ecs_filter = .without;
        // zlinter-disable-next-line declaration_naming - zlinter cannot resolve a type that comes from a generic call or an alias, so it reads the TitleCase type name as a constant
        pub const Type = T;
    };
}

const Kind = enum { write, read, opt_write, opt_read, with, without };
const Term = struct { T: type, kind: Kind };

fn isContainer(T: type) bool {
    return switch (@typeInfo(T)) {
        .@"struct", .@"union", .@"enum", .@"opaque" => true,
        else => false,
    };
}

fn parseTerm(T: type) Term {
    switch (@typeInfo(T)) {
        .pointer => |p| {
            if (p.size != .one) @compileError("query term must be a single-item pointer: " ++ @typeName(T));
            return .{ .T = p.child, .kind = if (p.attrs.@"const") .read else .write };
        },
        .optional => |o| switch (@typeInfo(o.child)) {
            .pointer => |p| return .{ .T = p.child, .kind = if (p.attrs.@"const") .opt_read else .opt_write },
            else => return .{ .T = o.child, .kind = .opt_read },
        },
        else => {},
    }
    if (comptime isContainer(T) and @hasDecl(T, "ecs_filter")) {
        return .{ .T = T.Type, .kind = if (T.ecs_filter == .with) .with else .without };
    }
    return .{ .T = T, .kind = .read };
}

fn isData(k: Kind) bool {
    return k != .with and k != .without;
}

fn isWriteKind(k: Kind) bool {
    return k == .write or k == .opt_write;
}

fn isOptional(k: Kind) bool {
    return k == .opt_write or k == .opt_read;
}

pub const absent: u32 = std.math.maxInt(u32);

/// What a system needs to know about a query to schedule it.
pub const Access = struct {
    comp_read: Mask = .{},
    comp_write: Mask = .{},
};

pub fn Query(comptime terms: anytype) type {
    const n_terms = terms.len;
    const parsed: [n_terms]Term = comptime blk: {
        var out: [n_terms]Term = undefined;
        for (0..n_terms) |i| out[i] = parseTerm(terms[i]);
        break :blk out;
    };
    const n_data = comptime blk: {
        var n: usize = 0;
        for (parsed) |t| {
            if (isData(t.kind)) n += 1;
        }
        break :blk n;
    };
    const data: [n_data]Term = comptime blk: {
        var out: [n_data]Term = undefined;
        var k: usize = 0;
        for (parsed) |t| {
            if (isData(t.kind)) {
                out[k] = t;
                k += 1;
            }
        }
        break :blk out;
    };

    return struct {
        const Self = @This();
        pub const ecs_query = true;

        pub const Match = struct { arch: u32, offs: [n_data]u32 };

        pub const State = struct {
            matches: std.ArrayList(Match) = .empty,
            /// Archetypes [0, seen) were already tested.
            seen: u32 = 0,
            /// Cumulative piece counts per match, rebuilt by every parEach.
            prefix: std.ArrayList(u32) = .empty,

            pub fn deinit(s: *State, alloc: std.mem.Allocator) void {
                s.matches.deinit(alloc);
                s.prefix.deinit(alloc);
            }
        };

        /// A view: the world it iterates plus a cache the world owns. Cheap to copy.
        world: *World,
        state: *State,

        pub const Cache = State;

        /// Records the components this query reads and writes.
        pub fn access(acc: *Access) void {
            inline for (parsed) |t| {
                if (comptime isData(t.kind)) {
                    const id = reg.components.of(t.T);
                    if (comptime isWriteKind(t.kind)) acc.comp_write.set(id) else acc.comp_read.set(id);
                }
            }
        }

        fn masks() struct { need: Mask, deny: Mask } {
            var need: Mask = .{};
            var deny: Mask = .{};
            inline for (parsed) |t| {
                const id = reg.components.of(t.T);
                switch (comptime t.kind) {
                    .write, .read, .with => need.set(id),
                    .without => deny.set(id),
                    .opt_write, .opt_read => {},
                }
            }
            return .{ .need = need, .deny = deny };
        }

        /// Tests archetypes created since the last call. Cheap when nothing changed.
        pub fn refresh(self: Self) void {
            const w = self.world;
            const st = self.state;
            const n: u32 = @intCast(w.archetypes.items.len);
            if (st.seen == n) return;
            const z = prof.zone("ecs.query_refresh");
            defer z.end();
            const m = masks();
            for (w.archetypes.items[st.seen..n]) |a| {
                if (!a.mask.containsAll(m.need) or a.mask.intersects(m.deny)) continue;
                var match: Match = .{ .arch = a.id, .offs = undefined };
                inline for (data, 0..) |t, k| {
                    const id = reg.components.of(t.T);
                    if (!a.mask.has(id)) {
                        match.offs[k] = absent;
                    } else if (@sizeOf(t.T) == 0) {
                        match.offs[k] = 0;
                    } else {
                        match.offs[k] = a.offs[a.col_slot[id]];
                    }
                }
                st.matches.append(w.alloc, match) catch @panic("ecs: out of memory (query)");
            }
            st.seen = n;
            st.prefix.ensureTotalCapacity(w.alloc, st.matches.items.len + 1) catch @panic("ecs: out of memory (query)");
        }

        /// Number of matching entities.
        pub fn count(self: Self) usize {
            const w = self.world;
            self.refresh();
            var n: usize = 0;
            for (self.state.matches.items) |m| n += w.archetypes.items[m.arch].total_rows;
            return n;
        }

        // ------------------------------------------------------------------ chunk views

        fn termIndex(T: type) usize {
            inline for (data, 0..) |t, k| {
                if (t.T == T) return k;
            }
            @compileError(@typeName(T) ++ " is not a data term of this query");
        }

        fn SliceOf(T: type) type {
            const t = data[termIndex(T)];
            return if (comptime isWriteKind(t.kind)) []T else []const T;
        }

        pub const Chunk = struct {
            n: u32,
            data: arch_mod.ChunkPtr,
            offs: *const [n_data]u32,
            /// Position of the chunk in the query's iteration order (stable between frames when
            /// nothing structural changed). Command records use it for ordering.
            index: u32,

            pub inline fn len(self: Chunk) usize {
                return self.n;
            }

            pub inline fn entities(self: Chunk) []const Entity {
                const p: [*]const Entity = @ptrCast(@alignCast(self.data));
                return p[0..self.n];
            }

            /// The column of `T` in this chunk: `[]T` for write terms, `[]const T` for read terms,
            /// empty for an optional term the archetype lacks.
            pub inline fn slice(self: Chunk, T: type) SliceOf(T) {
                const k = comptime termIndex(T);
                const Out = SliceOf(T);
                const off = self.offs[k];
                if (off == absent) return &.{};
                if (@sizeOf(T) == 0) {
                    const p: [*]T = @ptrFromInt(@alignOf(T));
                    return p[0..self.n];
                }
                const p: [*]T = @ptrCast(@alignCast(self.data + off));
                const out: Out = p[0..self.n];
                return out;
            }
        };

        pub const ChunkIter = struct {
            q: Self,
            w: *World,
            mi: u32 = 0,
            ci: u32 = 0,
            flat: u32 = 0,

            pub fn next(it: *ChunkIter) ?Chunk {
                const ms = it.q.state.matches.items;
                while (it.mi < ms.len) {
                    const a = it.w.archetypes.items[ms[it.mi].arch];
                    if (it.ci >= a.chunks.items.len) {
                        it.mi += 1;
                        it.ci = 0;
                        continue;
                    }
                    const ch = a.chunks.items[it.ci];
                    it.ci += 1;
                    const c: Chunk = .{ .n = ch.count, .data = ch.data, .offs = &ms[it.mi].offs, .index = it.flat };
                    it.flat += 1;
                    return c;
                }
                return null;
            }
        };

        /// Iterates the matching chunks. Do not make structural changes while iterating.
        pub fn chunks(self: Self) ChunkIter {
            self.refresh();
            return .{ .q = self, .w = self.world };
        }

        // ------------------------------------------------------------------ each / parEach

        const ParamKind = enum { ctx, entity, cmd, term };
        const Param = struct { kind: ParamKind, term: usize = 0, by_ptr: bool = false };

        const CtxMode = enum { none, caller };

        fn plan(F: type, comptime ctx_mode: CtxMode) []const Param {
            const info = @typeInfo(F).@"fn";
            comptime var out: [info.param_types.len]Param = undefined;
            comptime var next_term: usize = 0;
            inline for (info.param_types, 0..) |maybe, i| {
                // zlinter-disable-next-line declaration_naming - zlinter cannot resolve a type that comes from a generic call or an alias, so it reads the TitleCase type name as a constant
                const P = maybe orelse @compileError("query callback parameters must have concrete types");
                if (ctx_mode == .caller and i == 0) {
                    out[i] = .{ .kind = .ctx };
                } else if (P == Entity) {
                    out[i] = .{ .kind = .entity };
                } else if (P == *Commands) {
                    out[i] = .{ .kind = .cmd };
                } else {
                    if (next_term >= n_data) @compileError("query callback takes more parameters than the query has data terms: " ++ @typeName(F));
                    const t = data[next_term];
                    const T = t.T;
                    out[i] = .{ .kind = .term, .term = next_term };
                    switch (t.kind) {
                        .write => if (P != *T) @compileError("query term *" ++ @typeName(T) ++ " needs a parameter of type *" ++ @typeName(T) ++ ", found " ++ @typeName(P)),
                        .read => {
                            if (P == *const T) {
                                out[i].by_ptr = true;
                            } else if (P != T) @compileError("query term " ++ @typeName(T) ++ " needs a parameter of type " ++ @typeName(T) ++ " or *const " ++ @typeName(T) ++ ", found " ++ @typeName(P));
                        },
                        .opt_write => if (P != ?*T) @compileError("query term ?*" ++ @typeName(T) ++ " needs a parameter of type ?*" ++ @typeName(T) ++ ", found " ++ @typeName(P)),
                        .opt_read => {
                            if (P == ?*const T) {
                                out[i].by_ptr = true;
                            } else if (P != ?T) @compileError("query term ?" ++ @typeName(T) ++ " needs a parameter of type ?" ++ @typeName(T) ++ " or ?*const " ++ @typeName(T) ++ ", found " ++ @typeName(P));
                        },
                        else => unreachable,
                    }
                    next_term += 1;
                }
            }
            if (next_term != n_data) @compileError("query callback must take one parameter per data term, in order: " ++ @typeName(F));
            const final = out;
            return &final;
        }

        fn usesCmd(comptime pl: []const Param) bool {
            inline for (pl) |p| if (p.kind == .cmd) return true;
            return false;
        }

        fn ColPtr(comptime k: usize) type {
            const t = data[k];
            const T = t.T;
            const base = if (comptime isWriteKind(t.kind)) [*]T else [*]const T;
            return if (comptime isOptional(t.kind)) ?base else base;
        }

        fn colPtr(comptime k: usize, base: arch_mod.ChunkPtr, off: u32) ColPtr(k) {
            const t = data[k];
            const T = t.T;
            // zlinter-disable-next-line declaration_naming - zlinter cannot resolve a type that comes from a generic call or an alias, so it reads the TitleCase type name as a constant
            const Raw = if (comptime isWriteKind(t.kind)) [*]T else [*]const T;
            if (comptime isOptional(t.kind)) {
                if (off == absent) return null;
            }
            if (comptime @sizeOf(T) == 0) {
                const p: Raw = @ptrFromInt(@alignOf(T));
                return p;
            }
            const p: Raw = @ptrCast(@alignCast(base + off));
            return p;
        }

        inline fn colAdd(comptime k: usize, c: ColPtr(k), rows: u32) ColPtr(k) {
            if (comptime isOptional(data[k].kind)) return if (c) |p| p + rows else null;
            return c + rows;
        }

        /// Runs `f` for rows `lo..hi` of one chunk. Always inlined into the loop.
        // zlinter-disable-next-line max_positional_args - the comptime function and parameter list cannot move into an options struct
        inline fn runChunk(comptime f: anytype, comptime pl: []const Param, ctx: anytype, ch: ChunkRef, lo: u32, hi: u32, m: *const Match, flat: u32, cmd: ?*Commands) void {
            // zlinter-disable-next-line declaration_naming - zlinter cannot resolve a type that comes from a generic call or an alias, so it reads the TitleCase type name as a constant
            const ColsT = comptime blk: {
                var tys: [n_data]type = undefined;
                for (0..n_data) |k| tys[k] = ColPtr(k);
                break :blk @Tuple(&tys);
            };
            var cols: ColsT = undefined;
            inline for (0..n_data) |k| cols[k] = colAdd(k, colPtr(k, ch.data, m.offs[k]), lo);
            var ent = @as([*]const Entity, @ptrCast(@alignCast(ch.data))) + lo;
            if (comptime usesCmd(pl)) cmd.?.job = flat;
            const Args = std.meta.ArgsTuple(@TypeOf(f));
            // The LLVM of Zig 0.17 does not turn `col[row]` into a moving pointer on aarch64. It
            // multiplies the row by the component size for every column on every row.
            var left = hi -| lo;
            while (left != 0) : (left -= 1) {
                var args: Args = undefined;
                inline for (pl, 0..) |p, pi| {
                    switch (comptime p.kind) {
                        .ctx => args[pi] = ctx,
                        .entity => args[pi] = ent[0],
                        .cmd => args[pi] = cmd.?,
                        .term => {
                            const t = data[p.term];
                            const c = cols[p.term];
                            switch (comptime t.kind) {
                                .write => args[pi] = &c[0],
                                .read => args[pi] = if (comptime p.by_ptr) &c[0] else c[0],
                                .opt_write => args[pi] = if (c) |ptr| &ptr[0] else null,
                                .opt_read => args[pi] = if (c) |ptr| (if (comptime p.by_ptr) &ptr[0] else ptr[0]) else null,
                                else => unreachable,
                            }
                        },
                    }
                }
                @call(.always_inline, f, args);
                ent += 1;
                inline for (0..n_data) |k| cols[k] = colAdd(k, cols[k], 1);
            }
        }

        /// Calls `f` for every matching entity on the calling thread. The parameters of `f` follow
        /// the query: an optional `Entity`, one parameter per data term in order, and optionally a
        /// `*Commands`. `f` is inlined into the loop.
        pub fn each(self: Self, comptime f: anytype) void {
            self.eachImpl({}, f, .none);
        }

        /// `each` with caller data: `f` takes `ctx` (any value, normally a pointer to the caller's
        /// data) as its first parameter, then the usual ones. `f` is inlined like in `each`. By
        /// convention `ctx` is read-only shared state; keep per-entity results in the entity's own
        /// components.
        pub fn eachCtx(self: Self, ctx: anytype, comptime f: anytype) void {
            self.eachImpl(ctx, f, .caller);
        }

        fn eachImpl(self: Self, ctx: anytype, comptime f: anytype, comptime ctx_mode: CtxMode) void {
            const w = self.world;
            const pl = comptime plan(@TypeOf(f), ctx_mode);
            const z = prof.zone("ecs.each");
            defer z.end();
            self.refresh();
            w.lockIteration();
            defer w.unlockIteration();
            var cmd_store: Commands = undefined;
            const cmd: ?*Commands = if (comptime usesCmd(pl)) blk: {
                cmd_store = w.commands();
                break :blk &cmd_store;
            } else null;
            var flat: u32 = 0;
            for (self.state.matches.items) |*m| {
                const a = w.archetypes.items[m.arch];
                for (a.chunks.items) |ch| {
                    runChunk(f, pl, ctx, ch, 0, ch.count, m, flat, cmd);
                    flat += 1;
                }
            }
        }

        fn JobCtx(C: type) type {
            return struct {
                q: Self,
                w: *World,
                batch: u32,
                total: u32,
                sys: u32,
                user: C,
            };
        }

        /// Like `each`, but the rows are split across the worker threads, in pieces of
        /// `config.work_unit` bytes. A piece never spans two chunks. `f` must not touch
        /// shared state without synchronisation; use the `*Commands` parameter for structural
        /// changes.
        pub fn parEach(self: Self, comptime f: anytype) void {
            self.parEachImpl({}, f, 1024, .none);
        }

        /// `parEach` with caller data, see `eachCtx`. `ctx` is copied once and every worker gets the
        /// same value, so it must be safe to read from all threads at once.
        pub fn parEachCtx(self: Self, ctx: anytype, comptime f: anytype) void {
            self.parEachImpl(ctx, f, 1024, .caller);
        }

        pub fn parEachCtxMin(self: Self, ctx: anytype, comptime f: anytype, min_rows: u32) void {
            self.parEachImpl(ctx, f, min_rows, .caller);
        }

        /// `parEach` for rows that cost a lot: a job gets at least `min_rows` rows (when the
        /// pieces are that small) instead of 1024, so a few hundred heavy rows still spread over
        /// the workers.
        pub fn parEachMin(self: Self, comptime f: anytype, min_rows: u32) void {
            self.parEachImpl({}, f, min_rows, .none);
        }

        fn parEachImpl(self: Self, ctx_val: anytype, comptime f: anytype, min_rows: u32, comptime ctx_mode: CtxMode) void {
            const w = self.world;
            const pl = comptime plan(@TypeOf(f), ctx_mode);
            const JC = JobCtx(@TypeOf(ctx_val));
            const z = prof.zone("ecs.parEach");
            defer z.end();
            self.refresh();
            const st = self.state;
            const ms = st.matches.items;
            if (ms.len == 0) return;
            st.prefix.resize(w.alloc, ms.len + 1) catch @panic("ecs: out of memory (query)");
            var total: u32 = 0;
            var rows: u64 = 0;
            for (ms, 0..) |m, i| {
                st.prefix.items[i] = total;
                const a = w.archetypes.items[m.arch];
                total += a.pieces();
                rows += a.total_rows;
            }
            st.prefix.items[ms.len] = total;
            if (total == 0) return;

            const threads: u32 = w.pool.n_workers + 1;
            const avg_rows: u32 = @intCast(@max(1, rows / total));
            const min_batch = (min_rows + avg_rows - 1) / avg_rows;
            const batch = @max(1, @max(min_batch, total / (threads * 32)));
            const n_jobs = (total + batch - 1) / batch;

            const Thunk = struct {
                fn run(ctx_ptr: *anyopaque, job: u32, thread: u32) align(cfg.hot_fn_align) void {
                    const ctx: *JC = @ptrCast(@alignCast(ctx_ptr));
                    const q = ctx.q;
                    const world = ctx.w;
                    const prefix = q.state.prefix.items;
                    const matches = q.state.matches.items;
                    var cmd_store: Commands = .{ .world = world, .buf = &world.cmd_bufs[thread], .sys = ctx.sys };
                    const cmd: ?*Commands = if (comptime usesCmd(pl)) &cmd_store else null;
                    var flat = job * ctx.batch;
                    const end = @min(ctx.total, flat + ctx.batch);
                    // Last match whose first chunk is <= flat.
                    var lo: usize = 0;
                    var hi: usize = matches.len;
                    while (hi - lo > 1) {
                        const mid = (lo + hi) / 2;
                        if (prefix[mid] <= flat) lo = mid else hi = mid;
                    }
                    var mi = lo;
                    while (flat < end) {
                        while (flat >= prefix[mi + 1]) mi += 1;
                        const a = world.archetypes.items[matches[mi].arch];
                        const per = a.piecesPerChunk();
                        const piece = flat - prefix[mi];
                        const ch = a.chunks.items[piece / per];
                        const row0 = (piece % per) * a.piece_rows;
                        runChunk(f, pl, ctx.user, ch, row0, @min(ch.count, row0 + a.piece_rows), &matches[mi], flat, cmd);
                        flat += 1;
                    }
                }
            };
            var ctx: JC = .{ .q = self, .w = w, .batch = batch, .total = total, .sys = system.current_sys, .user = ctx_val };
            w.lockIteration();
            defer w.unlockIteration();
            w.pool.run(n_jobs, &ctx, Thunk.run);
        }
    };
}

/// Random access by entity inside a system. Declares its terms like a query does, so the scheduler
/// knows which components the system reads and writes: `lookup: ecs.Lookup(.{ *Health, Transform })`.
/// `get` returns `?*T` for a `*T` term and `?*const T` for a plain `T` term.
pub fn Lookup(comptime terms: anytype) type {
    const n = terms.len;
    const parsed: [n]Term = comptime blk: {
        var out: [n]Term = undefined;
        for (0..n) |i| {
            out[i] = parseTerm(terms[i]);
            if (!(out[i].kind == .write or out[i].kind == .read)) @compileError("Lookup terms are *T or T");
        }
        break :blk out;
    };
    return struct {
        const Self = @This();
        pub const ecs_lookup = true;
        world: *World,

        pub fn access(acc: *Access) void {
            inline for (parsed) |t| {
                const id = reg.components.of(t.T);
                if (t.kind == .write) acc.comp_write.set(id) else acc.comp_read.set(id);
            }
        }

        fn kindOf(T: type) Kind {
            inline for (parsed) |t| {
                if (t.T == T) return t.kind;
            }
            @compileError(@typeName(T) ++ " is not a term of this Lookup");
        }

        pub inline fn get(self: Self, T: type, e: Entity) if (kindOf(T) == .write) ?*T else ?*const T {
            return self.world.get(T, e);
        }

        /// Presence only. Entities change archetype at sync points, never while systems run.
        pub fn has(self: Self, T: type, e: Entity) bool {
            return self.world.has(T, e);
        }

        pub fn isAlive(self: Self, e: Entity) bool {
            return self.world.isAlive(e);
        }
    };
}
