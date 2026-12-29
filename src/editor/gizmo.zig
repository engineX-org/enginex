//! ImGuizmo through the C shim in `gizmo_shim.h`: the transform handles and the view cube of the
//! 3D Scene view. Matrices are `math3d.Mat4` (column-major, as ImGuizmo wants them).
const m3 = @import("../math3d.zig");

pub const Op = enum(c_int) { translate = 0, rotate = 1, scale = 2 };
pub const Space = enum(c_int) { local = 0, world = 1 };

extern fn gz_begin_frame() void;
extern fn gz_set_viewport(drawlist: ?*anyopaque, x: f32, y: f32, w: f32, h: f32, orthographic: c_int) void;
extern fn gz_manipulate(view: [*]const f32, projection: [*]const f32, op: c_int, mode: c_int, matrix: [*]f32, snap: ?[*]const f32) c_int;
extern fn gz_is_over() c_int;
extern fn gz_is_using() c_int;
extern fn gz_held_moves_y() c_int;
extern fn gz_view_cube(view: [*]f32, length: f32, x: f32, y: f32, w: f32, h: f32, background: c_uint) void;
extern fn gz_view_cube_hovered() c_int;
extern fn gz_view_cube_using() c_int;

pub fn beginFrame() void {
    gz_begin_frame();
}

/// The panel the gizmo draws into, with the draw list of the current window.
pub fn setViewport(o: struct { drawlist: ?*anyopaque, x: f32, y: f32, w: f32, h: f32, orthographic: bool }) void {
    gz_set_viewport(o.drawlist, o.x, o.y, o.w, o.h, @intFromBool(o.orthographic));
}

/// Draws the handles of `op` on `matrix` and lets the pointer drag them. Returns true when
/// `matrix` changed this frame. `snap` is the step (units, degrees or scale factor) or null.
pub fn manipulate(o: struct { view: m3.Mat4, proj: m3.Mat4, op: Op, space: Space, matrix: *m3.Mat4, snap: ?f32 }) bool {
    const s = [3]f32{ o.snap orelse 0, o.snap orelse 0, o.snap orelse 0 };
    return gz_manipulate(&o.view.m, &o.proj.m, @backingInt(o.op), @backingInt(o.space), &o.matrix.m, if (o.snap != null) &s else null) != 0;
}

pub fn isOver() bool {
    return gz_is_over() != 0;
}

/// A handle is held: the drag is in progress.
pub fn isUsing() bool {
    return gz_is_using() != 0;
}

/// The held handle is a translate handle that moves along the gizmo's y axis: the Y arrow, the YZ
/// or XY plane, or the screen plane.
pub fn heldMovesY() bool {
    return gz_held_moves_y() != 0;
}

/// The view cube. Changes `view` when the user clicks or drags it.
pub fn viewCube(o: struct { view: *m3.Mat4, length: f32, x: f32, y: f32, w: f32, h: f32, background: u32 }) void {
    gz_view_cube(&o.view.m, o.length, o.x, o.y, o.w, o.h, o.background);
}

pub fn viewCubeHovered() bool {
    return gz_view_cube_hovered() != 0;
}

pub fn viewCubeUsing() bool {
    return gz_view_cube_using() != 0;
}
