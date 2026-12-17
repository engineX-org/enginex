//! Chapter I constants: the tile size, the enums the scene file uses and the unit conversions.
//! The world itself (solids, rings, props, enemies, zones, camera regions) is in
//! `scenes/chapter1.zon` and `prefabs/`; see scene_load.zig.
const m = @import("engine").math;
const Rect = m.Rect;
const Vec2 = m.Vec2;

/// Tile size in pixels. Rectangles in the scene file that say "tiles" are multiplied by it.
pub const T: f32 = 48.0;

pub const Region = enum { outpost, mine, plank, timber, beam };
pub const CheckpointId = enum { yard, street, mine, shelter, escape };
pub const EnemyKind = enum { rebel, trooper, mite };
pub const NpcId = enum { officer, elder, child, scout };
pub const ZoneId = enum { briefing, street_bark, shaft_hint, mine_enter, drill_crew, shelter, escape_ring, finale };

pub const MINE_TOP_Y: f32 = 22.0; // camera below this reads as "mine"

pub fn px(p: Vec2) Vec2 {
    return p.scale(T);
}

pub fn rpx(r: Rect) Rect {
    return r.scaled(T);
}
