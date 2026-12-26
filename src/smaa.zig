//! SMAA 1x (Jimenez et al., MIT, the `smaa` package): the shared images and pipelines of the edge
//! detection and blending weight passes. The effect itself (the blend pass, its fields and what it
//! reads) is `rendergraph/effects.zig`; `gfx` records the passes. Compiled only when the build has SMAA.
const sokol = @import("sokol");
const sg = sokol.gfx;
const area_data = @import("smaa_area");
const search_data = @import("smaa_search");
const shd = @import("shd_smaa");

/// Formats of the two images between the passes: the edges (red: left edge, green: top edge of a
/// pixel) and the blending weights.
pub const edges_format: sg.PixelFormat = .RG8;
pub const weights_format: sg.PixelFormat = .RGBA8;

const area_w: i32 = 160;
const area_h: i32 = 560;
const search_w: i32 = 64;
const search_h: i32 = 16;

comptime {
    if (@sizeOf(@TypeOf(area_data.areaTexBytes)) != area_w * area_h * 2) @compileError("smaa: AreaTex.h is not 160 x 560 RG8");
    if (@sizeOf(@TypeOf(search_data.searchTexBytes)) != search_w * search_h) @compileError("smaa: SearchTex.h is not 64 x 16 R8");
}

pub const Textures = struct { area: sg.View, search: sg.View };
pub const Pipelines = struct { edges: sg.Pipeline, weights: sg.Pipeline };

var area_img: sg.Image = .{};
var search_img: sg.Image = .{};
var tex: Textures = .{ .area = .{}, .search = .{} };
var pipes: ?Pipelines = null;
var shaders: [2]sg.Shader = .{ .{}, .{} };

/// The lookup textures of the weight pass, uploaded on first use: AreaTex.h as RG8 160 x 560 and
/// SearchTex.h as R8 64 x 16.
pub fn textures() Textures {
    if (tex.area.id != 0) return tex;
    area_img = sg.makeImage(.{
        .width = area_w,
        .height = area_h,
        .pixel_format = .RG8,
        .data = .{ .ptr = &area_data.areaTexBytes, .size = @sizeOf(@TypeOf(area_data.areaTexBytes)) },
    });
    search_img = sg.makeImage(.{
        .width = search_w,
        .height = search_h,
        .pixel_format = .R8,
        .data = .{ .ptr = &search_data.searchTexBytes, .size = @sizeOf(@TypeOf(search_data.searchTexBytes)) },
    });
    tex = .{
        .area = sg.makeView(.{ .texture = .{ .image = area_img } }),
        .search = sg.makeView(.{ .texture = .{ .image = search_img } }),
    };
    return tex;
}

/// The pipelines of the edge and weight passes, made on first use. Neither blends or tests depth.
pub fn pipelines() Pipelines {
    if (pipes) |p| return p;
    const backend = sg.queryBackend();
    shaders[0] = sg.makeShader(shd.smaaEdgesShaderDesc(backend));
    shaders[1] = sg.makeShader(shd.smaaWeightsShaderDesc(backend));
    var out: Pipelines = undefined;
    inline for (.{ .{ "edges", 0, edges_format }, .{ "weights", 1, weights_format } }) |e| {
        var d: sg.PipelineDesc = .{ .shader = shaders[e[1]], .color_count = 1 };
        d.depth.pixel_format = .NONE;
        d.colors[0].pixel_format = e[2];
        @field(out, e[0]) = sg.makePipeline(d);
    }
    pipes = out;
    return out;
}

/// Destroys the pipelines and shaders; the next `pipelines` call builds them again.
pub fn invalidate() void {
    const p = pipes orelse return;
    sg.destroyPipeline(p.edges);
    sg.destroyPipeline(p.weights);
    for (&shaders) |*s| {
        sg.destroyShader(s.*);
        s.* = .{};
    }
    pipes = null;
}
