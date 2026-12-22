//! hero3d: a small playable 3D game on the engine. A skinned hero (a Jolt character) runs, jumps, dashes and
//! swings a sword; a wolf patrols, chases and bites; floating crystals are collected through physics sensors;
//! props have colliders made from their models; the orbit camera keeps out of walls. The level is
//! `hero3d.scene` with prefabs in `prefabs/`, so it is data.
//!
//!   zig build hero3d -- [--assets=<folder>] [--res=1600x900] [--scale=1] [--no-ssao] [--no-fog] [--shot=/abs/file.png] [--lockstep]
//!   add --offscreen to any lockstep check or shot: no window, no display (Metal, Vulkan on Linux)
//!   zig build hero3d -- --point-shadow-check             (window: shadows of two point lights darken the ground)
//!   zig build hero3d -- --run-frames=120                 (window, real time, with the loading frame: quits after 120 frames)
//!   zig build hero3d -- --distance-check                (window: a fade over a draw distance and a shadow distance has no pop)
//!   zig build hero3d -- --distance-field=60 --draw-distance=80 --draw-fade=10 --shadow-distance=40   (a field of props to time it)
//!   zig build hero3d -- --lod-check                     (window: a camera backing away from a prop crosses its levels of detail with no pop)
//!   zig build hero3d -- --lod --distance-field=60 [--lod-bias=<f>] [--lod-threshold=<px>]   (levels on, the field of props; prints triangle counts)
//!   zig build hero3d -- --morph-check [--morph=cpu|gpu]  (window: morph targets at weights 0, 0.5 and 1, weights animated by hand and by a clip)
//!   zig build hero3d -- --skin256-check                 (window: a skin of 256 joints is drawn where its palette puts every ring)
//!   zig build hero3d -- --influence8-check              (window: vertices weighted to 8 joints are drawn where all 8 weights put them)
//!   zig build hero3d -- --occlusion-check               (window: a frame path with occlusion culling on equals the same path with it off)
//!   zig build hero3d -- --occlusion-wall=40 --occlusion-culling   (a wall in front of a field of props to time it)
//!   zig build hero3d -- --aa-check                       (window: MSAA and FXAA soften the edges of a block)
//!   zig build hero3d -- --env-check                      (window: the sky, its ambient light and its reflections)
//!   zig build hero3d -- --sky-check                      (window: colours are sRGB as written, the renderer lights with their linear value)
//!   zig build hero3d -- --sky-shape-check                (the sun disc has a gradient at the default exposure, and the sky does not pinch at the zenith)
//!   zig build hero3d -- --material-check                 (window: materials on the builtin meshes)
//!   zig build hero3d -- --editor --editor-aa-check [--editor-aa-focus=Game]   (window: the panel preview follows the FXAA switch)
//!   zig build hero3d -- --headless --selftest            (extraction, animation, first-frame and scene save and reload checks)
//!   zig build hero3d -- --headless --anim-check          (a door tween and a light timeline: events on their ticks, the same numbers with 0 and all workers)
//!   zig build hero3d -- --headless --animgraph-check     (an animation graph on the hero's model: states, weights, events, masked layer, hash across workers and a reload)
//!   zig build hero3d -- --headless --nav-check           (the committed hero3d.navmesh is what a fresh bake of the level makes; the wolf reaches a hero behind a wall by its path where a straight chase cannot)
//!   zig build hero3d -- --editor --editor-nav-check     (window and GPU: Bake navigation in the editor, sent to zig-out/nav_bake, writes the bytes of the committed hero3d.navmesh; the Scene view shows the mesh and the wolf's path, the Game view neither; `--editor-nav-shots=<dir>` keeps the pictures)
//!   zig build hero3d-nav-bake                            (bakes the level to examples/hero3d/assets/hero3d.navmesh; `--headless --nav-bake[=<file>]` does the same)
//!   zig build hero3d -- [--anim-lod-off] [--no-anim-rate] [--no-anim-share] [--no-anim-skip-hidden] [--anim-lod-hold] [--anim-budget=<n>]   (animation level of detail is on; these turn parts of it off or add a budget. The autopilot hashes do not change. The headless autopilot builds no frames, so skipping hidden entities skips nothing there)
//!   zig build hero3d -- --headless --animlod-check        (a crowd of the hero: update rate LOD, budget, shared poses, hidden entities; no pop, same hashes with the features on)
//!   zig build hero3d -- --headless --attach-check        (a prop on a joint of the hero: within 1 mm of the skin with rate LOD, a budget, a pin, after a hidden period; same for 0 and N workers)
//!   zig build -Doptimize=ReleaseFast hero3d -- --animlod-bench=5000 [--animlod-only=<name>] [--animlod-workers=<n|all>]   (animation time of 5000 characters with the features off and on, for 0, 1, 2, 4, 8 and all workers)
//!   zig build hero3d -- --headless --autopilot --seed=1 [--ticks=1800] [--workers=N]   (prints a trace)
//!   zig build hero3d -- --headless --autopilot-check --seed=1 [--tick-hash=file] [--expect-hash=0x..] [--expect-state=0x..]   (two runs and 0 vs N workers give one trace; the file gets a line of subsystem hashes per tick)
//!   zig build -Doptimize=ReleaseFast hero3d -- --bench=out.json --frames=600
//!
//! Keys: WASD / left stick move, Space / A jump (coyote time, jump buffer), Shift / B dash, left mouse / X
//! attack, mouse / right stick look, wheel zoom, F / Y first person, Tab mouse capture, G debug views,
//! F3 profiler, Esc quit.
//! Options: --view=orbit|fp --yaw=<rad> --pitch=<rad> --distance=<m> --hero-at=<x>,<z> --debug=<name>
//! --cluster=cpu|gpu --no-shadows --no-vsync --unthrottled (macOS, with --no-vsync) --scene=<file> --graph=<file>
//! --report-startup --workers=<n> --msaa=1|2|4|8 (samples of the hdr and depth targets) --fxaa | --no-fxaa
//! --taa (temporal antialiasing, no MSAA unless --msaa) --render-scale=<f> (0.25 to 4: below 1 renders smaller and scales
//! up, above 1 supersamples) --debug=velocity, or --aa-graph for the graph alone: these load hero3d_aa.zon, which hero3d.zon does not have the passes for
//! --glow (glow of the scene's Environment, in hero3d_glow.zon) --glow-off (the stage in the graph, the Environment off) --glow-no-stage
//! (the default graph, the baseline of a benchmark) --glow-blend=additive|screen|softlight|replace|mix --glow-intensity=<f> --glow-levels=<n> (levels 1 to n at weight 0.5)
//! --glow-check, with --glow-ref for its reference shot (the rendered check of the glow, window and GPU)
//! --dof (depth of field of the live camera, in hero3d_dof.zon) --dof-off (the stage in the graph, the camera off) --dof-no-stage (the default graph,
//! the baseline of a benchmark) --dof-shape=box|hexagon|circle --dof-quality=very_low|low|medium|high --dof-amount=<f> --dof-near (blur what is near too)
//! --dof-check, with --dof-ref for its reference shot (the rendered check of the depth of field, window and GPU)
//! --exposure (auto exposure on the cameras, in hero3d_exposure.zon) --exposure-multiplier=<f> --exposure-speed=<f> --exposure-scale=<f>
//! --exposure-off (the stage in the graph, the cameras without exposure) --exposure-no-stage (the default graph, the baseline of a benchmark)
//! --tonemap=aces_fit|linear|reinhard|filmic|aces|agx --tonemap-white=<f> (the curve and the white point of the tonemap material)
//! --exposure-check, with --exposure-ref for its reference shot (the rendered check of exposure, auto exposure and the curves, window and GPU)
//! --decals (paint on the ground: a target with a normal map and a glossy ORM texture, a glowing ring) --decals-n=<n> (n small decals on a grid over the
//! ground in view, for benchmarks) --decal-check (the rendered check of decals: footprint, fades, normal fade, cull mask, orbiting without flicker, window and GPU)
//! --debug-draw (debug shapes: the wolf's route and its sight and lose ranges, a sphere on every crystal; in the game and, with --editor, in the Scene view)
//! --debugdraw-check (the rendered check of debug drawing: a line in front of a wall, a depth tested box behind it, the same box on top, a 2D circle, window and GPU)
//! --taa-motion-check (masked leaves under temporal antialiasing: smear and flicker of a walking cut-out, and the first frame of a model that took the index of a destroyed one)
//! --editor --editor-taa-check (the editor's Scene view softens an edge with the temporal pass on, and no ghost of a block that left and came back stays visible)
//! --taa-sharpen-check (a cube that emits 5.0 on a floor that emits 0.1: the sharpening of the temporal pass stays within its bound)
//! --fsr2 (FSR2 upscaling at --render-scale=<f>, 0.5 by default) --fsr2-quality=quality|balanced|performance|ultra (the scale of that mode)
//! --no-fsr2 (the same graph with a plain bilinear resample): these load hero3d_fsr2.zon
//! --smaa (SMAA 1x on the tonemapped image, no MSAA unless --msaa) --smaa-preset=low|medium|high|ultra --smaa-threshold=<f>
//! --no-smaa (the same graph with the pass off): these load hero3d_smaa.zon
//! --volumetric (volumetric fog in the scene's Environment, with --volfog-grid=<w>x<h>x<d> for the grid and
//! --no-volfog-temporal for no history, --volfog-density=<f>): loads hero3d_volumetric.zon, which hero3d.zon does not have the stage for
//! --volfog-check (the rendered check of the volumetric fog, window and GPU)
//! --ssr (screen space reflections: a polished and a satin pool in front of the arch, and the scene's Environment asks for them)
//! with --ssr-steps=<n>, --ssr-half (half resolution) and --ssr-off (the stage in the graph, the Environment off): loads hero3d_ssr.zon;
//! --ssr-no-stage has the same pools and view with hero3d.zon (the baseline of a benchmark)
//! --ssr-check, with --ssr-ref for its reference shot (the rendered check of the reflections, window and GPU)
//! --ssil (screen space indirect lighting: a red wall and a shaded return wall beside the arch, and the scene's Environment asks for it)
//! with --ssil-radius=<m>, --ssil-intensity=<f>, --ssil-half (half resolution) and --ssil-off (the stage in the graph, the Environment off):
//! loads hero3d_ssil.zon; --ssil-no-stage has the same walls and view with hero3d.zon (the baseline of a benchmark)
//! --ssil-check, with --ssil-ref for its reference shot (the rendered check of the indirect light, window and GPU)
//! --ssao-check (the rendered check of the ambient occlusion: thin occluders, creases, the debug view, a moving camera; window and GPU)
//! --sdfgi (a closed room lit through a window, with SDFGI on) with --sdfgi-off (the stage in the graph, the Environment off),
//! --sdfgi-no-stage (the same room with hero3d.zon, the baseline of a benchmark), --sdfgi-cascades=<n>, --sdfgi-bounce=<f>, --sdfgi-rays=<n>, --sdfgi-moving-light, --sdfgi-teleport, --sdfgi-warmup=<n>, --sdfgi-normal-bias=<f>
//! and --sdfgi-debug=<gi|cascades>: loads hero3d_sdfgi.zon
//! --sdfgi-check, with --sdfgi-ref for its reference shot (the rendered check of SDFGI, window and GPU)
//! --no-roughness-limiter (the screen space roughness limiter off; it is on by default), --roughness-amount=<f> and --roughness-limit=<f>
//! --roughness-check (the rendered check of the roughness limiter: shimmer of a normal-mapped floor, a flat plate, window and GPU)
//! --streaming (asset streaming over a road of 10 stations of props, 900 m long, that holds more than the memory budget; the camera
//! walks it) with --streaming-budget=<mb> and --streaming-off (the same world with every model loaded at the start, the baseline of
//! a benchmark): the stats of the streamer print every 120 frames
//! --streaming-check, with --streaming-ref for its reference run (the rendered check of the asset streaming, window and GPU)
//! --particles (GPU particles: embers and smoke at the shrine, and a spark fountain) with --particles-amount=<n> for the number of
//! embers, --particles-cpu (simulate on the CPU), --particles-off (the stage in the graph, switched off) and --particles-no-stage
//! (the same emitters with hero3d.zon, the baseline of a benchmark): loads hero3d_particles.zon
//! --particles-check, with --particles-ref for its reference shot and --particles-repeat for the second run (the rendered check of the
//! particles, window and GPU)
//! --trails (trails: an orb that wanders around the shrine, a swinging blade and a burst of sparks that all leave ribbons) with
//! --trails-amount=<n> for the number of sparks, --trails-off (the stage in the graph, switched off) and --trails-no-stage (the same
//! entities with hero3d.zon, the baseline of a benchmark): loads hero3d_particles.zon
//! --trails-check, with --trails-ref for its reference shot and --trails-repeat for the second run (the rendered check of the
//! trails, window and GPU)
//! --quality-check (gfx.setAntialiasing and gfx.setUpscaler through every mode on the default graph, window and GPU)
//! The assets are in `assets/` next to this file. `--assets=<folder>` or the HERO3D_ART environment variable
//! points at another folder.
const std = @import("std");
const e = @import("enginex");
const game = @import("game.zig");
const autopilot = @import("autopilot.zig");

const ecs = e.ecs;
const gfx = e.gfx;
const point_shadow_check = @import("point_shadow_check.zig");
const aa_check = @import("aa_check.zig");
const env_check = @import("env_check.zig");
const material_check = @import("material_check.zig");
const roughness_check = @import("roughness_check.zig");
const sky_check = @import("sky_check.zig");
const sky_shape_check = @import("sky_shape_check.zig");
const fogstart_check = @import("fogstart_check.zig");
const fx_check = @import("fx_check.zig");
const taa_check = @import("taa_check.zig");
const taa_sharpen_check = @import("taa_sharpen_check.zig");
const taa_motion_check = @import("taa_motion_check.zig");
const glow_check = @import("glow_check.zig");
const dof_check = @import("dof_check.zig");
const exposure_check = @import("exposure_check.zig");
const decal_check = @import("decal_check.zig");
const fsr2_check = @import("fsr2_check.zig");
const smaa_check = @import("smaa_check.zig");
const quality_check = @import("quality_check.zig");
const volfog_check = @import("volfog_check.zig");
const ssr_check = @import("ssr_check.zig");
const ssil_check = @import("ssil_check.zig");
const ssao_check = @import("ssao_check.zig");
const particles_check = @import("particles_check.zig");
const trails_check = @import("trails_check.zig");
const sdfgi_check = @import("sdfgi_check.zig");
const streaming_check = @import("streaming_check.zig");
const shadow_check = @import("shadow_check.zig");
const debugdraw_check = @import("debugdraw_check.zig");
const distance_check = @import("distance_check.zig");
const lod_check = @import("lod_check.zig");
const skin256_check = @import("skin256_check.zig");
const influence8_check = @import("influence8_check.zig");
const morph_check = @import("morph_check.zig");
const occlusion_check = @import("occlusion_check.zig");
const editor_aa_check = @import("editor_aa_check.zig");
var editor_aa: editor_aa_check.Check = .{};
const editor_taa_check = @import("editor_taa_check.zig");
var editor_taa: editor_taa_check.Check = .{};
const editor_nav_check = @import("editor_nav_check.zig");
var editor_nav: editor_nav_check.Check = .{};
const prof = e.profiler;
const m = e.math;
const r3d = e.r3d;
const tr = e.transform;
const text = e.text;
const c3 = r3d.camera3d;
const Vec3 = e.math3d.Vec3;
const Quat = e.math3d.Quat;

/// What the scene editor needs from this game (`enginex.editor.Host.from`): the world, the scene it was
/// loaded from and how to build it again from edited text.
const EditorHost = struct {
    pub fn editorWorld(_: *EditorHost) *ecs.World {
        return &sim.world;
    }

    pub fn editorScene(_: *EditorHost) e.editor.SceneRefs {
        return .{ .prefabs = &sim.prefabs, .loaded = &sim.loaded };
    }

    pub fn editorReload(_: *EditorHost, bytes: []const u8) void {
        const scene_copy = e.fileio.alloc.dupeSentinel(u8, bytes, 0) catch @panic("oom");
        sim.destroy(e.fileio.alloc);
        sim = game.Sim.create(e.fileio.alloc, .{ .workers = sim_workers, .scene_text = scene_copy, .editor = true }) catch |err| {
            std.debug.print("hero3d: the editor handed over a scene that does not load: {s}\n", .{@errorName(err)});
            @panic("scene");
        };
        if (sim_text) |old| e.fileio.alloc.free(old);
        sim_text = scene_copy;
    }

    pub fn editorOverlay(_: *EditorHost, world: *ecs.World) void {
        if (opt_debug_draw) debugShapes(world);
    }
};

