const std = @import("std");
const zlinter = @import("zlinter");
const Ast = std.zig.Ast;

pub const Config = struct {
    severity: zlinter.rules.LintProblemSeverity = .@"error",
};

pub const Span = struct {
    first: Ast.TokenIndex,
    last: Ast.TokenIndex,

    pub fn ofNode(tree: Ast, node: Ast.Node.Index) Span {
        return .{ .first = tree.firstToken(node), .last = tree.lastToken(node) };
    }

    pub fn ofToken(token: Ast.TokenIndex) Span {
        return .{ .first = token, .last = token };
    }
};

pub const Spec = struct {
    id: []const u8,
    message: []const u8,
    node: ?*const fn (tree: Ast, node: Ast.Node.Index) ?Span = null,
    nodes: ?*const fn (arena: std.mem.Allocator, tree: Ast, node: Ast.Node.Index, out: *std.ArrayList(Span)) std.mem.Allocator.Error!void = null,
    token: ?*const fn (tree: Ast, token: Ast.TokenIndex) ?Span = null,
};

pub fn Rule(comptime spec: Spec) type {
    return struct {
        pub const id = spec.id;
        pub const message = spec.message;

        pub fn buildRule(options: zlinter.rules.RuleOptions) zlinter.rules.LintRule {
            _ = options;
            return .{ .rule_id = spec.id, .run = &run };
        }

        fn run(
            rule: zlinter.rules.LintRule,
            session: *zlinter.session.LintSession,
            doc: *const zlinter.session.LintDocument,
            options: zlinter.rules.RunOptions,
        ) zlinter.rules.RunError!?zlinter.results.LintResult {
            const config = options.getConfig(Config);
            if (config.severity == .off) return null;
            const arena = session.runtime.sessionArena();
            const tree = doc.tree(session);

            var problems: std.ArrayList(zlinter.results.LintProblem) = .empty;
            if (spec.node) |match| {
                for (0..tree.nodes.len) |i| {
                    const node: Ast.Node.Index = @fromBackingInt(@intCast(i));
                    const span = match(tree, node) orelse continue;
                    try problems.append(arena, try problem(arena, rule, config, tree, span));
                }
            }
            if (spec.nodes) |collect| {
                var spans: std.ArrayList(Span) = .empty;
                for (0..tree.nodes.len) |i| {
                    const node: Ast.Node.Index = @fromBackingInt(@intCast(i));
                    try collect(arena, tree, node, &spans);
                }
                for (spans.items) |span| try problems.append(arena, try problem(arena, rule, config, tree, span));
            }
            if (spec.token) |match| {
                for (0..tree.tokens.len) |i| {
                    const span = match(tree, @intCast(i)) orelse continue;
                    try problems.append(arena, try problem(arena, rule, config, tree, span));
                }
            }
            if (problems.items.len == 0) return null;

            std.mem.sort(zlinter.results.LintProblem, problems.items, {}, startsBefore);
            return try zlinter.results.LintResult.init(doc.file_id, try problems.toOwnedSlice(arena));
        }

        fn problem(
            arena: std.mem.Allocator,
            rule: zlinter.rules.LintRule,
            config: Config,
            tree: Ast,
            span: Span,
        ) !zlinter.results.LintProblem {
            return .{
                .rule_id = rule.rule_id,
                .severity = config.severity,
                .start = .startOfToken(tree, span.first),
                .end = .endOfToken(tree, span.last),
                .message = try arena.dupe(u8, spec.message),
            };
        }

        fn startsBefore(_: void, a: zlinter.results.LintProblem, b: zlinter.results.LintProblem) bool {
            return a.start.byte_offset < b.start.byte_offset;
        }
    };
}

pub fn isIdentifier(tree: Ast, token: Ast.TokenIndex, name: []const u8) bool {
    return tree.tokenTag(token) == .identifier and std.mem.eql(u8, tree.tokenSlice(token), name);
}

