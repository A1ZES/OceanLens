//! Tide estimate: high and low waters are the peaks and dips of the hourly
//! modelled sea level (Open-Meteo `sea_level_height_msl`). The model includes
//! pressure and surge effects and is not for navigation, so the output is
//! always labelled as an estimate.

const std = @import("std");

pub const Kind = enum { high, low };

pub const Extreme = struct {
    kind: Kind,
    /// Unix seconds (UTC).
    time: i64,
    /// Metres relative to mean sea level.
    height: f64,
};

/// Hours on each side an extreme must dominate. Filters small wiggles from
/// pressure noise; real semidiurnal tides are ~6 h apart.
/// shortcut: fixed 2 h window, revisit if mixed/diurnal tide coasts show missed or fake extremes.
const window = 2;

/// Finds tide extremes in an hourly series. `times` and `levels` are parallel;
/// null levels (no data) are skipped. Times are refined to sub-hour with a
/// parabola through the three samples around each peak.
pub fn findExtremes(gpa: std.mem.Allocator, times: []const i64, levels: []const ?f64) ![]Extreme {
    std.debug.assert(times.len == levels.len);
    var out: std.ArrayList(Extreme) = .empty;
    errdefer out.deinit(gpa);

    if (levels.len < 3) return out.toOwnedSlice(gpa);

    var i: usize = 1;
    while (i + 1 < levels.len) : (i += 1) {
        const y0 = levels[i - 1] orelse continue;
        const y1 = levels[i] orelse continue;
        const y2 = levels[i + 1] orelse continue;

        // ">" on one side and ">=" on the other so a flat top of two equal
        // samples is reported once, not twice.
        const kind: Kind = if (y1 > y0 and y1 >= y2)
            .high
        else if (y1 < y0 and y1 <= y2)
            .low
        else
            continue;
        if (!dominatesWindow(levels, i, kind)) continue;

        const denom = y0 - 2 * y1 + y2;
        const offset = if (denom == 0) 0 else 0.5 * (y0 - y2) / denom; // in samples, |offset| <= 0.5
        const step: f64 = @floatFromInt(times[i + 1] - times[i]);
        try out.append(gpa, .{
            .kind = kind,
            .time = times[i] + @as(i64, @intFromFloat(@round(offset * step))),
            .height = y1 - 0.25 * (y0 - y2) * offset,
        });
    }
    return out.toOwnedSlice(gpa);
}

fn dominatesWindow(levels: []const ?f64, i: usize, kind: Kind) bool {
    const y = levels[i].?;
    const lo = i -| window;
    const hi = @min(levels.len - 1, i + window);
    for (levels[lo .. hi + 1], lo..) |maybe, j| {
        const v = maybe orelse continue;
        if (j == i) continue;
        switch (kind) {
            .high => if (v > y) return false,
            .low => if (v < y) return false,
        }
    }
    return true;
}

/// First extreme of `kind` strictly after `after` (unix seconds).
pub fn next(extremes: []const Extreme, kind: Kind, after: i64) ?Extreme {
    for (extremes) |e| if (e.kind == kind and e.time > after) return e;
    return null;
}

const testing = std.testing;

fn sineSeries(comptime n: usize, period_h: f64, amp: f64, phase_h: f64) struct { [n]i64, [n]?f64 } {
    var times: [n]i64 = undefined;
    var levels: [n]?f64 = undefined;
    for (0..n) |k| {
        const h: f64 = @floatFromInt(k);
        times[k] = @intCast(k * 3600);
        levels[k] = amp * @cos(2 * std.math.pi * (h - phase_h) / period_h);
    }
    return .{ times, levels };
}

