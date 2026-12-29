const deep = @import("sub/deep.zig");

/// A lamp.
pub const Lamp = struct {
    /// How bright it is.
    /// One lux per unit.
    energy: f32 = 1,
    plain: bool = false,

    pub const Shade = struct {
        /// The colour.
        tint: u32 = 0,
    };
};

test {
    _ = deep;
}