var opt_debug_draw = false;

fn debugShapes(world: *ecs.World) void {
    const d = e.debug.of(world);
    const lift = Vec3.v(0, 0.05, 0);
    var wolves = world.query(.{ game.Wolf, tr.Transform3D }).chunks();
    while (wolves.next()) |ch| {
        for (ch.slice(game.Wolf), ch.slice(tr.Transform3D)) |wf, t| {
            const route = [3]Vec3{ wf.route[0].add(lift), wf.route[1].add(lift), wf.route[2].add(lift) };
            d.polyline(&route, true, .{ .color = m.Color.hex("ffa630") });
            for (route) |p| d.cross(p, 0.5, .{ .color = m.Color.hex("ffa630"), .depth_test = false });
            d.circle(t.pos.add(lift), Vec3.up, wf.sight, .{ .color = m.Color.hex("ffe14d") });
            d.circle(t.pos.add(lift), Vec3.up, wf.lose, .{ .color = m.Color.hex("ff5a4d") });
            d.arrow(t.pos.add(Vec3.v(0, 1, 0)), t.pos.add(Vec3.v(-m.det.sin(wf.heading), 1, -m.det.cos(wf.heading))), .{ .color = m.Color.hex("ffffff"), .depth_test = false });
        }
    }
    var crystals = world.query(.{ game.Crystal, tr.Transform3D }).chunks();
    while (crystals.next()) |ch| {
        for (ch.slice(tr.Transform3D)) |t| d.sphere(t.pos, 0.45, .{ .color = m.Color.hex("4de1ff") });
    }
}

const Act = enum { fwd, back, left, right, jump, dash, attack, cam, debug, mouse, quit };

var map: e.input.ActionMap(Act) = .{};
var sim: *game.Sim = undefined;
/// `--editor`: the scene editor hosts the game (see `EditorHost`).
var in_editor = false;
var sim_workers: ?u32 = null;
/// The text the current `sim` was built from (the editor rebuilds from edited scene text).
var sim_text: ?[:0]u8 = null;
var ap: ?autopilot.Autopilot = null;
var font: text.FontVar = undefined;
var mouse_captured = false;
var prev_mouse_attack = false;
var tick_count: u32 = 0;
var frames: u32 = 0;

var opt_spin = false;
/// `--walk`: the camera's focus moves along x at 5 m/s.
var opt_walk = false;
var opt_streaming_budget: ?f32 = null;
var shot_path: ?[:0]const u8 = null;
var shot_tick: u32 = 70;
var selftest = false;
var point_check: ?point_shadow_check.Check = null;
var aa_checker: ?aa_check.Check = null;
var env_checker: ?env_check.Check = null;
var material_checker: ?material_check.Check = null;
var roughness_checker: ?roughness_check.Check = null;
var sky_checker: ?sky_check.Check = null;
var sky_shape_checker: ?sky_shape_check.Check = null;
var fogstart_checker: ?fogstart_check.Check = null;
/// `--sky-check` loads hero3d_sky.zon, which copies the HDR target to the window.
var sky_graph = false;
var fx_checker: ?fx_check.Check = null;
var run_frames: u32 = 0;
/// `--msaa` and `--fxaa` / `--no-fxaa`, applied to the render graph once it is running.
var opt_msaa: ?u8 = null;
var opt_fxaa: ?bool = null;
/// `--taa`, `--render-scale=<f>` and `--debug=velocity` need the passes of hero3d_aa.zon.
var opt_taa = false;
var opt_fsr2 = false;
var opt_render_scale: ?f32 = null;
var opt_velocity_view = false;
var aa_graph = false;
var taa_checker: ?taa_check.Check = null;
var taa_sharpen_checker: ?taa_sharpen_check.Check = null;
var taa_motion_checker: ?taa_motion_check.Check = null;
/// `--fsr2`, `--fsr2-quality=<mode>`, `--no-fsr2` and `--fsr2-check` need the passes of hero3d_fsr2.zon.
var fsr2_graph = false;
var opt_fsr2_quality: ?f32 = null;
var opt_no_fsr2 = false;
var fsr2_checker: ?fsr2_check.Check = null;
/// `--smaa`, `--smaa-preset=<name>`, `--smaa-threshold=<f>`, `--no-smaa` and `--smaa-check` need the passes of hero3d_smaa.zon.
var smaa_graph = false;
var opt_smaa_preset: ?f32 = null;
var opt_smaa_threshold: ?f32 = null;
var opt_no_smaa = false;
var smaa_checker: ?smaa_check.Check = null;
var smaa_ref_checker: ?smaa_check.Reference = null;
/// `--quality-check` switches the settings of the default graph through every mode at run time.
var quality_checker: ?quality_check.Check = null;
var volfog_checker: ?volfog_check.Check = null;
var ssr_checker: ?ssr_check.Check = null;
var ssil_checker: ?ssil_check.Check = null;
var ssao_checker: ?ssao_check.Check = null;
var sdfgi_checker: ?sdfgi_check.Check = null;
/// `--streaming`: the road of props with asset streaming on (`--streaming-off`: every model loaded, as before).
var streaming_demo = false;
var streaming_checker: ?streaming_check.Check = null;
var particles_checker: ?particles_check.Check = null;
var trails_checker: ?trails_check.Check = null;
/// `--trails`: the trails demo, on the particles graph.
var trails_demo = false;
var opt_trails_off = false;
var opt_trails_amount: u32 = 400;
var trails_orbs: [3]ecs.Entity = @splat(ecs.Entity.null_entity);
var trails_center = Vec3{};
/// `--particles`: hero3d_particles.zon, and emitters at the shrine.
var particles_graph = false;
var particles_demo = false;
var opt_particles_amount: u32 = 2000;
var opt_particles_cpu = false;
var opt_particles_off = false;
var shadow_checker: ?shadow_check.Check = null;
var debugdraw_checker: ?debugdraw_check.Check = null;
var distance_checker: ?distance_check.Check = null;
var lod_checker: ?lod_check.Check = null;
var skin256_checker: ?skin256_check.Check = null;
var influence8_checker: ?influence8_check.Check = null;
var morph_checker: ?morph_check.Check = null;
/// `--lod`: levels of detail are made and used; every 120 frames the triangle counts print.
var lod_demo = false;
/// `--distance-field=<n>`: a field of props with draw and shadow distances (see `distance_check.Field`).
var distance_field: ?distance_check.Field = null;
var occlusion_checker: ?occlusion_check.Check = null;
/// `--occlusion-wall=<n>`: a wall in front of an n x n field of props (see `occlusion_check.spawnWall`).
var occlusion_wall: u32 = 0;
var self_failed = false;
var scene_override: ?[:0]const u8 = null;
var start_fp = false;
var opt_ticks: u32 = 0;
var show_trace = false;
var first_frame_stats: ?r3d.render.Stats = null;

fn fail(comptime fmt: []const u8, args: anytype) void {
    std.debug.print("hero3d: FAIL " ++ fmt ++ "\n", args);
    self_failed = true;
}

fn init(_: *anyopaque) void {
    map.bind(.fwd, &.{ .{ .key = .W }, .{ .key = .UP }, .{ .axis = .{ .axis = .left_y, .dir = -1 } } });
    map.bind(.back, &.{ .{ .key = .S }, .{ .key = .DOWN }, .{ .axis = .{ .axis = .left_y, .dir = 1 } } });
    map.bind(.left, &.{ .{ .key = .A }, .{ .key = .LEFT }, .{ .axis = .{ .axis = .left_x, .dir = -1 } } });
    map.bind(.right, &.{ .{ .key = .D }, .{ .key = .RIGHT }, .{ .axis = .{ .axis = .left_x, .dir = 1 } } });
    map.bind(.jump, &.{ .{ .key = .SPACE }, .{ .button = .a } });
    map.bind(.dash, &.{ .{ .key = .LEFT_SHIFT }, .{ .key = .RIGHT_SHIFT }, .{ .button = .b } });
    map.bind(.attack, &.{ .{ .key = .J }, .{ .button = .x } });
    map.bind(.cam, &.{ .{ .key = .F }, .{ .button = .y } });
    map.bind(.debug, &.{.{ .key = .G }});
    map.bind(.mouse, &.{.{ .key = .TAB }});
    map.bind(.quit, &.{.{ .key = .ESCAPE }});
    if (start_fp) sim.setFirstPerson(true);
    if (!gfx.headless and !selftest and shot_path == null and ap == null and !in_editor) setMouse(true);
}

fn setMouse(on: bool) void {
    mouse_captured = on;
    e.input.lockMouse(on);
}

fn shutdown(_: *anyopaque) void {
    r3d.render.shutdown();
}

/// The controls of this tick from the keyboard, the mouse and the pads.
fn readControls() void {
    const ctl = sim.controls();
    ctl.* = .{};
    const look = c3.pollLook(0.0 + 1.0 / 60.0);
    if (sim.firstPerson()) {
        sim.world.get(c3.FirstPerson, sim.fp_cam).?.look(.{ .x = look.x, .y = -look.y });
    } else {
        const orbit = sim.world.get(c3.ThirdPersonOrbit, sim.orbit_cam).?;
        orbit.look(look);
        orbit.zoom(-e.input.mouseScroll() * 0.4);
    }
    const mouse_attack = e.input.mouseDown(0) and mouse_captured;
    ctl.move = game.moveFrom(sim.camYaw(), map.axis(.left, .right), map.axis(.back, .fwd));
    ctl.jump_pressed = map.justPressed(.jump);
    ctl.jump_held = map.pressed(.jump);
    ctl.dash_pressed = map.justPressed(.dash);
    ctl.attack_pressed = map.justPressed(.attack) or (mouse_attack and !prev_mouse_attack);
    prev_mouse_attack = mouse_attack;
}

/// The HUD font is baked a few ticks in, once the first real frame is on screen (about 100 ms of work). ASCII is all the HUD says.
fn loadFont() void {
    font = .{ .font = text.loadFontUpTo("fonts/Cormorant.ttf", 126) };
    text.finish();
    font_ready = true;
}

var font_ready = false;

fn tick(_: *anyopaque, dt: f32, _: f32) void {
    tick_count += 1;
    if (in_editor and !sim.playable()) return;
    if (!font_ready and tick_count == 4) loadFont();
    map.update();
    if (map.justPressed(.quit)) e.app.requestQuit(0);
    if (map.justPressed(.cam)) sim.setFirstPerson(!sim.firstPerson());
    if (map.justPressed(.mouse) and !gfx.headless) setMouse(!mouse_captured);
    if (map.justPressed(.debug)) {
        const n = @typeInfo(r3d.render.Debug).@"enum".field_names.len;
        r3d.env.debug = @fromBackingInt(@intCast((@backingInt(r3d.env.debug) + 1) % n));
    }
    if (ap) |*a| {
        a.step(sim);
        if (opt_spin) sim.world.get(c3.ThirdPersonOrbit, sim.orbit_cam).?.yaw += dt * 0.35;
    } else if (!selftest and point_check == null and aa_checker == null and env_checker == null and material_checker == null and roughness_checker == null and sky_checker == null and sky_shape_checker == null and fogstart_checker == null and fx_checker == null and volfog_checker == null and ssr_checker == null and ssil_checker == null and ssao_checker == null and sdfgi_checker == null and shadow_checker == null and streaming_checker == null and particles_checker == null and trails_checker == null) readControls();
    if (streaming_demo and streaming_checker == null) if (game.byName(&sim.world, "focus")) |ent| {
        sim.world.get(tr.Transform3D, ent).?.pos = Vec3.v(0, 1.6, streaming_check.demoFocusZ(tick_count));
    };
    if (opt_walk) if (game.byName(&sim.world, "focus")) |ent| {
        sim.world.get(tr.Transform3D, ent).?.pos.x += 5.0 * dt;
    };
    if (trails_demo and trails_checker == null) trailsDemoStep();
    if (taa_motion_checker) |*tc| tc.tick(sim, frames, dt);
    sim.tick(dt);
    if (ap) |*a| {
        a.after(sim);
        if (opt_ticks != 0 and a.ticks >= opt_ticks) {
            std.debug.print("hero3d: autopilot done ticks={d} crystals={d}/{d} deaths={d} hash=0x{x:0>16}\n", .{ a.ticks, sim.heroState().crystals, sim.stats().crystals_total, sim.heroState().deaths, a.digest() });
            e.app.requestQuit(0);
        }
    }
    if (selftest) selfCheck();
}

fn drawHud(cv: *gfx.Canvas) void {
    if (!sim.playable()) return;
    const st = sim.stats();
    const h = sim.heroState();
    var buf: [96]u8 = undefined;
    const big: text.Style = .{ .font = &font, .size = 34, .color = m.Color.hex("f2efe6"), .outline_size = 5, .outline_color = m.Color.rgba(0, 0, 0, 0.8) };
    const small: text.Style = .{ .font = &font, .size = 22, .color = m.Color.hex("d8d3c4"), .outline_size = 4, .outline_color = m.Color.rgba(0, 0, 0, 0.8) };
    const l1 = std.fmt.bufPrint(&buf, "Crystals {d} / {d}", .{ h.crystals, st.crystals_total }) catch "";
    _ = text.drawLine(cv, big, m.v2(24, 16), l1, null);
    // Health as pips.
    var i: u8 = 0;
    while (i < h.max_hp) : (i += 1) {
        const col = if (i < h.hp) m.Color.hex("e4604a") else m.Color.rgba(0.2, 0.1, 0.1, 0.7);
        cv.rect(m.Rect.r(26 + @as(f32, @floatFromInt(i)) * 26, 62, 20, 20), col);
    }
    if (h.crystals == st.crystals_total and st.crystals_total > 0) _ = text.drawLine(cv, big, m.v2(24, 92), "All crystals found", null);
    _ = text.drawLine(cv, small, m.v2(24, gfx.view_h - 34), "WASD move  Space jump  Shift dash  click attack  F first person", null);
}