test "semidiurnal sine: finds every high and low with sub-hour timing" {
    const period = 12.42; // M2 tide
    const phase = 3.3; // first high at 03:18
    const times, const levels = sineSeries(48, period, 1.2, phase);
    const ex = try findExtremes(testing.allocator, &times, &levels);
    defer testing.allocator.free(ex);

    // highs at 3.3, 15.72, 28.14, 40.56 h; lows half a period later
    try testing.expectEqual(7, ex.len);
    for (ex, 0..) |e, k| {
        const expected_h = phase + @as(f64, @floatFromInt(k)) * period / 2;
        const got_h = @as(f64, @floatFromInt(e.time)) / 3600;
        try testing.expectEqual(if (k % 2 == 0) Kind.high else Kind.low, e.kind);
        try testing.expect(@abs(got_h - expected_h) < 10.0 / 60.0); // within 10 minutes
        try testing.expect(@abs(@abs(e.height) - 1.2) < 0.05);
    }
}

test "real Setúbal model data (2026-11-28, UTC)" {
    // Open-Meteo sea_level_height_msl at 38.48,-8.89, hourly from 2026-11-28T00:00Z
    const levels = [_]?f64{ -0.94, -0.33, 0.31, 0.80, 1.02, 0.92, 0.50, -0.13, -0.80, -1.35, -1.67, -1.69, -1.43, -0.94, -0.35, 0.20, 0.56, 0.64, 0.43, -0.02, -0.57, -1.07, -1.40, -1.48 };
    var times: [levels.len]i64 = undefined;
    for (&times, 0..) |*x, k| x.* = 1795824000 + @as(i64, @intCast(k)) * 3600;
    const ex = try findExtremes(testing.allocator, &times, &levels);
    defer testing.allocator.free(ex);

    // the final low at 23:00 is the last sample, so it can't be confirmed yet
    try testing.expectEqual(3, ex.len);
    try testing.expectEqual(Kind.high, ex[0].kind); // ~04:00
    try testing.expectEqual(Kind.low, ex[1].kind); // ~10:34
    try testing.expectEqual(Kind.high, ex[2].kind); // ~16:50
    try testing.expect(@abs(ex[1].time - (1795824000 + 10 * 3600 + 34 * 60)) < 5 * 60);
}

test "small wiggles inside the window are not tides" {
    const levels = [_]?f64{ 0.0, 0.5, 1.0, 0.98, 0.99, 0.6, 0.1, -0.5, -1.0, -0.6 };
    var times: [levels.len]i64 = undefined;
    for (&times, 0..) |*x, k| x.* = @as(i64, @intCast(k)) * 3600;
    const ex = try findExtremes(testing.allocator, &times, &levels);
    defer testing.allocator.free(ex);
    try testing.expectEqual(2, ex.len);
    try testing.expectEqual(Kind.high, ex[0].kind);
    try testing.expect(@abs(ex[0].time - 2 * 3600) < 3600);
    try testing.expectEqual(Kind.low, ex[1].kind);
}

test "flat top reported once; nulls skipped" {
    const levels = [_]?f64{ 0.0, 0.5, 1.0, 1.0, 0.5, 0.0, null, -0.3, -0.6, -0.3 };
    var times: [levels.len]i64 = undefined;
    for (&times, 0..) |*x, k| x.* = @as(i64, @intCast(k)) * 3600;
    const ex = try findExtremes(testing.allocator, &times, &levels);
    defer testing.allocator.free(ex);
    try testing.expectEqual(2, ex.len);
    try testing.expectEqual(Kind.high, ex[0].kind);
    try testing.expectEqual(Kind.low, ex[1].kind);
}

test "next picks the first matching extreme after a time" {
    const ex = [_]Extreme{
        .{ .kind = .high, .time = 100, .height = 1 },
        .{ .kind = .low, .time = 200, .height = -1 },
        .{ .kind = .high, .time = 300, .height = 1 },
    };
    try testing.expectEqual(300, next(&ex, .high, 100).?.time);
    try testing.expectEqual(200, next(&ex, .low, 0).?.time);
    try testing.expectEqual(null, next(&ex, .low, 200));
}
