//! Courier's scripted editor session (`zig build courier-check -- --editor --editor-shots=<dir>`): the pictures
//! the README shows. The editor calls `step` once per frame; this file knows Courier's scene (which
//! entity is the floor, where the hero's capsule is) and the engine only offers the `Session`.
const e = @import("enginex");
const std = @import("std");
const m = e.math;

pub const Script = struct {
    dir: []const u8,
    select: ?u32 = null,
    /// A scene id with terrain, selected for `editor_floor.png` (the Inspector shows its style).
    floor: u32 = 1,
    /// The prefab file opened in a tab for `editor_prefab_tab.png`.
    prefab: []const u8 = "prefabs/lantern.scene",
    /// A scene id whose Collider2D is shown, and whose Hierarchy row gets the right-click menu.
    capsule: u32 = 5,
    /// A scene file below the main scene's, opened in a tab (it has a context scene).
    sub_scene: []const u8 = "scenes/mine.scene",
    /// A scene id of `sub_scene` the view is centred on (zoom 20%); 0 leaves the camera as it is.
    sub_focus: u32 = 0,

    /// The entity the script created for the rebuild timing.
    timing: ?u32 = null,

    pub fn hook(self: *Script) e.editor.ScriptHook {
        return .{ .ctx = self, .step = step };
    }
};

/// The Render Graph panel floats over the first frames; the editor shots start after it.
const script_start: u32 = 130;

fn step(ctx: ?*anyopaque, s: *e.editor.Session, frame: u32) void {
    const sc: *Script = @ptrCast(@alignCast(ctx.?));
    if (frame < script_start) return graphStep(s, frame, sc);
    var pb: [600]u8 = undefined;
    switch (frame - script_start) {
        0 => s.hideGraphPanel(),
        45 => shot(s, &pb, sc, "editor_default"),
        60 => if (sc.select) |id| s.selectAndFrame(id),
        110 => shot(s, &pb, sc, "editor_selected"),
        115 => if (sc.select) |id| {
            if (s.doc().getField(m.Vec2, id, "Transform2D", "pos")) |p| {
                s.report("move", s.doc().setPos(.{ .sid = id, .pos = .{ .x = p.x + 96, .y = p.y - 48 } }));
                s.report("move", s.doc().closeEdit());
            } else |err| @panic(@errorName(err));
        },
        150 => shot(s, &pb, sc, "editor_moved"),
        // Rebuild timings (they are logged: "scene rebuilt in N ms").
        155 => sc.timing = s.doc().createEntity("timing") catch null,
        160 => if (sc.timing) |id| s.report("delete", s.doc().deleteEntity(id)),
        165 => if (s.doc().getField(m.Rect, 1, "Solid", "tiles")) |r| {
            var r2 = r;
            r2.size.y += 1;
            s.report("tiles", s.doc().setField(1, "Solid", "tiles", r2));
        } else |err| @panic(@errorName(err)),
        // A floor with its style: the Inspector shows the style's textures and colours.
        170 => s.selectAndFrame(sc.floor),
        175 => s.scrollInspectorTo("Terrain"),
        210 => shot(s, &pb, sc, "editor_floor"),
        // A prefab in its own tab.
        215 => s.openTab(sc.prefab),
        260 => shot(s, &pb, sc, "editor_prefab_tab"),
        265 => s.switchTab(0),
        // The capsule's two points have IDs of their own: the Inspector shows both.
        270 => {
            s.selectAndFrame(sc.capsule);
            s.scrollInspectorTo("Collider2D");
        },
        300 => shot(s, &pb, sc, "editor_capsule"),
        // The right-click menu of the hero's row, with Open scene open.
        305 => s.openRowMenu(.{ .sid = sc.capsule, .submenu = true }),
        325 => shot(s, &pb, sc, "editor_menu"),
        330 => s.closeRowMenu(),
        // A sub-scene in a tab: exactly its file, then with its context.
        340 => {
            s.setContext(.{ .on = false });
            s.openTab(sc.sub_scene);
        },
        350 => if (sc.sub_focus != 0) s.centerOn(sc.sub_focus, 0.2),
        385 => shot(s, &pb, sc, "editor_subscene_alone"),
        390 => s.setContext(.{ .on = true }),
        435 => shot(s, &pb, sc, "editor_subscene_context"),
        // The Game view with the context on and off: the two pictures are the same.
        440 => s.focusWindow("Game"),
        465 => shot(s, &pb, sc, "editor_game_context_on"),
        470 => s.setContext(.{ .on = false }),
        495 => shot(s, &pb, sc, "editor_game_context_off"),
        500 => {
            s.setContext(.{ .on = true });
            s.focusWindow("Scene");
        },
        505 => s.switchTab(0),
        530 => s.quit(),
        else => {},
    }
}

/// Two pictures of the Render Graph panel: the light mask target, and a material being edited.
fn graphStep(s: *e.editor.Session, frame: u32, sc: *Script) void {
    var pb: [600]u8 = undefined;
    switch (frame) {
        20 => s.selectGraphTarget("lit"),
        80 => shot(s, &pb, sc, "graph_light_mask"),
        100 => {
            s.selectGraphPass("post");
            s.setMaterialParam("materials/post.material", "vignette", &.{0.85});
            s.setMaterialParam("materials/post.material", "grain", &.{0.12});
            s.setMaterialParam("materials/post.material", "darkness", &.{0.55});
            s.selectGraphTarget("post");
        },
        125 => shot(s, &pb, sc, "graph_material"),
        else => {},
    }
}

fn shot(s: *e.editor.Session, buf: []u8, sc: *const Script, name: []const u8) void {
    s.screenshot(std.mem.print(buf, "{s}/{s}.png", .{ sc.dir, name }) catch return);
}
