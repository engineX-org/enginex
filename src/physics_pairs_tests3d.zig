const Pairs = @import("physics_pairs_tests.zig").Pairs;

test "physics3d: a trigger built again around a body inside it sends no second enter, and its exit in the tick it shrinks away from the body" {
    try Pairs(.@"3d").rebuiltTrigger();
}

test "physics3d: a body built again inside a trigger sends no second enter, and its exit in the tick it is built outside" {
    try Pairs(.@"3d").rebuiltVisitor();
}

test "physics3d: a crate or the floor it rests on built again sends no second collision enter, and the exit in the tick the floor is built away from the crate" {
    try Pairs(.@"3d").rebuiltContact();
}

test "physics3d: a destroyed visitor, trigger or crate sends the exits of its pairs, and the entity that is left gets the hook" {
    try Pairs(.@"3d").destroyed();
}
