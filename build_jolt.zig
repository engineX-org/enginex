//! Builds Jolt Physics and the joltc C wrapper (both unmodified packages from build.zig.zon)
//! into one static library, with the compiler switches Jolt's own CMake sets. The source list is
//! Jolt/Jolt.cmake of the pinned release minus the compute shaders and the debug renderer;
//! regenerate it when `jolt` in build.zig.zon moves.
const std = @import("std");

pub const Options = struct {
    target: std.Build.ResolvedTarget,
    optimize: std.builtin.OptimizeMode,
    /// Same inputs give the same results on every CPU and OS Jolt supports (no FMA, strict
    /// floating point). Costs a little speed. Results on one machine and build are identical
    /// either way.
    cross_platform_determinism: bool = true,
    /// Jolt assertions; default on for Debug builds.
    asserts: ?bool = null,
};

pub const Built = struct {
    lib: *std.Build.Step.Compile,
    /// A module with the translated joltc.h.
    c: *std.Build.Module,
};

/// `b` owns the steps, `eb` is the builder of the engine package that holds the dependencies.
pub fn add(b: *std.Build, eb: *std.Build, o: Options) Built {
    const jolt = eb.dependency("jolt", .{});
    const joltc = eb.dependency("joltc", .{});
    const target = o.target;
    const mod = b.createModule(.{ .target = target, .optimize = o.optimize, .link_libc = true, .link_libcpp = true });

    var flags: std.ArrayList([]const u8) = .empty;
    flags.appendSlice(b.allocator, &.{ "-std=c++17", "-fno-exceptions", "-fno-rtti", "-fno-sanitize=undefined", "-fno-strict-aliasing" }) catch @panic("oom");
    const det = o.cross_platform_determinism;
    if (det) flags.append(b.allocator, "-ffp-contract=off") catch @panic("oom");

    mod.addCMacro("JPH_OBJECT_LAYER_BITS", "32");
    if (o.asserts orelse (o.optimize == .debug)) mod.addCMacro("JPH_ENABLE_ASSERTS", "");
    if (det) mod.addCMacro("JPH_CROSS_PLATFORM_DETERMINISTIC", "");

    // The instruction set Jolt compiles for has to match what the compiler may emit, so its
    // JPH_USE_* switches follow the target's CPU features.
    if (target.result.cpu.arch == .x86_64) {
        const x86 = std.Target.x86.Feature;
        const cpu = target.result.cpu;
        if (cpu.has(.x86, x86.sse4_1)) mod.addCMacro("JPH_USE_SSE4_1", "");
        if (cpu.has(.x86, x86.sse4_2)) mod.addCMacro("JPH_USE_SSE4_2", "");
        if (cpu.has(.x86, x86.avx)) mod.addCMacro("JPH_USE_AVX", "");
        if (cpu.has(.x86, x86.avx2)) mod.addCMacro("JPH_USE_AVX2", "");
        if (cpu.has(.x86, x86.lzcnt)) mod.addCMacro("JPH_USE_LZCNT", "");
        if (cpu.has(.x86, x86.bmi)) mod.addCMacro("JPH_USE_TZCNT", "");
        if (cpu.has(.x86, x86.f16c)) mod.addCMacro("JPH_USE_F16C", "");
        if (cpu.has(.x86, x86.fma) and !det) mod.addCMacro("JPH_USE_FMADD", "");
    }

    mod.addIncludePath(jolt.path("."));
    mod.addIncludePath(joltc.path("include"));
    mod.addCSourceFiles(.{ .root = jolt.path("Jolt"), .files = &jolt_sources, .flags = flags.items });
    mod.addCSourceFiles(.{ .root = joltc.path("src"), .files = &.{ "joltc.cpp", "joltc_assert.cpp" }, .flags = flags.items });
    mod.addCSourceFiles(.{ .root = joltc.path("src"), .files = &.{"joltc.c"}, .flags = &.{} });

    const lib = b.addLibrary(.{ .name = "jolt", .linkage = .static, .root_module = mod });

    const tc = b.addTranslateC(.{
        .root_source_file = joltc.path("include/joltc.h"),
        .target = target,
        .optimize = o.optimize,
    });
    tc.addIncludePath(joltc.path("include"));
    return .{ .lib = lib, .c = tc.createModule() };
}

