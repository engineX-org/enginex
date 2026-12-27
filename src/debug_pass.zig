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

pub const Pass = struct {
    shader: sg.Shader = .{},
    pipes: [2]sg.Pipeline = .{ .{}, .{} },
    buf: sg.Buffer = .{},
    buf_cap: usize = 0,
    smp: sg.Sampler = .{},
    depths: [gfx.max_views]Depth = @splat(.{}),
    blank: Depth = .{},

    fn pipeline(self: *Pass, gx: *gfx.Gfx, window: bool) sg.Pipeline {
        const i = @intFromBool(!window);
        if (self.pipes[i].id != 0) return self.pipes[i];
        if (self.shader.id == 0) self.shader = gx.programShader("debugline", shd.debuglineShaderDesc);
        var d: sg.PipelineDesc = .{ .shader = self.shader, .color_count = 1 };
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
        self.pipes[i] = sg.makePipeline(d);
        return self.pipes[i];
    }

    /// Puts the frame's segments on the device. Once per frame, not inside a pass.
    pub fn upload(self: *Pass, lines: []const Line) void {
        if (lines.len == 0) return;
        if (lines.len > self.buf_cap) {
            if (self.buf.id != 0) sg.destroyBuffer(self.buf);
            self.buf_cap = std.math.ceilPowerOfTwo(usize, @max(lines.len, 1024)) catch lines.len;
            self.buf = sg.makeBuffer(.{ .usage = .{ .vertex_buffer = true, .write_transient = true }, .size = self.buf_cap * @sizeOf(Line) });
        }
        const bytes = lines.len * @sizeOf(Line);
        sg.writeBufferTransient(.{ .src = .{ .data = .{ .ptr = lines.ptr, .size = bytes } }, .dst = .{ .buffer = self.buf }, .size = bytes });
        if (self.smp.id == 0) self.smp = sg.makeSampler(.{ .min_filter = .NEAREST, .mag_filter = .NEAREST, .mipmap_filter = .NEAREST, .wrap_u = .CLAMP_TO_EDGE, .wrap_v = .CLAMP_TO_EDGE });
        self.blank.make(1, 1);
    }

    /// The depth attachment of view `set` at this size, for the renderer to fill. Not inside a pass.
    pub fn depthTarget(self: *Pass, set: usize, w: i32, h: i32) sg.View {
        self.depths[set].make(w, h);
        return self.depths[set].att;
    }

    /// Draws segments `first` to `first + count` of the uploaded ones. Inside the present pass.
    pub fn draw(self: *Pass, gx: *gfx.Gfx, first: u32, count: u32, p: Params) void {
        if (count == 0 or self.buf.id == 0) return;
        sg.applyPipeline(self.pipeline(gx, p.window));
        const vs = shd.VsParams{ .mvp = p.mvp, .screen = .{ p.width, p.height, p.line_px, if (gx.origin_top_left) 1 else 0 } };
        sg.applyUniforms(shd.UB_vs_params, sg.asRange(&vs));
        var bind = sg.Bindings{};
        bind.vertex_buffers[0] = self.buf;
        bind.vertex_buffer_offsets[0] = @intCast(first * @sizeOf(Line));
        bind.views[shd.VIEW_dl_depth] = if (p.depth_set) |s| self.depths[s].tex else self.blank.tex;
        bind.samplers[shd.SMP_dl_smp] = self.smp;
        sg.applyBindings(bind);
        sg.draw(0, 6, count);
    }

    pub fn invalidate(self: *Pass) void {
        for (&self.pipes) |*p| {
            if (p.id != 0) sg.destroyPipeline(p.*);
            p.* = .{};
        }
        if (self.shader.id != 0) sg.destroyShader(self.shader);
        self.shader = .{};
    }
};
