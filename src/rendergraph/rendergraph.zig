//! Render graph: the data-driven frame pipeline. See `schema.zig` for the file format,
//! `effects.zig` for the shaders a graph can name, `plan.zig` for the compiler and `host.zig` for
//! loading and hot reload. `gfx.zig` runs the plan on the GPU.
const std = @import("std");

pub const schema = @import("schema.zig");
pub const effects = @import("effects.zig");
pub const plan = @import("plan.zig");
pub const host = @import("host.zig");
pub const reload = @import("reload.zig");
pub const quality = @import("quality.zig");
pub const settings = @import("settings.zig");
pub const writer = @import("writer.zig");
pub const reflect = @import("../material/reflect.zig");
pub const material = @import("../material/material.zig");

test {
    std.testing.refAllDecls(@This());
    _ = @import("tests.zig");
    _ = @import("quality_tests.zig");
}
