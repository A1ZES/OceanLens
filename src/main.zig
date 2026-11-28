//! oceanlens: one JSON snapshot of fishing conditions for a lat/lon.
//!
//! Exit codes: 0 ok, 1 network/API/timeout, 2 bad arguments, 3 no marine data.

const std = @import("std");
const Io = std.Io;
const cli = @import("cli.zig");
const meteo = @import("meteo.zig");
const snapshot = @import("snapshot.zig");
const render = @import("render.zig");

pub fn main(init: std.process.Init) !u8 {
    const arena = init.arena.allocator();
    const io = init.io;
    const argv = try init.minimal.args.toSlice(arena);

    var out_buf: [4096]u8 = undefined;
    var out_file: Io.File.Writer = .init(.stdout(), io, &out_buf);
    const out = &out_file.interface;

    const args = switch (cli.parse(argv[1..])) {
        .run => |a| a,
        .help => {
            try out.writeAll(cli.usage);
            try out.flush();
            return 0;
        },
        .invalid => |msg| return fail("{s}\n\n{s}", .{ msg, cli.usage }, 2),
    };

    // one extra day so "next high/low" late in the last day can still be found
    const fetch_days: u8 = @min(cli.max_days, (args.days orelse 1) + 1);
    const data = switch (meteo.fetch(io, arena, init.environ_map, args.lat, args.lon, fetch_days)) {
        .ok => |d| d,
        .failure => |f| return fail("{s}", .{f.msg}, 1),
    };

    const now = Io.Clock.real.now(io).toSeconds();
    const rep = snapshot.build(arena, data, args.lat, args.lon, now, args.days) catch |err| switch (err) {
        error.NoMarineData => return fail("no marine data for {d}, {d}: the spot is inland or outside ocean model coverage. Pick a point on the water.", .{ args.lat, args.lon }, 3),
        error.NoWeatherData => return fail("weather data does not cover the current time", .{}, 1),
        error.OutOfMemory => return error.OutOfMemory,
    };

    // render fully before writing so a failure never leaves partial JSON on stdout
    var buf: Io.Writer.Allocating = .init(arena);
    if (args.pretty) try render.pretty(rep, &buf.writer) else try render.json(rep, &buf.writer);
    try out.writeAll(buf.written());
    try out.flush();
    return 0;
}

fn fail(comptime fmt: []const u8, args: anytype, code: u8) u8 {
    std.debug.print("oceanlens: error: " ++ fmt ++ "\n", args);
    return code;
}

test {
    // refAllDecls also type-checks code no test calls (e.g. the fetch path)
    std.testing.refAllDecls(cli);
    std.testing.refAllDecls(meteo);
    std.testing.refAllDecls(snapshot);
    std.testing.refAllDecls(render);
}
