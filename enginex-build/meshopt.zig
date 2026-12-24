//! Builds meshoptimizer (the unmodified `meshopt` package from build.zig.zon) into a static
//! library. The engine uses its simplifier to generate mesh LODs at import; the C++ files below are
//! what `meshopt_simplifyWithAttributes` needs.
const std = @import("std");

pub const Options = struct {
    target: std.Build.ResolvedTarget,
    optimize: std.builtin.OptimizeMode,
};

/// `b` owns the steps, `eb` is the builder of the engine package that holds the dependency.
pub fn add(b: *std.Build, eb: *std.Build, o: Options) *std.Build.Step.Compile {
    const dep = eb.dependency("meshopt", .{});
    const mod = b.createModule(.{ .target = o.target, .optimize = o.optimize, .link_libc = true, .link_libcpp = true });
    mod.addCSourceFiles(.{
        .root = dep.path("src"),
        .files = &.{ "allocator.cpp", "indexgenerator.cpp", "simplifier.cpp" },
        .flags = &.{ "-std=c++11", "-fno-exceptions", "-fno-rtti", "-fno-sanitize=undefined" },
    });
    return b.addLibrary(.{ .name = "meshopt", .linkage = .static, .root_module = mod });
}
