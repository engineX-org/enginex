const enginex = @import("enginex");
const std = @import("std");

pub fn build(b: *std.Build) void {
    const eng = enginex.create(b);
    // Adds the executable and the steps `run` and `test`. Options such as -Deditor=false,
    // -Dbackend=gl and -Dprofiler=false come with it.
    const game = eng.addGame(.{
        .name = "post-effect",
        .root_source_file = b.path("src/main.zig"),
        .profile = .@"2d",
        .assets = b.path("assets"),
        // The scene editor reads and writes the scenes and the render graph here.
        .project_dir = b.path("src"),
        .target = b.standardTargetOptions(.{}),
        .optimize = b.standardOptimizeOption(.{}),
    });
    game.addShader(.{ .name = "pixelate", .source = "src/shaders/pixelate.glsl" });
}
