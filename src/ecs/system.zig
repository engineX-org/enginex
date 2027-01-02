//! Systems and the scheduler.
//!
//! A system is a plain function whose parameters declare what it touches:
//!
//!     fn move(q: ecs.Query(.{ *Position, Velocity }), time: ecs.Res(Time), cmd: *ecs.Commands) void
//!
//! Queries and `Lookup`s (random access by entity) declare component access, `Res(T)` /
//! `ResMut(T)` declare resource access, and `EventWriter(T)` / `EventReader(T)` write and read the queue
//! `Events(T)` (`events.zig`). A system that takes `*World` is exclusive: it gets its
//! own level, never runs beside another system, runs on the calling thread, and may spawn, destroy, add and
//! remove directly. Use it for rare whole-world work. Per phase the
//! scheduler orders systems into levels: a system lands one level after the last earlier system
//! it conflicts with (a write overlapping the other's read or write of the same component or
//! resource). Levels run one after another, the systems of one level run in parallel. The levels
//! only depend on the registered systems, so they are computed once when the set changes.
const cfg = @import("config.zig");
const cmds = @import("commands.zig");
const events = @import("events.zig");
const prof = @import("prof.zig");
const query_mod = @import("query.zig");
const reg = @import("registry.zig");
const std = @import("std");
const World = @import("world.zig").World;

const Mask = cfg.Mask;

/// Key of the system running on this thread (0 outside systems). Commands recorded under it are
/// applied in this order.
// zlinter-disable-next-line no_global_vars - per thread by definition: the system the thread is running
pub threadlocal var current_sys: u32 = 0;

/// Phases run in this order. Add new ones anywhere; the scheduler reads the enum.
pub const Phase = enum { pre_update, update, post_update, render_extract };
pub const phase_count = @typeInfo(Phase).@"enum".field_names.len;

/// A named group of systems. Order between groups is declared with `World.configureSet`, so the order the
/// modules are installed in does not matter. A system added with `addSystem` is in `.game`; a game puts its own
/// systems in a set with `addSystemIn`. Systems of one set, and of sets with no declared order, run in the order
/// they were added.
pub const Set = enum {
    /// Timers (`timer.install`), before `.game`.
    time,
    transform,
    /// Asset resolution that later systems of the tick read.
    assets,
    nav,
    steering,
    anim,
    /// Skeleton steps, which read what the animation steps wrote.
    skeleton,
    /// Game code, and every system added without a set.
    game,
    physics,
    /// Game code that reads this tick's collision events (after `.physics`) or animation events (after `.anim` and
    /// `.skeleton`). It runs before the cameras.
    react,
    camera,
    /// Game code that reads the view the cameras settled on.
    view,
    /// Game code meant to run while the game is paused (menus, the HUD): leave it out of the sets given to
    /// `World.pause`.
    ui,
};
pub const set_count = @typeInfo(Set).@"enum".field_names.len;
pub const SetMask = std.bit_set.Integer(set_count);

/// For every set the sets that must run before it in one phase, closed over chains (`a` before `b` before `c` also
/// makes `a` before `c`).
pub const SetOrder = struct {
    before: [set_count]SetMask = @splat(.empty),

    pub fn mustPrecede(o: *const SetOrder, a: Set, b: Set) bool {
        return o.before[@backingInt(b)].isSet(@backingInt(a));
    }

    pub fn add(o: *SetOrder, a: Set, b: Set) void {
        o.before[@backingInt(b)].set(@backingInt(a));
        var changed = true;
        while (changed) {
            changed = false;
            for (0..set_count) |x| {
                var acc = o.before[x];
                var it = o.before[x].iterator(.{});
                while (it.next()) |y| acc.setUnion(o.before[y]);
                if (acc.mask != o.before[x].mask) {
                    o.before[x] = acc;
                    changed = true;
                }
            }
        }
    }
};

/// Read access to the singleton of type `T`.
pub fn Res(T: type) type {
    return struct {
        pub const ecs_res = false;
        // zlinter-disable-next-line declaration_naming - zlinter cannot resolve a type that comes from a generic call or an alias, so it reads the TitleCase type name as a constant
        pub const Type = T;
        ptr: *const T,
        pub inline fn get(self: @This()) *const T {
            return self.ptr;
        }
    };
}

