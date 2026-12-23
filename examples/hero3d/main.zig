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
//!   zig build -Doptimize=ReleaseFast hero3d -- --skin-crowd=200 --distance=30 --bench=out.json --frames=300 --no-vsync   (200 animated characters with shadows, for the GPU time of skinning)
//!   zig build hero3d -- --lod-check                     (window: a camera backing away from a prop crosses its levels of detail with no pop)
//!   zig build hero3d -- --lod --distance-field=60 [--lod-bias=<f>] [--lod-threshold=<px>]   (levels on, the field of props; prints triangle counts)
//!   zig build hero3d -- --morph-check                       (window: morph targets at weights 0, 0.5 and 1, weights animated by hand and by a clip)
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
//! --no-shadows --no-vsync --unthrottled (macOS, with --no-vsync) --scene=<file> --graph=<file>
//! --report-startup --workers=<n> --msaa=1|2|4|8 (samples of the hdr and depth targets) --fxaa | --no-fxaa
//! --taa (temporal antialiasing, no MSAA unless --msaa) --render-scale=<f> (0.25 to 4: below 1 renders smaller and scales
//! up, above 1 supersamples) --debug=velocity, or --aa-graph for the graph alone: these load hero3d_aa.zon, which hero3d.zon does not have the passes for
//! --glow (glow of the scene's Environment, in hero3d_glow.zon) --glow-off (the stage in the graph, switched off) --glow-no-stage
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
//! with --ssr-steps=<n>, --ssr-half (half resolution) and --ssr-off (the stage in the graph, switched off): loads hero3d_ssr.zon;
//! --ssr-no-stage has the same pools and view with hero3d.zon (the baseline of a benchmark)
//! --ssr-check, with --ssr-ref for its reference shot (the rendered check of the reflections, window and GPU)
//! --ssil (screen space indirect lighting: a red wall and a shaded return wall beside the arch)
//! with --ssil-radius=<m>, --ssil-intensity=<f>, --ssil-half (half resolution) and --ssil-off (the stage in the graph, switched off):
//! loads hero3d_ssil.zon; --ssil-no-stage has the same walls and view with hero3d.zon (the baseline of a benchmark)
//! --ssil-check, with --ssil-ref for its reference shot (the rendered check of the indirect light, window and GPU)
//! --ssao-check (the rendered check of the ambient occlusion: thin occluders, creases, the debug view, a moving camera; window and GPU)
//! --sdfgi (a closed room lit through a window, with SDFGI on) with --sdfgi-off (the stage in the graph, switched off),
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
//! embers, --particles-off (the stage in the graph, switched off) and --particles-no-stage
//! (the same emitters with hero3d.zon, the baseline of a benchmark): loads hero3d_particles.zon
//! --particles-check, with --particles-ref for its reference shot and --particles-repeat for the second run (the rendered check of the
//! particles, window and GPU)
//! --trails (trails: an orb that wanders around the shrine, a swinging blade and a burst of sparks that all leave ribbons) with
//! --trails-amount=<n> for the number of sparks, --trails-off (the stage in the graph, switched off) and --trails-no-stage (the same
//! entities with hero3d.zon, the baseline of a benchmark): loads hero3d_particles.zon
//! --trails-check, with --trails-ref for its reference shot and --trails-repeat for the second run (the rendered check of the
//! trails, window and GPU)
//! --quality-check (gfx.setAntialiasing and gfx.setUpscaler through every mode on the default graph, window and GPU)
//! The assets are in `assets/` next to this file. `--assets=<folder>` points at another folder.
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
const shadow_bias_check = @import("shadow_bias_check.zig");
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
const ssr_turn_check = @import("ssr_turn_check.zig");
const ssil_check = @import("ssil_check.zig");
const ssao_check = @import("ssao_check.zig");
const particles_check = @import("particles_check.zig");
const trails_check = @import("trails_check.zig");
const sdfgi_check = @import("sdfgi_check.zig");
const streaming_check = @import("streaming_check.zig");
const shadow_check = @import("shadow_check.zig");
const debugdraw_check = @import("debugdraw_check.zig");
const distance_check = @import("distance_check.zig");
const skin_bench = @import("skin_bench.zig");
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
const render3d = e.render3d;
const tr = e.transform;
const text = e.text;
const c3 = e.camera3d;
const Vec3 = e.math3d.Vec3;
const Quat = e.math3d.Quat;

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
var shadow_bias_checker: ?shadow_bias_check.Check = null;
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
var ssr_turn_checker: ?ssr_turn_check.Check = null;
var ssil_checker: ?ssil_check.Check = null;
var ssao_checker: ?ssao_check.Check = null;
var sdfgi_checker: ?sdfgi_check.Check = null;
/// `--streaming`: the road of props with asset streaming on (`--streaming-off`: every model loaded).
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
var skin_crowd: u32 = 0;
/// `--occlusion-wall=<n>`: a wall in front of an n x n field of props (see `occlusion_check.spawnWall`).
var occlusion_wall: u32 = 0;
var self_failed = false;
var scene_override: ?[:0]const u8 = null;
var start_fp = false;
var opt_ticks: u32 = 0;
var show_trace = false;
var first_frame_stats: ?render3d.render.Stats = null;

fn fail(comptime fmt: []const u8, args: anytype) void {
    std.debug.print("hero3d: FAIL " ++ fmt ++ "\n", args);
    self_failed = true;
}

