//! AMD FidelityFX Super Resolution 2.2.1 (MIT) on sokol: the host side of the compute shaders of the
//! `fsr2` package. It does what `ffx_fsr2.cpp` does for one context (resources, constants, the order
//! and size of the dispatches) and leaves out reactive and transparency masks, half precision and
//! dynamic resolution. Auto exposure is on. A `scene3d` camera must be perspective.
//!
//! The images FSR2 keeps are formats sokol can bind as storage images: `r32f` where the package
//! uses `r16f`, `r8` or `rg8`, and `rgba16f` where it uses `rg16f`, `rgba8` or `rgba16`.
const fileio = @import("../fileio.zig");
const math = @import("../math.zig");
const sokol = @import("sokol");
const std = @import("std");
const sg = sokol.gfx;

const shd_accumulate = @import("shd_fsr2_accumulate");
const shd_depth_clip = @import("shd_fsr2_depth_clip");
const shd_lock = @import("shd_fsr2_lock");
const shd_luminance = @import("shd_fsr2_compute_luminance_pyramid");
const shd_rcas = @import("shd_fsr2_rcas");
const shd_reconstruct = @import("shd_fsr2_reconstruct_previous_depth");

/// The constant buffer of the passes (`cbFSR2_t`), the same in each of the shaders.
// zlinter-disable-next-line declaration_naming - zlinter cannot resolve a type that comes from a generic call or an alias, so it reads the TitleCase type name as a constant
const Constants = shd_accumulate.Cbfsr2T;
comptime {
    for ([_]type{ shd_luminance, shd_reconstruct, shd_depth_clip, shd_lock, shd_rcas }) |m| {
        if (@sizeOf(m.Cbfsr2T) != @sizeOf(Constants)) @compileError("the FSR2 shaders disagree on cbFSR2_t");
    }
}

/// The mip of the luminance pyramid the shading change detection reads (`FFX_FSR2_SHADING_CHANGE_MIP_LEVEL`).
const shading_change_mip = 4;

/// What `ffxFsr2GetJitterPhaseCount` returns: the length of the jitter sequence.
pub fn jitterPhaseCount(render_w: i32, display_w: i32) i32 {
    const ratio = @as(f32, @floatFromInt(display_w)) / @as(f32, @floatFromInt(render_w));
    return @intFromFloat(8.0 * ratio * ratio);
}

/// The rectangle `SpdSetup` of `ffx_spd.h` gives the luminance pyramid for a render size.
pub const Spd = struct {
    groups: [2]u32,
    num_groups: u32,
    mips: u32,
};

pub fn spdSetup(w: u32, h: u32) Spd {
    const gx = (w - 1) / 64 + 1;
    const gy = (h - 1) / 64 + 1;
    const res: f32 = @floatFromInt(@max(w, h));
    return .{ .groups = .{ gx, gy }, .num_groups = gx * gy, .mips = @intFromFloat(@min(@floor(std.math.log2(res)), 12)) };
}

/// `FsrRcasCon` of `ffx_fsr1.h` with the sharpness remapped the way `fsr2Dispatch` does: `sharpness`
/// 1 is the strongest, and 0 is a lobe of zero (the filter passes the image through).
pub fn rcasConfig(sharpness: f32) [4]i32 {
    if (sharpness <= 0) return .{ 0, 0, 0, 0 };
    const stops = -2.0 * sharpness + 2.0;
    const sharp: f32 = std.math.exp2(-stops);
    const half: u16 = @bitCast(@as(f16, @floatCast(sharp)));
    const packed_half: u32 = @as(u32, half) | (@as(u32, half) << 16);
    return .{ @bitCast(sharp), @bitCast(packed_half), 0, 0 };
}

/// `deviceToViewDepth` of `setupDeviceDepthToViewSpaceDepthParams` for a depth buffer that is not
/// inverted and has a far plane: view depth is `[1] / (depth + [0])`, and `[2]`, `[3]` undo the x and y
/// scale of the projection.
pub fn deviceToView(near: f32, far: f32, tan_half_y: f32, aspect: f32) [4]f32 {
    const q = far / (near - far);
    const cot = 1.0 / tan_half_y;
    return .{ -q, q * near, aspect / cot, 1.0 / cot };
}