/// Write access to the singleton of type `T`.
pub fn ResMut(T: type) type {
    return struct {
        pub const ecs_res = true;
        // zlinter-disable-next-line declaration_naming - zlinter cannot resolve a type that comes from a generic call or an alias, so it reads the TitleCase type name as a constant
        pub const Type = T;
        ptr: *T,
        pub inline fn get(self: @This()) *T {
            return self.ptr;
        }
    };
}

fn isContainer(T: type) bool {
    return switch (@typeInfo(T)) {
        .@"struct", .@"union", .@"enum", .@"opaque" => true,
        else => false,
    };
}

fn isQuery(T: type) bool {
    return isContainer(T) and @hasDecl(T, "ecs_query");
}

fn isLookup(T: type) bool {
    return isContainer(T) and @hasDecl(T, "ecs_lookup");
}

fn isRes(T: type) bool {
    return isContainer(T) and @hasDecl(T, "ecs_res");
}

fn isEvents(T: type) bool {
    return isContainer(T) and @hasDecl(T, "ecs_events");
}

fn hasState(T: type) bool {
    return isQuery(T) or (isEvents(T) and !T.ecs_events);
}

const RunFn = *const fn (*World, *anyopaque, *cmds.Commands) void;

pub const System = struct {
    id: u32,
    run: RunFn,
    /// Brings the system's query caches up to date on the calling thread, so workers never
    /// allocate.
    refresh: *const fn (*World, *anyopaque) void,
    state: *anyopaque,
    /// Takes `*World`: runs alone in its own level.
    exclusive: bool,
    freeState: *const fn (*anyopaque, std.mem.Allocator) void,
    comp_read: Mask,
    comp_write: Mask,
    res_read: Mask,
    res_write: Mask,
    set: Set = .game,
    name: []const u8 = "",
    edit: bool = false,
    /// Profiler zone ("sys.<name>") of a system added with `addSystemNamed`; `no_zone` otherwise.
    zone_id: u16 = no_zone,
    /// Nanoseconds the last run took on its thread. Written by that thread only, read by the world
    /// after the level has finished, then cleared.
    ns: u64 = 0,

    pub const no_zone: u16 = std.math.maxInt(u16);

    fn conflicts(a: *const System, b: *const System) bool {
        if (a.exclusive or b.exclusive) return true;
        return a.comp_write.intersects(b.comp_read) or a.comp_write.intersects(b.comp_write) or
            b.comp_write.intersects(a.comp_read) or
            a.res_write.intersects(b.res_read) or a.res_write.intersects(b.res_write) or
            b.res_write.intersects(a.res_read);
    }
};

