const e = @import("enginex");
const std = @import("std");

// ANCHOR: check
fn checkScore(score: u32, limit: u32) bool {
    const ok = score <= limit;
    e.log.result(ok, "score: {d}, limit {d}\n", .{ score, limit });
    return ok;
}
// ANCHOR_END: check

// ANCHOR: expect
fn failsOverLimit() bool {
    e.log.expectErr(.{ .contains = "score:" });
    _ = checkScore(12, 10);
    return e.log.endExpectedErr();
}
// ANCHOR_END: expect

test "headless and ci: a check that fails on purpose asserts its error line, and a passing one prints none" {
    try std.testing.expect(failsOverLimit());
    e.log.expectErr(.{ .contains = "score:" });
    try std.testing.expect(checkScore(8, 10));
    try std.testing.expect(!e.log.endExpectedErr());
}
