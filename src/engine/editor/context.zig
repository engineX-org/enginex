//! The context preview of a tab: the scene that instances the file being edited, drawn greyed out
//! around it, as Unity shows a prefab's environment. The document hands a game the text of the
//! context scene (`Request`); the game builds it in a world of its own that no panel sees, so it is
//! not in the Hierarchy, cannot be selected and is never saved. `leaveOut` is what the game does with
//! the loaded context: the instances of the edited file go (the tab shows that file itself) and the
//! rest is placed so the edited file sits where it does in the parent.
const std = @import("std");
const ecs = @import("../ecs/ecs.zig");
const scene = @import("../scene/scene.zig");
const transform = @import("../transform.zig");
const m = @import("../math.zig");
const fields = @import("fields.zig");

/// What `editorContext` receives. `bytes` is only valid during the call.
pub const Request = struct {
    /// The context scene as the files have it.
    bytes: []const u8,
    /// The file the tab edits, as a scene file's `.prefab` names it.
    hide: []const u8,
    /// Where `bytes` comes from (for messages and for the game's prefab names).
    path: []const u8,
};

/// Destroys every instance of `hide` in `world` (the roots and their tree nodes) and returns how far
/// the first of them sat from where the file puts its root: the context is shifted by minus that, so
/// the edited file, shown where its file puts it, lines up with the rest. Zero when the context has
/// no instance of the file, or one that was not moved.
pub fn leaveOut(world: *ecs.World, prefabs: *scene.Prefabs, hide: []const u8) m.Vec2 {
    var roots: std.ArrayList(ecs.Entity) = .empty;
    defer roots.deinit(prefabs.gpa);
    var q = world.query(.{scene.PrefabLink}).chunks();
    while (q.next()) |ch| {
        for (ch.entities(), ch.slice(scene.PrefabLink)) |e, l| {
            if (std.mem.eql(u8, l.path, hide)) roots.append(prefabs.gpa, e) catch return .{};
        }
    }
    if (roots.items.len == 0) return .{};
    const offset = offsetOf(world, prefabs, roots.items[0]);
    var nodes: std.ArrayList(ecs.Entity) = .empty;
    defer nodes.deinit(prefabs.gpa);
    var cq = world.query(.{scene.PrefabChild}).chunks();
    while (cq.next()) |ch| {
        for (ch.entities(), ch.slice(scene.PrefabChild)) |e, pc| {
            for (roots.items) |r| {
                if (pc.root.eql(r)) {
                    nodes.append(prefabs.gpa, e) catch return offset;
                    break;
                }
            }
        }
    }
    for (nodes.items) |e| world.destroy(e);
    for (roots.items) |e| world.destroy(e);
    return offset;
}

/// World position of instance root `root` minus the position its file gives the root.
fn offsetOf(world: *ecs.World, prefabs: *scene.Prefabs, root: ecs.Entity) m.Vec2 {
    const reg = prefabs.reg;
    const entry = reg.find("Transform2D") orelse return .{};
    const loc = fields.locate(&reg.entries[entry].fields, "pos") orelse return .{};
    const nr = (scene.nodeOf(world, prefabs, root) catch return .{}) orelse return .{};
    const file_bytes = nr.node.find(entry) orelse return .{};
    var file_pos: m.Vec2 = undefined;
    @memcpy(std.mem.asBytes(&file_pos), file_bytes[loc.offset..][0..@sizeOf(m.Vec2)]);
    const at = (transform.computeWorld(world, root) orelse return .{}).pos;
    return at.sub(file_pos);
}
