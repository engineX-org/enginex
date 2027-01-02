const Rules = @import("behaviour_tests.zig").Rules;

test "behaviour: 3D: a player crosses two of three trigger seeds and exactly those two are destroyed; a seed touched by an entity without the component stays" {
    try Rules(.@"3d").crossing();
}

test "behaviour: 3D: a rule that names no component runs on a collision with any entity and destroys the other" {
    try Rules(.@"3d").collision();
}

test "behaviour: 3D: a rule that names a component the game lacks never runs and is reported once" {
    try Rules(.@"3d").unknown();
}

test "behaviour: 3D: a touch spawns a prefab at the rule's entity plus the offset and another where the other entity is; they have no parent, join the scene of the rule, are not saved and go when the scene changes" {
    try Rules(.@"3d").spawning();
}

test "behaviour: 3D: an exit rule runs when the other entity is destroyed; its action on the other entity is skipped with no report, and its action on its own entity runs" {
    try Rules(.@"3d").destroyedOther();
}

test "behaviour: 3D: an exit rule with other_has runs when the other entity that had the component is destroyed, and not when one that never had it is" {
    try Rules(.@"3d").destroyedOtherHas();
}

test "behaviour: 3D: an exit rule runs once when the player stops touching the seed, after the enter rule, with the player as its other entity; an entity without the component runs neither" {
    try Rules(.@"3d").leaving();
}
