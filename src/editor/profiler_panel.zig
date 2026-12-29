const ecs = @import("../ecs/ecs.zig");
const ig = @import("ig.zig");
const profiler = @import("../profiler.zig");
const std = @import("std");
const c = ig.c;

const Editor = @import("Editor.zig");

const dim = ig.v4(0.6, 0.6, 0.65, 1.0);

pub fn draw(ed: *Editor, stats: ?*const profiler.Stats) void {
    if (!ed.beginPanel(.{ .panel = .profiler })) return;
    const w = ed.world();
    defer c.igEnd();
    if (!profiler.enabled) {
        ig.textColoredf(dim, "Built with -Dprofile=false.", .{});
        return;
    }
    const s = stats orelse return;
    const fr = s.recentFrame();
    ig.textf("frame {d:.2} ms avg   {d:.2} p95   {d:.2} max", .{ fr.avg, fr.p95, fr.max });
    ig.textf("gpu {d:.2} ms   draws {d:.0}   passes {d:.0}   vertices {d:.0}", .{ s.counterLast("gpu.ms"), s.counterLast("gpu.draws"), s.counterLast("gpu.passes"), s.counterLast("gfx.vertices") });
    ig.textf("allocs/frame {d:.0}   live {d:.0} KB   entities {d}", .{ s.counterLast("mem.allocs"), s.counterLast("mem.live_kb"), w.entityCount() });
    var times: [profiler.ring_len]f32 = undefined;
    const nt = s.frameTimes(&times);
    c.igPlotLinesEx("##frames", &times, @intCast(nt), 0, "frame ms", 0, 33, ig.v2(-std.math.floatMin(f32), 56), @sizeOf(f32));
    var rows: [24]profiler.ZoneRow = undefined;
    const n = s.recentZones(&rows);
    if (c.igBeginTable("zones", 4, c.ImGuiTableFlags_RowBg | c.ImGuiTableFlags_SizingStretchProp | c.ImGuiTableFlags_ScrollY)) {
        c.igTableSetupColumnEx("zone", c.ImGuiTableColumnFlags_WidthStretch, 3, 0);
        c.igTableSetupColumnEx("avg ms", 0, 1, 0);
        c.igTableSetupColumnEx("p95 ms", 0, 1, 0);
        c.igTableSetupColumnEx("max ms", 0, 1, 0);
        c.igTableHeadersRow();
        for (rows[0..n]) |r| {
            c.igTableNextRow();
            _ = c.igTableSetColumnIndex(0);
            ig.textf("{s}", .{r.name});
            _ = c.igTableSetColumnIndex(1);
            ig.textf("{d:.3}", .{r.avg});
            _ = c.igTableSetColumnIndex(2);
            ig.textf("{d:.3}", .{r.p95});
            _ = c.igTableSetColumnIndex(3);
            ig.textf("{d:.3}", .{r.max});
        }
        c.igEndTable();
    }
}
