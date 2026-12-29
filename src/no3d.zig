// zlinter-disable no_empty_block - every function stands in for the 3D renderer in a 2D project and does nothing
//! What `gfx` calls in place of the 3D renderer when the project has no 3D half (profile `2d`). A
//! graph with a `scene3d` pass never gets this far: the render graph loader refuses it.
const Gfx = @import("gfx.zig").Gfx;

pub const Render3d = struct {
    fsr2: fsr2.Shared = .{},

    pub fn deinit(_: *Render3d) void {}
    pub fn invalidatePipelines(_: *Render3d) void {}
    pub fn beginPrepare(_: *Render3d) void {}
    pub fn prepareStep(_: *Render3d, _: *Gfx, _: anytype, _: anytype, _: bool) void {}
    pub fn prepareView(_: *Render3d, _: *Gfx, _: usize, _: anytype) void {}
    pub fn uploadFrame(_: *Render3d, _: *Gfx) void {}
    pub fn endView(_: *Render3d, _: *Gfx) void {}
    pub fn runStep(_: *Render3d, _: anytype) void {}
    pub fn cameraParams(_: *Render3d) [4]f32 {
        return .{ 0, 0, 0, 0 };
    }
    pub fn tonemapParams(_: *Render3d) [4]f32 {
        return .{ 0, 0, 0, 0 };
    }
    pub fn debugMode(_: *Render3d) f32 {
        return 0;
    }
    pub fn viewMatrix(_: *Render3d) [16]f32 {
        return @import("math3d.zig").Mat4.identity.m;
    }
    pub fn invViewProj(_: *Render3d) [16]f32 {
        return @import("math3d.zig").Mat4.identity.m;
    }
    pub fn cameraPos(_: *Render3d) [3]f32 {
        return .{ 0, 0, 0 };
    }
    pub fn sunDir(_: *Render3d) [4]f32 {
        return .{ 0, 0, 0, 0 };
    }
    pub fn skyTexture(_: *Render3d) @import("gfx.zig").Texture {
        return .{};
    }
    pub fn skyParams(_: *Render3d) [4]f32 {
        return .{ 0, 0, 0, 0 };
    }
    pub fn takeHistoryReset(_: *Render3d, _: usize) bool {
        return false;
    }
    pub fn debugView(_: *Render3d, _: *Gfx, _: anytype, _: i32, _: i32) ?@import("math3d.zig").Mat4 {
        return null;
    }
    pub fn jitterNdc(_: *Render3d) [2]f32 {
        return .{ 0, 0 };
    }
};
/// FSR2 does not exist without the 3D renderer; `gfx` never runs it.
pub const fsr2 = struct {
    pub const Context = struct {
        pub fn destroy(_: *Context) void {}
    };
    pub const Shared = struct {
        pub fn invalidate(_: *Shared) void {}
    };
    pub fn jitterPhaseCount(_: i32, _: i32) i32 {
        return 1;
    }
};
pub const smaa = struct {
    pub const Pass = struct {
        pub fn pipelines(_: *Pass) void {}
        pub fn invalidate(_: *Pass) void {}
    };
};
