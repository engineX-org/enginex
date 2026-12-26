const kit = @import("rule_kit.zig");
const std = @import("std");
const Ast = std.zig.Ast;

const R = kit.Rule(.{
    .id = "create_returns_pointer",
    .message = "`create(o: struct { gpa: Allocator, ... }) !*T` allocates the struct and returns the pointer",
    .nodes = collect,
});

pub const Config = kit.Config;
pub const buildRule = R.buildRule;

fn collect(arena: std.mem.Allocator, tree: Ast, node: Ast.Node.Index, out: *std.ArrayList(kit.Span)) std.mem.Allocator.Error!void {
    var members_buffer: [2]Ast.Node.Index = undefined;
    const container = kit.containerOf(tree, node, &members_buffer) orelse return;
    for (container.members) |member| {
        if (tree.nodeTag(member) != .fn_decl) continue;
        var buffer: [1]Ast.Node.Index = undefined;
        const proto = tree.fullFnProto(&buffer, member) orelse continue;
        const name = proto.name_token orelse continue;
        if (!kit.isIdentifier(tree, name, "create")) continue;
        const returns_pointer = if (proto.ast.return_type.unwrap()) |ret| kit.returnsOwnPointer(tree, ret, container) else false;
        if (!returns_pointer or !kit.takesAllocator(tree, proto.ast.params)) try out.append(arena, kit.Span.ofToken(name));
    }
}

test "create allocates and returns a pointer to its own struct" {
    try kit.expectCases(R, &.{
        .{ .source = "const T = struct {\n    pub fn create(o: struct { gpa: std.mem.Allocator, a: u32 }) !*T { _ = o; return undefined; }\n};" },
        .{ .source = "const T = struct {\n    pub fn create(o: struct { gpa: Allocator }) *T { _ = o; return undefined; }\n};" },
        .{ .source = "const T = struct {\n    pub fn create(gpa: std.mem.Allocator) !*T { _ = gpa; return undefined; }\n};" },
        .{ .source = "const T = struct {\n    pub fn create(o: struct { gpa: Allocator }) !*@This() { _ = o; return undefined; }\n};" },
        .{ .source = "const T = struct {\n    pub fn create(o: struct { a: u32 }) !*T { _ = o; return undefined; }\n};", .hits = &.{"create"} },
        .{ .source = "const T = struct {\n    pub fn create(o: struct { gpa: Allocator }) !T { _ = o; return undefined; }\n};", .hits = &.{"create"} },
        .{ .source = "const T = struct {\n    pub fn create(o: struct { gpa: Allocator }) !*Other { _ = o; return undefined; }\n};", .hits = &.{"create"} },
        .{ .source = "const T = struct {\n    pub fn create(a: u32) T { return .{ .a = a }; }\n};", .hits = &.{"create"} },
        .{ .source = "const T = struct {\n    pub fn create() void {}\n};", .hits = &.{"create"} },
        .{ .source = "const T = struct {\n    pub fn init(a: u32) T { return .{ .a = a }; }\n    pub fn deinit(t: *T) void { _ = t; }\n};" },
        .{ .source = "// pub fn create() void\nconst s = \"fn create() void\";\nconst T = struct {};\n" },
    });
}
