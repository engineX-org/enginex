//! Clustered forward lighting: the view frustum is cut into a 3D grid of clusters (froxels), and
//! every cluster gets the list of lights that reach it, so a fragment shades with the few lights
//! of its own cluster instead of all of them.
//!
//! Grid: `gx` x `gy` tiles of the screen (by NDC, so the grid follows the viewport size) and `gz`
//! depth slices that grow exponentially from the near plane to the far plane. A cluster's box is
//! the view-space box around its eight corners. A light reaches a cluster when its bounding sphere
//! (`lights.boundingSphere`) touches that box. A cluster keeps at most `max_per_cluster` lights, in
//! ascending light order; further lights are dropped.
//!
//! A compute shader (`cluster.glsl`, one thread per cluster) writes the lists into one R32UI image, with
//! cluster = (z * gy + y) * gx + x, and the fragment shader reads that image as a texture.
//!
//! The image is `list_width` (`max_per_cluster` + 1) texels wide and `list_rows` rows high: row
//! `c` holds the lights of cluster `c` and, in its last texel, their count; row `clusters + c` the
//! same for the decals (a decal is a box, and reaches a cluster when the boxes overlap), and row
//! `2 * clusters + c` for the reflection probes (boxes too).
const m3 = @import("../math3d.zig");

pub const gx = 16;
pub const gy = 9;
pub const gz = 24;
pub const clusters = gx * gy * gz;
pub const max_per_cluster = 64;
/// Texels per row of the list image: the indices, then the count.
pub const list_width = max_per_cluster + 1;
pub const list_rows = 3 * clusters;

/// What the grid depends on: the camera.
pub const View = struct {
    view: m3.Mat4,
    near: f32,
    far: f32,
    /// Half extents of the near plane per unit depth for a perspective camera (tan of the half
    /// angles); half width and height in metres for an orthographic one.
    half_x: f32,
    half_y: f32,
    ortho: bool = false,
};