pub fn init(w: *World, comptime f: anytype) System {
    const F = @TypeOf(f);
    const info = @typeInfo(F).@"fn";
    const n = info.param_types.len;

    const n_states = comptime blk: {
        var c: usize = 0;
        for (info.param_types) |maybe| {
            if (hasState(maybe.?)) c += 1;
        }
        break :blk c;
    };
    // zlinter-disable-next-line declaration_naming - zlinter cannot resolve a type that comes from a generic call or an alias, so it reads the TitleCase type name as a constant
    const States = comptime blk: {
        var tys: [n_states]type = undefined;
        var k: usize = 0;
        for (info.param_types) |maybe| {
            if (hasState(maybe.?)) {
                tys[k] = maybe.?.State;
                k += 1;
            }
        }
        break :blk @Tuple(&tys);
    };
    const state_index = comptime blk: {
        var out: [n]usize = @splat(0);
        var k: usize = 0;
        for (info.param_types, 0..) |maybe, i| {
            if (hasState(maybe.?)) {
                out[i] = k;
                k += 1;
            }
        }
        break :blk out;
    };

    const Thunks = struct {
        fn run(world: *World, state_ptr: *anyopaque, cmd: *cmds.Commands) align(cfg.hot_fn_align) void {
            const st: *States = @ptrCast(@alignCast(state_ptr));
            var args: std.meta.ArgsTuple(F) = undefined;
            inline for (info.param_types, 0..) |maybe, i| {
                // zlinter-disable-next-line declaration_naming - zlinter cannot resolve a type that comes from a generic call or an alias, so it reads the TitleCase type name as a constant
                const P = maybe.?;
                if (comptime isQuery(P)) {
                    args[i] = P{ .world = world, .state = &st[state_index[i]] };
                } else if (comptime isEvents(P)) {
                    const queue = world.resource(events.Events(P.Type)) orelse
                        @panic("ecs: a system needs the events " ++ @typeName(P.Type) ++ " but World.addEvents never added them");
                    args[i] = if (P.ecs_events) P{ .queue = queue } else P{ .queue = queue, .cursor = &st[state_index[i]] };
                } else if (comptime isLookup(P)) {
                    args[i] = P{ .world = world };
                } else if (comptime isRes(P)) {
                    const ptr = world.resource(P.Type) orelse
                        @panic("ecs: a system needs resource " ++ @typeName(P.Type) ++ " but it was never inserted");
                    args[i] = P{ .ptr = ptr };
                } else if (P == *cmds.Commands) {
                    args[i] = cmd;
                } else if (P == *World) {
                    args[i] = world;
                } else {
                    @compileError("unsupported system parameter " ++ @typeName(P) ++ "; use Query, Lookup, Res, ResMut, EventWriter, EventReader, *Commands or *World");
                }
            }
            @call(.always_inline, f, args);
        }

        fn refresh(world: *World, state_ptr: *anyopaque) void {
            const st: *States = @ptrCast(@alignCast(state_ptr));
            inline for (info.param_types, 0..) |maybe, i| {
                // zlinter-disable-next-line declaration_naming - zlinter cannot resolve a type that comes from a generic call or an alias, so it reads the TitleCase type name as a constant
                const P = maybe.?;
                if (comptime isQuery(P)) (P{ .world = world, .state = &st[state_index[i]] }).refresh();
            }
        }

        fn freeState(state_ptr: *anyopaque, alloc: std.mem.Allocator) void {
            const st: *States = @ptrCast(@alignCast(state_ptr));
            inline for (0..n_states) |k| {
                if (comptime @hasDecl(@TypeOf(st[k]), "deinit")) st[k].deinit(alloc);
            }
            alloc.destroy(st);
        }
    };

    const st = w.alloc.create(States) catch @panic("ecs: out of memory (system)");
    inline for (0..n_states) |k| st[k] = .{};

    var s: System = .{
        .id = w.next_system_id,
        .run = Thunks.run,
        .refresh = Thunks.refresh,
        .state = st,
        .exclusive = comptime blk: {
            for (info.param_types) |maybe| {
                if (maybe.? == *World) break :blk true;
            }
            break :blk false;
        },
        .freeState = Thunks.freeState,
        .comp_read = .{},
        .comp_write = .{},
        .res_read = .{},
        .res_write = .{},
    };
    w.next_system_id += 1;
    inline for (info.param_types) |maybe| {
        // zlinter-disable-next-line declaration_naming - zlinter cannot resolve a type that comes from a generic call or an alias, so it reads the TitleCase type name as a constant
        const P = maybe.?;
        if (comptime isQuery(P) or isLookup(P)) {
            var acc: query_mod.Access = .{};
            P.access(&acc);
            s.comp_read.unite(acc.comp_read);
            s.comp_write.unite(acc.comp_write);
        } else if (comptime isRes(P)) {
            const id = reg.resources.of(P.Type);
            if (P.ecs_res) s.res_write.set(id) else s.res_read.set(id);
        } else if (comptime isEvents(P)) {
            const id = reg.resources.of(events.Events(P.Type));
            if (P.ecs_events) s.res_write.set(id) else s.res_read.set(id);
        }
    }
    return s;
}

