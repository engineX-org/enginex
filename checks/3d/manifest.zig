pub const Kind = enum { check, editor };

pub const default_run = "check";

pub const Run = struct {
    name: []const u8,
    graph: ?[]const u8 = null,
};

pub const Check = struct {
    name: []const u8,
    scene: []const u8,
    graph: []const u8 = "checks3d.zon",
    runs: []const Run = &.{.{ .name = default_run }},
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
    .{
        .name = "aa",
        .scene = "scenes/aa.scene",
        .about = "Rendered check of MSAA and FXAA (window and GPU)",
    },
    .{
        .name = "taa",
        .scene = "scenes/taa.scene",
        .graph = "aa.zon",
        .about = "Rendered check of temporal antialiasing and the render scale (window and GPU)",
    },
    .{
        .name = "taasharpen",
        .scene = "scenes/taasharpen.scene",
        .graph = "aa.zon",
        .about = "Rendered check that the sharpening of the temporal pass cannot push a bright rim past its bound (window and GPU)",
    },
    .{
        .name = "taamotion",
        .scene = "scenes/taamotion.scene",
        .graph = "aa.zon",
        .about = "Rendered check of the velocity of moving, skinned and blended meshes under temporal antialiasing (window and GPU)",
    },
    .{
        .name = "fsr2",
        .scene = "scenes/taa.scene",
        .graph = "fsr2.zon",
        .about = "Rendered check of FSR2 upscaling (window and GPU)",
    },
    .{
        .name = "smaa",
        .scene = "scenes/smaa.scene",
        .graph = "smaa.zon",
        .runs = &.{ .{ .name = "ref", .graph = "checks3d.zon" }, .{ .name = "check" } },
        .about = "Rendered check of SMAA (window and GPU)",
    },
    .{
        .name = "quality",
        .scene = "scenes/taa.scene",
        .about = "Rendered check of the antialiasing and upscaling settings (window and GPU)",
    },
    .{
        .name = "editoraa",
        .scene = "scenes/taa.scene",
        .runs = &.{ .{ .name = "scene" }, .{ .name = "game" } },
        .kind = .editor,
        .about = "Editor check that the Render Graph panel preview follows the FXAA switch (window and GPU)",
    },
    .{
        .name = "editortaa",
        .scene = "scenes/taa.scene",
        .graph = "aa.zon",
        .kind = .editor,
        .about = "Editor check of temporal antialiasing in the Scene view (window and GPU)",
    },
    .{
        .name = "glow",
        .scene = "scenes/glow.scene",
        .graph = "glow.zon",
        .runs = &.{ .{ .name = "ref", .graph = "checks3d.zon" }, .{ .name = "check" } },
        .about = "Rendered check of glow (window and GPU)",
    },
    .{
        .name = "dof",
        .scene = "scenes/dof.scene",
        .graph = "dof.zon",
        .runs = &.{ .{ .name = "ref", .graph = "checks3d.zon" }, .{ .name = "check" } },
        .about = "Rendered check of depth of field (window and GPU)",
    },
    .{
        .name = "exposure",
        .scene = "scenes/exposure.scene",
        .graph = "exposure.zon",
        .runs = &.{ .{ .name = "ref", .graph = "checks3d.zon" }, .{ .name = "check" } },
        .about = "Rendered check of exposure, auto exposure and the tonemap curves (window and GPU)",
    },
    .{
        .name = "volfog",
        .scene = "scenes/volfog.scene",
        .graph = "volumetric.zon",
        .runs = &.{ .{ .name = "ref", .graph = "checks3d.zon" }, .{ .name = "check" } },
        .about = "Rendered check of volumetric fog (window and GPU)",
    },
    .{
        .name = "ssr",
        .scene = "scenes/ssr.scene",
        .graph = "ssr.zon",
        .runs = &.{ .{ .name = "ref", .graph = "checks3d.zon" }, .{ .name = "check" } },
        .about = "Rendered check of screen space reflections (window and GPU)",
    },
    .{
        .name = "ssrturn",
        .scene = "scenes/ssrturn.scene",
        .graph = "ssr.zon",
        .about = "Rendered check of reflections that travel across the screen (window and GPU)",
    },
    .{
        .name = "ssil",
        .scene = "scenes/ssil.scene",
        .graph = "ssil.zon",
        .runs = &.{ .{ .name = "ref", .graph = "checks3d.zon" }, .{ .name = "check" } },
        .about = "Rendered check of screen space indirect lighting (window and GPU)",
    },
    .{
        .name = "sdfgi",
        .scene = "scenes/sdfgi.scene",
        .graph = "sdfgi.zon",
        .runs = &.{ .{ .name = "ref", .graph = "checks3d.zon" }, .{ .name = "check" } },
        .about = "Rendered check of SDFGI (window and GPU)",
    },
};