/// An image that compute passes write and later passes sample, and a pass can clear.
const Img = struct {
    img: sg.Image = .{},
    tex: sg.View = .{},
    store: sg.View = .{},
    att: sg.View = .{},
    w: i32 = 0,
    h: i32 = 0,

    fn make(w: i32, h: i32, fmt: sg.PixelFormat) Img {
        const img = sg.makeImage(.{ .usage = .{ .color_attachment = true, .storage_image = true }, .width = w, .height = h, .pixel_format = fmt });
        return .{
            .img = img,
            .tex = sg.makeView(.{ .texture = .{ .image = img } }),
            .store = sg.makeView(.{ .storage_image = .{ .image = img } }),
            .att = sg.makeView(.{ .color_attachment = .{ .image = img } }),
            .w = w,
            .h = h,
        };
    }

    fn clear(i: Img, c: [4]f32) void {
        var pa = sg.PassAction{};
        pa.colors[0] = .{ .load_action = .CLEAR, .clear_value = .{ .r = c[0], .g = c[1], .b = c[2], .a = c[3] } };
        var at = sg.Attachments{};
        at.colors[0] = i.att;
        sg.beginPass(.{ .action = pa, .attachments = at });
        sg.endPass();
    }

    fn destroy(i: *Img) void {
        if (i.img.id == 0) return;
        sg.destroyView(i.att);
        sg.destroyView(i.store);
        sg.destroyView(i.tex);
        sg.destroyImage(i.img);
        i.* = .{};
    }
};

const Buf = struct {
    buf: sg.Buffer = .{},
    view: sg.View = .{},

    fn make(words: usize, init: u32) Buf {
        const n = @max(words, 1);
        const data = fileio.uncounted.alloc(u32, n) catch @panic("oom");
        defer fileio.uncounted.free(data);
        @memset(data, init);
        const b = sg.makeBuffer(.{ .usage = .{ .storage_buffer = true }, .data = sg.asRange(data) });
        return .{ .buf = b, .view = sg.makeView(.{ .storage_buffer = .{ .buffer = b } }) };
    }

    fn destroy(b: *Buf) void {
        if (b.buf.id == 0) return;
        sg.destroyView(b.view);
        sg.destroyBuffer(b.buf);
        b.* = .{};
    }
};

/// A compute pipeline and the shader it was made from.
const Pass = struct {
    pipe: sg.Pipeline = .{},
    shader: sg.Shader = .{},

    fn make(desc: sg.ShaderDesc) Pass {
        const sh = sg.makeShader(desc);
        return .{ .pipe = sg.makePipeline(.{ .compute = true, .shader = sh }), .shader = sh };
    }

    fn destroy(p: Pass) void {
        sg.destroyPipeline(p.pipe);
        sg.destroyShader(p.shader);
    }
};