fn render(_: *anyopaque, alpha: f32, _: f32) void {
    frames += 1;
    if (opt_sdfgi_moving_light or opt_sdfgi_teleport) sdfgiBenchStep();
    const view = c3.viewForRender(&sim.world, alpha);
    r3d.beginFrame(&sim.world, view, alpha);
    if (opt_debug_draw and !in_editor) debugShapes(&sim.world);
    if (frames == 1) first_frame_stats = r3d.render.stats;
    if (prof.enabled) {
        const s = r3d.render.stats;
        prof.counter("r3d.draws", s.draws);
        prof.counter("r3d.instances", s.instances);
        prof.counter("r3d.visible", s.visible);
        prof.counter("r3d.lights", s.lights);
        prof.counter("r3d.shadow_draws", s.shadow_draws);
        prof.counter("r3d.point_lights", s.point_lights);
        prof.counter("r3d.point_faces", s.point_faces);
        prof.counter("r3d.point_draws", s.point_draws);
        prof.counter("r3d.range_culled", s.range_culled);
        prof.counter("r3d.faded", s.faded);
        prof.counter("r3d.triangles", s.triangles);
        prof.counter("r3d.shadow_triangles", s.shadow_triangles);
        prof.counter("r3d.occlusion_culled", s.occlusion_culled);
        prof.counter("r3d.occluder_triangles", s.occluder_triangles);
        prof.counter("r3d.cluster_overflow", s.cluster_overflow);
    }
    if (!gfx.headless and font_ready) drawHud(gfx.layer("hud"));
    if (frames == 1) {
        setAntialiasing(opt_msaa, opt_fxaa);
        applyEffectFlags();
        applyAaOptions();
        applyFsr2Options();
        applySmaaOptions();
    }
    if (run_frames != 0 and frames >= run_frames) e.app.requestQuit(0);
    if (point_check) |*pc| if (pc.step(sim, frames, tick_count)) |code| e.app.requestQuit(code);
    if (aa_checker) |*ac| if (ac.step(frames, tick_count)) |code| e.app.requestQuit(code);
    if (env_checker) |*ec| if (ec.step(sim, frames, tick_count)) |code| e.app.requestQuit(code);
    if (material_checker) |*mc| if (mc.step(sim, frames, tick_count)) |code| e.app.requestQuit(code);
    if (roughness_checker) |*rc| if (rc.step(sim, frames, tick_count)) |code| e.app.requestQuit(code);
    if (sky_checker) |*kc| if (kc.step(sim, frames, tick_count)) |code| e.app.requestQuit(code);
    if (sky_shape_checker) |*kc| if (kc.step(sim, frames, tick_count)) |code| e.app.requestQuit(code);
    if (fogstart_checker) |*fc| if (fc.step(sim, frames, tick_count)) |code| e.app.requestQuit(code);
    if (fx_checker) |*fc| if (fc.step(sim, frames, tick_count)) |code| e.app.requestQuit(code);
    if (taa_checker) |*tc| if (tc.step(sim, frames, tick_count)) |code| e.app.requestQuit(code);
    if (taa_sharpen_checker) |*tc| if (tc.step(sim, frames, tick_count)) |code| e.app.requestQuit(code);
    if (taa_motion_checker) |*tc| if (tc.step(frames, tick_count)) |code| e.app.requestQuit(code);
    if (glow_checker) |*gc| if (gc.step(sim, frames, tick_count)) |code| e.app.requestQuit(code);
    if (dof_checker) |*dc| if (dc.step(sim, frames, tick_count)) |code| e.app.requestQuit(code);
    if (exposure_checker) |*xc| if (xc.step(sim, frames, tick_count)) |code| e.app.requestQuit(code);
    if (decal_checker) |*dc| if (dc.step(sim, frames, tick_count)) |code| e.app.requestQuit(code);
    if (fsr2_checker) |*fc| if (fc.step(sim, frames, tick_count)) |code| e.app.requestQuit(code);
    if (smaa_checker) |*sc| if (sc.step(frames, tick_count)) |code| e.app.requestQuit(code);
    if (smaa_ref_checker) |*sc| if (sc.step(frames, tick_count)) |code| e.app.requestQuit(code);
    if (quality_checker) |*qc| if (qc.step(frames, tick_count)) |code| e.app.requestQuit(code);
    if (volfog_checker) |*vc| if (vc.step(sim, frames, tick_count)) |code| e.app.requestQuit(code);
    if (ssr_checker) |*sc| if (sc.step(sim, frames, tick_count)) |code| e.app.requestQuit(code);
    if (ssil_checker) |*sc| if (sc.step(sim, frames, tick_count)) |code| e.app.requestQuit(code);
    if (ssao_checker) |*sc| if (sc.step(sim, frames, tick_count)) |code| e.app.requestQuit(code);
    if (sdfgi_checker) |*sc| if (sc.step(sim, frames, tick_count)) |code| e.app.requestQuit(code);
    if (streaming_checker) |*sc| if (sc.step(sim, frames, tick_count)) |code| e.app.requestQuit(code);
    if (streaming_demo and streaming_checker == null and frames % 120 == 0) {
        const st = r3d.streaming.stats;
        std.debug.print("hero3d: streaming: {d} models loaded ({d:.1} MB), {d} in flight, {d} loads, {d} unloads, {d} texture upgrades, main thread {d:.2} ms (longest {d:.2})\n", .{ st.loaded, @as(f64, @floatFromInt(st.resident_bytes)) / 1048576.0, st.in_flight, st.loads, st.unloads, st.upgrades, st.update_ms, st.update_ms_max });
    }
    if (particles_checker) |*pc| if (pc.step(sim, frames, tick_count)) |code| e.app.requestQuit(code);
    if (trails_checker) |*tc| if (tc.step(sim, frames, tick_count)) |code| e.app.requestQuit(code);
    if (shadow_checker) |*hc| if (hc.step(sim, frames, tick_count)) |code| e.app.requestQuit(code);
    if (debugdraw_checker) |*dc| if (dc.step(sim, frames, tick_count)) |code| e.app.requestQuit(code);
    if (distance_checker) |*dc| if (dc.step(sim, frames, tick_count)) |code| e.app.requestQuit(code);
    if (lod_checker) |*lc| if (lc.step(sim, frames, tick_count)) |code| e.app.requestQuit(code);
    if (skin256_checker) |*sc| if (sc.step(sim, frames, tick_count)) |code| e.app.requestQuit(code);
    if (influence8_checker) |*ic| if (ic.step(sim, frames, tick_count)) |code| e.app.requestQuit(code);
    if (morph_checker) |*mc| if (mc.step(sim, frames, tick_count)) |code| e.app.requestQuit(code);
    if (lod_demo and lod_checker == null and frames % 120 == 0) {
        const st = r3d.render.stats;
        std.debug.print("hero3d: lod: {d} triangles in the camera lists, {d} in the shadow lists, {d} draws\n", .{ st.triangles, st.shadow_triangles, st.draws });
    }
    if (occlusion_checker) |*oc| if (oc.step(sim, frames, tick_count)) |code| e.app.requestQuit(code);
    if (shot_path) |p| {
        // A shot waits for the simulation, not for a frame count: frames can outrun ticks at launch.
        if (shot_frame_at == 0 and tick_count >= shot_tick and frames > 2) {
            shot_frame_at = frames;
            gfx.requestScreenshot(p);
            const st = r3d.render.stats;
            std.debug.print("hero3d: view ({d:.2}, {d:.2}, {d:.2}) hero ({d:.2}, {d:.2}, {d:.2})\n", .{ view.pos.x, view.pos.y, view.pos.z, sim.heroPos().x, sim.heroPos().y, sim.heroPos().z });
            std.debug.print("hero3d: shot: {d} entities, {d} visible, {d} draws ({d} instances), {d} shadow draws, {d} lights ({d} point shadows, {d} faces), {s} binning, overflow {d}\n", .{ st.entities, st.visible, st.draws, st.instances, st.shadow_draws, st.lights, st.point_lights, st.point_faces, if (st.cluster_gpu) "gpu" else "cpu", st.cluster_overflow });
        }
        if (shot_frame_at != 0 and frames == shot_frame_at + 8) e.app.requestQuit(0);
    }
}

var shot_frame_at: u32 = 0;

/// Sets the samples of the `hdr` and `depth` targets and switches the `fxaa` pass, as the Render
/// Graph panel would. A null leaves that setting as the graph file has it.
fn setAntialiasing(samples: ?u8, fxaa: ?bool) void {
    const h = gfx.graphHost() orelse return;
    if (samples) |n| for (h.parsed.graph.targets, 0..) |t, i| {
        if (std.mem.eql(u8, t.name, "hdr") or std.mem.eql(u8, t.name, "depth")) {
            if (!h.setSamples(i, n)) std.debug.print("hero3d: --msaa={d}: {s}", .{ n, h.diag.message() });
        }
    };
    if (fxaa) |on| for (h.parsed.graph.passes, 0..) |p, i| {
        if (std.mem.eql(u8, p.name, "fxaa")) _ = h.setEnabled(i, on);
    };
}

fn setPass(h: anytype, name: []const u8, on: bool) void {
    for (h.parsed.graph.passes, 0..) |p, i| {
        if (std.mem.eql(u8, p.name, name)) _ = h.setEnabled(i, on);
    }
}

/// `--taa`, `--render-scale` and `--debug=velocity` on hero3d_aa.zon, as the Render Graph panel would set them.
fn applyAaOptions() void {
    if (!aa_graph) return;
    const h = gfx.graphHost() orelse return;
    setPass(h, "taa", opt_taa);
    if (opt_render_scale) |s| {
        if (!h.setRenderScale(s)) std.debug.print("hero3d: --render-scale={d}: out of range\n", .{s});
        setPass(h, "resample", true);
    }
    if (opt_velocity_view) setPass(h, "velocity_view", true);
}

/// `--fsr2-quality`, `--render-scale` and `--no-fsr2` on hero3d_fsr2.zon, as the Render Graph panel would set them.
fn applyFsr2Options() void {
    if (!fsr2_graph) return;
    const h = gfx.graphHost() orelse return;
    if (opt_render_scale) |s| {
        if (!h.setRenderScale(s)) std.debug.print("hero3d: --render-scale={d}: out of range\n", .{s});
    }
    if (opt_velocity_view) setPass(h, "velocity_view", true);
    for (h.parsed.graph.passes, 0..) |p, i| {
        if (!std.mem.eql(u8, p.name, "fsr2")) continue;
        if (opt_fsr2_quality) |q| _ = h.setConstant(i, "quality", &.{q});
        if (opt_no_fsr2) _ = h.setEnabled(i, false);
    }
}

/// `--smaa-preset`, `--smaa-threshold` and `--no-smaa` on hero3d_smaa.zon: the pass is on unless told otherwise.
fn applySmaaOptions() void {
    if (!smaa_graph) return;
    const h = gfx.graphHost() orelse return;
    for (h.parsed.graph.passes, 0..) |p, i| {
        if (!std.mem.eql(u8, p.name, "smaa")) continue;
        if (opt_smaa_preset) |v| _ = h.setConstant(i, "preset", &.{v});
        if (opt_smaa_threshold) |v| _ = h.setConstant(i, "edge_threshold", &.{v});
        _ = h.setEnabled(i, !opt_no_smaa);
    }
}

/// How the SMAA check changes the pass: the calls the Render Graph panel makes.
fn smaaSetter(on: bool, preset: f32, threshold: f32) void {
    const h = gfx.graphHost() orelse return;
    for (h.parsed.graph.passes, 0..) |p, i| {
        if (!std.mem.eql(u8, p.name, "smaa")) continue;
        _ = h.setConstant(i, "preset", &.{preset});
        _ = h.setConstant(i, "edge_threshold", &.{threshold});
        _ = h.setEnabled(i, on);
    }
}

/// `--no-ssao` and `--no-fog`: the passes of ambient occlusion off in the graph, fog off in the scene.
var opt_no_ssao = false;
var opt_no_fog = false;
/// `--volumetric`: hero3d_volumetric.zon, and the scene's Environment asks for volumetric fog.
var volumetric_graph = false;
var opt_no_volfog_temporal = false;
var opt_volfog_density: ?f32 = null;
/// `--ssr`: hero3d_ssr.zon, a pool, and the scene's Environment asks for screen space reflections.
var ssr_graph = false;
/// The pools and the view of `--ssr`, whether or not the graph has the stage.
var ssr_demo = false;
var opt_ssr_off = false;
var opt_ssr_half = false;
var opt_ssr_steps: ?u32 = null;
/// `--ssil`: hero3d_ssil.zon, two walls, and the scene's Environment asks for screen space indirect lighting.
var ssil_graph = false;
/// The walls and the view of `--ssil`, whether or not the graph has the stage.
var ssil_demo = false;
var opt_ssil_off = false;
var opt_ssil_half = false;
var opt_ssil_radius: ?f32 = null;
var opt_ssil_intensity: ?f32 = null;
/// `--glow`: hero3d_glow.zon, and the scene's Environment asks for glow.
var glow_graph = false;
var glow_checker: ?glow_check.Check = null;
var glow_demo = false;
/// `--exposure`: hero3d_exposure.zon, and the cameras ask for auto exposure.
var exposure_graph = false;
var exposure_checker: ?exposure_check.Check = null;
var exposure_demo = false;
var opt_exposure_off = false;
var opt_exposure_multiplier: ?f32 = null;
var opt_exposure_speed: ?f32 = null;
var opt_exposure_scale: ?f32 = null;
/// `--tonemap=<curve>` and `--tonemap-white=<f>`: the curve and the white point of the scene's Environment.
var opt_tonemap: ?r3d.environment.Tonemap = null;
var opt_tonemap_white: ?f32 = null;
var opt_glow_off = false;
var opt_glow_blend: ?r3d.environment.GlowBlend = null;
var opt_glow_intensity: ?f32 = null;
var opt_glow_levels: ?u32 = null;
/// `--dof`: hero3d_dof.zon, and the live cameras ask for depth of field.
var dof_graph = false;
var dof_checker: ?dof_check.Check = null;
var decal_checker: ?decal_check.Check = null;
/// `--decals` (and `--decals-n=<n>`): decals on the ground in front of the camera, from the default textures.
var decals_demo = false;
var opt_decals_n: u32 = 0;
var opt_decals_hero = false;
var dof_demo = false;
var opt_dof_off = false;
var opt_dof_near = false;
var opt_dof_shape: ?r3d.camera3d.BokehShape = null;
var opt_dof_quality: ?r3d.camera3d.BokehQuality = null;
var opt_dof_amount: ?f32 = null;
/// `--sdfgi`: hero3d_sdfgi.zon and the room of `checks/sdfgi.scene`, whose Environment asks for SDFGI.
var sdfgi_graph = false;
/// The room and the view of `--sdfgi`, whether or not the graph has the stage.
var sdfgi_demo = false;
var opt_sdfgi_off = false;
var opt_sdfgi_cascades: ?u32 = null;
var opt_sdfgi_bounce: ?f32 = null;
var opt_sdfgi_rays: ?u32 = null;
/// `--sdfgi-moving-light`: a point light that moves every frame. `--sdfgi-teleport`: the camera jumps 300 m into the closed box
/// of the check in frame 40, before a benchmark starts counting.
var opt_sdfgi_moving_light = false;
var opt_sdfgi_teleport = false;
var sdfgi_light: ?e.ecs.Entity = null;
var opt_sdfgi_warmup: ?u32 = null;
var opt_sdfgi_normal_bias: ?f32 = null;
var opt_sdfgi_debug: ?r3d.render.Debug = null;

fn applyEffectFlags() void {
    if (opt_no_ssao) if (gfx.graphHost()) |h| for (h.parsed.graph.passes, 0..) |p, i| {
        if (std.mem.eql(u8, p.name, "ssao_depth") or std.mem.eql(u8, p.name, "ssao") or std.mem.eql(u8, p.name, "ssao_blur")) _ = h.setEnabled(i, false);
    };
    if (volumetric_graph and volfog_checker == null) volumetricDemo();
    if (ssr_demo and ssr_checker == null) ssrDemo();
    if (ssil_demo and ssil_checker == null) ssilDemo();
    if (glow_demo) glowDemo();
    if (dof_demo) dofDemo();
    if (exposure_demo) exposureDemo();
    if (opt_tonemap != null or opt_tonemap_white != null) tonemapOptions();
    if (decals_demo and decal_checker == null) decalsDemo();
    if (sdfgi_demo and sdfgi_checker == null) sdfgiDemo();
    if (distance_field) |f| distance_check.spawnField(&sim.world, f);
    if (occlusion_wall > 0) occlusion_check.spawnWall(&sim.world, occlusion_wall);
    if (particles_graph and particles_checker == null and trails_checker == null) particlesAntialiasing();
    if (particles_demo and particles_checker == null) particlesDemo();
    if (trails_demo and trails_checker == null) trailsDemo();
    if (opt_particles_off or opt_trails_off) _ = gfx.setParticles(false) catch {};
    if (opt_no_fog) if (game.byName(&sim.world, "environment")) |ent| {
        if (sim.world.get(r3d.Environment, ent)) |env| env.fog = false;
    };
}

/// `--volumetric`: thin fog that hangs low, a low sun behind the arch facing the camera so beams show through
/// the arch and between the pillars, darker ambient light, and a fog volume around the shrine lit by its lights.
/// The scene file stays as it is.
fn volumetricDemo() void {
    if (game.byName(&sim.world, "environment")) |ent| {
        if (sim.world.get(r3d.Environment, ent)) |env| {
            env.volumetric_fog = true;
            env.volumetric_fog_density = opt_volfog_density orelse 0.03;
            env.volumetric_fog_anisotropy = 0.8;
            env.volumetric_fog_ambient_inject = 0;
            env.volumetric_fog_length = 40;
            env.fog_height_falloff = 0.1;
            env.ambient_energy = 0.2;
            env.volumetric_fog_sky_affect = 0.25;
            if (opt_no_volfog_temporal) env.volumetric_fog_temporal_reprojection = false;
        }
    }
    if (game.byName(&sim.world, "sun")) |ent| {
        if (sim.world.get(tr.Transform3D, ent)) |t| t.rot = Quat.axisAngle(Vec3.up, 0.18).mul(Quat.axisAngle(Vec3.right, std.math.degreesToRadians(205)));
    }
    for ([_][]const u8{ "shrine glow", "arch lantern" }) |name| if (game.byName(&sim.world, name)) |ent| {
        if (sim.world.get(r3d.PointLight, ent)) |l| l.volumetric_fog_energy = 0.3;
    };
    for ([_][]const u8{ "shrine spot a", "shrine spot b" }) |name| if (game.byName(&sim.world, name)) |ent| {
        if (sim.world.get(r3d.SpotLight, ent)) |l| l.volumetric_fog_energy = 0.3;
    };
    const shrine = game.byName(&sim.world, "shrine") orelse return;
    const at = (tr.world3(&sim.world, shrine) orelse return).pos;
    _ = sim.world.spawn(.{
        tr.Transform3D{ .pos = at.add(Vec3.v(0, 1.6, 0)) },
        r3d.FogVolume{ .shape = .ellipsoid, .size = Vec3.v(5, 3.5, 5), .density = 0.12, .albedo = m.Color.fromLinear(1, 0.8, 0.55), .edge_fade = 0.7 },
    });
}

