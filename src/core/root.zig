//! Pure computation with no I/O: moon, tide and time-zone math.
//! Kept separate so it can also be built for WebAssembly later.

pub const moon = @import("moon.zig");
pub const tide = @import("tide.zig");
pub const tz = @import("tz.zig");

test {
    @import("std").testing.refAllDecls(@This());
}
