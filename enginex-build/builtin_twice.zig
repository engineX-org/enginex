//! Must not compile: a game lists a built-in component in its own list. `zig build test-2d` expects the error.
const e = @import("enginex");

comptime {
    _ = e.scene.gameComponents(.{e.transform.Transform2D});
}