/// The pipelines and samplers every context shares.
pub const Shared = struct {
    ready: bool = false,
    luminance: Pass = .{},
    reconstruct: Pass = .{},
    depth_clip: Pass = .{},
    lock: Pass = .{},
    accumulate: Pass = .{},
    rcas: Pass = .{},
    point: sg.Sampler = .{},
    linear: sg.Sampler = .{},
    /// A single zero texel the reactive and transparency masks read.
    zero: sg.Image = .{},
    zero_tex: sg.View = .{},

    fn ensure(shared: *Shared) void {
        if (shared.ready) return;
        const be = sg.queryBackend();
        shared.* = .{
            .ready = true,
            .luminance = Pass.make(shd_luminance.fsr2LuminanceShaderDesc(be)),
            .reconstruct = Pass.make(shd_reconstruct.fsr2ReconstructShaderDesc(be)),
            .depth_clip = Pass.make(shd_depth_clip.fsr2DepthClipShaderDesc(be)),
            .lock = Pass.make(shd_lock.fsr2LockShaderDesc(be)),
            .accumulate = Pass.make(shd_accumulate.fsr2AccumulateShaderDesc(be)),
            .rcas = Pass.make(shd_rcas.fsr2RcasShaderDesc(be)),
            .point = sg.makeSampler(.{ .min_filter = .NEAREST, .mag_filter = .NEAREST, .mipmap_filter = .NEAREST, .wrap_u = .CLAMP_TO_EDGE, .wrap_v = .CLAMP_TO_EDGE }),
            .linear = sg.makeSampler(.{ .min_filter = .LINEAR, .mag_filter = .LINEAR, .mipmap_filter = .NEAREST, .wrap_u = .CLAMP_TO_EDGE, .wrap_v = .CLAMP_TO_EDGE }),
        };
        const zero = [_]u8{0};
        shared.zero = sg.makeImage(.{ .width = 1, .height = 1, .pixel_format = .R8, .data = sg.asRange(&zero) });
        shared.zero_tex = sg.makeView(.{ .texture = .{ .image = shared.zero } });
    }

    /// Frees what the contexts share (the backend is going away, or the shaders changed).
    pub fn invalidate(shared: *Shared) void {
        if (!shared.ready) return;
        for ([_]Pass{ shared.luminance, shared.reconstruct, shared.depth_clip, shared.lock, shared.accumulate, shared.rcas }) |p| p.destroy();
        sg.destroySampler(shared.point);
        sg.destroySampler(shared.linear);
        sg.destroyView(shared.zero_tex);
        sg.destroyImage(shared.zero);
        shared.* = .{};
    }
};

/// What one frame of FSR2 reads and writes.
pub const Params = struct {
    /// The pipelines and samplers of the renderer that owns the context.
    shared: *const Shared,
    /// The jittered HDR scene, the velocity (rg16f, half clip space) and the depth of the velocity
    /// stage, all at `render` size, as texture views.
    color: sg.View,
    velocity: sg.View,
    depth: sg.View,
    /// The rgba16f image of display size the upscaled picture goes to, as a storage image view.
    output: sg.View,
    render: math.Size,
    display: math.Size,
    /// This frame's jitter: the picture is moved right and down by it, in render pixels.
    jitter: [2]f32,
    /// Motion vector units to UV: -1 for x, and y with the sign of the image's rows.
    motion_scale: [2]f32,
    near: f32,
    far: f32,
    tan_half_y: f32,
    /// Seconds since the last frame, clamped to 0..1 by `dispatch`.
    dt: f32,
    /// 0 to 1, as `FfxFsr2DispatchDescription.sharpness`; 0 passes the image through RCAS.
    sharpness: f32,
    /// The history is not valid: the first frame, a camera cut, a new size.
    reset: bool,
};