pub fn identifierIn(tree: Ast, token: Ast.TokenIndex, names: []const []const u8) bool {
    if (tree.tokenTag(token) != .identifier) return false;
    const slice = tree.tokenSlice(token);
    for (names) |name| {
        if (std.mem.eql(u8, slice, name)) return true;
    }
    return false;
}

pub fn tokenAfter(tree: Ast, token: Ast.TokenIndex, tag: std.zig.Token.Tag) bool {
    return token + 1 < tree.tokens.len and tree.tokenTag(token + 1) == tag;
}

pub fn tokenBefore(tree: Ast, token: Ast.TokenIndex, tag: std.zig.Token.Tag) bool {
    return token > 0 and tree.tokenTag(token - 1) == tag;
}

pub fn lastName(tree: Ast, node: Ast.Node.Index) ?[]const u8 {
    return switch (tree.nodeTag(node)) {
        .identifier => tree.tokenSlice(tree.nodeMainToken(node)),
        .field_access => tree.tokenSlice(tree.nodeData(node).node_and_token[1]),
        // zlinter-disable-next-line require_exhaustive_enum_switch - Ast.Node.Tag has more than 200 tags and only the names a call can have matter here
        else => null,
    };
}

pub fn endsWithPath(tree: Ast, node: Ast.Node.Index, names: []const []const u8) bool {
    return matchPath(.{ .tree = tree, .node = node, .names = names, .whole = false });
}

pub fn isPath(tree: Ast, node: Ast.Node.Index, names: []const []const u8) bool {
    return matchPath(.{ .tree = tree, .node = node, .names = names, .whole = true });
}

fn matchPath(o: struct { tree: Ast, node: Ast.Node.Index, names: []const []const u8, whole: bool }) bool {
    var current = o.node;
    var i = o.names.len;
    while (i > 0) {
        i -= 1;
        switch (o.tree.nodeTag(current)) {
            .field_access => {
                const lhs, const name = o.tree.nodeData(current).node_and_token;
                if (!isIdentifier(o.tree, name, o.names[i])) return false;
                if (i == 0) return !o.whole;
                current = lhs;
            },
            .identifier => return i == 0 and isIdentifier(o.tree, o.tree.nodeMainToken(current), o.names[0]),
            else => return false,
        }
    }
    return false;
}

pub const Call = struct {
    callee: Ast.Node.Index,
    params: []const Ast.Node.Index,
};

pub fn call(tree: Ast, buffer: *[1]Ast.Node.Index, node: Ast.Node.Index) ?Call {
    const full = tree.fullCall(buffer, node) orelse return null;
    return .{ .callee = full.ast.fn_expr, .params = full.ast.params };
}

pub fn method(tree: Ast, node: Ast.Node.Index) ?struct { receiver: Ast.Node.Index, name: []const u8 } {
    if (tree.nodeTag(node) != .field_access) return null;
    const receiver, const name = tree.nodeData(node).node_and_token;
    return .{ .receiver = receiver, .name = tree.tokenSlice(name) };
}

pub fn nameIn(name: []const u8, names: []const []const u8) bool {
    for (names) |candidate| {
        if (std.mem.eql(u8, name, candidate)) return true;
    }
    return false;
}

pub const Case = struct {
    source: [:0]const u8,
    hits: []const []const u8 = &.{},
};

pub fn expectCases(R: type, cases: []const Case) !void {
    for (cases) |case| {
        var expected: std.ArrayList(zlinter.testing.LintProblemExpectation) = .empty;
        defer expected.deinit(std.testing.allocator);
        for (case.hits) |hit| {
            try expected.append(std.testing.allocator, .{
                .rule_id = R.id,
                .severity = .@"error",
                .slice = hit,
                .message = R.message,
            });
        }
        zlinter.testing.testRunRule(R.buildRule(.{}), case.source, .{}, Config{}, expected.items) catch |err| {
            std.log.err("failing snippet:\n{s}\n", .{case.source});
            return err;
        };
    }
}

const max_names = 9;

