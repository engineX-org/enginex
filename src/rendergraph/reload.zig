//! Replaces shader programs of a running graph by recompiled ones (shader hot reload), without a
//! GPU: the checks and the registry and plan changes live here, so tests can drive them. `gfx`
//! then rebuilds the GPU objects.
const fx = @import("effects.zig");
const host_mod = @import("host.zig");
const material = @import("../material/material.zig");
const plan_mod = @import("plan.zig");
const std = @import("std");

const Host = host_mod.Host;
const Material = material.Material;

pub const Error = error{ Incompatible, InvalidMaterial, InvalidGraph, OutOfMemory };

/// Replaces the programs of the registry with `entries` (`entries[i].info` is the new
/// reflection). The effects written in code keep their uniform layout, so the new blocks and
/// textures must have the sizes and slots they use. Materials are checked again against the new
/// reflection, so a material can follow a shader whose parameters changed. Nothing changes unless
/// everything fits; the reason is in `h.diag`.
pub fn updatePrograms(h: *Host, entries: []const fx.ProgramEntry) Error!void {
    h.diag.reset();
    const reg = h.reg;
    var ok = true;
    for (reg.slice()) |*e| {
        if (e.from_material) continue;
        for (entries) |en| {
            if (!std.mem.eql(u8, e.programName(), en.name)) continue;
            for (e.blocks) |b| {
                var found = false;
                for (en.info.blockList()) |nb| if (nb.slot == b.slot) {
                    found = true;
                    if (nb.size != b.size) {
                        h.diag.print("{s}: effect '{s}' expects {d} bytes in uniform block {d}, the new shader has {d}: its code needs a rebuild\n", .{ en.file, e.name, b.size, b.slot, nb.size });
                        ok = false;
                    }
                };
                if (!found) {
                    h.diag.print("{s}: effect '{s}' needs uniform block {d}, the new shader has none: its code needs a rebuild\n", .{ en.file, e.name, b.slot });
                    ok = false;
                }
            }
            for (e.textures) |t| {
                var found = false;
                for (en.info.imageList()) |im| if (im.slot == t.view) {
                    found = true;
                };
                if (!found) {
                    h.diag.print("{s}: effect '{s}' reads texture slot {d} ('{s}'), the new shader has none: its code needs a rebuild\n", .{ en.file, e.name, t.view, t.name });
                    ok = false;
                }
            }
        }
    }
    if (!ok) return error.Incompatible;

    // Materials against the new reflection, in a copy of the registry.
    const tmp = try h.gpa.create(fx.Registry);
    defer h.gpa.destroy(tmp);
    tmp.* = reg.*;
    for (entries) |en| tmp.addProgram(en) catch return error.OutOfMemory;
    var fresh_mats: std.ArrayList(Material) = .empty;
    defer {
        for (fresh_mats.items) |*mm| mm.deinit();
        fresh_mats.deinit(h.gpa);
    }
    var which: std.ArrayList(usize) = .empty;
    defer which.deinit(h.gpa);
    for (h.mats.items, 0..) |mt, i| {
        var uses = false;
        for (entries) |en| if (std.mem.eql(u8, mt.mat.desc.program, en.name)) {
            uses = true;
        };
        if (!uses) continue;
        const text = try mt.mat.text(h.gpa);
        defer h.gpa.free(text);
        const textz = try h.gpa.dupeSentinel(u8, text, 0);
        defer h.gpa.free(textz);
        var nm = material.load(h.gpa, mt.path orelse mt.mat.name, textz, tmp, &h.diag) catch |err| switch (err) {
            error.InvalidMaterial => return error.InvalidMaterial,
            error.OutOfMemory => return error.OutOfMemory,
        };
        errdefer nm.deinit();
        const keep = try nm.arena.allocator().dupe(u8, mt.mat.name);
        nm.name = keep;
        nm.desc.name = keep;
        try fresh_mats.append(h.gpa, nm);
        try which.append(h.gpa, i);
        tmp.put(nm.desc) catch return error.OutOfMemory;
    }
    // The graph must still compile with them.
    var trial = plan_mod.compile(.{ .gpa = h.gpa, .file = h.source.name, .graph = &h.parsed.graph, .reg = tmp.slice(), .viewports = h.plan.viewports[0..h.plan.outputs], .diag = &h.diag }) catch return error.InvalidGraph;
    trial.deinit();

    // Commit.
    for (entries) |en| h.reg.addProgram(en) catch return error.OutOfMemory;
    var fresh: [fx.max_effects]u16 = undefined;
    var n_fresh: usize = 0;
    for (fresh_mats.items, which.items) |nm, i| {
        const slot = &h.mats.items[i];
        h.reg.put(nm.desc) catch |err| @panic(@errorName(err));
        slot.mat.deinit();
        slot.mat.* = nm;
        if (h.reg.find(nm.name)) |ei| {
            fresh[n_fresh] = ei;
            n_fresh += 1;
        }
    }
    fresh_mats.clearRetainingCapacity();
    if (!h.recompile(fresh[0..n_fresh])) return error.InvalidGraph;
}
