//! The names of the render graph the Inspector picks from: the layers a 2D component draws into
//! (`.pick = .layer`), the passes that run an effect (`.pick = .{ .render_pass = .{ .effect = "builtin:composite" } }`)
//! and the layers as the bits of a camera's mask (`.bits = render_picks.layer_bits`). The 2D modules
//! call `register` in their `install`.
const ecs = @import("ecs/ecs.zig");
const gfx = @import("gfx.zig");
const scene = @import("scene/scene.zig");
const std = @import("std");

const Answer = scene.pick.Answer;

pub const layer_bits = "render_layers";

fn graphOf(w: *const ecs.World) ?*@import("rendergraph/host.zig").Host {
    return (gfx.Gfx.of(w) orelse return null).graphHost();
}

fn listLayers(req: *const scene.pick.Request, out: scene.ChoiceSink) Answer {
    const h = graphOf(req.world) orelse return .unknown;
    for (h.plan.layers) |l| out.name(l.name);
    return .listed;
}

fn listPasses(req: *const scene.pick.Request, out: scene.ChoiceSink) Answer {
    const h = graphOf(req.world) orelse return .unknown;
    const want = req.pick.render_pass.effect;
    for (h.parsed.graph.passes) |p| {
        const effect: []const u8 = switch (p.kind) {
            .fullscreen => |f| f.effect,
            .present => |f| f.effect,
            else => "",
        };
        if (want.len == 0 or std.mem.eql(u8, effect, want)) out.name(p.name);
    }
    return .listed;
}

fn listLayerBits(world: *ecs.World, out: scene.ChoiceSink) Answer {
    const h = graphOf(world) orelse return .unknown;
    for (h.plan.layers) |l| out.name(l.name);
    return .listed;
}

/// Registers the lists in the table of `w`. Calling it again changes nothing.
pub fn register(w: *ecs.World) void {
    const picks = scene.pick.Table.of(w);
    picks.register(.layer, "", listLayers);
    picks.register(.render_pass, "", listPasses);
    picks.registerBits(layer_bits, listLayerBits);
}