/// `--ssr`: two pools between the camera and the arch, one polished and one satin, so the arch, the pillars and
/// the hero show in them, sharp in the first and blurred in the second. The scene file stays as it is.
fn ssrDemo() void {
    if (game.byName(&sim.world, "environment")) |ent| {
        if (sim.world.get(r3d.Environment, ent)) |env| {
            env.ssr = !opt_ssr_off;
            env.ssr_half_resolution = opt_ssr_half;
            if (opt_ssr_steps) |n| env.ssr_max_steps = n;
        }
    }
    _ = sim.world.spawn(.{
        tr.Transform3D{ .pos = Vec3.v(-3.3, 0.015, -4.4), .scale = Vec3.v(6.5, 0.03, 7.6) },
        r3d.MeshRenderer{ .mesh = "builtin:cube", .material = "materials/pool.material", .cast_shadows = false },
    });
    _ = sim.world.spawn(.{
        tr.Transform3D{ .pos = Vec3.v(3.3, 0.015, -4.4), .scale = Vec3.v(6.5, 0.03, 7.6) },
        r3d.MeshRenderer{ .mesh = "builtin:cube", .material = "materials/pool_satin.material", .cast_shadows = false },
    });
}

/// `--dof`: the cameras blur what is more than 8 m away, from 8 to 20 m, a little more than the default amount (`--dof-off`
/// leaves the blur off, `--dof-near` blurs what is within 1.2 m of the camera too).
fn dofDemo() void {
    for ([_][]const u8{ "orbit camera", "first person camera" }) |name| {
        const ent = game.byName(&sim.world, name) orelse continue;
        const cam = sim.world.get(r3d.Camera3D, ent) orelse continue;
        if (opt_dof_off) continue;
        cam.dof = .{
            .far = true,
            .far_distance = 8,
            .far_transition = 12,
            .near = opt_dof_near,
            .near_distance = 1.2,
            .near_transition = 1,
            .amount = opt_dof_amount orelse 0.12,
        };
        if (opt_dof_shape) |s| cam.dof.shape = s;
        if (opt_dof_quality) |q| cam.dof.quality = q;
    }
}

fn tonemapOptions() void {
    if (game.byName(&sim.world, "environment")) |ent| {
        if (sim.world.get(r3d.Environment, ent)) |env| {
            if (opt_tonemap) |c| env.tonemap = c;
            if (opt_tonemap_white) |w| env.tonemap_white = w;
        }
    }
}

/// `--exposure`: both cameras follow the brightness of the image (`--exposure-off` leaves them as they are).
fn exposureDemo() void {
    for ([_][]const u8{ "orbit camera", "first person camera" }) |name| {
        const ent = game.byName(&sim.world, name) orelse continue;
        const cam = sim.world.get(r3d.Camera3D, ent) orelse continue;
        cam.exposure.auto = !opt_exposure_off;
        if (opt_exposure_multiplier) |k| cam.exposure.multiplier = k;
        if (opt_exposure_speed) |k| cam.exposure.speed = k;
        if (opt_exposure_scale) |k| cam.exposure.scale = k;
    }
}

/// `--decals`: a target of paint on the ground left of the hero with a normal map and a glossy ORM texture, a glowing
/// ring on the right, and a decal on the arch's wall. `--decals-n=<n>` adds `n` small decals on a grid over the ground in
/// view (for benchmarks), each with its own turn.
fn decalsDemo() void {
    const D = r3d.Decal;
    const rot = struct {
        fn yaw(a: f32) Quat {
            return Quat.axisAngle(Vec3.up, a);
        }
    }.yaw;
    if (opt_decals_hero) {
        _ = sim.world.spawn(.{
            tr.Transform3D{ .pos = Vec3.v(-2.2, 0.1, 1.2), .rot = rot(0.4) },
            D{ .size = Vec3.v(2.6, 1, 2.6), .texture_albedo = "decals/target.png", .texture_normal = "decals/target_n.png", .texture_orm = "decals/target_orm.png" },
        });
        _ = sim.world.spawn(.{
            tr.Transform3D{ .pos = Vec3.v(2.4, 0.1, 0.4), .rot = rot(-0.3) },
            D{ .size = Vec3.v(2.2, 1, 2.2), .texture_emission = "decals/target_glow.png", .texture_albedo = "decals/target.png", .albedo_mix = 0.25, .emission_energy = 2.5 },
        });
    }
    var i: u32 = 0;
    const n = opt_decals_n;
    const cols: u32 = @max(1, @as(u32, @intFromFloat(@ceil(@sqrt(@as(f32, @floatFromInt(@max(n, 1))) * 1.6)))));
    while (i < n) : (i += 1) {
        const r: u32 = i / cols;
        const c: u32 = i % cols;
        const rows: u32 = (n + cols - 1) / cols;
        const fx = (@as(f32, @floatFromInt(c)) + 0.5) / @as(f32, @floatFromInt(cols)) - 0.5;
        const fz = (@as(f32, @floatFromInt(r)) + 0.5) / @as(f32, @floatFromInt(rows)) - 0.5;
        _ = sim.world.spawn(.{
            tr.Transform3D{ .pos = Vec3.v(fx * 16, 0.05, 1.5 + fz * 8), .rot = rot(@as(f32, @floatFromInt(i)) * 0.7) },
            D{ .size = Vec3.v(1.6, 1, 1.6), .texture_albedo = "decals/target.png", .texture_normal = "decals/target_n.png", .texture_orm = "decals/target_orm.png" },
        });
    }
}

/// `--glow`: the scene's Environment turns glow on with the defaults of the Environment (`--glow-off` leaves it off).
fn glowDemo() void {
    if (game.byName(&sim.world, "environment")) |ent| {
        if (sim.world.get(r3d.Environment, ent)) |env| {
            env.glow = !opt_glow_off;
            if (opt_glow_blend) |b| env.glow_blend_mode = b;
            if (opt_glow_intensity) |k| env.glow_intensity = k;
            if (opt_glow_levels) |n| {
                const w = [_]*f32{ &env.glow_level_1, &env.glow_level_2, &env.glow_level_3, &env.glow_level_4, &env.glow_level_5, &env.glow_level_6, &env.glow_level_7 };
                for (w, 0..) |p, i| p.* = if (i < n) 0.5 else 0;
            }
            // Dusk: the lamps, the crystals and the sun's reflections are what is above the threshold.
            env.energy = 0.3;
            env.ambient_energy = 0.3;
            env.reflection_energy = 0.5;
        }
    }
    if (game.byName(&sim.world, "sun")) |ent| {
        if (sim.world.get(r3d.DirectionalLight, ent)) |l| l.intensity = 1.2;
    }
    // A few small lamps in front of the arch.
    const lamps = [_]struct { pos: Vec3, size: f32, cool: bool }{
        .{ .pos = Vec3.v(-2.6, 1.3, -3.2), .size = 0.22, .cool = false },
        .{ .pos = Vec3.v(2.4, 2.2, -4.0), .size = 0.3, .cool = true },
        .{ .pos = Vec3.v(0.6, 0.9, -1.0), .size = 0.12, .cool = false },
        .{ .pos = Vec3.v(-0.9, 2.6, -5.5), .size = 0.4, .cool = true },
        .{ .pos = Vec3.v(4.6, 0.6, -0.5), .size = 0.1, .cool = false },
    };
    for (lamps) |l| _ = sim.world.spawn(.{
        tr.Transform3D{ .pos = l.pos, .scale = Vec3.v(l.size, l.size, l.size) },
        r3d.MeshRenderer{ .mesh = "builtin:cube", .material = if (l.cool) "materials/glow_lamp_cool.material" else "materials/glow_lamp_warm.material", .cast_shadows = false },
    });
}

/// `--ssil`: a red wall behind the hero in full sun, a pale floor in front of it and a pale wall at its left end in the
/// shade, so the floor and the shaded wall take the red light the wall bounces. The scene file stays as it is.
fn ssilDemo() void {
    if (game.byName(&sim.world, "environment")) |ent| {
        if (sim.world.get(r3d.Environment, ent)) |env| {
            env.ssil = !opt_ssil_off;
            env.ssil_half_resolution = opt_ssil_half;
            if (opt_ssil_radius) |r| env.ssil_radius = r;
            if (opt_ssil_intensity) |k| env.ssil_intensity = k;
        }
    }
    const white = "materials/ssil_white.material";
    _ = sim.world.spawn(.{
        tr.Transform3D{ .pos = Vec3.v(-2.5, 0, -5.6), .scale = Vec3.v(7, 3, 0.3) },
        r3d.MeshRenderer{ .mesh = "builtin:cube", .material = "materials/ssil_red.material" },
    });
    _ = sim.world.spawn(.{
        tr.Transform3D{ .pos = Vec3.v(-5.85, 0, -3.4), .scale = Vec3.v(0.3, 3, 4.6) },
        r3d.MeshRenderer{ .mesh = "builtin:cube", .material = white },
    });
    _ = sim.world.spawn(.{
        tr.Transform3D{ .pos = Vec3.v(-2.5, 0, -3.3), .scale = Vec3.v(7, 0.03, 4.4) },
        r3d.MeshRenderer{ .mesh = "builtin:cube", .material = white, .cast_shadows = false },
    });
}

/// `--trails`: a glowing orb that wanders around the shrine, a blade that swings through the air at the speed of a sword, a
/// burst of sparks with trails, all at dusk so the added light shows. `--trails-off` switches the stage off and
/// `--trails-no-stage` runs the same on hero3d.zon.
fn trailsDemo() void {
    if (game.byName(&sim.world, "environment")) |ent| {
        if (sim.world.get(r3d.Environment, ent)) |env| {
            env.energy = 0.12;
            env.ambient_energy = 0.8;
        }
    }
    if (game.byName(&sim.world, "sun")) |ent| {
        if (sim.world.get(r3d.DirectionalLight, ent)) |l| l.intensity *= 0.12;
    }
    const shrine = game.byName(&sim.world, "shrine") orelse return;
    trails_center = (tr.world3(&sim.world, shrine) orelse return).pos.add(Vec3.v(0, 1.4, 0));
    const gold = [4]m.Color{
        m.Color.fromLinear(1.0, 0.85, 0.4).withAlpha(1),
        m.Color.fromLinear(1.0, 0.55, 0.12).withAlpha(0.8),
        m.Color.fromLinear(0.9, 0.25, 0.05).withAlpha(0.4),
        m.Color.fromLinear(0.5, 0.08, 0.02).withAlpha(0),
    };
    const cyan = [4]m.Color{
        m.Color.fromLinear(0.6, 1.0, 1.0).withAlpha(1),
        m.Color.fromLinear(0.2, 0.7, 1.0).withAlpha(0.7),
        m.Color.fromLinear(0.05, 0.3, 1.0).withAlpha(0.35),
        m.Color.fromLinear(0.02, 0.1, 0.6).withAlpha(0),
    };
    trails_orbs[0] = sim.world.spawn(.{
        tr.Transform3D{ .pos = trails_center },
        r3d.Trail3D{ .lifetime = 1.6, .look = .{ .width = 0.22, .color_ramp = cyan, .blend = .additive, .energy = 5 } },
    });
    trails_orbs[1] = sim.world.spawn(.{
        tr.Transform3D{ .pos = trails_center },
        r3d.Trail3D{ .lifetime = 0.35, .look = .{ .width = 0.5, .width_curve = .{ 0.4, 1, 0.8, 0 }, .color_ramp = gold, .blend = .additive, .energy = 6 } },
    });
    _ = sim.world.spawn(.{
        tr.Transform3D{ .pos = trails_center.add(Vec3.v(0, 0.2, 0)) },
        r3d.GpuParticles3D{
            .amount = opt_trails_amount,
            .lifetime = 2.2,
            .lifetime_randomness = 0.3,
            .blend = .additive,
            .size = .{ .x = 0.04, .y = 0.04 },
            .energy = 6,
            .trail_enabled = true,
            .trail_lifetime = 0.45,
            .trail_points = 16,
            .trail = .{ .width = 0.05, .color_ramp = gold, .blend = .additive, .energy = 3 },
            .process = .{
                .direction = Vec3.v(0, 1, 0),
                .spread = 60,
                .initial_velocity_min = 1.2,
                .initial_velocity_max = 3.2,
                .gravity = Vec3.v(0, -2.5, 0),
                .color_ramp = gold,
            },
        },
    });
}

/// Moves the orb (a slow figure of eight around the shrine) and the blade (a pendulum through a half circle).
fn trailsDemoStep() void {
    const t = @as(f32, @floatFromInt(tick_count)) / 60.0;
    if (trails_orbs[0].isNull()) return;
    if (sim.world.get(tr.Transform3D, trails_orbs[0])) |x| {
        x.pos = trails_center.add(Vec3.v(2.6 * @sin(t * 0.9), 0.4 * @sin(t * 1.7), 1.8 * @sin(t * 1.8)));
    }
    if (sim.world.get(tr.Transform3D, trails_orbs[1])) |x| {
        const a = 1.25 * @sin(t * 3.4);
        x.pos = trails_center.add(Vec3.v(2.2 * @sin(a), 2.2 * (1 - @cos(a)) - 1.0, 0.8));
    }
}

/// `--particles --taa` and `--particles --fsr2`: the particles graph gets the passes of the mode with `addToGraph`, then the setting.
fn particlesAntialiasing() void {
    if (opt_fsr2) {
        gfx.addToGraph(.fsr2) catch |err| return std.debug.print("hero3d: --fsr2 with particles: {s}\n", .{@errorName(err)});
        gfx.setUpscaler(.{ .fsr2 = if (opt_fsr2_quality) |q| (if (q <= 1) .quality else if (q <= 2) .balanced else if (q <= 3) .performance else .ultra_performance) else .quality }) catch {};
    } else if (opt_taa) {
        gfx.addToGraph(.taa) catch |err| return std.debug.print("hero3d: --taa with particles: {s}\n", .{@errorName(err)});
        gfx.setAntialiasing(.taa) catch {};
    }
}

