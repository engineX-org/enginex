const std = @import("std");
const enginex = @import("enginex");

pub fn build(b: *std.Build) void {
    // Adds the executable and the steps `run` and `test`. Options such as -Deditor=false,
    // -Dbackend=vulkan and -Dprofiler=false come with it.
    _ = enginex.addGame(b, .{
        .name = "{{name}}",
        .root_source_file = b.path("src/main.zig"),
        .profile = .@"{{profile}}",
        .assets = b.path("assets"),
        // The scene editor reads and writes the scenes and the render graph here.
        .project_dir = b.path("src"),
        .target = b.standardTargetOptions(.{}),
        .optimize = b.standardOptimizeOption(.{}),
    });
}
