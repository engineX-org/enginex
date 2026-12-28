const std = @import("std");
const stm = @import("sokol").time;

const idle = 0;
const starting = 1;
const running = 2;

// zlinter-disable-next-line no_global_vars - sokol_time keeps one start time per process, set up once
var state = std.atomic.Value(u8).init(idle);

/// Sets sokol_time up once per process: its `stm_setup` takes a new start time on every call.
pub fn ensure() void {
    if (state.load(.acquire) == running) return;
    if (state.cmpxchgStrong(idle, starting, .acquire, .monotonic) == null) {
        stm.setup();
        state.store(running, .release);
        return;
    }
    while (state.load(.acquire) != running) std.atomic.spinLoopHint();
}

test "the clock does not go back when it is ensured again" {
    ensure();
    const before = stm.now();
    ensure();
    ensure();
    try std.testing.expect(stm.now() >= before);
}
