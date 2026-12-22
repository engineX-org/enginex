const std = @import("std");
const builtin = @import("builtin");

pub const Default = struct {
    /// Worker threads next to the calling thread.
    workers: u32,
    reason: []const u8,
};

var reason_buf: [64]u8 = undefined;

/// The default worker count and the reason for it. Not thread safe: call it from the thread that
/// creates the world.
pub fn defaultWorkers() Default {
    const logical: u32 = @intCast(@max(1, std.Thread.getCpuCount() catch 1));
    if (performanceCores()) |p| {
        if (p >= 1 and p < logical) {
            const text = std.fmt.bufPrint(&reason_buf, "{d} performance cores, {d} logical cpus", .{ p, logical }) catch "performance cores";
            return .{ .workers = p - 1, .reason = text };
        }
    }
    return .{ .workers = logical - 1, .reason = "logical cpus - 1" };
}

fn performanceCores() ?u32 {
    return switch (builtin.os.tag) {
        .macos => macCores(),
        .linux => linuxCores(),
        .windows => windowsCores(),
        else => null,
    };
}

extern "c" fn sysctlbyname(name: [*:0]const u8, oldp: ?*anyopaque, oldlenp: ?*usize, newp: ?*anyopaque, newlen: usize) c_int;

fn sysctlU32(name: [*:0]const u8) ?u32 {
    var v: u32 = 0;
    var len: usize = @sizeOf(u32);
    if (sysctlbyname(name, &v, &len, null, 0) != 0 or len != @sizeOf(u32)) return null;
    return v;
}

/// `hw.perflevel0` is the fastest class; `hw.perflevel1` exists only when there is a second class.
fn macCores() ?u32 {
    if (comptime builtin.os.tag != .macos) return null;
    _ = sysctlU32("hw.perflevel1.physicalcpu") orelse return null;
    return sysctlU32("hw.perflevel0.physicalcpu");
}

const FILE = opaque {};
extern "c" fn fopen(path: [*:0]const u8, mode: [*:0]const u8) ?*FILE;
extern "c" fn fclose(f: *FILE) c_int;
extern "c" fn fread(ptr: [*]u8, size: usize, n: usize, f: *FILE) usize;

const max_cpus = 1024;
const perf_capacity_percent = 70;

fn readSysfs(buf: []u8, comptime fmt: []const u8, args: anytype) ?[]const u8 {
    var path_buf: [96]u8 = undefined;
    const path = std.fmt.bufPrint(&path_buf, "/sys/devices/system/cpu/cpu{d}/" ++ fmt ++ "\x00", args) catch return null;
    const f = fopen(@ptrCast(path.ptr), "r") orelse return null;
    defer _ = fclose(f);
    const n = fread(buf.ptr, 1, buf.len, f);
    return std.mem.trim(u8, buf[0..n], " \n\r\t");
}

fn countPerformance(capacity: []const u32, leader: []const bool) ?u32 {
    var max: u32 = 0;
    for (capacity) |c| max = @max(max, c);
    if (max == 0) return null;
    var perf: u32 = 0;
    var slow = false;
    for (capacity, leader) |c, l| {
        if (c == 0) continue;
        if (@as(u64, c) * 100 >= @as(u64, max) * perf_capacity_percent) {
            if (l) perf += 1;
        } else slow = true;
    }
    return if (slow and perf > 0) perf else null;
}

/// The kernel's `cpu_capacity` (1024 for the biggest core) is the class. The maximum frequency is
/// not used: one class of cores spreads over several of them by boost binning.
fn linuxCores() ?u32 {
    if (comptime builtin.os.tag != .linux) return null;
    var capacity: [max_cpus]u32 = @splat(0);
    var leader: [max_cpus]bool = @splat(true);
    const n: usize = @min(max_cpus, std.Thread.getCpuCount() catch return null);
    var buf: [128]u8 = undefined;
    var found = false;
    for (0..n) |i| {
        const cap_text = readSysfs(&buf, "cpu_capacity", .{i}) orelse continue;
        capacity[i] = std.fmt.parseInt(u32, cap_text, 10) catch continue;
        found = true;
        if (readSysfs(&buf, "topology/thread_siblings_list", .{i})) |sib| {
            const end = std.mem.indexOfAny(u8, sib, ",-") orelse sib.len;
            const first = std.fmt.parseInt(usize, sib[0..end], 10) catch i;
            leader[i] = first == i;
        }
    }
    if (!found) return null;
    return countPerformance(capacity[0..n], leader[0..n]);
}

const SYSTEM_CPU_SET_INFORMATION = extern struct {
    size: u32,
    kind: u32,
    id: u32,
    group: u16,
    logical_processor_index: u8,
    core_index: u8,
    last_level_cache_index: u8,
    numa_node_index: u8,
    efficiency_class: u8,
    flags: u8,
    /// `Reserved` and `SchedulingClass` share these bytes in the Windows header.
    reserved_or_scheduling_class: u32,
    allocation_tag: u64,
};

comptime {
    std.debug.assert(@sizeOf(SYSTEM_CPU_SET_INFORMATION) == 32);
}

extern "kernel32" fn GetCurrentProcess() callconv(.winapi) ?*anyopaque;
extern "kernel32" fn GetSystemCpuSetInformation(info: ?*SYSTEM_CPU_SET_INFORMATION, len: u32, returned: *u32, process: ?*anyopaque, flags: u32) callconv(.winapi) c_int;

/// `EfficiencyClass` grows with performance; every core of a one-class CPU has class 0.
fn windowsCores() ?u32 {
    if (comptime builtin.os.tag != .windows) return null;
    var storage: [16384]u8 align(8) = undefined;
    var returned: u32 = 0;
    if (GetSystemCpuSetInformation(@ptrCast(&storage), storage.len, &returned, GetCurrentProcess(), 0) == 0) return null;
    var best: u8 = 0;
    var off: usize = 0;
    while (off + @sizeOf(SYSTEM_CPU_SET_INFORMATION) <= returned) {
        const rec: *const SYSTEM_CPU_SET_INFORMATION = @ptrCast(@alignCast(&storage[off]));
        if (rec.size == 0) return null;
        if (rec.kind == 0) best = @max(best, rec.efficiency_class);
        off += rec.size;
    }
    if (best == 0) return null;
    var seen: [4096]bool = @splat(false);
    var cores: u32 = 0;
    off = 0;
    while (off + @sizeOf(SYSTEM_CPU_SET_INFORMATION) <= returned) {
        const rec: *const SYSTEM_CPU_SET_INFORMATION = @ptrCast(@alignCast(&storage[off]));
        off += rec.size;
        if (rec.kind != 0 or rec.efficiency_class != best) continue;
        const key = (@as(usize, rec.group) * 256 + rec.core_index) % seen.len;
        if (!seen[key]) {
            seen[key] = true;
            cores += 1;
        }
    }
    return if (cores > 0) cores else null;
}

test "cpu: performance cores are counted once per physical core (the OS query cannot be faked from outside)" {
    const caps = [_]u32{ 1024, 1024, 1024, 1024, 512, 512, 0 };
    const lead = [_]bool{ true, false, true, false, true, true, true };
    try std.testing.expectEqual(@as(?u32, 2), countPerformance(&caps, &lead));
    const flat = [_]u32{ 1024, 1024, 1024, 1024 };
    try std.testing.expectEqual(@as(?u32, null), countPerformance(&flat, lead[0..4]));
    const three = [_]u32{ 1024, 800, 800, 300 };
    try std.testing.expectEqual(@as(?u32, 3), countPerformance(&three, &.{ true, true, true, true }));
}
