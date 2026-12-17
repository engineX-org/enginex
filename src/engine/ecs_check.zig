//! Root of the cross-compile check (`zig build check-cross`): just the ECS and platform tests,
//! without the rest of the engine.
test {
    _ = @import("ecs/ecs.zig");
}