/// `--particles`: a bed of embers that rise from the shrine with the wind in them, a column of smoke above it, and a
/// fountain of sparks near the arch. The scene file stays as it is.
fn particlesDemo() void {
    // Dusk: embers and sparks are added light, which a bright day washes out.
    if (game.byName(&sim.world, "environment")) |ent| {
        if (sim.world.get(r3d.Environment, ent)) |env| {
            env.energy = 0.12;
            env.ambient_energy = 0.8;
        }
    }
    if (game.byName(&sim.world, "sun")) |ent| {
        if (sim.world.get(r3d.DirectionalLight, ent)) |l| l.intensity *= 0.12;
    }
    const shrine = game.byName(&sim.world, "shrine") orelse return;
    const at = (tr.world3(&sim.world, shrine) orelse return).pos;
    const ember_ramp = [4]m.Color{
        m.Color.fromLinear(0.6, 0.15, 0.02).withAlpha(0),
        m.Color.fromLinear(1.0, 0.45, 0.08).withAlpha(0.9),
        m.Color.fromLinear(0.9, 0.18, 0.03).withAlpha(0.6),
        m.Color.fromLinear(0.3, 0.04, 0.01).withAlpha(0),
    };
    _ = sim.world.spawn(.{
        tr.Transform3D{ .pos = at.add(Vec3.v(0, 1.4, 0)) },
        r3d.GpuParticles3D{
            .amount = opt_particles_amount,
            .lifetime = 5,
            .lifetime_randomness = 0.4,
            .blend = .additive,
            .size = .{ .x = 0.05, .y = 0.05 },
            .energy = 4,
            .edge_softness = 0.9,
            .process = .{
                .emission_shape = .sphere,
                .emission_extents = Vec3.v(0.5, 0.5, 0.5),
                .direction = Vec3.v(0, 1, 0),
                .spread = 40,
                .initial_velocity_min = 0.3,
                .initial_velocity_max = 1.2,
                .gravity = Vec3.v(0, 0.35, 0),
                .damping_min = 0.1,
                .damping_max = 0.3,
                .turbulence_strength = 1.6,
                .turbulence_scale = 0.8,
                .scale_min = 0.4,
                .scale_max = 1.6,
                .color_ramp = ember_ramp,
            },
        },
    });
    // Smoke: dark and dull, alpha blended, big and slow, thin at both ends of its life, growing as it rises.
    const smoke_ramp = [4]m.Color{
        m.Color.fromLinear(0.07, 0.07, 0.075).withAlpha(0),
        m.Color.fromLinear(0.06, 0.06, 0.065).withAlpha(0.55),
        m.Color.fromLinear(0.05, 0.05, 0.055).withAlpha(0.4),
        m.Color.fromLinear(0.04, 0.04, 0.045).withAlpha(0),
    };
    _ = sim.world.spawn(.{
        tr.Transform3D{ .pos = at.add(Vec3.v(0.2, 1.7, 0)) },
        r3d.GpuParticles3D{
            .amount = 36,
            .lifetime = 11,
            .lifetime_randomness = 0.3,
            .size = .{ .x = 2.6, .y = 2.6 },
            .edge_softness = 1,
            .softness = 0.6,
            .process = .{
                .emission_shape = .sphere,
                .emission_extents = Vec3.v(0.35, 0.2, 0.35),
                .direction = Vec3.v(0, 1, 0),
                .spread = 18,
                .initial_velocity_min = 0.15,
                .initial_velocity_max = 0.35,
                .gravity = Vec3.v(0.04, 0.02, 0),
                .damping_min = 0.02,
                .damping_max = 0.05,
                .turbulence_strength = 0.25,
                .turbulence_scale = 0.25,
                .turbulence_speed = 0.08,
                .angle_min = 0,
                .angle_max = 360,
                .angular_velocity_min = -5,
                .angular_velocity_max = 5,
                .scale_min = 0.7,
                .scale_max = 1.2,
                .scale_curve = .{ 0.5, 1.0, 1.6, 2.3 },
                .color_ramp = smoke_ramp,
            },
        },
    });
    const spark_ramp = [4]m.Color{
        m.Color.fromLinear(1, 0.8, 0.4).withAlpha(0),
        m.Color.fromLinear(1, 0.7, 0.25).withAlpha(1),
        m.Color.fromLinear(1, 0.5, 0.1).withAlpha(0.8),
        m.Color.fromLinear(0.8, 0.2, 0.05).withAlpha(0),
    };
    _ = sim.world.spawn(.{
        tr.Transform3D{ .pos = Vec3.v(-2.2, 0.1, -4.2) },
        r3d.GpuParticles3D{
            .amount = 300,
            .lifetime = 1.6,
            .blend = .additive,
            .billboard = .stretched,
            .size = .{ .x = 0.02, .y = 0.025 },
            .stretch = 0.06,
            .energy = 6,
            .process = .{
                .direction = Vec3.v(0, 1, 0),
                .spread = 18,
                .initial_velocity_min = 3,
                .initial_velocity_max = 5.5,
                .collision_mode = .rigid,
                .collision_bounce = 0.4,
                .color_ramp = spark_ramp,
            },
        },
    });
    _ = sim.world.spawn(.{
        tr.Transform3D{},
        r3d.ParticleCollider{ .shape = .plane },
    });
}

/// `--sdfgi`: the scene's Environment is as the room file has it, with the command line's changes.
fn sdfgiDemo() void {
    if (game.byName(&sim.world, "environment")) |ent| {
        if (sim.world.get(r3d.Environment, ent)) |env| {
            env.sdfgi = !opt_sdfgi_off;
            if (opt_sdfgi_cascades) |n| env.sdfgi_cascades = n;
            if (opt_sdfgi_bounce) |b| env.sdfgi_bounce_feedback = b;
            if (opt_sdfgi_rays) |n| env.sdfgi_probe_ray_count = n;
            if (opt_sdfgi_warmup) |n| env.sdfgi_warmup_sweeps = n;
            if (opt_sdfgi_normal_bias) |b| env.sdfgi_normal_bias = b;
        }
    }
    if (opt_sdfgi_debug) |d| r3d.env.debug = d;
    if (opt_sdfgi_moving_light) sdfgi_light = sim.world.spawn(.{
        tr.Transform3D{ .pos = Vec3.v(3, 1.2, -3) },
        r3d.PointLight{ .intensity = 40, .range = 6, .cast_shadows = false },
    });
}

/// The per-frame motion of `--sdfgi-moving-light` and `--sdfgi-teleport`.
fn sdfgiBenchStep() void {
    if (sdfgi_light) |ent| {
        const t = @as(f32, @floatFromInt(frames)) * 0.05;
        sim.world.get(tr.Transform3D, ent).?.pos = Vec3.v(3.0 * @cos(t), 1.2, -3.0 + 2.0 * @sin(t));
    }
    if (opt_sdfgi_teleport and frames == 40) {
        const orbit = sim.world.get(c3.ThirdPersonOrbit, sim.orbit_cam).?;
        orbit.damping = .{ .exp_per_second = 1.0e6 };
        orbit.yaw = 0;
        orbit.pitch = 0;
        orbit.distance = 3.6;
        sim.world.get(c3.Camera3D, sim.orbit_cam).?.fov_deg = 50;
        if (game.byName(&sim.world, "focus")) |ent| sim.world.get(tr.Transform3D, ent).?.pos = Vec3.v(300.07, 0.43, 298.11);
    }
}

fn aaSetter(msaa: u8, fxaa: bool) void {
    setAntialiasing(msaa, fxaa);
}

/// Headless checks of the whole path: scene, colliders, animation, extraction, the first frame. Exits non-zero on a failure.
fn selfCheck() void {
    const hero_anim = sim.world.get(r3d.Animator, sim.hero).?;
    const mr = sim.world.get(r3d.MeshRenderer, sim.hero).?;
    if (tick_count == 90) {
        if (mr.rt.asset == r3d.assets.invalid) fail("the hero's model was not loaded", .{});
        const a = r3d.assets.get(mr.rt.asset);
        if (a.model.meshes.len != 3 or a.model.skin == null or a.model.skin.?.joints.len != 45) fail("hero.glb is not what the art folder promises", .{});
        if (!std.mem.eql(u8, hero_anim.currentName(&a.model), "Idle-loop")) fail("the hero is not idling: '{s}'", .{hero_anim.currentName(&a.model)});
        const hero_rows = r3d.anim.palettes.current(hero_anim);
        const palette_moved = hero_rows != null and !std.mem.eql(u8, std.mem.asBytes(&hero_rows.?[3]), std.mem.asBytes(&r3d.anim.identity_rows));
        if (!palette_moved) fail("the hero's pose never left the bind pose", .{});
        // The hero stands on the ground it was given, and props have bodies.
        if (!sim.world.get(e.physics3d.CharacterState3D, sim.hero).?.on_floor) fail("the hero is not on the floor", .{});
        var bodies: u32 = 0;
        var bit = sim.world.query(.{e.physics3d.Body3D}).chunks();
        while (bit.next()) |ch| bodies += @intCast(ch.entities().len);
        if (bodies < 20) fail("only {d} physics bodies", .{bodies});
        // Moving: run forward.
        sim.controls().move = Vec3.v(0, 0, -1);
    }
    if (tick_count == 120) {
        const a = r3d.assets.get(mr.rt.asset);
        if (!std.mem.eql(u8, hero_anim.currentName(&a.model), "Run-loop")) fail("running did not switch the clip: '{s}'", .{hero_anim.currentName(&a.model)});
        const view = c3.current(&sim.world);
        r3d.beginFrame(&sim.world, view, 1);
        const s = r3d.render.stats;
        if (s.visible < 10) fail("only {d} entities visible", .{s.visible});
        if (s.lights < 15) fail("only {d} lights in view", .{s.lights});
        var shadowed_points: u32 = 0;
        var pit = sim.world.query(.{r3d.PointLight}).chunks();
        while (pit.next()) |ch| for (ch.slice(r3d.PointLight)) |pl| {
            if (pl.cast_shadows) shadowed_points += 1;
        };
        if (shadowed_points < 1) fail("no point light casts shadows", .{});
        if (r3d.render.frame.n_point_shadows > r3d.lights.max_point_shadows) fail("{d} point shadow slots", .{r3d.render.frame.n_point_shadows});
        const sun = r3d.render.frame.sun orelse return fail("no sun", .{});
        if (sun.cascades != 4) fail("the sun has {d} cascades", .{sun.cascades});
        // The first frame, built before any tick (`first_frame_stats`), drew the same entities as a frame
        // in steady state: everything the scene holds, with the camera where the rig puts it.
        const f = first_frame_stats orelse return fail("no first frame", .{});
        if (f.entities != s.entities) fail("the first frame had {d} entities, a steady one {d}", .{ f.entities, s.entities });
        const lo = s.visible -| s.visible / 5;
        if (f.visible < lo or f.visible > s.visible + s.visible / 5) fail("the first frame showed {d} entities, a steady one {d}", .{ f.visible, s.visible });
        checkArt();
        checkHerolessTab();
        checkSaveReload();
        if (!self_failed) std.debug.print("hero3d: selftest ok ({d} entities, {d} visible, {d} lights, first frame {d} visible)\n", .{ s.entities, s.visible, s.lights, f.visible });
        e.app.requestQuit(if (self_failed) 1 else 0);
    }
}

/// The editor rebuilds the world from the open tab: one without the hero and the cameras (a prefab) must
/// draw, and the HUD must leave the hero alone.
/// The wolf and the props are what the art folder promises: counts, clips, three embedded textures and a normal map.
fn checkArt() void {
    const gpa = e.fileio.alloc;
    const Model = r3d.model.Model;
    var wolf = Model.load(gpa, "wolf.glb") catch return fail("wolf.glb does not load", .{});
    defer wolf.deinit();
    if (wolf.meshes.len != 1 or wolf.skin == null or wolf.skin.?.joints.len != 36 or wolf.images.len != 3) fail("wolf.glb is not what the art folder promises", .{});
    for ([_][]const u8{ "Idle-loop", "Run-loop", "Leap", "Bite", "Emerge" }) |clip| {
        if (wolf.clipIndex(clip) == null) fail("wolf.glb has no clip {s}", .{clip});
    }
    for ([_][]const u8{ "arch", "boulder_moss", "crystal_cluster", "lantern_shrine", "pillar_broken", "root_tree", "training_dummy" }) |prop| {
        var nb: [64]u8 = undefined;
        const name = std.fmt.bufPrint(&nb, "props/{s}.glb", .{prop}) catch unreachable;
        var md = Model.load(gpa, name) catch return fail("{s} does not load", .{name});
        defer md.deinit();
        const mt = md.materials[md.meshes[0].primitives[0].material];
        const none = r3d.model.none;
        if (md.images.len != 3 or mt.base_color_image == none or mt.orm_image == none or mt.normal_image == none) fail("{s} lacks its three textures", .{name});
        if (md.bounds.isEmpty()) fail("{s} has no bounds", .{name});
    }
}

fn checkSaveReload() void {
    const p3 = e.physics3d;
    const alloc = e.fileio.alloc;
    if (p3.unbuiltShapes(&sim.world) != 0) return fail("{d} bodies of the loaded world have no shape", .{p3.unbuiltShapes(&sim.world)});
    var out: std.Io.Writer.Allocating = .init(alloc);
    defer out.deinit();
    var diag: e.scene.Diag = .{};
    e.scene.save(&sim.world, &sim.prefabs, &out.writer, .{ .diag = &diag }) catch |err| return fail("the world does not save: {s}", .{@errorName(err)});
    const saved = e.scene.loader_dupeZ(alloc, out.written()) catch return fail("out of memory", .{});
    defer alloc.free(saved);
    const again = game.Sim.create(alloc, .{ .workers = sim_workers, .scene_text = saved }) catch |err| return fail("the saved scene does not load: {s}", .{@errorName(err)});
    defer again.destroy(alloc);
    for (0..3) |_| again.tick(1.0 / 60.0);
    const unbuilt = p3.unbuiltShapes(&again.world);
    if (unbuilt != 0) fail("{d} bodies of the reloaded world have no shape", .{unbuilt});
    var bodies: u32 = 0;
    var bit = again.world.query(.{p3.Body3D}).chunks();
    while (bit.next()) |ch| bodies += @intCast(ch.entities().len);
    if (bodies < 20) fail("only {d} physics bodies after a save and reload", .{bodies});
}

fn checkHerolessTab() void {
    const tab_text: [:0]const u8 = ".{\n    .version = 1,\n    .entities = .{\n        .{ .id = 1, .prefab = \"prefabs/crystal.scene\" },\n    },\n}\n";
    const keep = sim;
    sim = game.Sim.create(e.fileio.alloc, .{ .workers = sim_workers, .scene_text = tab_text, .editor = true }) catch |err| return fail("the hero-less tab does not load: {s}", .{@errorName(err)});
    defer {
        sim.destroy(e.fileio.alloc);
        sim = keep;
    }
    if (sim.playable()) return fail("a tab without the hero is playable", .{});
    var ctx: u8 = 0;
    for (0..3) |_| render(&ctx, 1, 0);
    drawHud(undefined);
    if (r3d.render.stats.entities == 0) fail("the hero-less tab drew nothing", .{});
}

fn argValue(args: []const [:0]const u8, name: []const u8) ?[:0]const u8 {
    for (args[1..]) |a| {
        if (a.len > name.len + 3 and std.mem.startsWith(u8, a, "--") and std.mem.startsWith(u8, a[2..], name) and a[2 + name.len] == '=') return a[3 + name.len ..];
    }
    return null;
}

fn argInt(args: []const [:0]const u8, name: []const u8, default: u32) u32 {
    const v = argValue(args, name) orelse return default;
    return std.fmt.parseInt(u32, v, 10) catch default;
}

fn argFloat(args: []const [:0]const u8, name: []const u8) ?f32 {
    const v = argValue(args, name) orelse return null;
    return std.fmt.parseFloat(f32, v) catch null;
}

fn hasFlag(args: []const [:0]const u8, name: []const u8) bool {
    for (args[1..]) |a| if (a.len == name.len + 2 and std.mem.startsWith(u8, a, "--") and std.mem.eql(u8, a[2..], name)) return true;
    return false;
}

/// HERO3D_ART, where the platform has an environment to read.
fn artFromEnv() ?[]const u8 {
    if (@import("builtin").os.tag == .windows) return null;
    const p = std.c.getenv("HERO3D_ART") orelse return null;
    return std.mem.span(p);
}

