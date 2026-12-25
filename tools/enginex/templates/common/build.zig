const std = @import("std");
const enginex = @import("enginex");

pub fn build(b: *std.Build) void {
    const eng = enginex.create(b);
    // Adds the executable and the steps `run` and `test`. Options such as -Deditor=false,
    // -Dbackend=gl and -Dprofiler=false come with it.
    _ = eng.addGame(.{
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
