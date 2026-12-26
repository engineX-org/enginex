const kit = @import("rule_kit.zig");
const std = @import("std");
const Ast = std.zig.Ast;

const R = kit.Rule(.{
    .id = "init_returns_value",
    .message = "`init(o: struct { ... }) T` returns the value, init and initFoo never return a pointer, and neither init nor create takes a pointer to its own struct to fill",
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
        const is_init = isInitName(tree.tokenSlice(name)) and tree.tokenTag(name) == .identifier;
        if (!is_init and !kit.isIdentifier(tree, name, "create")) continue;
        const fills_self = proto.ast.params.len > 0 and
            kit.pointsToContainer(tree, proto.ast.params[0], container) and
            !takesRunnerContext(tree, proto.ast.params[1..]);
        const returns_pointer = if (proto.ast.return_type.unwrap()) |ret| kit.returnsOwnPointer(tree, ret, container) else false;
        if (fills_self or (is_init and returns_pointer)) try out.append(arena, kit.Span.ofToken(name));
    }
}

fn isInitName(name: []const u8) bool {
    if (!std.mem.startsWith(u8, name, "init")) return false;
    return name.len == 4 or std.ascii.isUpper(name[4]);
}

fn takesRunnerContext(tree: Ast, rest: []const Ast.Node.Index) bool {
    for (rest) |type_node| {
        const ptr = tree.fullPtrType(type_node) orelse continue;
        const last = kit.lastName(tree, ptr.ast.child_type) orelse continue;
        if (std.mem.eql(u8, last, "Ctx")) return true;
    }
    return false;
}

test "init and create never fill a pointer to their own struct" {
    try kit.expectCases(R, &.{
        .{ .source = "const T = struct {\n    pub fn init(t: *T) void { _ = t; }\n};", .hits = &.{"init"} },
        .{ .source = "const T = struct {\n    pub fn init(t: *T, o: struct { a: u32 }) !void { _ = t; _ = o; }\n};", .hits = &.{"init"} },
        .{ .source = "const T = struct {\n    pub fn init(t: *@This()) void { _ = t; }\n};", .hits = &.{"init"} },
        .{ .source = "const T = struct {\n    const Self = @This();\n    pub fn init(t: *Self) void { _ = t; }\n};", .hits = &.{"init"} },
        .{ .source = "const T = @This();\nfield: u32,\npub fn init(t: *T) void { _ = t; }\n", .hits = &.{"init"} },
        .{ .source = "const T = struct {\n    pub fn create(t: *T, o: struct { gpa: Allocator }) !*T { _ = t; _ = o; return undefined; }\n};", .hits = &.{"create"} },
        .{ .source = "const T = struct {\n    pub fn init(o: struct { a: u32 }) !*T { _ = o; return undefined; }\n};", .hits = &.{"init"} },
        .{ .source = "const T = struct {\n    pub fn init(a: u32) *T { _ = a; return undefined; }\n};", .hits = &.{"init"} },
        .{ .source = "const T = struct {\n    pub fn init(t: *T) void { _ = t; }\n    pub fn create(t: *T) void { _ = t; }\n};", .hits = &.{ "init", "create" } },
        .{ .source = "const T = struct {\n    pub fn create(o: struct { slot: *T, args: CreateArgs }) void { _ = o; }\n};" },
        .{ .source = "const T = struct {\n    pub fn initWith(o: struct { a: u32 }) T { return .{ .a = o.a }; }\n};" },
        .{ .source = "const T = struct {\n    pub fn initNav(o: struct { a: u32 }) !*T { _ = o; return undefined; }\n};", .hits = &.{"initNav"} },
        .{ .source = "const T = struct {\n    pub fn initDisk(t: *T) void { _ = t; }\n};", .hits = &.{"initDisk"} },
        .{ .source = "const T = struct {\n    pub fn initialize(o: struct { a: u32 }) *T { _ = o; return undefined; }\n};" },
        .{ .source = "const T = struct {\n    pub fn createNav(o: struct { gpa: Allocator }) !*T { _ = o; return undefined; }\n};" },
        .{ .source = "const T = struct {\n    pub fn init(o: struct { a: u32 }) T { return .{ .a = o.a }; }\n};" },
        .{ .source = "const T = struct {\n    pub fn init(o: struct { a: u32 }) !T { return .{ .a = o.a }; }\n};" },
        .{ .source = "const T = struct {\n    pub fn init(a: u32) T { return .{ .a = a }; }\n};" },
        .{ .source = "const T = struct {\n    pub fn init(other: *Other) void { _ = other; }\n};" },
        .{ .source = "const T = struct {\n    pub fn init(o: struct { a: u32 }) *Other { _ = o; return undefined; }\n};" },
        .{ .source = "const T = struct {\n    pub fn create(o: struct { gpa: Allocator }) !*T { _ = o; return undefined; }\n};" },
        .{ .source = "const T = struct {\n    pub fn deinit(t: *T) void { _ = t; }\n    pub fn reset(t: *T) void { _ = t; }\n};" },
        .{ .source = "const G = struct {\n    pub fn init(g: *G, ctx: *e.app.Ctx, flags: Flags) !void { _ = g; _ = ctx; _ = flags; }\n};" },
        .{ .source = "const G = struct {\n    pub fn init(g: *G, ctx: *Ctx) !void { _ = g; _ = ctx; }\n};" },
        .{ .source = "const A = struct {\n    pub fn init(a: *B) void { _ = a; }\n};\nconst B = struct {};" },
        .{ .source = "// pub fn init(t: *T) void\nconst s = \"fn init(t: *T) void\";\nconst T = struct {};\n" },
    });
}