pub const Schedule = struct {
    dirty: bool = true,
    /// System indices sorted by level, registration order inside a level.
    order: std.ArrayList(u32) = .empty,
    /// End offset in `order` of each level.
    level_end: std.ArrayList(u32) = .empty,
    level_scratch: std.ArrayList(u32) = .empty,

    pub fn deinit(s: *Schedule, alloc: std.mem.Allocator) void {
        s.order.deinit(alloc);
        s.level_end.deinit(alloc);
        s.level_scratch.deinit(alloc);
    }

    /// The first pair of systems whose sets must each run before the other, or null.
    pub fn findCycle(systems: []const System, order: *const SetOrder) ?[2]u32 {
        for (systems, 0..) |a, i| {
            for (systems[i + 1 ..], i + 1..) |b, j| {
                if (order.mustPrecede(a.set, b.set) and order.mustPrecede(b.set, a.set)) return .{ @intCast(i), @intCast(j) };
            }
        }
        return null;
    }

    pub fn build(s: *Schedule, alloc: std.mem.Allocator, systems: []const System, order: *const SetOrder) void {
        s.order.clearRetainingCapacity();
        s.level_end.clearRetainingCapacity();
        s.level_scratch.clearRetainingCapacity();
        s.dirty = false;
        const n = systems.len;
        if (n == 0) return;
        s.level_scratch.resize(alloc, 2 * n) catch @panic("ecs: out of memory (schedule)");
        const level = s.level_scratch.items[0..n];
        const seq = s.level_scratch.items[n..];
        const waiting = alloc.alloc(u32, n) catch @panic("ecs: out of memory (schedule)");
        defer alloc.free(waiting);
        const placed = alloc.alloc(bool, n) catch @panic("ecs: out of memory (schedule)");
        defer alloc.free(placed);
        @memset(placed, false);
        for (0..n) |j| {
            var c: u32 = 0;
            for (0..n) |i| {
                if (i != j and order.mustPrecede(systems[i].set, systems[j].set)) c += 1;
            }
            waiting[j] = c;
        }
        for (0..n) |k| {
            var pick: usize = n;
            for (0..n) |j| {
                if (!placed[j] and waiting[j] == 0) {
                    pick = j;
                    break;
                }
            }
            if (pick == n) @panic("ecs: the order of the system sets has a cycle");
            placed[pick] = true;
            seq[k] = @intCast(pick);
            for (0..n) |j| {
                if (j != pick and order.mustPrecede(systems[pick].set, systems[j].set)) waiting[j] -= 1;
            }
        }
        var max_level: u32 = 0;
        for (0..n) |k| {
            const j = seq[k];
            var l: u32 = 0;
            for (0..k) |m| {
                const i = seq[m];
                if (systems[i].conflicts(&systems[j])) l = @max(l, level[i] + 1);
            }
            level[j] = l;
            max_level = @max(max_level, l);
        }
        var l: u32 = 0;
        while (l <= max_level) : (l += 1) {
            for (0..n) |k| {
                if (level[seq[k]] == l) s.order.append(alloc, seq[k]) catch @panic("ecs: out of memory (schedule)");
            }
            s.level_end.append(alloc, @intCast(s.order.items.len)) catch @panic("ecs: out of memory (schedule)");
        }
    }
};

pub const LevelCtx = struct {
    w: *World,
    systems: []System,
    order: []const u32,
};

/// Pool job: run the idx-th system of a level.
pub fn runLevelItem(ctx_ptr: *anyopaque, idx: u32, thread: u32) void {
    const ctx: *LevelCtx = @ptrCast(@alignCast(ctx_ptr));
    const s = &ctx.systems[ctx.order[idx]];
    const skipped = if (ctx.w.in_update_edit) !s.edit else ctx.w.paused_sets.isSet(@backingInt(s.set));
    if (skipped) return;
    const prev = current_sys;
    current_sys = s.id;
    defer current_sys = prev;
    var cmd: cmds.Commands = .{ .world = ctx.w, .buf = &ctx.w.cmd_bufs[thread], .sys = s.id };
    if (s.exclusive) ctx.w.exclusive_running = true;
    defer if (s.exclusive) {
        ctx.w.exclusive_running = false;
    };
    if (s.zone_id == System.no_zone) {
        s.run(ctx.w, s.state, &cmd);
    } else {
        const t0 = prof.nowNs();
        s.run(ctx.w, s.state, &cmd);
        s.ns = prof.nowNs() -% t0;
    }
}