/// `--autopilot-check`: the same seed twice, then with every worker count, must give one trace.
fn autopilotCheck(args: []const [:0]const u8) u8 {
    const seed: u64 = argInt(args, "seed", 1);
    const ticks = argInt(args, "ticks", 1500);
    gfx.headless = true;
    const gpa = e.fileio.alloc;
    const runs = [_]?u32{ 0, 0, null };
    var first: ?autopilot.Result = null;
    defer if (first) |f| gpa.free(f.trace);
    var ok = true;
    for (runs, 0..) |workers, i| {
        var tick_log: std.Io.Writer.Allocating = .init(gpa);
        defer tick_log.deinit();
        const want_log = i == 0 and argValue(args, "tick-hash") != null;
        const r = autopilot.run(gpa, seed, ticks, workers, null, if (want_log) &tick_log.writer else null) catch |err| {
            std.debug.print("hero3d: autopilot failed: {s}\n", .{@errorName(err)});
            return 1;
        };
        defer if (i != 0) gpa.free(r.trace);
        if (want_log) {
            var pbuf: [512]u8 = undefined;
            const zp = std.fmt.bufPrintSentinel(&pbuf, "{s}", .{argValue(args, "tick-hash").?}, 0) catch return 1;
            if (!e.fileio.writeFile(zp, tick_log.written())) {
                std.debug.print("hero3d: cannot write {s}\n", .{zp});
                return 1;
            }
        }
        if (i == 0) {
            std.debug.print("{s}", .{r.trace});
            std.debug.print("hero3d: autopilot ticks={d} seed={d} crystals={d} deaths={d} hash=0x{x:0>16} state=0x{x:0>16}\n", .{ ticks, seed, r.crystals, r.deaths, r.hash, r.state });
            first = r;
            continue;
        }
        const label = if (workers) |w| if (w == 0) "again with 0 workers" else "with workers" else "with all workers";
        if (r.hash != first.?.hash or r.state != first.?.state or !std.mem.eql(u8, r.trace, first.?.trace)) {
            std.debug.print("hero3d: FAIL {s} gave hash 0x{x:0>16}, the first run 0x{x:0>16}\n", .{ label, r.hash, first.?.hash });
            ok = false;
        } else std.debug.print("hero3d: {s}: same trace\n", .{label});
    }
    // Pinned values (`--expect-hash=0x..`, `--expect-state=0x..`): the same on every machine and build mode.
    for ([_]struct { flag: []const u8, got: u64 }{ .{ .flag = "expect-hash", .got = first.?.hash }, .{ .flag = "expect-state", .got = first.?.state } }) |pin| {
        const v = argValue(args, pin.flag) orelse continue;
        const want = std.fmt.parseInt(u64, std.mem.trimStart(u8, v, "0x"), 16) catch {
            std.debug.print("hero3d: bad --{s}={s}\n", .{ pin.flag, v });
            return 2;
        };
        if (want != pin.got) {
            std.debug.print("hero3d: FAIL {s}: this machine gave 0x{x:0>16}, expected 0x{x:0>16}\n", .{ pin.flag, pin.got, want });
            ok = false;
        } else std.debug.print("hero3d: {s} matches\n", .{pin.flag});
    }
    if (first.?.crystals < 3) {
        std.debug.print("hero3d: FAIL the autopilot collected only {d} crystals\n", .{first.?.crystals});
        ok = false;
    }
    return if (ok) 0 else 1;
}

