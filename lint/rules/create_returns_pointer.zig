const kit = @import("rule_kit.zig");
const std = @import("std");
const Ast = std.zig.Ast;

const R = kit.Rule(.{
    .id = "create_returns_pointer",
    .message = "`create(o: struct { gpa: Allocator, ... }) !*T` returns a pointer and takes an allocator; the allocator may be a `*Build`, and `create(o: struct { slot: *T, ... }) void` fills a slot `World.insertCreate` owns",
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
        const returns_pointer = if (proto.ast.return_type.unwrap()) |ret| kit.returnsPointer(tree, ret) else false;
        const allocates = returns_pointer and kit.takesAllocatorOrBuild(tree, proto.ast.params);
        if (!allocates and !fillsSlot(tree, proto, container)) try out.append(arena, kit.Span.ofToken(name));
    }
}

fn fillsSlot(tree: Ast, proto: Ast.full.FnProto, container: kit.Container) bool {
    const ret = proto.ast.return_type.unwrap() orelse return false;
    if (!kit.isIdentifier(tree, tree.nodeMainToken(ret), "void")) return false;
    for (proto.ast.params) |type_node| {
        var buffer: [2]Ast.Node.Index = undefined;
        const full = tree.fullContainerDecl(&buffer, type_node) orelse continue;
        for (full.ast.members) |member| {
            const field = tree.fullContainerField(member) orelse continue;
            if (!std.mem.eql(u8, tree.tokenSlice(field.ast.main_token), "slot")) continue;
            const field_type = field.ast.type_expr.unwrap() orelse continue;
            if (kit.pointsToContainer(tree, field_type, container)) return true;
        }
    }
    return false;
}

test "create allocates and returns a pointer to its own struct" {
    try kit.expectCases(R, &.{
        .{ .source = "const T = struct {\n    pub fn create(o: struct { gpa: std.mem.Allocator, a: u32 }) !*T { _ = o; return undefined; }\n};" },
        .{ .source = "const T = struct {\n    pub fn create(o: struct { gpa: Allocator }) *T { _ = o; return undefined; }\n};" },
        .{ .source = "const T = struct {\n    pub fn create(gpa: std.mem.Allocator) !*T { _ = gpa; return undefined; }\n};" },
        .{ .source = "const T = struct {\n    pub fn create(o: struct { gpa: Allocator }) !*@This() { _ = o; return undefined; }\n};" },
        .{ .source = "const T = struct {\n    pub fn create(o: struct { a: u32 }) !*T { _ = o; return undefined; }\n};", .hits = &.{"create"} },
        .{ .source = "const T = struct {\n    pub fn create(o: struct { gpa: Allocator }) !T { _ = o; return undefined; }\n};", .hits = &.{"create"} },
        .{ .source = "const T = struct {\n    pub fn create(o: struct { gpa: Allocator }) !*Other { _ = o; return undefined; }\n};" },
        .{ .source = "pub fn create(b: *std.Build) *Other { _ = b; return undefined; }\n" },
        .{ .source = "const T = struct {\n    pub fn create(o: struct { b: *std.Build, a: u32 }) *T { _ = o; return undefined; }\n};" },
        .{ .source = "const T = struct {\n    pub fn create(b: *Build) *T { _ = b; return undefined; }\n};" },
        .{ .source = "const T = struct {\n    pub fn create(o: struct { slot: *T, args: CreateArgs }) void { _ = o; }\n};" },
        .{ .source = "const T = struct {\n    pub fn create(o: struct { slot: *Other, args: CreateArgs }) void { _ = o; }\n};", .hits = &.{"create"} },
        .{ .source = "const T = struct {\n    pub fn create(o: struct { args: CreateArgs }) void { _ = o; }\n};", .hits = &.{"create"} },
        .{ .source = "const T = struct {\n    pub fn create(o: struct { slot: *T }) !T { _ = o; return undefined; }\n};", .hits = &.{"create"} },
        .{ .source = "const T = struct {\n    pub fn create(o: struct { a: u32 }) *T { _ = o; return undefined; }\n};", .hits = &.{"create"} },
        .{ .source = "const T = struct {\n    pub fn create(a: u32) T { return .{ .a = a }; }\n};", .hits = &.{"create"} },
        .{ .source = "const T = struct {\n    pub fn create() void {}\n};", .hits = &.{"create"} },
        .{ .source = "const T = struct {\n    pub fn init(a: u32) T { return .{ .a = a }; }\n    pub fn deinit(t: *T) void { _ = t; }\n};" },
        .{ .source = "// pub fn create() void\nconst s = \"fn create() void\";\nconst T = struct {};\n" },
    });
}