const jolt_sources = [_][]const u8{
    "AABBTree/AABBTreeBuilder.cpp",
    "Core/Color.cpp",
    "Core/Factory.cpp",
    "Core/IssueReporting.cpp",
    "Core/JobSystemSingleThreaded.cpp",
    "Core/JobSystemThreadPool.cpp",
    "Core/JobSystemWithBarrier.cpp",
    "Core/LinearCurve.cpp",
    "Core/Memory.cpp",
    "Core/Profiler.cpp",
    "Core/RTTI.cpp",
    "Core/Semaphore.cpp",
    "Core/StringTools.cpp",
    "Core/TickCounter.cpp",
    "Geometry/ConvexHullBuilder.cpp",
    "Geometry/ConvexHullBuilder2D.cpp",
    "Geometry/Indexify.cpp",
    "Geometry/OrientedBox.cpp",
    "Math/Vec3.cpp",
    "ObjectStream/SerializableObject.cpp",
    "Physics/Body/Body.cpp",
    "Physics/Body/BodyCreationSettings.cpp",
    "Physics/Body/BodyInterface.cpp",
    "Physics/Body/BodyManager.cpp",
    "Physics/Body/MassProperties.cpp",
    "Physics/Body/MotionProperties.cpp",
    "Physics/Character/Character.cpp",
    "Physics/Character/CharacterBase.cpp",
    "Physics/Character/CharacterVirtual.cpp",
    "Physics/Collision/BroadPhase/BroadPhase.cpp",
    "Physics/Collision/BroadPhase/BroadPhaseBruteForce.cpp",
    "Physics/Collision/BroadPhase/BroadPhaseQuadTree.cpp",
    "Physics/Collision/BroadPhase/QuadTree.cpp",
    "Physics/Collision/CastConvexVsTriangles.cpp",
    "Physics/Collision/CastSphereVsTriangles.cpp",
    "Physics/Collision/CollideConvexVsTriangles.cpp",
    "Physics/Collision/CollideSphereVsTriangles.cpp",
    "Physics/Collision/CollisionDispatch.cpp",
    "Physics/Collision/CollisionGroup.cpp",
    "Physics/Collision/EstimateCollisionResponse.cpp",
    "Physics/Collision/GroupFilter.cpp",
    "Physics/Collision/GroupFilterTable.cpp",
    "Physics/Collision/ManifoldBetweenTwoFaces.cpp",
    "Physics/Collision/NarrowPhaseQuery.cpp",
    "Physics/Collision/NarrowPhaseStats.cpp",
    "Physics/Collision/PhysicsMaterial.cpp",
    "Physics/Collision/PhysicsMaterialSimple.cpp",
    "Physics/Collision/Shape/BoxShape.cpp",
    "Physics/Collision/Shape/CapsuleShape.cpp",
    "Physics/Collision/Shape/CompoundShape.cpp",
    "Physics/Collision/Shape/ConvexHullShape.cpp",
    "Physics/Collision/Shape/ConvexShape.cpp",
    "Physics/Collision/Shape/CylinderShape.cpp",
    "Physics/Collision/Shape/DecoratedShape.cpp",
    "Physics/Collision/Shape/EmptyShape.cpp",
    "Physics/Collision/Shape/HeightFieldShape.cpp",
    "Physics/Collision/Shape/MeshShape.cpp",
    "Physics/Collision/Shape/MutableCompoundShape.cpp",
    "Physics/Collision/Shape/OffsetCenterOfMassShape.cpp",
    "Physics/Collision/Shape/PlaneShape.cpp",
    "Physics/Collision/Shape/RotatedTranslatedShape.cpp",
    "Physics/Collision/Shape/ScaledShape.cpp",
    "Physics/Collision/Shape/Shape.cpp",
    "Physics/Collision/Shape/SphereShape.cpp",
    "Physics/Collision/Shape/StaticCompoundShape.cpp",
    "Physics/Collision/Shape/TaperedCapsuleShape.cpp",
    "Physics/Collision/Shape/TaperedCylinderShape.cpp",
    "Physics/Collision/Shape/TriangleShape.cpp",
    "Physics/Collision/TransformedShape.cpp",
    "Physics/Constraints/ConeConstraint.cpp",
    "Physics/Constraints/Constraint.cpp",
    "Physics/Constraints/ConstraintManager.cpp",
    "Physics/Constraints/ContactConstraintManager.cpp",
    "Physics/Constraints/DistanceConstraint.cpp",
    "Physics/Constraints/FixedConstraint.cpp",
    "Physics/Constraints/GearConstraint.cpp",
    "Physics/Constraints/HingeConstraint.cpp",
    "Physics/Constraints/MotorSettings.cpp",
    "Physics/Constraints/PathConstraint.cpp",
    "Physics/Constraints/PathConstraintPath.cpp",
    "Physics/Constraints/PathConstraintPathHermite.cpp",
    "Physics/Constraints/PointConstraint.cpp",
    "Physics/Constraints/PulleyConstraint.cpp",
    "Physics/Constraints/RackAndPinionConstraint.cpp",
    "Physics/Constraints/SixDOFConstraint.cpp",
    "Physics/Constraints/SliderConstraint.cpp",
    "Physics/Constraints/SpringSettings.cpp",
    "Physics/Constraints/SwingTwistConstraint.cpp",
    "Physics/Constraints/TwoBodyConstraint.cpp",
    "Physics/DeterminismLog.cpp",
    "Physics/Hair/Hair.cpp",
    "Physics/Hair/HairSettings.cpp",
    "Physics/Hair/HairShaders.cpp",
    "Physics/Hair/RegisterHair.cpp",
    "Physics/IslandBuilder.cpp",
    "Physics/LargeIslandSplitter.cpp",
    "Physics/PhysicsScene.cpp",
    "Physics/PhysicsSystem.cpp",
    "Physics/PhysicsUpdateContext.cpp",
    "Physics/Ragdoll/Ragdoll.cpp",
    "Physics/SoftBody/SoftBodyCreationSettings.cpp",
    "Physics/SoftBody/SoftBodyMotionProperties.cpp",
    "Physics/SoftBody/SoftBodyShape.cpp",
    "Physics/SoftBody/SoftBodySharedSettings.cpp",
    "Physics/StateRecorderImpl.cpp",
    "Physics/Vehicle/MotorcycleController.cpp",
    "Physics/Vehicle/TrackedVehicleController.cpp",
    "Physics/Vehicle/VehicleAntiRollBar.cpp",
    "Physics/Vehicle/VehicleCollisionTester.cpp",
    "Physics/Vehicle/VehicleConstraint.cpp",
    "Physics/Vehicle/VehicleController.cpp",
    "Physics/Vehicle/VehicleDifferential.cpp",
    "Physics/Vehicle/VehicleEngine.cpp",
    "Physics/Vehicle/VehicleTrack.cpp",
    "Physics/Vehicle/VehicleTransmission.cpp",
    "Physics/Vehicle/Wheel.cpp",
    "Physics/Vehicle/WheeledVehicleController.cpp",
    "RegisterTypes.cpp",
    "Skeleton/SkeletalAnimation.cpp",
    "Skeleton/Skeleton.cpp",
    "Skeleton/SkeletonMapper.cpp",
    "Skeleton/SkeletonPose.cpp",
    "TriangleSplitter/TriangleSplitter.cpp",
    "TriangleSplitter/TriangleSplitterBinning.cpp",
    "TriangleSplitter/TriangleSplitterMean.cpp",
};