/// The state of one upscaler: its images and buffers, sized for a render and a display size.
pub const Context = struct {
    render: math.Size = .{ .w = 0, .h = 0 },
    display: math.Size = .{ .w = 0, .h = 0 },
    dil_depth: Img = .{},
    dil_mv: [2]Img = .{ .{}, .{} },
    lock_luma: Img = .{},
    prepared: Img = .{},
    reactive: Img = .{},
    lock_status: [2]Img = .{ .{}, .{} },
    upscaled: [2]Img = .{ .{}, .{} },
    new_locks: Img = .{},
    luma_history: [2]Img = .{ .{}, .{} },
    luma_mip: Img = .{},
    exposure: Img = .{},
    rec_depth: Buf = .{},
    spd_mip5: Buf = .{},
    spd_counter: Buf = .{},
    frame_index: u32 = 0,
    resource_frame: u32 = 0,
    jitter_phases: f32 = 0,
    first: bool = true,

    /// Makes the images again when the sizes changed. Returns true when it did, which means the
    /// history is empty.
    pub fn ensure(c: *Context, shared: *Shared, render: math.Size, display: math.Size) bool {
        shared.ensure();
        if (c.dil_depth.img.id != 0 and std.meta.eql(c.render, render) and std.meta.eql(c.display, display)) return false;
        c.destroy();
        c.render = render;
        c.display = display;
        const rw = render.w;
        const rh = render.h;
        const dw = display.w;
        const dh = display.h;
        c.dil_depth = Img.make(rw, rh, .R32F);
        c.dil_mv = .{ Img.make(rw, rh, .RGBA16F), Img.make(rw, rh, .RGBA16F) };
        c.lock_luma = Img.make(rw, rh, .R32F);
        c.prepared = Img.make(rw, rh, .RGBA16F);
        c.reactive = Img.make(rw, rh, .RGBA16F);
        c.lock_status = .{ Img.make(dw, dh, .RGBA16F), Img.make(dw, dh, .RGBA16F) };
        c.upscaled = .{ Img.make(dw, dh, .RGBA16F), Img.make(dw, dh, .RGBA16F) };
        c.new_locks = Img.make(dw, dh, .R32F);
        c.luma_history = .{ Img.make(dw, dh, .RGBA16F), Img.make(dw, dh, .RGBA16F) };
        c.luma_mip = Img.make(@max(1, (rw >> 1) >> shading_change_mip), @max(1, (rh >> 1) >> shading_change_mip), .RGBA16F);
        c.exposure = Img.make(1, 1, .RG32F);
        const words: usize = @intCast(rw * rh);
        // The farthest depth, which the lock pass writes again after each frame.
        c.rec_depth = Buf.make(words, 0x3f800000);
        const mip5: usize = @intCast(@divFloor(rw + 31, 32) * @divFloor(rh + 31, 32));
        c.spd_mip5 = Buf.make(mip5, 0);
        c.spd_counter = Buf.make(1, 0);
        for ([_]*const Img{ &c.dil_depth, &c.dil_mv[0], &c.dil_mv[1], &c.lock_luma, &c.prepared, &c.reactive, &c.new_locks, &c.luma_history[0], &c.luma_history[1] }) |i| i.clear(.{ 0, 0, 0, 0 });
        c.clearHistory();
        c.frame_index = 0;
        c.resource_frame = 0;
        c.jitter_phases = 0;
        c.first = true;
        return true;
    }

    /// What `fsr2Dispatch` clears when the accumulation restarts.
    fn clearHistory(c: *Context) void {
        for (c.lock_status) |i| i.clear(.{ 0, 0, 0, 0 });
        for (c.upscaled) |i| i.clear(.{ 0, 0, 0, 0 });
        c.luma_mip.clear(.{ 0, 0, 0, 0 });
        c.exposure.clear(.{ -1, 1e8, 0, 0 });
    }

    pub fn destroy(c: *Context) void {
        for ([_]*Img{ &c.dil_depth, &c.dil_mv[0], &c.dil_mv[1], &c.lock_luma, &c.prepared, &c.reactive, &c.lock_status[0], &c.lock_status[1], &c.upscaled[0], &c.upscaled[1], &c.new_locks, &c.luma_history[0], &c.luma_history[1], &c.luma_mip, &c.exposure }) |i| i.destroy();
        c.rec_depth.destroy();
        c.spd_mip5.destroy();
        c.spd_counter.destroy();
        c.* = .{};
    }

    fn constants(c: *Context, p: Params, reset: bool) Constants {
        var k = std.mem.zeroes(Constants);
        const aspect = @as(f32, @floatFromInt(p.render.w)) / @as(f32, @floatFromInt(p.render.h));
        const target: f32 = @floatFromInt(jitterPhaseCount(p.render.w, p.display.w));
        if (reset or c.jitter_phases == 0) {
            c.jitter_phases = target;
        } else if (target > c.jitter_phases) {
            c.jitter_phases += 1;
        } else if (target < c.jitter_phases) {
            c.jitter_phases -= 1;
        }
        const div: i32 = 2 << shading_change_mip;
        k.iSizes0 = .{ p.render.w, p.render.h, p.render.w, p.render.h };
        k.iSizes1 = .{ p.display.w, p.display.h, p.render.w, p.render.h };
        k.iLuma = .{ @divTrunc(p.render.w, div), @divTrunc(p.render.h, div), shading_change_mip, if (reset) 0 else @intCast(c.frame_index +% 1) };
        k.fDeviceToViewDepth = deviceToView(p.near, p.far, p.tan_half_y, aspect);
        k.fJitterMv = .{ p.jitter[0], p.jitter[1], p.motion_scale[0], p.motion_scale[1] };
        k.fDownscaleMvj = .{ @as(f32, @floatFromInt(p.render.w)) / @as(f32, @floatFromInt(p.display.w)), @as(f32, @floatFromInt(p.render.h)) / @as(f32, @floatFromInt(p.display.h)), 0, 0 };
        k.fExposure = .{ 1, 1, p.tan_half_y * aspect, c.jitter_phases };
        k.fMisc = .{ std.math.clamp(p.dt, 0, 1), 0, 1, 0 };
        return k;
    }

    /// The compute passes of one frame: luminance pyramid, reconstruction and dilation, depth clip,
    /// lock, accumulation, and the sharpening that writes `p.output`. `ensure` has been called with the
    /// sizes of `p`.
    pub fn dispatch(c: *Context, p: Params) void {
        const shared = p.shared;
        const reset = p.reset or c.first;
        c.first = false;
        if (reset) c.clearHistory();
        const odd = (c.resource_frame & 1) == 1;
        const lock_src = &c.lock_status[@intFromBool(odd)];
        const lock_dst = &c.lock_status[@intFromBool(!odd)];
        const up_src = &c.upscaled[@intFromBool(odd)];
        const up_dst = &c.upscaled[@intFromBool(!odd)];
        const mv_dst = &c.dil_mv[@intFromBool(odd)];
        const mv_prev = &c.dil_mv[@intFromBool(!odd)];
        const hist_src = &c.luma_history[@intFromBool(odd)];
        const hist_dst = &c.luma_history[@intFromBool(!odd)];
        c.resource_frame +%= 1;
        const k = c.constants(p, reset);
        c.frame_index = @intCast(k.iLuma[3]);

        const rw: u32 = @intCast(p.render.w);
        const rh: u32 = @intCast(p.render.h);
        const gx = (rw + 7) / 8;
        const gy = (rh + 7) / 8;

        const spd = spdSetup(rw, rh);
        // Metal does not show one threadgroup's device writes to another within a dispatch, so the last
        // group's pass over every group's mip runs alone in a second dispatch: the first one claims N+1 groups.
        const tail = spd.mips > 6;
        var spd_k = shd_luminance.CbspdT{ .mips = @intCast(spd.mips), .numWorkGroups = @intCast(spd.num_groups + @intFromBool(tail)), .workGroupOffset = .{ 0, 0 }, .renderSize = .{ p.render.w, p.render.h } };
        const spd_grids = [_][2]u32{ spd.groups, .{ 1, 1 } };
        for (spd_grids[0 .. 1 + @as(usize, @intFromBool(tail))]) |grid| {
            sg.beginPass(.{ .compute = true });
            sg.applyPipeline(shared.luminance.pipe);
            var b = sg.Bindings{};
            b.views[shd_luminance.VIEW_r_input_color_jittered] = p.color;
            b.views[shd_luminance.VIEW_rw_img_mip_shading_change] = c.luma_mip.store;
            b.views[shd_luminance.VIEW_rw_img_mip_5_t] = c.spd_mip5.view;
            b.views[shd_luminance.VIEW_rw_spd_global_atomic_t] = c.spd_counter.view;
            b.views[shd_luminance.VIEW_rw_auto_exposure] = c.exposure.store;
            b.samplers[shd_luminance.SMP_s_LinearClamp] = shared.linear;
            sg.applyBindings(b);
            sg.applyUniforms(shd_luminance.UB_cbFSR2_t, sg.asRange(&k));
            sg.applyUniforms(shd_luminance.UB_cbSPD_t, sg.asRange(&spd_k));
            sg.dispatch(@intCast(grid[0]), @intCast(grid[1]), 1);
            sg.endPass();
        }
        {
            sg.beginPass(.{ .compute = true });
            sg.applyPipeline(shared.reconstruct.pipe);
            var b = sg.Bindings{};
            b.views[shd_reconstruct.VIEW_r_input_motion_vectors] = p.velocity;
            b.views[shd_reconstruct.VIEW_r_input_depth] = p.depth;
            b.views[shd_reconstruct.VIEW_r_input_color_jittered] = p.color;
            b.views[shd_reconstruct.VIEW_r_input_exposure] = c.exposure.tex;
            b.views[shd_reconstruct.VIEW_rw_reconstructed_previous_nearest_depth_t] = c.rec_depth.view;
            b.views[shd_reconstruct.VIEW_rw_dilated_motion_vectors] = mv_dst.store;
            b.views[shd_reconstruct.VIEW_rw_dilatedDepth] = c.dil_depth.store;
            b.views[shd_reconstruct.VIEW_rw_lock_input_luma] = c.lock_luma.store;
            b.samplers[shd_reconstruct.SMP_s_PointClamp] = shared.point;
            sg.applyBindings(b);
            sg.applyUniforms(shd_reconstruct.UB_cbFSR2_t, sg.asRange(&k));
            sg.dispatch(@intCast(gx), @intCast(gy), 1);
            sg.endPass();
        }
        {
            sg.beginPass(.{ .compute = true });
            sg.applyPipeline(shared.depth_clip.pipe);
            var b = sg.Bindings{};
            b.views[shd_depth_clip.VIEW_r_reconstructed_previous_nearest_depth_t] = c.rec_depth.view;
            b.views[shd_depth_clip.VIEW_r_dilated_motion_vectors] = mv_dst.tex;
            b.views[shd_depth_clip.VIEW_r_dilatedDepth] = c.dil_depth.tex;
            b.views[shd_depth_clip.VIEW_r_reactive_mask] = shared.zero_tex;
            b.views[shd_depth_clip.VIEW_r_transparency_and_composition_mask] = shared.zero_tex;
            b.views[shd_depth_clip.VIEW_r_previous_dilated_motion_vectors] = mv_prev.tex;
            b.views[shd_depth_clip.VIEW_r_input_motion_vectors] = p.velocity;
            b.views[shd_depth_clip.VIEW_r_input_color_jittered] = p.color;
            b.views[shd_depth_clip.VIEW_r_input_depth] = p.depth;
            b.views[shd_depth_clip.VIEW_r_input_exposure] = c.exposure.tex;
            b.views[shd_depth_clip.VIEW_rw_dilated_reactive_masks] = c.reactive.store;
            b.views[shd_depth_clip.VIEW_rw_prepared_input_color] = c.prepared.store;
            b.samplers[shd_depth_clip.SMP_s_PointClamp] = shared.point;
            b.samplers[shd_depth_clip.SMP_s_LinearClamp] = shared.linear;
            sg.applyBindings(b);
            sg.applyUniforms(shd_depth_clip.UB_cbFSR2_t, sg.asRange(&k));
            sg.dispatch(@intCast(gx), @intCast(gy), 1);
            sg.endPass();
        }
        {
            sg.beginPass(.{ .compute = true });
            sg.applyPipeline(shared.lock.pipe);
            var b = sg.Bindings{};
            b.views[shd_lock.VIEW_r_lock_input_luma] = c.lock_luma.tex;
            b.views[shd_lock.VIEW_rw_new_locks] = c.new_locks.store;
            b.views[shd_lock.VIEW_rw_reconstructed_previous_nearest_depth_t] = c.rec_depth.view;
            b.samplers[shd_lock.SMP_s_PointClamp] = shared.point;
            sg.applyBindings(b);
            sg.applyUniforms(shd_lock.UB_cbFSR2_t, sg.asRange(&k));
            sg.dispatch(@intCast(gx), @intCast(gy), 1);
            sg.endPass();
        }
        {
            sg.beginPass(.{ .compute = true });
            sg.applyPipeline(shared.accumulate.pipe);
            var b = sg.Bindings{};
            b.views[shd_accumulate.VIEW_r_input_exposure] = c.exposure.tex;
            b.views[shd_accumulate.VIEW_r_dilated_reactive_masks] = c.reactive.tex;
            b.views[shd_accumulate.VIEW_r_dilated_motion_vectors] = mv_dst.tex;
            b.views[shd_accumulate.VIEW_r_internal_upscaled_color] = up_src.tex;
            b.views[shd_accumulate.VIEW_r_lock_status] = lock_src.tex;
            b.views[shd_accumulate.VIEW_r_prepared_input_color] = c.prepared.tex;
            b.views[shd_accumulate.VIEW_r_imgMips] = c.luma_mip.tex;
            b.views[shd_accumulate.VIEW_r_luma_history] = hist_src.tex;
            b.views[shd_accumulate.VIEW_rw_internal_upscaled_color] = up_dst.store;
            b.views[shd_accumulate.VIEW_rw_lock_status] = lock_dst.store;
            b.views[shd_accumulate.VIEW_rw_new_locks] = c.new_locks.store;
            b.views[shd_accumulate.VIEW_rw_luma_history] = hist_dst.store;
            b.samplers[shd_accumulate.SMP_s_PointClamp] = shared.point;
            b.samplers[shd_accumulate.SMP_s_LinearClamp] = shared.linear;
            sg.applyBindings(b);
            sg.applyUniforms(shd_accumulate.UB_cbFSR2_t, sg.asRange(&k));
            sg.dispatch(@intCast((p.display.w + 7) >> 3), @intCast((p.display.h + 7) >> 3), 1);
            sg.endPass();
        }
        {
            sg.beginPass(.{ .compute = true });
            sg.applyPipeline(shared.rcas.pipe);
            var b = sg.Bindings{};
            b.views[shd_rcas.VIEW_r_input_exposure] = c.exposure.tex;
            b.views[shd_rcas.VIEW_r_rcas_input] = up_dst.tex;
            b.views[shd_rcas.VIEW_rw_upscaled_output] = p.output;
            b.samplers[shd_rcas.SMP_s_PointClamp] = shared.point;
            sg.applyBindings(b);
            sg.applyUniforms(shd_rcas.UB_cbFSR2_t, sg.asRange(&k));
            sg.applyUniforms(shd_rcas.UB_cbRCAS_t, sg.asRange(&shd_rcas.CbrcasT{ .rcasConfig = rcasConfig(p.sharpness) }));
            sg.dispatch(@intCast((p.display.w + 15) >> 4), @intCast((p.display.h + 15) >> 4), 1);
            sg.endPass();
        }
    }
};

test "fsr2: the jitter sequence is 8 phases at native size and grows with the square of the ratio" {
    // Pins the formula of ffxFsr2GetJitterPhaseCount, which the plan and the renderer both rely on.
    try std.testing.expectEqual(@as(i32, 8), jitterPhaseCount(1920, 1920));
    try std.testing.expectEqual(@as(i32, 32), jitterPhaseCount(960, 1920));
    try std.testing.expectEqual(@as(i32, 72), jitterPhaseCount(640, 1920));
}

test "fsr2: the luminance pyramid covers the render size in 64 pixel groups and at most 12 mips" {
    // Pins SpdSetup, whose result the shader takes as constants.
    const s = spdSetup(1280, 720);
    try std.testing.expectEqual([2]u32{ 20, 12 }, s.groups);
    try std.testing.expectEqual(@as(u32, 240), s.num_groups);
    try std.testing.expectEqual(@as(u32, 10), s.mips);
    try std.testing.expectEqual(@as(u32, 12), spdSetup(16384, 16384).mips);
}