fn bindControls() void {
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

fn shutdownGame() void {
    render3d.render.shutdown();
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

fn tickGame(dt: f32) void {
    tick_count += 1;
    if (in_editor and !sim.playable()) return;
    if (!font_ready and tick_count == 4) loadFont();
    map.update();
    if (map.justPressed(.quit)) e.app.requestQuit(0);
    if (map.justPressed(.cam)) sim.setFirstPerson(!sim.firstPerson());
    if (map.justPressed(.mouse) and !gfx.headless) setMouse(!mouse_captured);
    if (map.justPressed(.debug)) {
        const n = @typeInfo(render3d.render.Debug).@"enum".field_names.len;
        render3d.settings.debug = @fromBackingInt(@intCast((@backingInt(render3d.settings.debug) + 1) % n));
    }
    if (ap) |*a| {
        a.step(sim);
        if (opt_spin) sim.world.get(c3.ThirdPersonOrbit, sim.orbit_cam).?.yaw += dt * 0.35;
    } else if (!selftest and point_check == null and aa_checker == null and env_checker == null and material_checker == null and roughness_checker == null and sky_checker == null and sky_shape_checker == null and fogstart_checker == null and shadow_bias_checker == null and fx_checker == null and volfog_checker == null and ssr_checker == null and ssr_turn_checker == null and ssil_checker == null and ssao_checker == null and sdfgi_checker == null and shadow_checker == null and streaming_checker == null and particles_checker == null and trails_checker == null) readControls();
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

fn renderGame(alpha: f32) void {
    frames += 1;
    const view = c3.viewAt(&sim.world, alpha);
    if (opt_debug_draw and !in_editor) debugShapes(&sim.world);
    if (frames == 1) first_frame_stats = render3d.render.stats;
    if (prof.enabled) {
        const s = render3d.render.stats;
        prof.counter("render3d.draws", s.draws);
        prof.counter("render3d.instances", s.instances);
        prof.counter("render3d.visible", s.visible);
        prof.counter("render3d.lights", s.lights);
        prof.counter("render3d.shadow_draws", s.shadow_draws);
        prof.counter("render3d.point_lights", s.point_lights);
        prof.counter("render3d.point_faces", s.point_faces);
        prof.counter("render3d.point_draws", s.point_draws);
        prof.counter("render3d.range_culled", s.range_culled);
        prof.counter("render3d.faded", s.faded);
        prof.counter("render3d.triangles", s.triangles);
        prof.counter("render3d.shadow_triangles", s.shadow_triangles);
        prof.counter("render3d.skin_meshes", s.skin_meshes);
        prof.counter("render3d.skin_vertices", s.skin_vertices);
        prof.counter("render3d.skin_shared", s.skin_shared);
        prof.counter("render3d.occlusion_culled", s.occlusion_culled);
        prof.counter("render3d.occluder_triangles", s.occluder_triangles);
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
    if (shadow_bias_checker) |*hc| if (hc.step(sim, frames, tick_count)) |code| e.app.requestQuit(code);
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
    if (ssr_turn_checker) |*sc| if (sc.step(sim, frames, tick_count)) |code| e.app.requestQuit(code);
    if (ssil_checker) |*sc| if (sc.step(sim, frames, tick_count)) |code| e.app.requestQuit(code);
    if (ssao_checker) |*sc| if (sc.step(sim, frames, tick_count)) |code| e.app.requestQuit(code);
    if (sdfgi_checker) |*sc| if (sc.step(sim, frames, tick_count)) |code| e.app.requestQuit(code);
    if (streaming_checker) |*sc| if (sc.step(sim, frames, tick_count)) |code| e.app.requestQuit(code);
    if (streaming_demo and streaming_checker == null and frames % 120 == 0) {
        const st = render3d.streaming.stats;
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
        const st = render3d.render.stats;
        std.debug.print("hero3d: lod: {d} triangles in the camera lists, {d} in the shadow lists, {d} draws\n", .{ st.triangles, st.shadow_triangles, st.draws });
    }
    if (occlusion_checker) |*oc| if (oc.step(sim, frames, tick_count)) |code| e.app.requestQuit(code);
    if (shot_path) |p| {
        // A shot waits for the simulation, not for a frame count: frames can outrun ticks at launch.
        if (shot_frame_at == 0 and tick_count >= shot_tick and frames > 2) {
            shot_frame_at = frames;
            gfx.requestScreenshot(p);
            const st = render3d.render.stats;
            std.debug.print("hero3d: view ({d:.2}, {d:.2}, {d:.2}) hero ({d:.2}, {d:.2}, {d:.2})\n", .{ view.pos.x, view.pos.y, view.pos.z, sim.heroPos().x, sim.heroPos().y, sim.heroPos().z });
            std.debug.print("hero3d: shot: {d} entities, {d} visible, {d} draws ({d} instances), {d} shadow draws, {d} lights ({d} point shadows, {d} faces)\n", .{ st.entities, st.visible, st.draws, st.instances, st.shadow_draws, st.lights, st.point_lights, st.point_faces });
        }
        if (shot_frame_at != 0 and frames == shot_frame_at + 8) e.app.requestQuit(0);
    }
    if (opt_sdfgi_moving_light or opt_sdfgi_teleport) sdfgiBenchStep();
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
var opt_tonemap: ?render3d.environment.Tonemap = null;
var opt_tonemap_white: ?f32 = null;
var opt_glow_off = false;
var opt_glow_blend: ?render3d.environment.GlowBlend = null;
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
var opt_dof_shape: ?e.camera3d.BokehShape = null;
var opt_dof_quality: ?e.camera3d.BokehQuality = null;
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
var opt_sdfgi_debug: ?render3d.render.Debug = null;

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
    if (skin_crowd > 0) skin_bench.spawnCrowd(&sim.world, skin_crowd);
    if (occlusion_wall > 0) occlusion_check.spawnWall(&sim.world, occlusion_wall);
    if (particles_graph and particles_checker == null and trails_checker == null) particlesAntialiasing();
    if (particles_demo and particles_checker == null) particlesDemo();
    if (trails_demo and trails_checker == null) trailsDemo();
    if (opt_particles_off or opt_trails_off) _ = gfx.setStage(.particles, false) catch {};
    if (opt_ssr_off) gfx.setStage(.ssr, false) catch {};
    if (opt_glow_off) gfx.setStage(.glow, false) catch {};
    if (opt_ssil_off) gfx.setStage(.ssil, false) catch {};
    if (opt_sdfgi_off) gfx.setStage(.sdfgi, false) catch {};
    if (opt_no_fog) if (game.byName(&sim.world, "environment")) |ent| {
        if (sim.world.get(render3d.Environment, ent)) |env| env.fog = false;
    };
}

/// `--volumetric`: thin fog that hangs low, a low sun behind the arch facing the camera so beams show through
/// the arch and between the pillars, darker ambient light, and a fog volume around the shrine lit by its lights.
/// The scene file stays as it is.
fn volumetricDemo() void {
    if (game.byName(&sim.world, "environment")) |ent| {
        if (sim.world.get(render3d.Environment, ent)) |env| {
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
        if (sim.world.get(render3d.PointLight3D, ent)) |l| l.volumetric_fog_energy = 0.3;
    };
    for ([_][]const u8{ "shrine spot a", "shrine spot b" }) |name| if (game.byName(&sim.world, name)) |ent| {
        if (sim.world.get(render3d.SpotLight3D, ent)) |l| l.volumetric_fog_energy = 0.3;
    };
    const shrine = game.byName(&sim.world, "shrine") orelse return;
    const at = (tr.world3D(&sim.world, shrine) orelse return).pos;
    _ = sim.world.spawn(.{
        tr.Transform3D{ .pos = at.add(Vec3.v(0, 1.6, 0)) },
        render3d.FogVolume{ .shape = .ellipsoid, .size = Vec3.v(5, 3.5, 5), .density = 0.12, .albedo = m.Color.fromLinear(1, 0.8, 0.55), .edge_fade = 0.7 },
    });
}

/// `--ssr`: two pools between the camera and the arch, one polished and one satin, so the arch, the pillars and
/// the hero show in them, sharp in the first and blurred in the second. The scene file stays as it is.
fn ssrDemo() void {
    if (game.byName(&sim.world, "environment")) |ent| {
        if (sim.world.get(render3d.Environment, ent)) |env| {
            env.ssr_half_resolution = opt_ssr_half;
            if (opt_ssr_steps) |n| env.ssr_max_steps = n;
        }
    }
    _ = sim.world.spawn(.{
        tr.Transform3D{ .pos = Vec3.v(-3.3, 0.015, -4.4), .scale = Vec3.v(6.5, 0.03, 7.6) },
        render3d.Mesh3D{ .mesh = "builtin:cube", .material = "materials/pool.material", .cast_shadows = false },
    });
    _ = sim.world.spawn(.{
        tr.Transform3D{ .pos = Vec3.v(3.3, 0.015, -4.4), .scale = Vec3.v(6.5, 0.03, 7.6) },
        render3d.Mesh3D{ .mesh = "builtin:cube", .material = "materials/pool_satin.material", .cast_shadows = false },
    });
}

/// `--dof`: the cameras blur what is more than 8 m away, from 8 to 20 m, a little more than the default amount (`--dof-off`
/// leaves the blur off, `--dof-near` blurs what is within 1.2 m of the camera too).
fn dofDemo() void {
    for ([_][]const u8{ "orbit camera", "first person camera" }) |name| {
        const ent = game.byName(&sim.world, name) orelse continue;
        const cam = sim.world.get(e.camera3d.Camera3D, ent) orelse continue;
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
        if (sim.world.get(render3d.Environment, ent)) |env| {
            if (opt_tonemap) |c| env.tonemap = c;
            if (opt_tonemap_white) |w| env.tonemap_white = w;
        }
    }
}

/// `--exposure`: both cameras follow the brightness of the image (`--exposure-off` leaves them as they are).
fn exposureDemo() void {
    for ([_][]const u8{ "orbit camera", "first person camera" }) |name| {
        const ent = game.byName(&sim.world, name) orelse continue;
        const cam = sim.world.get(e.camera3d.Camera3D, ent) orelse continue;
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
    const D = render3d.Decal;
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

fn glowDemo() void {
    if (game.byName(&sim.world, "environment")) |ent| {
        if (sim.world.get(render3d.Environment, ent)) |env| {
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
        if (sim.world.get(render3d.DirectionalLight3D, ent)) |l| l.intensity = 1.2;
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
        render3d.Mesh3D{ .mesh = "builtin:cube", .material = if (l.cool) "materials/glow_lamp_cool.material" else "materials/glow_lamp_warm.material", .cast_shadows = false },
    });
}

/// `--ssil`: a red wall behind the hero in full sun, a pale floor in front of it and a pale wall at its left end in the
/// shade, so the floor and the shaded wall take the red light the wall bounces. The scene file stays as it is.
fn ssilDemo() void {
    if (game.byName(&sim.world, "environment")) |ent| {
        if (sim.world.get(render3d.Environment, ent)) |env| {
            env.ssil_half_resolution = opt_ssil_half;
            if (opt_ssil_radius) |r| env.ssil_radius = r;
            if (opt_ssil_intensity) |k| env.ssil_intensity = k;
        }
    }
    const white = "materials/ssil_white.material";
    _ = sim.world.spawn(.{
        tr.Transform3D{ .pos = Vec3.v(-2.5, 0, -5.6), .scale = Vec3.v(7, 3, 0.3) },
        render3d.Mesh3D{ .mesh = "builtin:cube", .material = "materials/ssil_red.material" },
    });
    _ = sim.world.spawn(.{
        tr.Transform3D{ .pos = Vec3.v(-5.85, 0, -3.4), .scale = Vec3.v(0.3, 3, 4.6) },
        render3d.Mesh3D{ .mesh = "builtin:cube", .material = white },
    });
    _ = sim.world.spawn(.{
        tr.Transform3D{ .pos = Vec3.v(-2.5, 0, -3.3), .scale = Vec3.v(7, 0.03, 4.4) },
        render3d.Mesh3D{ .mesh = "builtin:cube", .material = white, .cast_shadows = false },
    });
}

/// `--trails`: a glowing orb that wanders around the shrine, a blade that swings through the air at the speed of a sword, a
/// burst of sparks with trails, all at dusk so the added light shows. `--trails-off` switches the stage off and
/// `--trails-no-stage` runs the same on hero3d.zon.
fn trailsDemo() void {
    if (game.byName(&sim.world, "environment")) |ent| {
        if (sim.world.get(render3d.Environment, ent)) |env| {
            env.energy = 0.12;
            env.ambient_energy = 0.8;
        }
    }
    if (game.byName(&sim.world, "sun")) |ent| {
        if (sim.world.get(render3d.DirectionalLight3D, ent)) |l| l.intensity *= 0.12;
    }
    const shrine = game.byName(&sim.world, "shrine") orelse return;
    trails_center = (tr.world3D(&sim.world, shrine) orelse return).pos.add(Vec3.v(0, 1.4, 0));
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
        render3d.Trail3D{ .lifetime = 1.6, .look = .{ .width = 0.22, .color_ramp = cyan, .blend = .additive, .energy = 5 } },
    });
    trails_orbs[1] = sim.world.spawn(.{
        tr.Transform3D{ .pos = trails_center },
        render3d.Trail3D{ .lifetime = 0.35, .look = .{ .width = 0.5, .width_curve = .{ 0.4, 1, 0.8, 0 }, .color_ramp = gold, .blend = .additive, .energy = 6 } },
    });
    _ = sim.world.spawn(.{
        tr.Transform3D{ .pos = trails_center.add(Vec3.v(0, 0.2, 0)) },
        render3d.GpuParticles3D{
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
                .spread_deg = 60,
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
        if (sim.world.get(render3d.Environment, ent)) |env| {
            env.energy = 0.12;
            env.ambient_energy = 0.8;
        }
    }
    if (game.byName(&sim.world, "sun")) |ent| {
        if (sim.world.get(render3d.DirectionalLight3D, ent)) |l| l.intensity *= 0.12;
    }
    const shrine = game.byName(&sim.world, "shrine") orelse return;
    const at = (tr.world3D(&sim.world, shrine) orelse return).pos;
    const ember_ramp = [4]m.Color{
        m.Color.fromLinear(0.6, 0.15, 0.02).withAlpha(0),
        m.Color.fromLinear(1.0, 0.45, 0.08).withAlpha(0.9),
        m.Color.fromLinear(0.9, 0.18, 0.03).withAlpha(0.6),
        m.Color.fromLinear(0.3, 0.04, 0.01).withAlpha(0),
    };
    _ = sim.world.spawn(.{
        tr.Transform3D{ .pos = at.add(Vec3.v(0, 1.4, 0)) },
        render3d.GpuParticles3D{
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
                .spread_deg = 40,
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
        render3d.GpuParticles3D{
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
                .spread_deg = 18,
                .initial_velocity_min = 0.15,
                .initial_velocity_max = 0.35,
                .gravity = Vec3.v(0.04, 0.02, 0),
                .damping_min = 0.02,
                .damping_max = 0.05,
                .turbulence_strength = 0.25,
                .turbulence_scale = 0.25,
                .turbulence_speed = 0.08,
                .angle_min_deg = 0,
                .angle_max_deg = 360,
                .angular_velocity_min_deg = -5,
                .angular_velocity_max_deg = 5,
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
        render3d.GpuParticles3D{
            .amount = 300,
            .lifetime = 1.6,
            .blend = .additive,
            .billboard = .stretched,
            .size = .{ .x = 0.02, .y = 0.025 },
            .stretch = 0.06,
            .energy = 6,
            .process = .{
                .direction = Vec3.v(0, 1, 0),
                .spread_deg = 18,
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
        render3d.ParticleCollider{ .shape = .plane },
    });
}

/// `--sdfgi`: the scene's Environment is as the room file has it, with the command line's changes.
fn sdfgiDemo() void {
    if (game.byName(&sim.world, "environment")) |ent| {
        if (sim.world.get(render3d.Environment, ent)) |env| {
            if (opt_sdfgi_cascades) |n| env.sdfgi_cascades = n;
            if (opt_sdfgi_bounce) |b| env.sdfgi_bounce_feedback = b;
            if (opt_sdfgi_rays) |n| env.sdfgi_probe_ray_count = n;
            if (opt_sdfgi_warmup) |n| env.sdfgi_warmup_sweeps = n;
            if (opt_sdfgi_normal_bias) |b| env.sdfgi_normal_bias = b;
        }
    }
    if (opt_sdfgi_debug) |d| render3d.settings.debug = d;
    if (opt_sdfgi_moving_light) sdfgi_light = sim.world.spawn(.{
        tr.Transform3D{ .pos = Vec3.v(3, 1.2, -3) },
        render3d.PointLight3D{ .intensity = 40, .range = 6, .cast_shadows = false },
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
    const hero_anim = sim.world.get(render3d.Animator3D, sim.hero).?;
    const mr = sim.world.get(render3d.Mesh3D, sim.hero).?;
    if (tick_count == 90) {
        if (mr.rt.asset == render3d.assets.invalid) fail("the hero's model was not loaded", .{});
        const a = render3d.assets.get(mr.rt.asset);
        if (a.model.meshes.len != 3 or a.model.skin == null or a.model.skin.?.joints.len != 45) fail("hero.glb is not what the art folder promises", .{});
        if (!std.mem.eql(u8, hero_anim.currentName(&a.model), "Idle-loop")) fail("the hero is not idling: '{s}'", .{hero_anim.currentName(&a.model)});
        const hero_rows = render3d.anim.palettes.current(hero_anim);
        const palette_moved = hero_rows != null and !std.mem.eql(u8, std.mem.asBytes(&hero_rows.?[3]), std.mem.asBytes(&render3d.anim.identity_rows));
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
        const a = render3d.assets.get(mr.rt.asset);
        if (!std.mem.eql(u8, hero_anim.currentName(&a.model), "Run-loop")) fail("running did not switch the clip: '{s}'", .{hero_anim.currentName(&a.model)});
        const view = c3.current(&sim.world);
        render3d.render.beginFrame(&sim.world, view, 1);
        const s = render3d.render.stats;
        if (s.visible < 10) fail("only {d} entities visible", .{s.visible});
        if (s.lights < 15) fail("only {d} lights in view", .{s.lights});
        var shadowed_points: u32 = 0;
        var pit = sim.world.query(.{render3d.PointLight3D}).chunks();
        while (pit.next()) |ch| for (ch.slice(render3d.PointLight3D)) |pl| {
            if (pl.cast_shadows) shadowed_points += 1;
        };
        if (shadowed_points < 1) fail("no point light casts shadows", .{});
        if (render3d.render.frame.n_point_shadows > render3d.lights.max_point_shadows) fail("{d} point shadow slots", .{render3d.render.frame.n_point_shadows});
        const sun = render3d.render.frame.sun orelse return fail("no sun", .{});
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
    const Model = render3d.model.Model;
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
        const none = render3d.model.none;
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
    const saved = e.scene.dupeZ(alloc, out.written()) catch return fail("out of memory", .{});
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
    for (0..3) |_| renderGame(1);
    drawHud(undefined);
    if (render3d.render.stats.entities == 0) fail("the hero-less tab drew nothing", .{});
}

fn needWindow(headless: bool, name: []const u8) void {
    if (!headless) return;
    std.debug.print("hero3d: --{s} needs a window\n", .{name});
    std.process.exit(2);
}

fn wantSsil(f: Game.Flags) bool {
    return f.ssil or f.ssil_no_stage or f.ssil_off or f.ssil_half or f.ssil_radius != null or f.ssil_intensity != null;
}

fn wantDof(f: Game.Flags) bool {
    return f.dof or f.dof_no_stage or f.dof_off or f.dof_near or f.dof_amount != null or f.dof_shape != null or f.dof_quality != null;
}

fn wantGlow(f: Game.Flags) bool {
    return f.glow or f.glow_no_stage or f.glow_off or f.glow_blend != null or f.glow_intensity != null or f.glow_levels > 0;
}

fn wantExposure(f: Game.Flags) bool {
    return f.exposure or f.exposure_no_stage or f.exposure_off or f.exposure_multiplier != null or f.exposure_speed != null or f.exposure_scale != null;
}

fn wantSsr(f: Game.Flags) bool {
    return f.ssr or f.ssr_no_stage or f.ssr_off or f.ssr_half or f.ssr_steps > 0;
}

fn wantParticles(f: Game.Flags) bool {
    return f.particles or f.particles_no_stage or f.particles_off;
}

fn wantSdfgi(f: Game.Flags) bool {
    return f.sdfgi or f.sdfgi_no_stage or f.sdfgi_off or f.sdfgi_cascades > 0 or f.sdfgi_bounce != null or f.sdfgi_rays != null or f.sdfgi_moving_light or f.sdfgi_teleport or f.sdfgi_warmup != null or f.sdfgi_normal_bias != null or f.sdfgi_debug != null;
}

const Graphs = struct {
    particles: bool = false,
    exposure: bool = false,
    dof: bool = false,
    glow: bool = false,
    sky: bool = false,
    sdfgi: bool = false,
    ssil: bool = false,
    ssr: bool = false,
    volumetric: bool = false,
    smaa: bool = false,
    fsr2: bool = false,
    aa: bool = false,
};

fn graphsOf(f: Game.Flags) Graphs {
    var g: Graphs = .{};
    const trails_on = f.trails_check or f.trails_ref or f.trails_repeat;
    const particles_on = f.particles_check or f.particles_ref or f.particles_repeat;
    const trails_wanted = f.trails or f.trails_no_stage or f.trails_off;
    g.particles = (wantParticles(f) and !f.particles_no_stage) or (particles_on and !f.particles_ref);
    if (trails_on) g.particles = !f.trails_ref;
    if (trails_wanted and !f.trails_no_stage) g.particles = true;
    g.exposure = (wantExposure(f) and !f.exposure_no_stage) or (f.exposure_check and !f.exposure_ref);
    g.dof = (wantDof(f) and !f.dof_no_stage) or (f.dof_check and !f.dof_ref);
    g.glow = (wantGlow(f) and !f.glow_no_stage) or (f.glow_check and !f.glow_ref);
    g.sky = f.sky_check or f.fogstart_check;
    g.sdfgi = (wantSdfgi(f) and !f.sdfgi_no_stage) or (f.sdfgi_check and !f.sdfgi_ref);
    g.ssil = (wantSsil(f) and !f.ssil_no_stage) or (f.ssil_check and !f.ssil_ref);
    g.ssr = (wantSsr(f) and !f.ssr_no_stage) or (f.ssr_check and !f.ssr_ref) or f.ssr_turn_check;
    g.volumetric = f.volumetric or (f.volfog_check and !f.volfog_ref);
    g.smaa = f.smaa or f.smaa_preset != null or f.smaa_threshold != null or f.no_smaa or f.smaa_check;
    g.fsr2 = !g.smaa and (f.fsr2 or f.fsr2_quality != null or f.no_fsr2 or f.fsr2_check);
    const velocity = if (f.debug) |d| std.mem.eql(u8, d, "velocity") else false;
    g.aa = !g.smaa and !g.fsr2 and (f.taa or f.editor_taa_check or f.render_scale != null or velocity or f.taa_check or f.taa_sharpen_check or f.taa_motion_check or f.distance_check or f.lod_check or f.skin256_check or f.influence8_check or f.morph_check or f.aa_graph);
    return g;
}

fn graphFile(f: Game.Flags) []const u8 {
    const g = graphsOf(f);
    if (g.particles) return "hero3d_particles.zon";
    if (g.exposure) return "hero3d_exposure.zon";
    if (g.dof) return "hero3d_dof.zon";
    if (g.glow) return "hero3d_glow.zon";
    if (g.sky) return "hero3d_sky.zon";
    if (g.sdfgi) return "hero3d_sdfgi.zon";
    if (g.ssil) return "hero3d_ssil.zon";
    if (g.ssr) return "hero3d_ssr.zon";
    if (g.volumetric) return "hero3d_volumetric.zon";
    if (g.smaa) return "hero3d_smaa.zon";
    if (g.fsr2) return "hero3d_fsr2.zon";
    if (g.aa) return "hero3d_aa.zon";
    return "hero3d.zon";
}

fn useAssets(ctx: *e.app.Ctx) void {
    if (ctx.flags.assets) |dir| {
        e.fileio.setAssetRoot(dir);
    } else if (!e.fileio.useDefaultAssetRoot()) {
        std.debug.print("hero3d: cannot find the assets (run from the repository root or pass --assets=<dir>)\n", .{});
        std.process.exit(2);
    }
    if (!e.fileio.assetExists("hero.glb") or !e.fileio.assetExists("fonts/Cormorant.ttf")) {
        std.debug.print("hero3d: the asset folder needs hero.glb and fonts/Cormorant.ttf\n", .{});
        std.process.exit(2);
    }
}

fn applyAnimLod(f: Game.Flags) void {
    if (f.anim_lod_off) {
        render3d.anim_lod.defaults = render3d.anim_lod.off;
    } else {
        render3d.anim_lod.defaults = .{
            .rate_lod = !f.no_anim_rate,
            .interpolate = !f.anim_lod_hold,
            .budget = f.anim_budget,
            .share_poses = !f.no_anim_share,
            .skip_hidden = !f.no_anim_skip_hidden,
        };
    }
}

/// `--autopilot-check`: the same seed twice, then with every worker count, must give one trace.
fn autopilotCheck(f: Game.Flags) u8 {
    const seed: u64 = f.seed;
    const ticks = f.ticks orelse 1500;
    gfx.headless = true;
    const gpa = e.fileio.alloc;
    const runs = [_]?u32{ 0, 0, null };
    var first: ?autopilot.Result = null;
    defer if (first) |r| gpa.free(r.trace);
    var ok = true;
    for (runs, 0..) |workers, i| {
        var tick_log: std.Io.Writer.Allocating = .init(gpa);
        defer tick_log.deinit();
        const want_log = i == 0 and f.tick_hash != null;
        const r = autopilot.run(gpa, seed, ticks, workers, null, if (want_log) &tick_log.writer else null) catch |err| {
            std.debug.print("hero3d: autopilot failed: {s}\n", .{@errorName(err)});
            return 1;
        };
        defer if (i != 0) gpa.free(r.trace);
        if (want_log) {
            var pbuf: [512]u8 = undefined;
            const zp = std.fmt.bufPrintSentinel(&pbuf, "{s}", .{f.tick_hash.?}, 0) catch return 1;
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
    for ([_]struct { flag: []const u8, value: ?[:0]const u8, got: u64 }{
        .{ .flag = "expect-hash", .value = f.expect_hash, .got = first.?.hash },
        .{ .flag = "expect-state", .value = f.expect_state, .got = first.?.state },
    }) |pin| {
        const v = pin.value orelse continue;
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

const Game = struct {
    pub const Flags = struct {
        scene_check: bool = false,
        editor_ids: bool = false,
        selftest: bool = false,
        anim_check: bool = false,
        animgraph_check: bool = false,
        animlod_check: bool = false,
        attach_check: bool = false,
        nav_check: bool = false,
        nav_bake: ?[:0]const u8 = null,
        animlod_bench: u32 = 0,
        animlod_only: ?[:0]const u8 = null,
        animlod_workers: ?[:0]const u8 = null,

        autopilot: bool = false,
        autopilot_check: bool = false,
        seed: u32 = 1,
        ticks: ?u32 = null,
        trace: bool = false,
        tick_hash: ?[:0]const u8 = null,
        expect_hash: ?[:0]const u8 = null,
        expect_state: ?[:0]const u8 = null,

        anim_lod_off: bool = false,
        no_anim_rate: bool = false,
        anim_lod_hold: bool = false,
        anim_budget: u32 = 0,
        no_anim_share: bool = false,
        no_anim_skip_hidden: bool = false,

        scene: ?[:0]const u8 = null,
        workers: ?u32 = null,
        spin: bool = false,
        walk: bool = false,
        shot: ?[:0]const u8 = null,
        shot_tick: u32 = 70,
        run_frames: u32 = 0,
        view: enum { orbit, fp } = .orbit,
        yaw: ?f32 = null,
        pitch: ?f32 = null,
        distance: ?f32 = null,
        hero_at: ?[:0]const u8 = null,
        debug: ?[:0]const u8 = null,
        debug_draw: bool = false,
        no_shadows: bool = false,
        no_point_shadows: bool = false,
        no_ssao: bool = false,
        no_fog: bool = false,
        texture_size: u32 = 0,

        msaa: u8 = 0,
        fxaa: bool = false,
        no_fxaa: bool = false,
        taa: bool = false,
        aa_graph: bool = false,
        render_scale: ?f32 = null,
        fsr2: bool = false,
        fsr2_quality: ?enum { quality, balanced, performance, ultra } = null,
        no_fsr2: bool = false,
        smaa: bool = false,
        smaa_preset: ?enum { low, medium, high, ultra } = null,
        smaa_threshold: ?f32 = null,
        no_smaa: bool = false,

        distance_field: u32 = 0,
        skin_crowd: u32 = 0,
        draw_distance: ?f32 = null,
        draw_fade: ?f32 = null,
        shadow_distance: ?f32 = null,
        lod: bool = false,
        lod_bias: ?f32 = null,
        lod_threshold: ?f32 = null,
        lod_shadow_scale: ?f32 = null,
        occlusion_wall: u32 = 0,
        occlusion_culling: bool = false,
        occlusion_width: u32 = 0,
        occlusion_triangles: u32 = 0,
        no_roughness_limiter: bool = false,
        roughness_amount: ?f32 = null,
        roughness_limit: ?f32 = null,

        glow: bool = false,
        glow_off: bool = false,
        glow_no_stage: bool = false,
        glow_blend: ?render3d.environment.GlowBlend = null,
        glow_intensity: ?f32 = null,
        glow_levels: u32 = 0,
        dof: bool = false,
        dof_off: bool = false,
        dof_no_stage: bool = false,
        dof_near: bool = false,
        dof_shape: ?e.camera3d.BokehShape = null,
        dof_quality: ?e.camera3d.BokehQuality = null,
        dof_amount: ?f32 = null,
        exposure: bool = false,
        exposure_off: bool = false,
        exposure_no_stage: bool = false,
        exposure_multiplier: ?f32 = null,
        exposure_speed: ?f32 = null,
        exposure_scale: ?f32 = null,
        tonemap: ?render3d.environment.Tonemap = null,
        tonemap_white: ?f32 = null,
        volumetric: bool = false,
        no_volfog_temporal: bool = false,
        volfog_density: ?f32 = null,
        volfog_grid: ?[:0]const u8 = null,
        ssr: bool = false,
        ssr_off: bool = false,
        ssr_half: bool = false,
        ssr_no_stage: bool = false,
        ssr_steps: u32 = 0,
        ssil: bool = false,
        ssil_off: bool = false,
        ssil_half: bool = false,
        ssil_no_stage: bool = false,
        ssil_radius: ?f32 = null,
        ssil_intensity: ?f32 = null,
        sdfgi: bool = false,
        sdfgi_off: bool = false,
        sdfgi_no_stage: bool = false,
        sdfgi_cascades: u32 = 0,
        sdfgi_bounce: ?f32 = null,
        sdfgi_rays: ?u32 = null,
        sdfgi_moving_light: bool = false,
        sdfgi_teleport: bool = false,
        sdfgi_warmup: ?u32 = null,
        sdfgi_normal_bias: ?f32 = null,
        sdfgi_debug: ?enum { gi, cascades } = null,
        particles: bool = false,
        particles_off: bool = false,
        particles_no_stage: bool = false,
        particles_amount: u32 = 0,
        trails: bool = false,
        trails_off: bool = false,
        trails_no_stage: bool = false,
        trails_amount: u32 = 0,
        decals: bool = false,
        decals_n: u32 = 0,
        streaming: bool = false,
        streaming_off: bool = false,
        streaming_budget: ?f32 = null,

        point_shadow_check: bool = false,
        shadow_check: bool = false,
        debugdraw_check: bool = false,
        distance_check: bool = false,
        lod_check: bool = false,
        lod_mutation: ?lod_check.Mutation = null,
        skin256_check: bool = false,
        skin256_mutation: ?skin256_check.Mutation = null,
        influence8_check: bool = false,
        influence8_mutation: ?influence8_check.Mutation = null,
        morph_check: bool = false,
        morph_mutation: ?morph_check.Mutation = null,
        occlusion_check: bool = false,
        aa_check: bool = false,
        env_check: bool = false,
        roughness_check: bool = false,
        material_check: bool = false,
        sky_check: bool = false,
        sky_shape_check: bool = false,
        fogstart_check: bool = false,
        shadow_bias_check: bool = false,
        sun_atlas: u32 = 4096,
        fx_check: bool = false,
        taa_check: bool = false,
        taa_sharpen_check: bool = false,
        taa_motion_check: bool = false,
        fsr2_check: bool = false,
        smaa_check: bool = false,
        smaa_ref: bool = false,
        quality_check: bool = false,
        volfog_check: bool = false,
        volfog_ref: bool = false,
        ssr_check: bool = false,
        ssr_ref: bool = false,
        ssr_turn_check: bool = false,
        ssao_check: bool = false,
        ssil_check: bool = false,
        ssil_ref: bool = false,
        decal_check: bool = false,
        dof_check: bool = false,
        dof_ref: bool = false,
        glow_check: bool = false,
        glow_ref: bool = false,
        exposure_check: bool = false,
        exposure_ref: bool = false,
        particles_check: bool = false,
        particles_ref: bool = false,
        particles_repeat: bool = false,
        trails_check: bool = false,
        trails_ref: bool = false,
        trails_repeat: bool = false,
        sdfgi_check: bool = false,
        sdfgi_ref: bool = false,
        streaming_check: bool = false,
        streaming_ref: bool = false,

        editor_taa_check: bool = false,
        editor_aa_check: bool = false,
        editor_aa_focus: ?[:0]const u8 = null,
        editor_aa_shot: ?[:0]const u8 = null,
        editor_nav_check: bool = false,
        editor_nav_shots: ?[:0]const u8 = null,
        editor_shots: ?[:0]const u8 = null,
        editor_select: u32 = 9,
        editor_light: u32 = 25,
        editor_context: ?[:0]const u8 = null,
    };

    pub fn tool(ctx: *e.app.Ctx, f: Flags) ?u8 {
        if (ctx.flags.scene_fmt) |path| {
            game.format(e.fileio.alloc, path) catch |err| {
                std.debug.print("hero3d: cannot format {s}: {s}\n", .{ path, @errorName(err) });
                return 1;
            };
            return 0;
        }
        if (f.editor_ids) return @import("ids_check.zig").run();
        if (f.scene_check) {
            const bad = game.check(e.fileio.alloc);
            if (bad == 0) std.debug.print("hero3d: scene and prefabs are canonical\n", .{});
            return if (bad == 0) 0 else 1;
        }
        const headless_check = f.autopilot_check or f.anim_check or f.animlod_check or f.attach_check or f.animlod_bench > 0 or f.animgraph_check or f.nav_check or f.nav_bake != null;
        if (!headless_check) return null;
        useAssets(ctx);
        applyAnimLod(f);
        if (f.autopilot_check) return autopilotCheck(f);
        gfx.headless = true;
        if (f.anim_check) return @import("anim_check.zig").run(e.fileio.alloc);
        if (f.animlod_check) return @import("animlod_check.zig").run(e.fileio.alloc);
        if (f.attach_check) return @import("attach_check.zig").run(e.fileio.alloc);
        if (f.animlod_bench > 0) return @import("animlod_check.zig").bench(e.fileio.alloc, @intCast(f.animlod_bench), f.animlod_only, f.animlod_workers);
        if (f.animgraph_check) return @import("animgraph_check.zig").run(e.fileio.alloc);
        if (f.nav_check) return @import("nav_check.zig").run(e.fileio.alloc);
        const bake = f.nav_bake.?;
        return @import("nav_check.zig").bake(e.fileio.alloc, if (bake.len == 0) null else bake);
    }

    pub fn wantsShots(f: Flags) bool {
        return f.shot != null or f.point_shadow_check or f.shadow_check or f.occlusion_check or f.lod_check or f.debugdraw_check or f.skin256_check or f.influence8_check or f.morph_check or f.distance_check or f.particles_check or f.particles_ref or f.particles_repeat or f.trails_check or f.trails_ref or f.trails_repeat or f.streaming_check or f.streaming_ref or f.aa_check or f.env_check or f.material_check or f.roughness_check or f.sky_check or f.sky_shape_check or f.fogstart_check or f.shadow_bias_check or f.fx_check or f.taa_check or f.taa_sharpen_check or f.taa_motion_check or f.glow_check or f.glow_ref or f.dof_check or f.dof_ref or f.decal_check or f.exposure_check or f.exposure_ref or f.fsr2_check or f.smaa_check or f.smaa_ref or f.quality_check or f.volfog_check or f.volfog_ref or f.ssr_check or f.ssr_turn_check or f.ssr_ref or f.ssil_check or f.ssil_ref or f.sdfgi_check or f.sdfgi_ref;
    }

    pub fn graphName(_: *e.app.Ctx, f: Flags) []const u8 {
        return graphFile(f);
    }

    pub fn configure(cfg: *e.app.Config, _: Flags) void {
        cfg.title = "hero3d";
    }

    pub fn init(_: *Game, ctx: *e.app.Ctx, f: Flags) !void {
        const headless = ctx.flags.headless;
        useAssets(ctx);
        applyAnimLod(f);
        selftest = f.selftest;
        if (selftest and !headless) {
            std.debug.print("hero3d: --selftest needs --headless\n", .{});
            std.process.exit(2);
        }
        opt_spin = f.spin;
        opt_walk = f.walk;
        shot_path = f.shot;
        shot_tick = f.shot_tick;
        if (f.point_shadow_check) {
            needWindow(headless, "point-shadow-check");
            point_check = .{};
            scene_override = point_shadow_check.scene_text;
        }
        if (f.shadow_check) {
            needWindow(headless, "shadow-check");
            shadow_checker = .{};
            scene_override = shadow_check.scene_text;
        }
        opt_debug_draw = f.debug_draw;
        if (f.debugdraw_check) {
            needWindow(headless, "debugdraw-check");
            debugdraw_checker = .{};
            scene_override = debugdraw_check.scene_text;
        }
        if (f.distance_check) {
            needWindow(headless, "distance-check");
            distance_checker = .{};
            scene_override = distance_check.scene_text;
        }
        if (f.lod or f.lod_check) {
            render3d.lod.settings.enabled = true;
            lod_demo = true;
        }
        if (f.lod_bias) |v| render3d.lod.settings.bias = v;
        if (f.lod_threshold) |v| render3d.lod.settings.threshold_px = v;
        if (f.lod_shadow_scale) |v| render3d.lod.settings.shadow_scale = v;
        if (f.lod_check) {
            needWindow(headless, "lod-check");
            lod_checker = .{};
            scene_override = lod_check.scene_text;
            if (f.lod_mutation) |mu| lod_check.mutation = mu;
        }
        if (f.skin256_check) {
            needWindow(headless, "skin256-check");
            skin256_checker = .{};
            scene_override = skin256_check.scene_text;
            if (f.skin256_mutation) |mu| skin256_check.mutation = mu;
        }
        if (f.influence8_check) {
            needWindow(headless, "influence8-check");
            influence8_checker = .{};
            scene_override = influence8_check.scene_text;
            if (f.influence8_mutation) |mu| influence8_check.mutation = mu;
        }
        if (f.morph_check) {
            needWindow(headless, "morph-check");
            morph_checker = .{};
            scene_override = morph_check.scene_text;
            if (f.morph_mutation) |mu| morph_check.mutation = mu;
        }
        if (f.occlusion_check) {
            needWindow(headless, "occlusion-check");
            occlusion_checker = .{};
            scene_override = occlusion_check.scene_text;
        }
        occlusion_wall = @intCast(f.occlusion_wall);
        if (f.occlusion_culling) render3d.settings.occlusion_culling = true;
        if (f.occlusion_width > 0) render3d.settings.occlusion_width = @intCast(f.occlusion_width);
        if (f.occlusion_triangles > 0) render3d.settings.occlusion_triangles = @intCast(f.occlusion_triangles);
        if (f.distance_field > 0) distance_field = .{
            .n = @intCast(f.distance_field),
            .draw_end = f.draw_distance orelse 0,
            .fade = f.draw_fade orelse 0,
            .shadow = f.shadow_distance orelse 0,
        };
        skin_crowd = f.skin_crowd;
        run_frames = @intCast(f.run_frames);
        if (f.aa_check) {
            needWindow(headless, "aa-check");
            aa_checker = .{ .set = aaSetter };
            scene_override = aa_check.scene_text;
        }
        if (f.env_check) {
            needWindow(headless, "env-check");
            env_checker = .{};
            scene_override = env_check.scene_text;
        }
        if (f.no_roughness_limiter) render3d.settings.roughness_limiter = false;
        if (f.roughness_amount) |a| render3d.settings.roughness_limiter_amount = a;
        if (f.roughness_limit) |l| render3d.settings.roughness_limiter_limit = l;
        if (f.roughness_check) {
            needWindow(headless, "roughness-check");
            roughness_checker = .{};
            scene_override = roughness_check.scene_text;
        }
        if (f.material_check) {
            needWindow(headless, "material-check");
            material_checker = .{};
            scene_override = material_check.scene_text;
        }
        if (f.sky_check) {
            needWindow(headless, "sky-check");
            sky_checker = .{};
            scene_override = sky_check.scene_text;
        }
        if (f.sky_shape_check) {
            needWindow(headless, "sky-shape-check");
            sky_shape_checker = .{};
            scene_override = sky_shape_check.scene_text;
        }
        if (f.fogstart_check) {
            needWindow(headless, "fogstart-check");
            fogstart_checker = .{};
            scene_override = fogstart_check.scene_text;
        }
        if (f.shadow_bias_check) {
            needWindow(headless, "shadow-bias-check");
            shadow_bias_checker = .{ .sun_atlas = f.sun_atlas };
            scene_override = shadow_bias_check.scene_text;
        }
        if (f.fx_check) {
            needWindow(headless, "fx-check");
            fx_checker = .{};
            scene_override = fx_check.scene_text;
        }
        if (f.msaa != 0) opt_msaa = @intCast(f.msaa);
        opt_no_ssao = f.no_ssao;
        opt_no_fog = f.no_fog;
        if (f.fxaa) opt_fxaa = true;
        if (f.no_fxaa) opt_fxaa = false;
        opt_taa = f.taa or f.editor_taa_check;
        opt_fsr2 = f.fsr2;
        opt_render_scale = f.render_scale;
        opt_velocity_view = if (f.debug) |d| std.mem.eql(u8, d, "velocity") else false;
        if (f.taa_check) {
            needWindow(headless, "taa-check");
            taa_checker = .{};
            scene_override = taa_check.scene_text;
        }
        if (f.editor_taa_check) scene_override = taa_check.scene_text;
        if (f.taa_sharpen_check) {
            needWindow(headless, "taa-sharpen-check");
            taa_sharpen_checker = .{};
            scene_override = taa_sharpen_check.scene_text;
        }
        if (f.taa_motion_check) {
            needWindow(headless, "taa-motion-check");
            taa_motion_checker = .{};
            scene_override = taa_motion_check.scene_text;
        }
        if (f.fsr2_quality) |q| opt_fsr2_quality = @as(f32, @floatFromInt(@backingInt(q) + 1));
        opt_no_fsr2 = f.no_fsr2;
        if (f.fsr2_check) {
            needWindow(headless, "fsr2-check");
            fsr2_checker = .{};
            scene_override = taa_check.scene_text;
        }
        if (f.smaa_preset) |p| opt_smaa_preset = @as(f32, @floatFromInt(@backingInt(p)));
        opt_smaa_threshold = f.smaa_threshold;
        opt_no_smaa = f.no_smaa;
        if (f.smaa_check) {
            needWindow(headless, "smaa-check");
            smaa_checker = .{ .set = smaaSetter };
            scene_override = smaa_check.scene_text;
        }
        if (f.smaa_ref) {
            needWindow(headless, "smaa-ref");
            smaa_ref_checker = .{ .set = aaSetter };
            scene_override = smaa_check.scene_text;
        }
        if (f.volfog_check) {
            needWindow(headless, "volfog-check");
            volfog_checker = .{};
            scene_override = volfog_check.scene_text;
        }
        if (f.volfog_ref) {
            needWindow(headless, "volfog-ref");
            volfog_checker = .{ .ref = true };
            scene_override = volfog_check.scene_text;
        }
        if (f.quality_check) {
            needWindow(headless, "quality-check");
            quality_checker = .{};
            scene_override = quality_check.scene_text;
        }
        opt_no_volfog_temporal = f.no_volfog_temporal;
        opt_volfog_density = f.volfog_density;
        if (f.volfog_grid) |g| {
            var it = std.mem.splitScalar(u8, g, 'x');
            const d = render3d.settings.volfog_grid;
            render3d.settings.volfog_grid = .{
                .w = std.fmt.parseInt(u32, it.next() orelse "", 10) catch d.w,
                .h = std.fmt.parseInt(u32, it.next() orelse "", 10) catch d.h,
                .d = std.fmt.parseInt(u32, it.next() orelse "", 10) catch d.d,
            };
        }
        if (f.ssr_check) {
            needWindow(headless, "ssr-check");
            ssr_checker = .{};
            scene_override = ssr_check.scene_text;
        }
        if (f.ssr_turn_check) {
            needWindow(headless, "ssr-turn-check");
            ssr_turn_checker = .{};
            scene_override = ssr_turn_check.scene_text;
        }
        if (f.ssao_check) {
            needWindow(headless, "ssao-check");
            ssao_checker = .{};
            scene_override = ssao_check.scene_text;
        }
        if (f.ssil_check) {
            needWindow(headless, "ssil-check");
            ssil_checker = .{};
            scene_override = ssil_check.scene_text;
        }
        if (f.ssil_ref) {
            needWindow(headless, "ssil-ref");
            ssil_checker = .{ .ref = true };
            scene_override = ssil_check.scene_text;
        }
        opt_ssil_off = f.ssil_off;
        opt_ssil_half = f.ssil_half;
        opt_ssil_radius = f.ssil_radius;
        opt_ssil_intensity = f.ssil_intensity;
        ssil_demo = wantSsil(f);
        if (f.ssr_ref) {
            needWindow(headless, "ssr-ref");
            ssr_checker = .{ .ref = true };
            scene_override = ssr_check.scene_text;
        }
        opt_dof_off = f.dof_off;
        opt_dof_near = f.dof_near;
        opt_dof_amount = f.dof_amount;
        opt_dof_shape = f.dof_shape;
        opt_dof_quality = f.dof_quality;
        opt_decals_hero = f.decals;
        opt_decals_n = f.decals_n;
        decals_demo = opt_decals_hero or opt_decals_n > 0;
        if (f.decal_check) {
            needWindow(headless, "decal-check");
            decal_checker = .{};
            scene_override = decal_check.scene_text;
        }
        dof_demo = wantDof(f);
        if (f.dof_check or f.dof_ref) {
            needWindow(headless, if (f.dof_ref) "dof-ref" else "dof-check");
            dof_checker = .{ .ref = f.dof_ref };
            scene_override = dof_check.scene_text;
        }
        opt_glow_off = f.glow_off;
        opt_glow_blend = f.glow_blend;
        opt_glow_intensity = f.glow_intensity;
        if (f.glow_levels > 0) opt_glow_levels = @intCast(f.glow_levels);
        glow_demo = wantGlow(f);
        if (f.glow_check or f.glow_ref) {
            needWindow(headless, if (f.glow_ref) "glow-ref" else "glow-check");
            glow_checker = .{ .ref = f.glow_ref };
            scene_override = glow_check.scene_text;
        }
        opt_exposure_off = f.exposure_off;
        opt_exposure_multiplier = f.exposure_multiplier;
        opt_exposure_speed = f.exposure_speed;
        opt_exposure_scale = f.exposure_scale;
        opt_tonemap_white = f.tonemap_white;
        opt_tonemap = f.tonemap;
        exposure_demo = wantExposure(f);
        if (f.exposure_check or f.exposure_ref) {
            needWindow(headless, if (f.exposure_ref) "exposure-ref" else "exposure-check");
            exposure_checker = .{ .ref = f.exposure_ref };
            scene_override = exposure_check.scene_text;
        }
        opt_ssr_off = f.ssr_off;
        opt_ssr_half = f.ssr_half;
        if (f.ssr_steps > 0) opt_ssr_steps = @intCast(f.ssr_steps);
        ssr_demo = wantSsr(f);
        if (f.particles_check or f.particles_ref or f.particles_repeat) {
            needWindow(headless, "particles-check");
            particles_checker = .{ .ref = f.particles_ref, .repeat = f.particles_repeat };
            scene_override = particles_check.scene_text;
        }
        opt_particles_off = f.particles_off;
        if (f.particles_amount > 0) opt_particles_amount = @intCast(f.particles_amount);
        particles_demo = wantParticles(f);
        if (f.trails_check or f.trails_ref or f.trails_repeat) {
            needWindow(headless, "trails-check");
            trails_checker = .{ .ref = f.trails_ref, .repeat = f.trails_repeat };
            scene_override = trails_check.scene_text;
        }
        opt_trails_off = f.trails_off;
        if (f.trails_amount > 0) opt_trails_amount = @intCast(f.trails_amount);
        trails_demo = f.trails or f.trails_no_stage or opt_trails_off;
        if (f.sdfgi_check) {
            needWindow(headless, "sdfgi-check");
            sdfgi_checker = .{};
            scene_override = sdfgi_check.scene_text;
        }
        if (f.sdfgi_ref) {
            needWindow(headless, "sdfgi-ref");
            sdfgi_checker = .{ .ref = true };
            scene_override = sdfgi_check.scene_text;
        }
        opt_sdfgi_off = f.sdfgi_off;
        if (f.sdfgi_cascades > 0) opt_sdfgi_cascades = @intCast(f.sdfgi_cascades);
        opt_sdfgi_bounce = f.sdfgi_bounce;
        opt_sdfgi_rays = f.sdfgi_rays;
        opt_sdfgi_moving_light = f.sdfgi_moving_light;
        opt_sdfgi_teleport = f.sdfgi_teleport;
        opt_sdfgi_warmup = f.sdfgi_warmup;
        opt_sdfgi_normal_bias = f.sdfgi_normal_bias;
        if (f.sdfgi_debug) |d| opt_sdfgi_debug = switch (d) {
            .gi => .sdfgi,
            .cascades => .sdfgi_cascades,
        };
        sdfgi_demo = wantSdfgi(f);
        if (sdfgi_demo and sdfgi_checker == null) scene_override = sdfgi_check.scene_text;
        opt_streaming_budget = f.streaming_budget;
        const streaming_off = f.streaming_off;
        streaming_demo = f.streaming or streaming_off or opt_streaming_budget != null;
        if (f.streaming_check or f.streaming_ref) {
            needWindow(headless, if (f.streaming_ref) "streaming-ref" else "streaming-check");
            streaming_checker = .{ .ref = f.streaming_ref };
        }
        if (streaming_demo or streaming_checker != null) {
            scene_override = streaming_check.scene_text;
            const ref = streaming_checker != null and streaming_checker.?.ref;
            if (!ref and !streaming_off) render3d.streaming.settings = streaming_check.settings(opt_streaming_budget orelse streaming_check.default_budget_mb);
        }
        if (f.scene) |p| {
            if (e.fileio.readFile(p)) |bytes| {
                defer e.fileio.alloc.free(bytes);
                scene_override = e.fileio.alloc.dupeSentinel(u8, bytes, 0) catch @panic("oom");
            } else std.debug.print("hero3d: cannot read {s}, using the built-in scene\n", .{p});
        }
        start_fp = f.view == .fp;
        if (f.debug) |d| render3d.settings.debug = std.meta.stringToEnum(render3d.render.Debug, d) orelse .none;
        if (f.no_shadows) render3d.settings.shadows = false;
        if (f.no_point_shadows) render3d.settings.point_shadows = false;
        if (f.texture_size != 0) render3d.assets.max_texture_size = f.texture_size;
        if (f.autopilot) {
            ap = autopilot.Autopilot.init(f.seed);
            opt_ticks = f.ticks orelse 0;
            if (headless and opt_ticks == 0) opt_ticks = 1800;
            if (f.trace or headless) {
                var wbuf: [256]u8 = undefined;
                _ = &wbuf;
                show_trace = true;
            }
        }

        in_editor = ctx.mode == .editor;
        sim_workers = f.workers;
        sim = try game.Sim.create(e.fileio.alloc, .{ .workers = f.workers, .scene_text = scene_override, .editor = in_editor });
        if (streaming_demo or streaming_checker != null) streaming_check.populate(sim);
        if (ap != null and show_trace) {
            trace_buf = std.Io.Writer.Allocating.init(e.fileio.alloc);
            ap.?.trace = &trace_buf.writer;
        }
        if (f.yaw) |y| sim.world.get(c3.ThirdPersonOrbit, sim.orbit_cam).?.yaw = y;
        if (f.pitch) |p| sim.world.get(c3.ThirdPersonOrbit, sim.orbit_cam).?.pitch = p;
        if (f.distance) |d| sim.world.get(c3.ThirdPersonOrbit, sim.orbit_cam).?.distance = d;
        if (f.hero_at) |at| {
            var it = std.mem.splitScalar(u8, at, ',');
            const x = std.fmt.parseFloat(f32, it.next() orelse "0") catch 0;
            const z = std.fmt.parseFloat(f32, it.next() orelse "0") catch 0;
            const t = sim.world.get(tr.Transform3D, sim.hero).?;
            t.pos = Vec3.v(x, 0, z);
        }
        if (ssr_demo and ssr_checker == null) {
            const orbit = sim.world.get(c3.ThirdPersonOrbit, sim.orbit_cam).?;
            if (f.pitch == null) orbit.pitch = 0.16;
            if (f.distance == null) orbit.distance = 5.2;
            if (f.hero_at == null) sim.world.get(tr.Transform3D, sim.hero).?.pos = Vec3.v(-1.2, 0, -1.8);
        }
        if (sdfgi_demo and sdfgi_checker == null) {
            const orbit = sim.world.get(c3.ThirdPersonOrbit, sim.orbit_cam).?;
            orbit.yaw = f.yaw orelse 0;
            orbit.pitch = f.pitch orelse 0.1;
            orbit.distance = f.distance orelse 3.4;
            sim.world.get(c3.Camera3D, sim.orbit_cam).?.fov_deg = 62;
            if (game.byName(&sim.world, "focus")) |ent| sim.world.get(tr.Transform3D, ent).?.pos = Vec3.v(0.6, 1.5, -3.3);
        }
        if (ssil_demo and ssil_checker == null) {
            const orbit = sim.world.get(c3.ThirdPersonOrbit, sim.orbit_cam).?;
            if (f.pitch == null) orbit.pitch = 0.26;
            if (f.distance == null) orbit.distance = 6.5;
            if (f.hero_at == null) sim.world.get(tr.Transform3D, sim.hero).?.pos = Vec3.v(-2.8, 0, -2.2);
        }
        if (headless) {
            sim.world.update(0);
            c3.snap(&sim.world);
        }

        const gr = graphsOf(f);
        particles_graph = gr.particles;
        exposure_graph = gr.exposure;
        dof_graph = gr.dof;
        glow_graph = gr.glow;
        sky_graph = gr.sky;
        sdfgi_graph = gr.sdfgi;
        ssil_graph = gr.ssil;
        ssr_graph = gr.ssr;
        volumetric_graph = gr.volumetric;
        smaa_graph = gr.smaa;
        fsr2_graph = gr.fsr2;
        aa_graph = gr.aa;
        bindControls();
    }

    pub fn deinit(_: *Game) void {
        shutdownGame();
        if (show_trace) std.debug.print("{s}", .{trace_buf.written()});
    }

    pub fn tick(_: *Game, _: *e.app.Ctx, dt: f32) void {
        tickGame(dt);
    }

    pub fn render(_: *Game, _: *e.app.Ctx, alpha: f32) void {
        renderGame(alpha);
    }

    pub fn configureEditor(_: *Game, o: *e.editor.Options, f: Flags) void {
        o.scene_path = if (f.editor_taa_check) "checks/taa.scene" else "hero3d.scene";
        o.new_entity_components = &.{"Transform3D"};
        o.grid = 1;
        o.script = if (f.editor_nav_check) blk: {
            if (f.editor_nav_shots) |dir| editor_nav.dir = dir;
            break :blk editor_nav.hook();
        } else if (f.editor_taa_check) editor_taa.hook() else if (f.editor_aa_check) blk: {
            if (f.editor_aa_focus) |w| editor_aa.focus = if (std.mem.eql(u8, w, "Game")) "Game" else "Scene";
            editor_aa.shot_dir = f.editor_aa_shot;
            break :blk editor_aa.hook();
        } else null;
        o.script3 = if (f.editor_shots) |dir| .{
            .dir = dir,
            .select = f.editor_select,
            .light = f.editor_light,
            .context_file = f.editor_context,
        } else null;
    }

    pub fn editorWorld(_: *Game) *ecs.World {
        return &sim.world;
    }

    pub fn editorScene(_: *Game) e.editor.SceneRefs {
        return .{ .prefabs = &sim.prefabs, .loaded = &sim.loaded };
    }

    pub fn editorReload(_: *Game, bytes: []const u8) void {
        const scene_copy = e.fileio.alloc.dupeSentinel(u8, bytes, 0) catch @panic("oom");
        sim.destroy(e.fileio.alloc);
        sim = game.Sim.create(e.fileio.alloc, .{ .workers = sim_workers, .scene_text = scene_copy, .editor = true }) catch |err| {
            std.debug.print("hero3d: the editor handed over a scene that does not load: {s}\n", .{@errorName(err)});
            @panic("scene");
        };
        if (sim_text) |old| e.fileio.alloc.free(old);
        sim_text = scene_copy;
    }

    pub fn editorOverlay(_: *Game, world: *ecs.World) void {
        if (opt_debug_draw) debugShapes(world);
    }
};

pub fn main(init: std.process.Init) void {
    e.app.runGame(Game, init, .{
        .name = "hero3d",
        .graph = "hero3d.zon",
        .files = @import("game_files").files,
        .audio = false,
        .loading_frame = true,
        .high_dpi = false,
        .shot_scale = 1,
    });
}

var trace_buf: std.Io.Writer.Allocating = undefined;
