//! Chapter I layout, in tiles (48 px). y grows downward. Rect(x, top, w, h).
//! Straight port of game/scripts/level.gd.
const m = @import("engine").math;
const Rect = m.Rect;
const Vec2 = m.Vec2;
const v2 = m.v2;

pub const T: f32 = 48.0;

pub const Region = enum { outpost, mine, plank, timber, beam };

pub const Solid = struct { r: Rect, region: Region };

fn s(x: f32, y: f32, w: f32, h: f32, region: Region) Solid {
    return .{ .r = Rect.r(x, y, w, h), .region = region };
}

pub const SOLIDS = [_]Solid{
    // --- Outpost surface ---
    s(-14, 10, 44, 16, .outpost), // parade yard
    s(-14, -24, 6, 34, .outpost), // left cliff
    s(14, 8, 4, 2, .outpost), // tutorial step
    s(30, 12, 3, 14, .outpost), // rubble pit floor
    s(33, 10, 45, 14, .outpost), // outpost street
    s(40, 7, 5, 0.6, .plank), // scaffold plank
    s(51, 8.2, 3, 1.8, .timber), // crate stack
    s(63, 2, 20, 0.8, .beam), // high imperial beam
    s(83, 2, 7, 22, .outpost), // eastern bluff, west half
    s(90, 13, 10, 11, .outpost), // chasm floor
    s(100, 2, 9, 22, .outpost), // eastern bluff, east half
    s(109, -24, 52, 26, .outpost), // far east cliff face
    // --- Mine ---
    s(60, 24, 18, 6, .mine), // west mine wall, above the hollow
    s(60, 34, 18, 10, .mine), // hollow floor
    s(60, 30, 7, 4, .mine), // hollow back wall
    s(78, 34, 22, 10, .mine), // mine floor A
    s(100, 38, 6, 6, .mine), // crystal pit bottom
    s(106, 34, 49, 10, .mine), // mine floor B
    s(88, 31, 3, 3, .mine), // rock shelf
    s(93, 29.5, 3, 0.6, .plank), // scaffold over the shelf
    s(109, 24, 46, 3, .mine), // mine ceiling east
    s(111, 31.5, 5, 2.5, .timber), // drill platform
    s(119, 32, 2, 2, .mine), // ore pile
    s(123, 30, 3, 0.6, .plank), // lookout plank
    s(155, 18, 6, 26, .mine), // east wall
    s(130, 27, 1.2, 4.2, .timber), // shelter door post
};

/// Crystal pit: touching hurts and returns you to the last safe ground.
pub const HAZARDS = [_]Rect{ Rect.r(100, 36.6, 6, 1.4), Rect.r(90, 11.6, 10, 1.4) };

/// Rope bridge over the crystal pit. It falls during the escape.
pub const BRIDGE = Rect.r(99.8, 34, 6.4, 0.5);
pub const BRIDGE_RING = v2(103, 28.2);

pub const RINGS = [_]Vec2{
    v2(61, 0.2), // to the high beam (escape)
    v2(93.2, -2.6), v2(97.4, -2.6), // chasm on the bluff
    v2(80.5, 29.5), v2(80.5, 24.0),
    v2(80.5, 18.5), v2(80.5, 13.0),
    v2(80.5, 7.5),
};

pub const CheckpointId = enum { yard, street, mine, shelter, escape };
pub const Checkpoint = struct { p: Vec2, id: CheckpointId, hidden: bool = false };
pub const CHECKPOINTS = [_]Checkpoint{
    .{ .p = v2(2, 10), .id = .yard },
    .{ .p = v2(36, 10), .id = .street },
    .{ .p = v2(86, 34), .id = .mine },
    .{ .p = v2(133, 34), .id = .shelter },
    .{ .p = v2(66, 10), .id = .escape, .hidden = true },
};

pub const START = v2(4, 10);

pub const EnemyKind = enum { rebel, trooper, mite };
pub const Spawn = struct { kind: EnemyKind = .trooper, p: Vec2, range: f32 };

pub const ENEMIES = [_]Spawn{
    .{ .kind = .rebel, .p = v2(47, 10), .range = 3 },
    .{ .kind = .rebel, .p = v2(60, 10), .range = 4 },
    .{ .kind = .mite, .p = v2(85, 34), .range = 2 },
    .{ .kind = .mite, .p = v2(89.5, 31), .range = 1 },
    .{ .kind = .mite, .p = v2(97, 34), .range = 2 },
    .{ .kind = .rebel, .p = v2(124.5, 34), .range = 2 },
    .{ .kind = .rebel, .p = v2(122, 34), .range = 2 },
    .{ .kind = .rebel, .p = v2(127, 34), .range = 2 },
};

/// Imperial troopers who are allies until the reveal.
pub const TROOPERS = [_]Spawn{
    .{ .p = v2(109, 34), .range = 3 },
    .{ .p = v2(114, 31.5), .range = 1 },
};

/// Hostile troopers that appear for the escape.
pub const ESCAPE_TROOPERS = [_]Spawn{
    .{ .p = v2(92, 34), .range = 3 },
    .{ .p = v2(45, 10), .range = 5 },
    .{ .p = v2(56, 10), .range = 4 },
};

