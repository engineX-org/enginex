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
    .{
        .name = "pointshadow",
        .scene = "scenes/pointshadow.scene",
        .about = "Rendered check of point light shadows (window and GPU)",
    },
    .{
        .name = "shadow",
        .scene = "scenes/shadow.scene",
        .about = "Rendered check of sun and spot light shadows (window and GPU)",
    },
    .{
        .name = "env",
        .scene = "scenes/env.scene",
        .about = "Rendered check of the sky, ambient light and reflections (window and GPU)",
    },
    .{
        .name = "fx",
        .scene = "scenes/fx.scene",
        .about = "Rendered check of ambient occlusion and fog (window and GPU)",
    },
    .{
        .name = "ssao",
        .scene = "scenes/ssao.scene",
        .about = "Rendered check of ambient occlusion (window and GPU)",
    },
    .{
        .name = "material",
        .scene = "scenes/material.scene",
        .about = "Rendered check of materials on the builtin meshes (window and GPU)",
    },
    .{
        .name = "roughness",
        .scene = "scenes/roughness.scene",
        .about = "Rendered check of the roughness limiter (window and GPU)",
    },
};
