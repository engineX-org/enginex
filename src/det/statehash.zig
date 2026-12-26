//! A hash of simulation state, for finding the first tick at which two runs (or two machines) differ.
//!
//! Feed it components, structs, floats, integers, enums and arrays: floats go in by bit pattern, so
//! a difference of one ulp changes the hash. Pointers and slices are skipped (they are addresses),
//! as are comptime-only fields. Hash each subsystem into its own `StateHash` and print one line per
//! tick; diff the files of two runs to find the first tick and the subsystem that went apart.
const std = @import("std");

pub const StateHash = struct {
    inner: std.hash.Wyhash = std.hash.Wyhash.init(0),

    pub fn update(s: *StateHash, v: anytype) void {
        const T = @TypeOf(v);
        switch (@typeInfo(T)) {
            .float, .int, .bool => s.inner.update(std.mem.asBytes(&v)),
            .@"enum" => s.update(@backingInt(v)),
            .@"struct" => |st| {
                if (@hasDecl(T, "toBits")) return s.update(v.toBits());
                inline for (st.field_names, st.field_types) |name, FT| {
                    if (comptime @typeInfo(FT) == .comptime_int or @typeInfo(FT) == .comptime_float or FT == type) continue;
                    s.update(@field(v, name));
                }
            },
            .array => for (v) |x| s.update(x),
            .vector => for (0..@typeInfo(T).vector.len) |i| s.update(v[i]),
            .optional => if (v) |p| {
                // zlinter-disable-next-line no_literal_args - update hashes any value; this one is the bool that marks a present optional, not a flag
                s.update(true);
                s.update(p);
                // zlinter-disable-next-line no_literal_args - update hashes any value; this one is the bool that marks an absent optional, not a flag
            } else s.update(false),
            .@"union" => switch (v) {
                inline else => |payload, tag| {
                    s.update(@backingInt(tag));
                    s.update(payload);
                },
            },
            else => {},
        }
    }

    pub fn final(s: *StateHash) u64 {
        return s.inner.final();
    }
};

test "det: state hash sees one ulp and skips pointers" {
    const S = struct { a: f32, b: u8, p: ?*const u8 = null };
    var h1: StateHash = .{};
    var h2: StateHash = .{};
    var h3: StateHash = .{};
    const x: u8 = 1;
    h1.update(S{ .a = 1.0, .b = 2 });
    h2.update(S{ .a = std.math.nextAfter(f32, 1.0, 2.0), .b = 2 });
    h3.update(S{ .a = 1.0, .b = 2, .p = &x });
    try std.testing.expect(h1.final() != h2.final());
    // A present pointer differs from an absent one by the optional's tag only, not by the address.
    var h4: StateHash = .{};
    const y: u8 = 9;
    h4.update(S{ .a = 1.0, .b = 2, .p = &y });
    try std.testing.expectEqual(h3.final(), h4.final());
}
