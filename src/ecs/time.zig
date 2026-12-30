//! The time of the tick, which systems read as `ecs.Res(ecs.Time)`.

/// A resource of every world. `World.update` sets it before the first phase.
pub const Time = struct {
    /// Seconds of game time in this tick: slowed by the game's time scale, and 0 while the world is paused.
    dt: f32 = 0,
    /// Seconds of this tick before the time scale and the pause.
    real_dt: f32 = 0,
    /// Game time since the world was made: the sum of `dt`.
    elapsed: f64 = 0,
    /// Time since the world was made: the sum of `real_dt`.
    real_elapsed: f64 = 0,
    /// The world is paused (`World.pause`).
    paused: bool = false,
};
