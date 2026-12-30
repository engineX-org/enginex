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
