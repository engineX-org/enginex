//! The line pass of `debug.zig`. `gfx` uploads the frame's segments once and draws them inside the
//! present pass, after the graph's last effect: 3D segments with the view's projection, 2D ones with
//! the output's world transform. A depth tested segment is compared in the pixel shader with a
//! depth image of its own, which the 3D renderer fills for the views that need it.
const sokol = @import("sokol");
const std = @import("std");
const sg = sokol.gfx;
const debug = @import("debug.zig");
const gfx = @import("gfx.zig");
const shd = @import("shd_debugline");

const Line = debug.Line;

var shader: sg.Shader = .{};
var pipes: [2]sg.Pipeline = .{ .{}, .{} };
var buf: sg.Buffer = .{};
var buf_cap: usize = 0;
var smp: sg.Sampler = .{};

const Depth = struct {
    img: sg.Image = .{},
    att: sg.View = .{},
    tex: sg.View = .{},
    w: i32 = 0,
    h: i32 = 0,

    fn make(d: *Depth, w: i32, h: i32) void {
        if (d.img.id != 0 and d.w == w and d.h == h) return;
        d.destroy();
        d.img = sg.makeImage(.{ .usage = .{ .depth_stencil_attachment = true }, .width = w, .height = h, .pixel_format = .DEPTH, .sample_count = 1 });
        d.att = sg.makeView(.{ .depth_stencil_attachment = .{ .image = d.img } });
        d.tex = sg.makeView(.{ .texture = .{ .image = d.img } });
        d.w = w;
        d.h = h;
        // Vulkan: sokol asserts when a pass samples an image no pass has written.
        var at = sg.Attachments{};
        at.depth_stencil = d.att;
        var pa = sg.PassAction{};
        pa.depth = .{ .load_action = .CLEAR, .store_action = .STORE, .clear_value = 1 };
        sg.beginPass(.{ .action = pa, .attachments = at });
        sg.endPass();
    }

    fn destroy(d: *Depth) void {
        if (d.img.id == 0) return;
        sg.destroyView(d.att);
        sg.destroyView(d.tex);
        sg.destroyImage(d.img);
        d.* = .{};
    }
};

var depths: [gfx.max_views]Depth = @splat(.{});
var blank: Depth = .{};

fn pipeline(gx: *gfx.Gfx, window: bool) sg.Pipeline {
    const i = @intFromBool(!window);
    if (pipes[i].id != 0) return pipes[i];
    if (shader.id == 0) shader = gx.programShader("debugline", shd.debuglineShaderDesc);
    var d: sg.PipelineDesc = .{ .shader = shader, .color_count = 1 };
    d.layout.buffers[0] = .{ .stride = @sizeOf(Line), .step_func = .PER_INSTANCE };
    d.layout.attrs[shd.ATTR_debugline_a0] = .{ .format = .FLOAT3, .offset = @offsetOf(Line, "a") };
    d.layout.attrs[shd.ATTR_debugline_b0] = .{ .format = .FLOAT3, .offset = @offsetOf(Line, "b") };
    d.layout.attrs[shd.ATTR_debugline_color0] = .{ .format = .UBYTE4N, .offset = @offsetOf(Line, "color") };
    d.layout.attrs[shd.ATTR_debugline_flags0] = .{ .format = .UBYTE4N, .offset = @offsetOf(Line, "depth") };
    d.colors[0].blend = .{
        .enabled = true,
        .src_factor_rgb = .SRC_ALPHA,
        .dst_factor_rgb = .ONE_MINUS_SRC_ALPHA,
        .src_factor_alpha = .ZERO,
        .dst_factor_alpha = .ONE,
    };
    if (!window) {
        d.sample_count = 1;
        d.depth.pixel_format = .NONE;
        d.colors[0].pixel_format = .RGBA8;
    }
    pipes[i] = sg.makePipeline(d);
    return pipes[i];
}

/// Puts the frame's segments on the device. Once per frame, not inside a pass.
pub fn upload(lines: []const Line) void {
    if (lines.len == 0) return;
    if (lines.len > buf_cap) {
        if (buf.id != 0) sg.destroyBuffer(buf);
        buf_cap = std.math.ceilPowerOfTwo(usize, @max(lines.len, 1024)) catch lines.len;
        buf = sg.makeBuffer(.{ .usage = .{ .vertex_buffer = true, .write_transient = true }, .size = buf_cap * @sizeOf(Line) });
    }
    const bytes = lines.len * @sizeOf(Line);
    sg.writeBufferTransient(.{ .src = .{ .data = .{ .ptr = lines.ptr, .size = bytes } }, .dst = .{ .buffer = buf }, .size = bytes });
    if (smp.id == 0) smp = sg.makeSampler(.{ .min_filter = .NEAREST, .mag_filter = .NEAREST, .mipmap_filter = .NEAREST, .wrap_u = .CLAMP_TO_EDGE, .wrap_v = .CLAMP_TO_EDGE });
    blank.make(1, 1);
}

/// The depth attachment of view `set` at this size, for the renderer to fill. Not inside a pass.
pub fn depthTarget(set: usize, w: i32, h: i32) sg.View {
    depths[set].make(w, h);
    return depths[set].att;
}

pub const Params = struct {
    /// World to clip space, column major.
    mvp: [16]f32,
    /// Size of the viewport in pixels and the width of a line in pixels.
    width: f32,
    height: f32,
    line_px: f32,
    /// The view whose depth image the depth tested segments read; null when none is.
    depth_set: ?usize = null,
    window: bool,
};

/// Draws segments `first` to `first + count` of the uploaded ones. Inside the present pass.
pub fn draw(gx: *gfx.Gfx, first: u32, count: u32, p: Params) void {
    if (count == 0 or buf.id == 0) return;
    sg.applyPipeline(pipeline(gx, p.window));
    const vs = shd.VsParams{ .mvp = p.mvp, .screen = .{ p.width, p.height, p.line_px, if (gx.origin_top_left) 1 else 0 } };
    sg.applyUniforms(shd.UB_vs_params, sg.asRange(&vs));
    var bind = sg.Bindings{};
    bind.vertex_buffers[0] = buf;
    bind.vertex_buffer_offsets[0] = @intCast(first * @sizeOf(Line));
    bind.views[shd.VIEW_dl_depth] = if (p.depth_set) |s| depths[s].tex else blank.tex;
    bind.samplers[shd.SMP_dl_smp] = smp;
    sg.applyBindings(bind);
    sg.draw(0, 6, count);
}

/// For `gfx`: the shader was recompiled, or the device is going away.
pub fn invalidate() void {
    for (&pipes) |*p| {
        if (p.id != 0) sg.destroyPipeline(p.*);
        p.* = .{};
    }
    if (shader.id != 0) sg.destroyShader(shader);
    shader = .{};
}
