pub const Pin = struct { seed: u32, ticks: u32, hash: u64, state: u64 };

pub const all = [_]Pin{
    .{ .seed = 1, .ticks = 1500, .hash = 0x232e59c3bbb0c215, .state = 0x50d533e9a91f7bef },
    .{ .seed = 7, .ticks = 1500, .hash = 0x1c5b69452a0ad331, .state = 0x48e6b65f0aa023ab },
};
