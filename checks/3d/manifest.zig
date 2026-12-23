pub const Kind = enum { check, editor };

pub const Check = struct {
    name: []const u8,
    scene: []const u8,
    graph: []const u8 = "checks3d.zon",
    kind: Kind = .check,
    bench: bool = false,
    about: []const u8,
};

pub const checks = [_]Check{
    .{
        .name = "sky",
        .scene = "scenes/sky.scene",
        .graph = "radiance.zon",
        .about = "Rendered check of the colour model: sRGB colours, linear lighting (window and GPU)",
    },
    .{
        .name = "skyshape",
        .scene = "scenes/skyshape.scene",
        .about = "Rendered check of the sun disc and the zenith of the sky (GPU)",
    },
    .{
        .name = "fogstart",
        .scene = "scenes/fogstart.scene",
        .graph = "radiance.zon",
        .about = "Rendered check of the height of the fog density (window and GPU)",
    },
};
