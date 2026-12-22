const std = @import("std");

pub const Options = struct {
    target: std.Build.ResolvedTarget,
    optimize: std.builtin.OptimizeMode,
};

pub const Built = struct {
    lib: *std.Build.Step.Compile,
    include: [2]std.Build.LazyPath,
};

pub const compile_flags: []const []const u8 = &.{ "-std=c++17", "-fno-exceptions", "-fno-rtti", "-ffp-contract=off", "-fno-sanitize=undefined" };

/// The libraries' qsort is the stable sort of the shim (`nav_qsort`): libc sorts order equal items
/// differently, which changes the bytes of a bake from one system to the next.
const library_flags = compile_flags ++ &[_][]const u8{"-Dqsort=nav_qsort"};

pub fn add(b: *std.Build, eb: *std.Build, o: Options) Built {
    const dep = eb.dependency("recast", .{});
    const mod = b.createModule(.{ .target = o.target, .optimize = o.optimize, .link_libc = true, .link_libcpp = true });
    const recast_inc = dep.path("Recast/Include");
    const detour_inc = dep.path("Detour/Include");
    mod.addIncludePath(recast_inc);
    mod.addIncludePath(detour_inc);
    mod.addCSourceFiles(.{ .root = dep.path("Recast/Source"), .files = &recast_sources, .flags = library_flags });
    mod.addCSourceFiles(.{ .root = dep.path("Detour/Source"), .files = &detour_sources, .flags = library_flags });
    return .{
        .lib = b.addLibrary(.{ .name = "recast", .linkage = .static, .root_module = mod }),
        .include = .{ recast_inc, detour_inc },
    };
}

const recast_sources = [_][]const u8{
    "Recast.cpp",
    "RecastAlloc.cpp",
    "RecastArea.cpp",
    "RecastAssert.cpp",
    "RecastContour.cpp",
    "RecastFilter.cpp",
    "RecastLayers.cpp",
    "RecastMesh.cpp",
    "RecastMeshDetail.cpp",
    "RecastRasterization.cpp",
    "RecastRegion.cpp",
};

const detour_sources = [_][]const u8{
    "DetourAlloc.cpp",
    "DetourAssert.cpp",
    "DetourCommon.cpp",
    "DetourNavMesh.cpp",
    "DetourNavMeshBuilder.cpp",
    "DetourNavMeshQuery.cpp",
    "DetourNode.cpp",
};