pub const Container = struct {
    members: []const Ast.Node.Index,
    names: [max_names]?[]const u8 = @splat(null),
};

pub fn containerOf(tree: Ast, node: Ast.Node.Index, buffer: *[2]Ast.Node.Index) ?Container {
    var out: Container = .{ .members = &.{} };
    var declared: ?[]const u8 = null;
    if (tree.nodeTag(node) == .root) {
        out.members = tree.rootDecls();
    } else {
        const decl = tree.fullVarDecl(node) orelse return null;
        const value = decl.ast.init_node.unwrap() orelse return null;
        const full = tree.fullContainerDecl(buffer, value) orelse return null;
        out.members = full.ast.members;
        declared = tree.tokenSlice(decl.ast.mut_token + 1);
    }
    var n: usize = 0;
    if (declared) |name| {
        out.names[n] = name;
        n += 1;
    }
    for (out.members) |member| {
        const decl = tree.fullVarDecl(member) orelse continue;
        const value = decl.ast.init_node.unwrap() orelse continue;
        if (!isThis(tree, value) or n == out.names.len) continue;
        out.names[n] = tree.tokenSlice(decl.ast.mut_token + 1);
        n += 1;
    }
    return out;
}

fn isThis(tree: Ast, node: Ast.Node.Index) bool {
    var buffer: [2]Ast.Node.Index = undefined;
    if (tree.builtinCallParams(&buffer, node) == null) return false;
    return std.mem.eql(u8, tree.tokenSlice(tree.nodeMainToken(node)), "@This");
}

fn namesContainer(tree: Ast, node: Ast.Node.Index, container: Container) bool {
    if (isThis(tree, node)) return true;
    if (tree.nodeTag(node) != .identifier) return false;
    const name = tree.tokenSlice(tree.nodeMainToken(node));
    for (container.names) |candidate| {
        if (candidate) |c| if (std.mem.eql(u8, c, name)) return true;
    }
    return false;
}

pub fn pointsToContainer(tree: Ast, type_node: Ast.Node.Index, container: Container) bool {
    const ptr = tree.fullPtrType(type_node) orelse return false;
    return ptr.size == .one and namesContainer(tree, ptr.ast.child_type, container);
}

pub fn returnsPointer(tree: Ast, return_type: Ast.Node.Index) bool {
    var node = return_type;
    if (tree.nodeTag(node) == .error_union) node = tree.nodeData(node).node_and_node[1];
    const ptr = tree.fullPtrType(node) orelse return false;
    return ptr.size == .one;
}

pub fn returnsOwnPointer(tree: Ast, return_type: Ast.Node.Index, container: Container) bool {
    var node = return_type;
    if (tree.nodeTag(node) == .error_union) node = tree.nodeData(node).node_and_node[1];
    return pointsToContainer(tree, node, container);
}

fn isAllocator(tree: Ast, node: Ast.Node.Index) bool {
    const last = lastName(tree, node) orelse return false;
    return std.mem.eql(u8, last, "Allocator");
}

fn isBuild(tree: Ast, node: Ast.Node.Index) bool {
    const ptr = tree.fullPtrType(node) orelse return false;
    const last = lastName(tree, ptr.ast.child_type) orelse return false;
    return std.mem.eql(u8, last, "Build");
}

fn isOwner(tree: Ast, node: Ast.Node.Index) bool {
    return isAllocator(tree, node) or isBuild(tree, node);
}

pub fn takesAllocatorOrBuild(tree: Ast, params: []const Ast.Node.Index) bool {
    for (params) |type_node| {
        if (isOwner(tree, type_node)) return true;
        var buffer: [2]Ast.Node.Index = undefined;
        const full = tree.fullContainerDecl(&buffer, type_node) orelse continue;
        for (full.ast.members) |member| {
            const field = tree.fullContainerField(member) orelse continue;
            const field_type = field.ast.type_expr.unwrap() orelse continue;
            if (isOwner(tree, field_type)) return true;
        }
    }
    return false;
}
