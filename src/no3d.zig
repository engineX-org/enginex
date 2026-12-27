// zlinter-disable no_empty_block - every function stands in for the 3D renderer in a 2D project and does nothing
//! What `gfx` calls in place of the 3D renderer when the project has no 3D half (profile `2d`). A
//! graph with a `scene3d` pass never gets this far: the render graph loader refuses it.
const Gfx = @import("gfx.zig").Gfx;

pub fn invalidatePipelines() void {}
pub fn beginPrepare() void {}
pub fn prepareStep(_: *Gfx, _: anytype, _: anytype, _: bool) void {}
pub fn prepareView(_: *Gfx, _: usize, _: anytype) void {}
pub fn uploadFrame(_: *Gfx) void {}
pub fn endView(_: *Gfx) void {}
pub fn runStep(_: anytype) void {}
pub fn cameraParams() [4]f32 {
    return .{ 0, 0, 0, 0 };
}
pub fn tonemapParams() [4]f32 {
    return .{ 0, 0, 0, 0 };
}
pub fn debugMode() f32 {
    return 0;
}
pub fn takeHistoryReset(_: usize) bool {
    return false;
}
pub fn debugView(_: *Gfx, _: anytype, _: i32, _: i32) ?@import("math3d.zig").Mat4 {
    return null;
}
pub fn jitterNdc() [2]f32 {
    return .{ 0, 0 };
}
/// FSR2 does not exist without the 3D renderer; `gfx` never runs it.
pub const fsr2 = struct {
    pub const Context = struct {
        pub fn destroy(_: *Context) void {}
    };
    pub fn invalidate() void {}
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
