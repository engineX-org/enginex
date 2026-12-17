//! Stand-in for the parts of sokol that the profiler names, used only by `zig build check-cross`
//! so the ECS tests compile for targets whose sokol libraries are not installed here.
pub const time = struct {
    pub fn setup() void {}
    pub fn now() u64 {
        return 0;
    }
    pub fn ns(t: u64) f64 {
        return @floatFromInt(t);
    }
};
pub const debugtext = struct {};
pub const log = struct {};
