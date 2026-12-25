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
        else => null,
    };
}

pub fn endsWithPath(tree: Ast, node: Ast.Node.Index, names: []const []const u8) bool {
    return matchPath(tree, node, names, false);
}

pub fn isPath(tree: Ast, node: Ast.Node.Index, names: []const []const u8) bool {
    return matchPath(tree, node, names, true);
}

fn matchPath(tree: Ast, node: Ast.Node.Index, names: []const []const u8, whole: bool) bool {
    var current = node;
    var i = names.len;
    while (i > 0) {
        i -= 1;
        switch (tree.nodeTag(current)) {
            .field_access => {
                const lhs, const name = tree.nodeData(current).node_and_token;
                if (!isIdentifier(tree, name, names[i])) return false;
                if (i == 0) return !whole;
                current = lhs;
            },
            .identifier => return i == 0 and isIdentifier(tree, tree.nodeMainToken(current), names[0]),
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

pub fn expectCases(comptime R: type, cases: []const Case) !void {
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
