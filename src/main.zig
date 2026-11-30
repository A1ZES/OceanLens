//! oceanlens: one JSON snapshot of fishing conditions for a lat/lon.
//!
//! Exit codes: 0 ok, 1 network/API/timeout, 2 bad arguments, 3 no marine data.

const std = @import("std");
const Io = std.Io;
const Allocator = std.mem.Allocator;
const cli = @import("cli.zig");
const meteo = @import("meteo.zig");
const snapshot = @import("snapshot.zig");
const render = @import("render.zig");
const serve = @import("serve.zig");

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
        .serve => return serve.run(io, arena, init.environ_map),
        .invalid => |msg| return fail("{s}\n\n{s}", .{ msg, cli.usage }, 2),
    };

    switch (try report(io, arena, init.environ_map, args)) {
        .ok => |text| {
            try out.writeAll(text);
            try out.flush();
            return 0;
        },
        .failure => |f| return fail("{s}", .{f.msg}, f.code),
    }
}

pub const Outcome = union(enum) {
    ok: []const u8,
    /// `code` is the exit code listed at the top of this file.
    failure: struct { msg: []const u8, code: u8 },
};

/// Fetches and renders the full report. `arena` must be threadsafe and outlive the result.
pub fn report(io: Io, arena: Allocator, env: *const std.process.Environ.Map, args: cli.Args) !Outcome {
    // one extra day so "next high/low" late in the last day can still be found
    const fetch_days: u8 = @min(cli.max_days, (args.days orelse 1) + 1);
    const data = switch (meteo.fetch(io, arena, env, args.lat, args.lon, fetch_days)) {
        .ok => |d| d,
        .failure => |f| return .{ .failure = .{ .msg = f.msg, .code = 1 } },
    };

    const now = Io.Clock.real.now(io).toSeconds();
    const rep = snapshot.build(arena, data, args.lat, args.lon, now, args.days) catch |err| switch (err) {
        error.NoMarineData => return .{ .failure = .{ .code = 3, .msg = try std.fmt.allocPrint(arena, "no marine data for {d}, {d}: the spot is inland or outside ocean model coverage. Pick a point on the water.", .{ args.lat, args.lon }) } },
        error.NoWeatherData => return .{ .failure = .{ .code = 1, .msg = "weather data does not cover the current time" } },
        error.OutOfMemory => return error.OutOfMemory,
    };

    // render fully before writing so a failure never leaves partial JSON on stdout
    var buf: Io.Writer.Allocating = .init(arena);
    if (args.pretty) try render.pretty(rep, args.hourly, &buf.writer) else try render.json(rep, &buf.writer);
    return .{ .ok = buf.written() };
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
    std.testing.refAllDecls(serve);
}