pub const NpcId = enum { officer, elder, child, scout };
pub const Npc = struct { id: NpcId, p: Vec2, scale: f32, name: []const u8, art: []const u8 };
pub const NPCS = [_]Npc{
    .{ .id = .officer, .p = v2(9, 10), .scale = 1.0, .name = "Prefect Vael", .art = "art/npc/officer.png" },
    .{ .id = .elder, .p = v2(141, 34), .scale = 0.92, .name = "Old Ama", .art = "art/npc/elder.png" },
    .{ .id = .child, .p = v2(144, 34), .scale = 0.66, .name = "Pip", .art = "art/npc/child.png" },
    .{ .id = .scout, .p = v2(106, 2), .scale = 0.9, .name = "Kesh", .art = "art/npc/scout.png" },
};

/// Non-colliding dark backdrops (behind the shaft).
pub const BACKDROPS = [_]Rect{ Rect.r(78, 10, 5, 24), Rect.r(67, 30, 10, 4) };

/// Cracked wall: strike it to open a hidden hollow with an ember vessel (+1 mask).
pub const BREAKABLES = [_]Rect{Rect.r(77, 30, 1, 4)};
pub const VESSEL_POS = v2(69.5, 34);
pub const HOLLOW = Rect.r(67, 30, 10, 4); // covered by rock until the wall breaks

pub const CamAreaName = enum { shaft, surface, mine };
pub const CamArea = struct { r: Rect, name: CamAreaName };
/// The view stays inside the first area that contains the hero.
pub const CAM_AREAS = [_]CamArea{
    .{ .r = Rect.r(76, 6, 9, 30), .name = .shaft },
    .{ .r = Rect.r(-8, -14, 123, 28.5), .name = .surface },
    .{ .r = Rect.r(58, 22, 103, 16.5), .name = .mine },
};

/// Set dressing: art path under art/props, x, y (floor line, or top for hanging), flip.
pub const Prop = struct { art: []const u8, x: f32, y: f32, flip: bool = false };
pub const PROPS = [_]Prop{
    .{ .art = "outpost/lamp", .x = 5.5, .y = 10 },                   .{ .art = "outpost/banner", .x = 11.8, .y = 4.6 },               .{ .art = "outpost/crates", .x = 20.5, .y = 10 },
    .{ .art = "outpost/rack", .x = 24.5, .y = 10 },                  .{ .art = "outpost/signpost", .x = 28.6, .y = 10 },              .{ .art = "outpost/sacks", .x = 36.2, .y = 10, .flip = true },
    .{ .art = "outpost/lamp", .x = 43.5, .y = 10 },                  .{ .art = "outpost/pots", .x = 48.5, .y = 10 },                  .{ .art = "outpost/barrels", .x = 55.6, .y = 10 },
    .{ .art = "outpost/cart", .x = 64.5, .y = 10 },                  .{ .art = "outpost/banner", .x = 69.0, .y = 4.4 },               .{ .art = "outpost/wheel", .x = 73.2, .y = 10 },
    .{ .art = "outpost/lamp", .x = 76.6, .y = 10, .flip = true },    .{ .art = "outpost/signpost", .x = 86.0, .y = 2, .flip = true }, .{ .art = "outpost/pots", .x = 102.2, .y = 2 },
    .{ .art = "outpost/lamp", .x = 107.6, .y = 2, .flip = true },    .{ .art = "mine/support", .x = 86.5, .y = 34 },                  .{ .art = "mine/ore", .x = 93.6, .y = 34 },
    .{ .art = "mine/crystal_big", .x = 97.6, .y = 34 },              .{ .art = "mine/cage", .x = 107.6, .y = 34 },                    .{ .art = "mine/crates_imp", .x = 112.3, .y = 31.5 },
    .{ .art = "mine/drill_bit", .x = 117.0, .y = 34, .flip = true }, .{ .art = "mine/support", .x = 128.5, .y = 34 },                 .{ .art = "mine/rope_bucket", .x = 133.6, .y = 34 },
    .{ .art = "mine/curtain", .x = 137.0, .y = 27.0 },               .{ .art = "mine/bedroll", .x = 143.0, .y = 34 },                 .{ .art = "outpost/pots", .x = 146.2, .y = 34 },
    .{ .art = "mine/crystal_small", .x = 150.5, .y = 34 },           .{ .art = "mine/crystal_big", .x = 153.2, .y = 34 },             .{ .art = "mine/crystal_small", .x = 68.2, .y = 34 },
    .{ .art = "mine/support", .x = 72.5, .y = 34 },
};

pub const RELIC_POS = v2(147.5, 34);
pub const SHAFT = Rect.r(78, 10, 5, 24);
pub const MINE_TOP_Y: f32 = 22.0; // camera below this reads as "mine"

pub const ZoneId = enum { briefing, street_bark, shaft_hint, mine_enter, drill_crew, shelter, escape_ring, finale };
/// Story trigger zones (tiles), indexed by ZoneId.
pub const ZONES = [_]Rect{
    Rect.r(6, 4, 6, 6), // briefing
    Rect.r(38, 2, 4, 8), // street_bark
    Rect.r(72, 2, 6, 8), // shaft_hint
    Rect.r(82, 26, 4, 8), // mine_enter
    Rect.r(105, 26, 5, 8), // drill_crew
    Rect.r(136, 26, 3, 8), // shelter
    Rect.r(55, 2, 6, 8), // escape_ring
    Rect.r(102.5, -6, 3, 8), // finale
};

pub fn px(p: Vec2) Vec2 {
    return p.scale(T);
}

pub fn rpx(r: Rect) Rect {
    return r.scaled(T);
}
