//! Process-wide type registries. A type gets its id at first use through a per-type static (the
//! same trick as the profiler zone ids). Registration takes a lock; every later lookup is one
//! atomic load.
const cfg = @import("config.zig");
const reflect = @import("../scene/reflect.zig");
const std = @import("std");
const sync = @import("../platform/sync.zig");
const World = @import("world.zig").World;

const Entity = cfg.Entity;

pub const invalid: u16 = std.math.maxInt(u16);

pub const Info = struct {
    size: u32,
    alignment: u32,
    name: []const u8,
    /// Called on the component before its storage is dropped.
    deinit: ?*const fn (*anyopaque) void,
    /// `World.addDerived` of the type, for an add by component id. Null for a type that derives nothing and has no
    /// `sceneDerive`.
    derive: ?*const fn (*World, Entity) void,
};

fn isContainer(T: type) bool {
    return switch (@typeInfo(T)) {
        .@"struct", .@"union", .@"enum", .@"opaque" => true,
        else => false,
    };
}

fn makeInfo(T: type) Info {
    const thunk = struct {
        fn call(p: *anyopaque) void {
            const self: *T = @ptrCast(@alignCast(p));
            self.deinit();
        }
        fn derive(w: *World, e: Entity) void {
            w.addDerived(T, e);
        }
    };
    const derives = comptime isContainer(T) and (reflect.derivesOf(T).len > 0 or @hasDecl(T, "sceneDerive"));
    return .{
        .size = @sizeOf(T),
        .alignment = @alignOf(T),
        .name = @typeName(T),
        .deinit = if (comptime isContainer(T) and @hasDecl(T, "deinit") and @sizeOf(T) > 0) &thunk.call else null,
        .derive = if (derives) &thunk.derive else null,
    };
}

/// `Kind` only separates the statics of different registries.
pub fn Registry(Kind: type, comptime cap: usize) type {
    return struct {
        const Atom = std.atomic.Value(u16);
        const unused = Kind;

        // zlinter-disable-next-line no_global_vars - type ids belong to the types of the program, not to a run or a world
        var infos: [cap]Info = undefined;
        // zlinter-disable-next-line no_global_vars - type ids belong to the types of the program, not to a run or a world
        var count: u32 = 0;
        // zlinter-disable-next-line no_global_vars - type ids belong to the types of the program, not to a run or a world
        var lock: sync.Mutex = .{};

        pub fn of(T: type) u16 {
            const id = tryOf(T);
            if (id == invalid) @panic("ecs: too many " ++ @typeName(Kind) ++ " types (max " ++ std.fmt.comptimePrint("{d}", .{cap}) ++ ")");
            return id;
        }

        /// Like `of`, but returns `invalid` instead of panicking when the table is full.
        pub fn tryOf(T: type) u16 {
            const S = struct {
                const key = T; // captures the type so every type gets its own static
                // zlinter-disable-next-line no_global_vars - type ids belong to the types of the program, not to a run or a world
                var id: Atom = .init(invalid);
            };
            const cur = S.id.load(.acquire);
            if (cur != invalid) return cur;
            lock.lock();
            defer lock.unlock();
            const again = S.id.load(.acquire);
            if (again != invalid) return again;
            if (count >= cap) return invalid;
            infos[count] = makeInfo(T);
            const new: u16 = @intCast(count);
            count += 1;
            S.id.store(new, .release);
            return new;
        }

        pub fn info(id: u16) *const Info {
            return &infos[id];
        }
    };
}

const ComponentKind = struct {};
const ResourceKind = struct {};
const BundleKind = struct {};
const QueryKind = struct {};

pub const components = Registry(ComponentKind, cfg.max_components);
pub const resources = Registry(ResourceKind, cfg.max_resources);
pub const bundles = Registry(BundleKind, 1024);
pub const queries = Registry(QueryKind, 1024);

// zlinter-disable-next-line declaration_naming - zlinter reads an alias of a function as a constant
pub const componentId = components.of;