pub fn main(init_: std.process.Init) !void {
    const args = try init_.minimal.args.toSlice(init_.arena.allocator());
    const headless = hasFlag(args, "headless");
    gfx.headless = headless;
    selftest = hasFlag(args, "selftest");
    if (argValue(args, "scene-fmt")) |path| {
        game.format(e.fileio.alloc, path) catch |err| {
            std.debug.print("hero3d: cannot format {s}: {s}\n", .{ path, @errorName(err) });
            std.process.exit(1);
        };
        std.process.exit(0);
    }
    if (hasFlag(args, "editor-ids")) std.process.exit(@import("ids_check.zig").run());
    if (hasFlag(args, "scene-check")) {
        const bad = game.check(e.fileio.alloc);
        if (bad == 0) std.debug.print("hero3d: scene and prefabs are canonical\n", .{});
        std.process.exit(if (bad == 0) 0 else 1);
    }
    if (argValue(args, "assets") orelse artFromEnv()) |art| {
        e.fileio.setAssetRoot(art);
    } else if (!e.fileio.useDefaultAssetRoot()) {
        std.debug.print("hero3d: cannot find the assets (run from the repository root, pass --assets=<dir> or set HERO3D_ART)\n", .{});
        std.process.exit(2);
    }
    if (!e.fileio.assetExists("hero.glb") or !e.fileio.assetExists("fonts/Cormorant.ttf")) {
        std.debug.print("hero3d: the asset folder needs hero.glb and fonts/Cormorant.ttf\n", .{});
        std.process.exit(2);
    }
    if (hasFlag(args, "anim-lod-off")) {
        r3d.anim_lod.defaults = r3d.anim_lod.off;
    } else {
        r3d.anim_lod.defaults = .{
            .rate_lod = !hasFlag(args, "no-anim-rate"),
            .interpolate = !hasFlag(args, "anim-lod-hold"),
            .budget = argInt(args, "anim-budget", 0),
            .share_poses = !hasFlag(args, "no-anim-share"),
            .skip_hidden = !hasFlag(args, "no-anim-skip-hidden"),
        };
    }
    if (hasFlag(args, "autopilot-check")) std.process.exit(autopilotCheck(args));
    if (hasFlag(args, "anim-check")) {
        gfx.headless = true;
        std.process.exit(@import("anim_check.zig").run(e.fileio.alloc));
    }
    if (hasFlag(args, "animlod-check")) {
        gfx.headless = true;
        std.process.exit(@import("animlod_check.zig").run(e.fileio.alloc));
    }
    if (hasFlag(args, "attach-check")) {
        gfx.headless = true;
        std.process.exit(@import("attach_check.zig").run(e.fileio.alloc));
    }
    if (argInt(args, "animlod-bench", 0) > 0) {
        gfx.headless = true;
        std.process.exit(@import("animlod_check.zig").bench(e.fileio.alloc, @intCast(argInt(args, "animlod-bench", 0)), argValue(args, "animlod-only"), argValue(args, "animlod-workers")));
    }
    if (hasFlag(args, "animgraph-check")) {
        gfx.headless = true;
        std.process.exit(@import("animgraph_check.zig").run(e.fileio.alloc));
    }
    if (hasFlag(args, "nav-check")) {
        gfx.headless = true;
        std.process.exit(@import("nav_check.zig").run(e.fileio.alloc));
    }
    if (hasFlag(args, "nav-bake") or argValue(args, "nav-bake") != null) {
        gfx.headless = true;
        std.process.exit(@import("nav_check.zig").bake(e.fileio.alloc, argValue(args, "nav-bake")));
    }
    opt_spin = hasFlag(args, "spin");
    opt_walk = hasFlag(args, "walk");
    shot_path = argValue(args, "shot");
    shot_tick = argInt(args, "shot-tick", 70);
    if (hasFlag(args, "point-shadow-check")) {
        if (headless) {
            std.debug.print("hero3d: --point-shadow-check needs a window\n", .{});
            std.process.exit(2);
        }
        point_check = .{};
        scene_override = point_shadow_check.scene_text;
    }
    if (hasFlag(args, "shadow-check")) {
        if (headless) {
            std.debug.print("hero3d: --shadow-check needs a window\n", .{});
            std.process.exit(2);
        }
        shadow_checker = .{};
        scene_override = shadow_check.scene_text;
    }
    opt_debug_draw = hasFlag(args, "debug-draw");
    if (hasFlag(args, "debugdraw-check")) {
        if (headless) {
            std.debug.print("hero3d: --debugdraw-check needs a window\n", .{});
            std.process.exit(2);
        }
        debugdraw_checker = .{};
        scene_override = debugdraw_check.scene_text;
    }
    if (hasFlag(args, "distance-check")) {
        if (headless) {
            std.debug.print("hero3d: --distance-check needs a window\n", .{});
            std.process.exit(2);
        }
        distance_checker = .{};
        scene_override = distance_check.scene_text;
    }
    if (hasFlag(args, "lod") or hasFlag(args, "lod-check")) {
        r3d.lod.settings.enabled = true;
        lod_demo = true;
    }
    if (argFloat(args, "lod-bias")) |v| r3d.lod.settings.bias = v;
    if (argFloat(args, "lod-threshold")) |v| r3d.lod.settings.threshold_px = v;
    if (argFloat(args, "lod-shadow-scale")) |v| r3d.lod.settings.shadow_scale = v;
    if (hasFlag(args, "lod-check")) {
        if (headless) {
            std.debug.print("hero3d: --lod-check needs a window\n", .{});
            std.process.exit(2);
        }
        lod_checker = .{};
        scene_override = lod_check.scene_text;
        if (argValue(args, "lod-mutation")) |mut_name| {
            lod_check.mutation = std.meta.stringToEnum(lod_check.Mutation, mut_name) orelse {
                std.debug.print("hero3d: --lod-mutation=coarse|hysteresis\n", .{});
                std.process.exit(2);
            };
        }
    }
    if (hasFlag(args, "skin256-check")) {
        if (headless) {
            std.debug.print("hero3d: --skin256-check needs a window\n", .{});
            std.process.exit(2);
        }
        skin256_checker = .{};
        scene_override = skin256_check.scene_text;
        if (argValue(args, "skin256-mutation")) |mut_name| {
            skin256_check.mutation = std.meta.stringToEnum(skin256_check.Mutation, mut_name) orelse {
                std.debug.print("hero3d: --skin256-mutation=clamp\n", .{});
                std.process.exit(2);
            };
        }
    }
    if (hasFlag(args, "influence8-check")) {
        if (headless) {
            std.debug.print("hero3d: --influence8-check needs a window\n", .{});
            std.process.exit(2);
        }
        influence8_checker = .{};
        scene_override = influence8_check.scene_text;
        if (argValue(args, "influence8-mutation")) |mut_name| {
            influence8_check.mutation = std.meta.stringToEnum(influence8_check.Mutation, mut_name) orelse {
                std.debug.print("hero3d: --influence8-mutation=four\n", .{});
                std.process.exit(2);
            };
        }
    }
    if (argValue(args, "morph")) |mm| r3d.env.morph_mode = std.meta.stringToEnum(r3d.render.BlendMode, mm) orelse .auto;
    if (hasFlag(args, "morph-check")) {
        if (headless) {
            std.debug.print("hero3d: --morph-check needs a window\n", .{});
            std.process.exit(2);
        }
        morph_checker = .{};
        scene_override = morph_check.scene_text;
        if (argValue(args, "morph-mutation")) |mut_name| {
            morph_check.mutation = std.meta.stringToEnum(morph_check.Mutation, mut_name) orelse {
                std.debug.print("hero3d: --morph-mutation=ignore|double|order|noprev|nonormals\n", .{});
                std.process.exit(2);
            };
        }
    }
    if (hasFlag(args, "occlusion-check")) {
        if (headless) {
            std.debug.print("hero3d: --occlusion-check needs a window\n", .{});
            std.process.exit(2);
        }
        occlusion_checker = .{};
        scene_override = occlusion_check.scene_text;
    }
    occlusion_wall = @intCast(argInt(args, "occlusion-wall", 0));
    if (hasFlag(args, "occlusion-culling")) r3d.env.occlusion_culling = true;
    if (argInt(args, "occlusion-width", 0) > 0) r3d.env.occlusion_width = @intCast(argInt(args, "occlusion-width", 256));
    if (argInt(args, "occlusion-triangles", 0) > 0) r3d.env.occlusion_triangles = @intCast(argInt(args, "occlusion-triangles", 30000));
    if (argInt(args, "distance-field", 0) > 0) distance_field = .{
        .n = @intCast(argInt(args, "distance-field", 0)),
        .draw_end = argFloat(args, "draw-distance") orelse 0,
        .fade = argFloat(args, "draw-fade") orelse 0,
        .shadow = argFloat(args, "shadow-distance") orelse 0,
    };
    run_frames = @intCast(argInt(args, "run-frames", 0));
    if (hasFlag(args, "aa-check")) {
        if (headless) {
            std.debug.print("hero3d: --aa-check needs a window\n", .{});
            std.process.exit(2);
        }
        aa_checker = .{ .set = aaSetter };
        scene_override = aa_check.scene_text;
    }
    if (hasFlag(args, "env-check")) {
        if (headless) {
            std.debug.print("hero3d: --env-check needs a window\n", .{});
            std.process.exit(2);
        }
        env_checker = .{};
        scene_override = env_check.scene_text;
    }
    if (hasFlag(args, "no-roughness-limiter")) r3d.render.env.roughness_limiter = false;
    if (argFloat(args, "roughness-amount")) |a| r3d.render.env.roughness_limiter_amount = a;
    if (argFloat(args, "roughness-limit")) |l| r3d.render.env.roughness_limiter_limit = l;
    if (hasFlag(args, "roughness-check")) {
        if (headless) {
            std.debug.print("hero3d: --roughness-check needs a window\n", .{});
            std.process.exit(2);
        }
        roughness_checker = .{};
        scene_override = roughness_check.scene_text;
    }
    if (hasFlag(args, "material-check")) {
        if (headless) {
            std.debug.print("hero3d: --material-check needs a window\n", .{});
            std.process.exit(2);
        }
        material_checker = .{};
        scene_override = material_check.scene_text;
    }
    if (hasFlag(args, "sky-check")) {
        if (headless) {
            std.debug.print("hero3d: --sky-check needs a window\n", .{});
            std.process.exit(2);
        }
        sky_checker = .{};
        sky_graph = true;
        scene_override = sky_check.scene_text;
    }
    if (hasFlag(args, "sky-shape-check")) {
        if (headless) {
            std.debug.print("hero3d: --sky-shape-check needs a window\n", .{});
            std.process.exit(2);
        }
        sky_shape_checker = .{};
        scene_override = sky_shape_check.scene_text;
    }
    if (hasFlag(args, "fogstart-check")) {
        if (headless) {
            std.debug.print("hero3d: --fogstart-check needs a window\n", .{});
            std.process.exit(2);
        }
        fogstart_checker = .{};
        sky_graph = true;
        scene_override = fogstart_check.scene_text;
    }
    if (hasFlag(args, "fx-check")) {
        if (headless) {
            std.debug.print("hero3d: --fx-check needs a window\n", .{});
            std.process.exit(2);
        }
        fx_checker = .{};
        scene_override = fx_check.scene_text;
    }
    if (argInt(args, "msaa", 0) != 0) opt_msaa = @intCast(argInt(args, "msaa", 1));
    opt_no_ssao = hasFlag(args, "no-ssao");
    opt_no_fog = hasFlag(args, "no-fog");
    if (hasFlag(args, "fxaa")) opt_fxaa = true;
    if (hasFlag(args, "no-fxaa")) opt_fxaa = false;
    opt_taa = hasFlag(args, "taa") or hasFlag(args, "editor-taa-check");
    opt_fsr2 = hasFlag(args, "fsr2");
    opt_render_scale = argFloat(args, "render-scale");
    opt_velocity_view = if (argValue(args, "debug")) |d| std.mem.eql(u8, d, "velocity") else false;
    if (hasFlag(args, "taa-check")) {
        if (headless) {
            std.debug.print("hero3d: --taa-check needs a window\n", .{});
            std.process.exit(2);
        }
        taa_checker = .{};
        scene_override = taa_check.scene_text;
    }
    if (hasFlag(args, "editor-taa-check")) scene_override = taa_check.scene_text;
    if (hasFlag(args, "taa-sharpen-check")) {
        if (headless) {
            std.debug.print("hero3d: --taa-sharpen-check needs a window\n", .{});
            std.process.exit(2);
        }
        taa_sharpen_checker = .{};
        scene_override = taa_sharpen_check.scene_text;
    }
    if (hasFlag(args, "taa-motion-check")) {
        if (headless) {
            std.debug.print("hero3d: --taa-motion-check needs a window\n", .{});
            std.process.exit(2);
        }
        taa_motion_checker = .{};
        scene_override = taa_motion_check.scene_text;
    }
    if (argValue(args, "fsr2-quality")) |q| {
        opt_fsr2_quality = if (std.mem.eql(u8, q, "quality")) 1 else if (std.mem.eql(u8, q, "balanced")) 2 else if (std.mem.eql(u8, q, "performance")) 3 else if (std.mem.eql(u8, q, "ultra")) 4 else blk: {
            std.debug.print("hero3d: --fsr2-quality={s}: use quality, balanced, performance or ultra\n", .{q});
            break :blk null;
        };
    }
    opt_no_fsr2 = hasFlag(args, "no-fsr2");
    if (hasFlag(args, "fsr2-check")) {
        if (headless) {
            std.debug.print("hero3d: --fsr2-check needs a window\n", .{});
            std.process.exit(2);
        }
        fsr2_checker = .{};
        scene_override = taa_check.scene_text;
    }
    if (argValue(args, "smaa-preset")) |p| {
        opt_smaa_preset = if (std.mem.eql(u8, p, "low")) 0 else if (std.mem.eql(u8, p, "medium")) 1 else if (std.mem.eql(u8, p, "high")) 2 else if (std.mem.eql(u8, p, "ultra")) 3 else blk: {
            std.debug.print("hero3d: --smaa-preset={s}: use low, medium, high or ultra\n", .{p});
            break :blk null;
        };
    }
    opt_smaa_threshold = argFloat(args, "smaa-threshold");
    opt_no_smaa = hasFlag(args, "no-smaa");
    if (hasFlag(args, "smaa-check")) {
        if (headless) {
            std.debug.print("hero3d: --smaa-check needs a window\n", .{});
            std.process.exit(2);
        }
        smaa_checker = .{ .set = smaaSetter };
        scene_override = smaa_check.scene_text;
    }
    if (hasFlag(args, "smaa-ref")) {
        if (headless) {
            std.debug.print("hero3d: --smaa-ref needs a window\n", .{});
            std.process.exit(2);
        }
        smaa_ref_checker = .{ .set = aaSetter };
        scene_override = smaa_check.scene_text;
    }
    if (hasFlag(args, "volfog-check")) {
        if (headless) {
            std.debug.print("hero3d: --volfog-check needs a window\n", .{});
            std.process.exit(2);
        }
        volfog_checker = .{};
        scene_override = volfog_check.scene_text;
    }
    if (hasFlag(args, "volfog-ref")) {
        if (headless) {
            std.debug.print("hero3d: --volfog-ref needs a window\n", .{});
            std.process.exit(2);
        }
        volfog_checker = .{ .ref = true };
        scene_override = volfog_check.scene_text;
    }
    if (hasFlag(args, "quality-check")) {
        if (headless) {
            std.debug.print("hero3d: --quality-check needs a window\n", .{});
            std.process.exit(2);
        }
        quality_checker = .{};
        scene_override = quality_check.scene_text;
    }
    volumetric_graph = hasFlag(args, "volumetric") or (volfog_checker != null and !volfog_checker.?.ref);
    opt_no_volfog_temporal = hasFlag(args, "no-volfog-temporal");
    opt_volfog_density = argFloat(args, "volfog-density");
    if (argValue(args, "volfog-grid")) |g| {
        var it = std.mem.splitScalar(u8, g, 'x');
        const d = r3d.render.env.volfog_grid;
        r3d.render.env.volfog_grid = .{
            .w = std.fmt.parseInt(u32, it.next() orelse "", 10) catch d.w,
            .h = std.fmt.parseInt(u32, it.next() orelse "", 10) catch d.h,
            .d = std.fmt.parseInt(u32, it.next() orelse "", 10) catch d.d,
        };
    }
    if (hasFlag(args, "ssr-check")) {
        if (headless) {
            std.debug.print("hero3d: --ssr-check needs a window\n", .{});
            std.process.exit(2);
        }
        ssr_checker = .{};
        scene_override = ssr_check.scene_text;
    }
    if (hasFlag(args, "ssao-check")) {
        if (headless) {
            std.debug.print("hero3d: --ssao-check needs a window\n", .{});
            std.process.exit(2);
        }
        ssao_checker = .{};
        scene_override = ssao_check.scene_text;
    }
    if (hasFlag(args, "ssil-check")) {
        if (headless) {
            std.debug.print("hero3d: --ssil-check needs a window\n", .{});
            std.process.exit(2);
        }
        ssil_checker = .{};
        scene_override = ssil_check.scene_text;
    }
    if (hasFlag(args, "ssil-ref")) {
        if (headless) {
            std.debug.print("hero3d: --ssil-ref needs a window\n", .{});
            std.process.exit(2);
        }
        ssil_checker = .{ .ref = true };
        scene_override = ssil_check.scene_text;
    }
    opt_ssil_off = hasFlag(args, "ssil-off");
    opt_ssil_half = hasFlag(args, "ssil-half");
    opt_ssil_radius = argFloat(args, "ssil-radius");
    opt_ssil_intensity = argFloat(args, "ssil-intensity");
    const ssil_no_stage = hasFlag(args, "ssil-no-stage");
    ssil_demo = hasFlag(args, "ssil") or ssil_no_stage or opt_ssil_off or opt_ssil_half or opt_ssil_radius != null or opt_ssil_intensity != null;
    ssil_graph = (ssil_demo and !ssil_no_stage) or (ssil_checker != null and !ssil_checker.?.ref);
    if (hasFlag(args, "ssr-ref")) {
        if (headless) {
            std.debug.print("hero3d: --ssr-ref needs a window\n", .{});
            std.process.exit(2);
        }
        ssr_checker = .{ .ref = true };
        scene_override = ssr_check.scene_text;
    }
    opt_dof_off = hasFlag(args, "dof-off");
    opt_dof_near = hasFlag(args, "dof-near");
    opt_dof_amount = argFloat(args, "dof-amount");
    if (argValue(args, "dof-shape")) |v| opt_dof_shape = std.meta.stringToEnum(r3d.camera3d.BokehShape, v) orelse blk: {
        std.debug.print("hero3d: --dof-shape={s}: use box, hexagon or circle\n", .{v});
        break :blk null;
    };
    if (argValue(args, "dof-quality")) |v| opt_dof_quality = std.meta.stringToEnum(r3d.camera3d.BokehQuality, v) orelse blk: {
        std.debug.print("hero3d: --dof-quality={s}: use very_low, low, medium or high\n", .{v});
        break :blk null;
    };
    opt_decals_hero = hasFlag(args, "decals");
    opt_decals_n = argInt(args, "decals-n", 0);
    decals_demo = opt_decals_hero or opt_decals_n > 0;
    if (hasFlag(args, "decal-check")) {
        if (headless) {
            std.debug.print("hero3d: --decal-check needs a window\n", .{});
            std.process.exit(2);
        }
        decal_checker = .{};
        scene_override = decal_check.scene_text;
    }
    const dof_no_stage = hasFlag(args, "dof-no-stage");
    dof_demo = hasFlag(args, "dof") or dof_no_stage or opt_dof_off or opt_dof_near or opt_dof_amount != null or opt_dof_shape != null or opt_dof_quality != null;
    for ([_][]const u8{ "dof-check", "dof-ref" }) |flag| if (hasFlag(args, flag)) {
        if (headless) {
            std.debug.print("hero3d: --{s} needs a window\n", .{flag});
            std.process.exit(2);
        }
        dof_checker = .{ .ref = std.mem.eql(u8, flag, "dof-ref") };
        scene_override = dof_check.scene_text;
    };
    dof_graph = (dof_demo and !dof_no_stage) or (dof_checker != null and !dof_checker.?.ref);
    opt_glow_off = hasFlag(args, "glow-off");
    if (argValue(args, "glow-blend")) |b| opt_glow_blend = std.meta.stringToEnum(r3d.environment.GlowBlend, b) orelse blk: {
        std.debug.print("hero3d: --glow-blend={s}: use additive, screen, softlight, replace or mix\n", .{b});
        break :blk null;
    };
    opt_glow_intensity = argFloat(args, "glow-intensity");
    if (argInt(args, "glow-levels", 0) > 0) opt_glow_levels = @intCast(argInt(args, "glow-levels", 0));
    const glow_no_stage = hasFlag(args, "glow-no-stage");
    glow_demo = hasFlag(args, "glow") or glow_no_stage or opt_glow_off or opt_glow_blend != null or opt_glow_intensity != null or opt_glow_levels != null;
    for ([_][]const u8{ "glow-check", "glow-ref" }) |flag| if (hasFlag(args, flag)) {
        if (headless) {
            std.debug.print("hero3d: --{s} needs a window\n", .{flag});
            std.process.exit(2);
        }
        glow_checker = .{ .ref = std.mem.eql(u8, flag, "glow-ref") };
        scene_override = glow_check.scene_text;
    };
    glow_graph = (glow_demo and !glow_no_stage) or (glow_checker != null and !glow_checker.?.ref);
    opt_exposure_off = hasFlag(args, "exposure-off");
    opt_exposure_multiplier = argFloat(args, "exposure-multiplier");
    opt_exposure_speed = argFloat(args, "exposure-speed");
    opt_exposure_scale = argFloat(args, "exposure-scale");
    opt_tonemap_white = argFloat(args, "tonemap-white");
    if (argValue(args, "tonemap")) |t| {
        opt_tonemap = std.meta.stringToEnum(r3d.environment.Tonemap, t) orelse blk: {
            std.debug.print("hero3d: --tonemap={s}: use aces_fit, linear, reinhard, filmic, aces or agx\n", .{t});
            break :blk null;
        };
    }
    const exposure_no_stage = hasFlag(args, "exposure-no-stage");
    exposure_demo = hasFlag(args, "exposure") or exposure_no_stage or opt_exposure_off or opt_exposure_multiplier != null or opt_exposure_speed != null or opt_exposure_scale != null;
    for ([_][]const u8{ "exposure-check", "exposure-ref" }) |flag| if (hasFlag(args, flag)) {
        if (headless) {
            std.debug.print("hero3d: --{s} needs a window\n", .{flag});
            std.process.exit(2);
        }
        exposure_checker = .{ .ref = std.mem.eql(u8, flag, "exposure-ref") };
        scene_override = exposure_check.scene_text;
    };
    exposure_graph = (exposure_demo and !exposure_no_stage) or (exposure_checker != null and !exposure_checker.?.ref);
    opt_ssr_off = hasFlag(args, "ssr-off");
    opt_ssr_half = hasFlag(args, "ssr-half");
    if (argInt(args, "ssr-steps", 0) > 0) opt_ssr_steps = @intCast(argInt(args, "ssr-steps", 0));
    const ssr_no_stage = hasFlag(args, "ssr-no-stage");
    ssr_demo = hasFlag(args, "ssr") or ssr_no_stage or opt_ssr_off or opt_ssr_half or opt_ssr_steps != null;
    ssr_graph = (ssr_demo and !ssr_no_stage) or (ssr_checker != null and !ssr_checker.?.ref);
    if (hasFlag(args, "particles-check") or hasFlag(args, "particles-ref") or hasFlag(args, "particles-repeat")) {
        if (headless) {
            std.debug.print("hero3d: --particles-check needs a window\n", .{});
            std.process.exit(2);
        }
        particles_checker = .{ .ref = hasFlag(args, "particles-ref"), .repeat = hasFlag(args, "particles-repeat") };
        scene_override = particles_check.scene_text;
    }
    opt_particles_cpu = hasFlag(args, "particles-cpu");
    opt_particles_off = hasFlag(args, "particles-off");
    if (argInt(args, "particles-amount", 0) > 0) opt_particles_amount = @intCast(argInt(args, "particles-amount", 0));
    const particles_no_stage = hasFlag(args, "particles-no-stage");
    particles_demo = hasFlag(args, "particles") or particles_no_stage or opt_particles_off or opt_particles_cpu or hasFlag(args, "particles-amount");
    particles_graph = (particles_demo and !particles_no_stage) or (particles_checker != null and !particles_checker.?.ref);
    if (opt_particles_cpu) r3d.particles.force_cpu = true;
    if (hasFlag(args, "trails-check") or hasFlag(args, "trails-ref") or hasFlag(args, "trails-repeat")) {
        if (headless) {
            std.debug.print("hero3d: --trails-check needs a window\n", .{});
            std.process.exit(2);
        }
        trails_checker = .{ .ref = hasFlag(args, "trails-ref"), .repeat = hasFlag(args, "trails-repeat") };
        scene_override = trails_check.scene_text;
        particles_graph = !trails_checker.?.ref;
    }
    opt_trails_off = hasFlag(args, "trails-off");
    if (argInt(args, "trails-amount", 0) > 0) opt_trails_amount = @intCast(argInt(args, "trails-amount", 0));
    const trails_no_stage = hasFlag(args, "trails-no-stage");
    trails_demo = hasFlag(args, "trails") or trails_no_stage or opt_trails_off;
    if (trails_demo and !trails_no_stage) particles_graph = true;
    if (hasFlag(args, "sdfgi-check")) {
        if (headless) {
            std.debug.print("hero3d: --sdfgi-check needs a window\n", .{});
            std.process.exit(2);
        }
        sdfgi_checker = .{};
        scene_override = sdfgi_check.scene_text;
    }
    if (hasFlag(args, "sdfgi-ref")) {
        if (headless) {
            std.debug.print("hero3d: --sdfgi-ref needs a window\n", .{});
            std.process.exit(2);
        }
        sdfgi_checker = .{ .ref = true };
        scene_override = sdfgi_check.scene_text;
    }
    opt_sdfgi_off = hasFlag(args, "sdfgi-off");
    if (argInt(args, "sdfgi-cascades", 0) > 0) opt_sdfgi_cascades = @intCast(argInt(args, "sdfgi-cascades", 0));
    opt_sdfgi_bounce = argFloat(args, "sdfgi-bounce");
    opt_sdfgi_rays = if (argFloat(args, "sdfgi-rays")) |v| @intFromFloat(v) else null;
    opt_sdfgi_moving_light = hasFlag(args, "sdfgi-moving-light");
    opt_sdfgi_teleport = hasFlag(args, "sdfgi-teleport");
    opt_sdfgi_warmup = if (argFloat(args, "sdfgi-warmup")) |v| @intFromFloat(v) else null;
    opt_sdfgi_normal_bias = argFloat(args, "sdfgi-normal-bias");
    if (argValue(args, "sdfgi-debug")) |d| opt_sdfgi_debug = if (std.mem.eql(u8, d, "gi")) .sdfgi else if (std.mem.eql(u8, d, "cascades")) .sdfgi_cascades else null;
    const sdfgi_no_stage = hasFlag(args, "sdfgi-no-stage");
    sdfgi_demo = hasFlag(args, "sdfgi") or sdfgi_no_stage or opt_sdfgi_off or opt_sdfgi_cascades != null or opt_sdfgi_bounce != null or opt_sdfgi_rays != null or opt_sdfgi_moving_light or opt_sdfgi_teleport or opt_sdfgi_warmup != null or opt_sdfgi_normal_bias != null or opt_sdfgi_debug != null;
    if (sdfgi_demo and sdfgi_checker == null) scene_override = sdfgi_check.scene_text;
    sdfgi_graph = (sdfgi_demo and !sdfgi_no_stage) or (sdfgi_checker != null and !sdfgi_checker.?.ref);
    opt_streaming_budget = argFloat(args, "streaming-budget");
    const streaming_off = hasFlag(args, "streaming-off");
    streaming_demo = hasFlag(args, "streaming") or streaming_off or opt_streaming_budget != null;
    for ([_][]const u8{ "streaming-check", "streaming-ref" }) |flag| if (hasFlag(args, flag)) {
        if (headless) {
            std.debug.print("hero3d: --{s} needs a window\n", .{flag});
            std.process.exit(2);
        }
        streaming_checker = .{ .ref = std.mem.eql(u8, flag, "streaming-ref") };
    };
    if (streaming_demo or streaming_checker != null) {
        scene_override = streaming_check.scene_text;
        const ref = streaming_checker != null and streaming_checker.?.ref;
        if (!ref and !streaming_off) r3d.streaming.settings = streaming_check.settings(opt_streaming_budget orelse streaming_check.default_budget_mb);
    }
    smaa_graph = hasFlag(args, "smaa") or opt_smaa_preset != null or opt_smaa_threshold != null or opt_no_smaa or smaa_checker != null;
    fsr2_graph = !smaa_graph and (hasFlag(args, "fsr2") or opt_fsr2_quality != null or opt_no_fsr2 or fsr2_checker != null);
    aa_graph = !smaa_graph and !fsr2_graph and (opt_taa or opt_render_scale != null or opt_velocity_view or taa_checker != null or taa_sharpen_checker != null or taa_motion_checker != null or hasFlag(args, "editor-taa-check") or distance_checker != null or lod_checker != null or skin256_checker != null or influence8_checker != null or morph_checker != null or hasFlag(args, "aa-graph"));
    if (argValue(args, "scene")) |p| {
        if (e.fileio.readFile(p)) |bytes| {
            defer e.fileio.alloc.free(bytes);
            scene_override = e.fileio.alloc.dupeSentinel(u8, bytes, 0) catch @panic("oom");
        } else std.debug.print("hero3d: cannot read {s}, using the built-in scene\n", .{p});
    }
    start_fp = if (argValue(args, "view")) |v| std.mem.eql(u8, v, "fp") else false;
    if (argValue(args, "debug")) |d| r3d.env.debug = std.meta.stringToEnum(r3d.render.Debug, d) orelse .none;
    if (argValue(args, "cluster")) |cm| r3d.env.cluster_mode = std.meta.stringToEnum(r3d.render.ClusterMode, cm) orelse .auto;
    if (hasFlag(args, "no-shadows")) r3d.env.shadows = false;
    if (hasFlag(args, "no-point-shadows")) r3d.env.point_shadows = false;
    if (argInt(args, "texture-size", 0) != 0) r3d.assets.max_texture_size = argInt(args, "texture-size", 2048);
    var width: i32 = 1600;
    var height: i32 = 900;
    if (argValue(args, "res")) |r| {
        var it = std.mem.splitScalar(u8, r, 'x');
        width = std.fmt.parseInt(i32, it.next() orelse "1600", 10) catch 1600;
        height = std.fmt.parseInt(i32, it.next() orelse "900", 10) catch 900;
    }
    if (hasFlag(args, "autopilot")) {
        ap = autopilot.Autopilot.init(argInt(args, "seed", 1));
        opt_ticks = argInt(args, "ticks", 0);
        if (headless and opt_ticks == 0) opt_ticks = 1800;
        if (hasFlag(args, "trace") or headless) {
            var wbuf: [256]u8 = undefined;
            _ = &wbuf;
            show_trace = true;
        }
    }

    const workers: ?u32 = if (argValue(args, "workers")) |_| argInt(args, "workers", 0) else null;
    in_editor = hasFlag(args, "editor");
    sim_workers = workers;
    sim = try game.Sim.create(e.fileio.alloc, .{ .workers = workers, .scene_text = scene_override, .editor = in_editor });
    defer sim.destroy(e.fileio.alloc);
    if (streaming_demo or streaming_checker != null) streaming_check.populate(sim);
    if (ap != null and show_trace) {
        trace_buf = std.Io.Writer.Allocating.init(e.fileio.alloc);
        ap.?.trace = &trace_buf.writer;
    }
    if (argFloat(args, "yaw")) |y| sim.world.get(c3.ThirdPersonOrbit, sim.orbit_cam).?.yaw = y;
    if (argFloat(args, "pitch")) |p| sim.world.get(c3.ThirdPersonOrbit, sim.orbit_cam).?.pitch = p;
    if (argFloat(args, "distance")) |d| sim.world.get(c3.ThirdPersonOrbit, sim.orbit_cam).?.distance = d;
    if (argValue(args, "hero-at")) |at| {
        var it = std.mem.splitScalar(u8, at, ',');
        const x = std.fmt.parseFloat(f32, it.next() orelse "0") catch 0;
        const z = std.fmt.parseFloat(f32, it.next() orelse "0") catch 0;
        const t = sim.world.get(tr.Transform3D, sim.hero).?;
        t.pos = Vec3.v(x, 0, z);
    }
    if (ssr_demo and ssr_checker == null) {
        // The demo's view: the hero stands in a pool and the camera looks across them at the arch.
        const orbit = sim.world.get(c3.ThirdPersonOrbit, sim.orbit_cam).?;
        if (argFloat(args, "pitch") == null) orbit.pitch = 0.16;
        if (argFloat(args, "distance") == null) orbit.distance = 5.2;
        if (argValue(args, "hero-at") == null) sim.world.get(tr.Transform3D, sim.hero).?.pos = Vec3.v(-1.2, 0, -1.8);
    }
    if (sdfgi_demo and sdfgi_checker == null) {
        // The demo's view: inside the room, looking at the far wall and the red wall.
        const orbit = sim.world.get(c3.ThirdPersonOrbit, sim.orbit_cam).?;
        orbit.yaw = argFloat(args, "yaw") orelse 0;
        orbit.pitch = argFloat(args, "pitch") orelse 0.1;
        orbit.distance = argFloat(args, "distance") orelse 3.4;
        sim.world.get(c3.Camera3D, sim.orbit_cam).?.fov_deg = 62;
        if (game.byName(&sim.world, "focus")) |ent| sim.world.get(tr.Transform3D, ent).?.pos = Vec3.v(0.6, 1.5, -3.3);
    }
    if (ssil_demo and ssil_checker == null) {
        // The demo's view: the hero stands before the red wall and the camera looks at it and the shaded wall.
        const orbit = sim.world.get(c3.ThirdPersonOrbit, sim.orbit_cam).?;
        if (argFloat(args, "pitch") == null) orbit.pitch = 0.26;
        if (argFloat(args, "distance") == null) orbit.distance = 6.5;
        if (argValue(args, "hero-at") == null) sim.world.get(tr.Transform3D, sim.hero).?.pos = Vec3.v(-2.8, 0, -2.2);
    }
    // In a headless run models load and the first view exists before anything is drawn; a windowed run
    // has no GPU yet here, so its models load in the first tick (after a loading frame).
    if (headless) {
        sim.world.update(0);
        c3.snap(&sim.world);
    }

    var bench: ?e.app.Bench = null;
    if (argValue(args, "bench")) |out| bench = .{ .frames = argInt(args, "frames", 600), .warmup = argInt(args, "warmup", 120), .out_path = out };
    if (selftest and !headless) {
        std.debug.print("hero3d: --selftest needs --headless\n", .{});
        std.process.exit(2);
    }

    var dummy: u8 = 0;
    const app_game: e.app.Game = .{ .ctx = &dummy, .init = init, .tick = tick, .render = render, .shutdown = shutdown };
    const app_config: e.app.Config = .{
        .title = "hero3d",
        .app_name = "Hero3D",
        .audio = false,
        .headless = headless,
        .offscreen = hasFlag(args, "offscreen"),
        .bench = bench,
        .lockstep = hasFlag(args, "lockstep"),
        .shot_size = if (hasFlag(args, "lockstep") and !headless and (shot_path != null or hasFlag(args, "point-shadow-check") or hasFlag(args, "shadow-check") or hasFlag(args, "occlusion-check") or hasFlag(args, "lod-check") or hasFlag(args, "debugdraw-check") or hasFlag(args, "skin256-check") or hasFlag(args, "influence8-check") or hasFlag(args, "morph-check") or hasFlag(args, "distance-check") or hasFlag(args, "particles-check") or hasFlag(args, "particles-ref") or hasFlag(args, "particles-repeat") or hasFlag(args, "trails-check") or hasFlag(args, "trails-ref") or hasFlag(args, "trails-repeat") or hasFlag(args, "streaming-check") or hasFlag(args, "streaming-ref") or hasFlag(args, "aa-check") or hasFlag(args, "env-check") or hasFlag(args, "material-check") or hasFlag(args, "roughness-check") or hasFlag(args, "sky-check") or hasFlag(args, "sky-shape-check") or hasFlag(args, "fogstart-check") or hasFlag(args, "fx-check") or hasFlag(args, "taa-check") or hasFlag(args, "taa-sharpen-check") or hasFlag(args, "taa-motion-check") or hasFlag(args, "glow-check") or hasFlag(args, "glow-ref") or hasFlag(args, "dof-check") or hasFlag(args, "dof-ref") or hasFlag(args, "decal-check") or hasFlag(args, "exposure-check") or hasFlag(args, "exposure-ref") or hasFlag(args, "fsr2-check") or hasFlag(args, "smaa-check") or hasFlag(args, "smaa-ref") or hasFlag(args, "quality-check") or hasFlag(args, "volfog-check") or hasFlag(args, "volfog-ref") or hasFlag(args, "ssr-check") or hasFlag(args, "ssr-ref") or hasFlag(args, "ssil-check") or hasFlag(args, "ssil-ref") or hasFlag(args, "sdfgi-check") or hasFlag(args, "sdfgi-ref")))
            .{ width * @as(i32, @intCast(argInt(args, "scale", 1))), height * @as(i32, @intCast(argInt(args, "scale", 1))) }
        else
            null,
        .report_startup = hasFlag(args, "report-startup"),
        .loading_frame = true,
        .width = width,
        .height = height,
        .high_dpi = false,
        .vsync = !hasFlag(args, "no-vsync"),
        .unthrottled = hasFlag(args, "unthrottled"),
        .render_graph = .{
            .name = if (particles_graph) "hero3d_particles.zon" else if (exposure_graph) "hero3d_exposure.zon" else if (dof_graph) "hero3d_dof.zon" else if (glow_graph) "hero3d_glow.zon" else if (sky_graph) "hero3d_sky.zon" else if (sdfgi_graph) "hero3d_sdfgi.zon" else if (ssil_graph) "hero3d_ssil.zon" else if (ssr_graph) "hero3d_ssr.zon" else if (volumetric_graph) "hero3d_volumetric.zon" else if (smaa_graph) "hero3d_smaa.zon" else if (fsr2_graph) "hero3d_fsr2.zon" else if (aa_graph) "hero3d_aa.zon" else "hero3d.zon",
            .embedded = if (particles_graph) @embedFile("hero3d_particles.zon") else if (exposure_graph) @embedFile("hero3d_exposure.zon") else if (dof_graph) @embedFile("hero3d_dof.zon") else if (glow_graph) @embedFile("hero3d_glow.zon") else if (sky_graph) @embedFile("hero3d_sky.zon") else if (sdfgi_graph) @embedFile("hero3d_sdfgi.zon") else if (ssil_graph) @embedFile("hero3d_ssil.zon") else if (ssr_graph) @embedFile("hero3d_ssr.zon") else if (volumetric_graph) @embedFile("hero3d_volumetric.zon") else if (smaa_graph) @embedFile("hero3d_smaa.zon") else if (fsr2_graph) @embedFile("hero3d_fsr2.zon") else if (aa_graph) @embedFile("hero3d_aa.zon") else @embedFile("hero3d.zon"),
            .materials = &.{
                .{ .name = "materials/taa.material", .text = @embedFile("materials/taa.material") },
                .{ .name = "materials/taa_sharpen_floor.material", .text = @embedFile("materials/taa_sharpen_floor.material") },
                .{ .name = "materials/taa_sharpen_lamp.material", .text = @embedFile("materials/taa_sharpen_lamp.material") },
                .{ .name = "materials/exposure_dark.material", .text = @embedFile("materials/exposure_dark.material") },
                .{ .name = "materials/exposure_bright.material", .text = @embedFile("materials/exposure_bright.material") },
                .{ .name = "materials/glow_lamp_warm.material", .text = @embedFile("materials/glow_lamp_warm.material") },
                .{ .name = "materials/glow_lamp_cool.material", .text = @embedFile("materials/glow_lamp_cool.material") },
                .{ .name = "materials/glow_e20.material", .text = @embedFile("materials/glow_e20.material") },
                .{ .name = "materials/glow_e300.material", .text = @embedFile("materials/glow_e300.material") },
                .{ .name = "materials/dof_e100.material", .text = @embedFile("materials/dof_e100.material") },
                .{ .name = "materials/dof_e010.material", .text = @embedFile("materials/dof_e010.material") },
                .{ .name = "materials/glow_e4.material", .text = @embedFile("materials/glow_e4.material") },
                .{ .name = "materials/glow_e098.material", .text = @embedFile("materials/glow_e098.material") },
                .{ .name = "materials/resample.material", .text = @embedFile("materials/resample.material") },
                .{ .name = "materials/velocity_view.material", .text = @embedFile("materials/velocity_view.material") },
                .{ .name = "materials/pbr.material", .text = @embedFile("materials/pbr.material") },
                .{ .name = "materials/pbr_skinned.material", .text = @embedFile("materials/pbr_skinned.material") },
                .{ .name = "materials/tonemap.material", .text = @embedFile("materials/tonemap.material") },
                .{ .name = "materials/ssao.material", .text = @embedFile("materials/ssao.material") },
                .{ .name = "materials/ssao_blur.material", .text = @embedFile("materials/ssao_blur.material") },
                .{ .name = "materials/ssao_white.material", .text = @embedFile("materials/ssao_white.material") },
                .{ .name = "materials/pool.material", .text = @embedFile("materials/pool.material") },
                .{ .name = "materials/pool_satin.material", .text = @embedFile("materials/pool_satin.material") },
                .{ .name = "materials/ssr_mirror.material", .text = @embedFile("materials/ssr_mirror.material") },
                .{ .name = "materials/ssr_rough.material", .text = @embedFile("materials/ssr_rough.material") },
                .{ .name = "materials/ssr_glow.material", .text = @embedFile("materials/ssr_glow.material") },
                .{ .name = "materials/ssr_white.material", .text = @embedFile("materials/ssr_white.material") },
                .{ .name = "materials/ssil_red.material", .text = @embedFile("materials/ssil_red.material") },
                .{ .name = "materials/ssil_white.material", .text = @embedFile("materials/ssil_white.material") },
                .{ .name = "materials/ssil_glow.material", .text = @embedFile("materials/ssil_glow.material") },
                .{ .name = "materials/material_metal.material", .text = @embedFile("materials/material_metal.material") },
                .{ .name = "materials/material_metal_rough.material", .text = @embedFile("materials/material_metal_rough.material") },
                .{ .name = "materials/material_matte.material", .text = @embedFile("materials/material_matte.material") },
                .{ .name = "materials/material_glow.material", .text = @embedFile("materials/material_glow.material") },
                .{ .name = "materials/material_grey.material", .text = @embedFile("materials/material_grey.material") },
                .{ .name = "materials/sdfgi_white.material", .text = @embedFile("materials/sdfgi_white.material") },
                .{ .name = "materials/sdfgi_red.material", .text = @embedFile("materials/sdfgi_red.material") },
                .{ .name = "materials/sdfgi_green.material", .text = @embedFile("materials/sdfgi_green.material") },
                .{ .name = "materials/sdfgi_floor.material", .text = @embedFile("materials/sdfgi_floor.material") },
                .{ .name = "materials/sdfgi_ground.material", .text = @embedFile("materials/sdfgi_ground.material") },
                .{ .name = "materials/sdfgi_glow.material", .text = @embedFile("materials/sdfgi_glow.material") },
                .{ .name = "materials/sdfgi_beacon.material", .text = @embedFile("materials/sdfgi_beacon.material") },
                .{ .name = "materials/sdfgi_box_wall.material", .text = @embedFile("materials/sdfgi_box_wall.material") },
                .{ .name = "materials/sdfgi_box_lamp.material", .text = @embedFile("materials/sdfgi_box_lamp.material") },
            },
            .path = if (argValue(args, "graph")) |g| g else if (particles_graph) e.fileio.projectFile("/hero3d_particles.zon") else if (exposure_graph) e.fileio.projectFile("/hero3d_exposure.zon") else if (dof_graph) e.fileio.projectFile("/hero3d_dof.zon") else if (glow_graph) e.fileio.projectFile("/hero3d_glow.zon") else if (sky_graph) e.fileio.projectFile("/hero3d_sky.zon") else if (sdfgi_graph) e.fileio.projectFile("/hero3d_sdfgi.zon") else if (ssil_graph) e.fileio.projectFile("/hero3d_ssil.zon") else if (ssr_graph) e.fileio.projectFile("/hero3d_ssr.zon") else if (volumetric_graph) e.fileio.projectFile("/hero3d_volumetric.zon") else if (smaa_graph) e.fileio.projectFile("/hero3d_smaa.zon") else if (fsr2_graph) e.fileio.projectFile("/hero3d_fsr2.zon") else if (aa_graph) e.fileio.projectFile("/hero3d_aa.zon") else e.fileio.projectFile("/hero3d.zon"),
        },
    };
    if (comptime e.build_options.editor) {
        if (in_editor) {
            var host_ctx: EditorHost = .{};
            std.process.exit(e.editor.run(app_game, app_config, .{
                .host = e.editor.Host.from(EditorHost, &host_ctx),
                .scene_path = if (hasFlag(args, "editor-taa-check")) "checks/taa.scene" else "hero3d.scene",
                .source_dir = e.fileio.project_dir,
                .new_entity_components = &.{"Transform3D"},
                .grid = 1,
                .asset_exists = e.fileio.assetExists,
                .script = if (hasFlag(args, "editor-nav-check")) blk: {
                    if (argValue(args, "editor-nav-shots")) |dir| editor_nav.dir = dir;
                    break :blk editor_nav.hook();
                } else if (hasFlag(args, "editor-taa-check")) editor_taa.hook() else if (hasFlag(args, "editor-aa-check")) blk: {
                    if (argValue(args, "editor-aa-focus")) |w| editor_aa.focus = if (std.mem.eql(u8, w, "Game")) "Game" else "Scene";
                    editor_aa.shot_dir = argValue(args, "editor-aa-shot");
                    break :blk editor_aa.hook();
                } else null,
                .script3 = if (argValue(args, "editor-shots")) |dir| .{
                    .dir = dir,
                    .select = @intCast(argInt(args, "editor-select", 9)),
                    .light = @intCast(argInt(args, "editor-light", 25)),
                    .context_file = argValue(args, "editor-context"),
                } else null,
            }));
        }
    } else if (in_editor) {
        std.debug.print("hero3d: this build has no editor (build with -Deditor=true)\n", .{});
        std.process.exit(2);
    }
    const code = e.app.run(app_game, app_config);
    if (show_trace) std.debug.print("{s}", .{trace_buf.written()});
    std.process.exit(code);
}

var trace_buf: std.Io.Writer.Allocating = undefined;
