//! Command-line argument parsing and validation.

const std = @import("std");

pub const max_days = 16; // Open-Meteo forecast limit

pub const Args = struct {
    lat: f64,
    lon: f64,
    pretty: bool = false,
    /// null = current snapshot only; N = also a per-day forecast for N days.
    days: ?u8 = null,
    /// --pretty only: an hour-by-hour table per day (JSON always has hourly data in "days").
    hourly: bool = false,
};

pub const Result = union(enum) {
    run: Args,
    help,
    serve,
    /// Human-readable reason; the caller prints it and exits non-zero.
    invalid: []const u8,
};

pub const usage =
    \\Usage: oceanlens <lat> <lon> [--pretty] [--days N] [--hourly]
    \\       oceanlens [--serve]
    \\
    \\Prints one JSON snapshot of fishing conditions for a spot:
    \\waves, swell, wind, temperatures, pressure, tide estimate, moon and solunar times.
    \\
    \\  <lat>        latitude in degrees, -90 to 90 (north positive)
    \\  <lon>        longitude in degrees, -180 to 180 (east positive)
    \\  --pretty     human-readable table instead of JSON
    \\  --days N     add a day-by-day forecast for N days (1-16)
    \\  --hourly     with --pretty: hour-by-hour table per day (today if no --days)
    \\  --serve      open a map in the browser; click a spot to see its conditions
    \\  -h, --help   show this help
    \\
    \\Example: oceanlens 38.48 -8.89 --days 3
    \\
;

/// `argv` excludes the program name.
pub fn parse(argv: []const []const u8) Result {
    if (argv.len == 0) return .serve; // double-clicking the exe opens the map
    var pretty = false;
    var hourly = false;
    var days: ?u8 = null;
    var positional: [2]f64 = undefined;
    var n_pos: usize = 0;

    var i: usize = 0;
    while (i < argv.len) : (i += 1) {
        const a = argv[i];
        if (eql(a, "-h") or eql(a, "--help")) return .help;
        if (eql(a, "--serve")) return if (argv.len == 1) .serve else .{ .invalid = "--serve takes no other arguments" };
        if (eql(a, "--pretty")) {
            pretty = true;
        } else if (eql(a, "--hourly")) {
            hourly = true;
        } else if (eql(a, "--days")) {
            i += 1;
            if (i == argv.len) return .{ .invalid = "--days needs a number (1-16)" };
            const n = std.fmt.parseInt(u8, argv[i], 10) catch return .{ .invalid = "--days must be a whole number from 1 to 16" };
            if (n < 1 or n > max_days) return .{ .invalid = "--days must be a whole number from 1 to 16" };
            days = n;
        } else if (isNumber(a)) {
            // checked before the "-" option test so negative coordinates work
            if (n_pos == 2) return .{ .invalid = "too many arguments: expected <lat> <lon>" };
            positional[n_pos] = std.fmt.parseFloat(f64, a) catch unreachable;
            n_pos += 1;
        } else if (a.len > 0 and a[0] == '-') {
            return .{ .invalid = "unknown option (see --help)" };
        } else {
            return .{ .invalid = "latitude and longitude must be numbers, e.g. 38.48 -8.89" };
        }
    }

    if (n_pos < 2) return .{ .invalid = "missing coordinates: expected <lat> <lon>" };
    const lat = positional[0];
    const lon = positional[1];
    if (!(lat >= -90 and lat <= 90)) return .{ .invalid = "latitude must be between -90 and 90" };
    if (!(lon >= -180 and lon <= 180)) return .{ .invalid = "longitude must be between -180 and 180" };
    if (hourly and days == null) days = 1; // hourly data lives in the per-day forecast
    return .{ .run = .{ .lat = lat, .lon = lon, .pretty = pretty, .days = days, .hourly = hourly } };
}

fn eql(a: []const u8, b: []const u8) bool {
    return std.mem.eql(u8, a, b);
}

/// Finite decimal number only: rejects "nan", "inf", hex and empty strings.
fn isNumber(s: []const u8) bool {
    if (s.len == 0) return false;
    for (s) |c| switch (c) {
        '0'...'9', '.', '-', '+', 'e', 'E' => {},
        else => return false,
    };
    const v = std.fmt.parseFloat(f64, s) catch return false;
    return std.math.isFinite(v);
}

const testing = std.testing;

test "valid coordinates, including negatives" {
    const r = parse(&.{ "38.48", "-8.89" });
    try testing.expectEqual(38.48, r.run.lat);
    try testing.expectEqual(-8.89, r.run.lon);
    try testing.expect(!r.run.pretty);
    try testing.expectEqual(null, r.run.days);
}

test "options in any position" {
    const r = parse(&.{ "--pretty", "-33.9", "--days", "3", "151.2" });
    try testing.expect(r.run.pretty);
    try testing.expectEqual(3, r.run.days.?);
    try testing.expectEqual(-33.9, r.run.lat);
    try testing.expectEqual(151.2, r.run.lon);
}

test "hourly implies today's forecast" {
    try testing.expectEqual(1, parse(&.{ "1", "2", "--hourly" }).run.days.?);
    try testing.expectEqual(5, parse(&.{ "1", "2", "--hourly", "--days", "5" }).run.days.?);
}

test "range edges are inclusive" {
    try testing.expect(parse(&.{ "90", "180" }) == .run);
    try testing.expect(parse(&.{ "-90", "-180" }) == .run);
}

test "rejects out of range and malformed input" {
    const bad = [_][]const []const u8{
        &.{ "90.1", "0" },
        &.{ "0", "-180.5" },
        &.{"38.48"},
        &.{ "abc", "1" },
        &.{ "nan", "1" },
        &.{ "inf", "1" },
        &.{ "1", "2", "3" },
        &.{ "1", "2", "--days" },
        &.{ "1", "2", "--days", "0" },
        &.{ "1", "2", "--days", "17" },
        &.{ "1", "2", "--days", "x" },
        &.{ "1", "2", "--wat" },
    };
    for (bad) |argv| try testing.expect(parse(argv) == .invalid);
}

test "serve stands alone" {
    try testing.expect(parse(&.{"--serve"}) == .serve);
    try testing.expect(parse(&.{}) == .serve);
    try testing.expect(parse(&.{ "--serve", "1", "2" }) == .invalid);
}

test "help wins" {
    try testing.expect(parse(&.{ "1", "--help" }) == .help);
    try testing.expect(parse(&.{"-h"}) == .help);
}
