//! Prints a snapshot as JSON (default) or as a human-readable table (--pretty).

const std = @import("std");
const Writer = std.Io.Writer;
const snapshot = @import("snapshot.zig");
const Report = snapshot.Report;
const Period = snapshot.Period;

pub fn json(rep: Report, w: *Writer) !void {
    var s: std.json.Stringify = .{ .writer = w, .options = .{ .whitespace = .indent_2 } };
    try s.beginObject();
    inline for (@typeInfo(snapshot.Snapshot).@"struct".field_names) |name| {
        try s.objectField(name);
        try s.write(@field(rep.snapshot, name));
    }
    // "days" only appears with --days
    if (rep.days) |d| {
        try s.objectField("days");
        try s.write(d);
    }
    try s.endObject();
    try w.writeByte('\n');
}

pub fn pretty(rep: Report, hourly: bool, w: *Writer) !void {
    const s = rep.snapshot;
    try w.print("OceanLens  {d:.4}, {d:.4}  ({s})  {s}\n\n", .{ s.location.lat, s.location.lon, s.location.timezone, s.time });
    if (s.location.marine_grid_distance_km >= 3) // e.g. inner estuary snapped to open coast
        try w.print("  Note      sea data is from the nearest model cell, {d} km away\n", .{s.location.marine_grid_distance_km});
    try w.print("  Waves     {f} m  {f} s  from {s}\n", .{ opt(s.waves.height_m), opt(s.waves.period_s), compass(s.waves.direction_deg) });
    try w.print("  Swell     {f} m  {f} s  from {s}\n", .{ opt(s.swell.height_m), opt(s.swell.period_s), compass(s.swell.direction_deg) });
    try w.print("  Wind      {f} km/h, gusts {f}  from {s}\n", .{ opt(s.wind.speed_kmh), opt(s.wind.gusts_kmh), compass(s.wind.direction_deg) });
    try w.print("  Water     {f} °C     Air {f} °C\n", .{ opt(s.water_temp_c), opt(s.air_temp_c) });
    try w.print("  Pressure  {f} hPa    Cloud {f} %   Rain {f} mm\n", .{ opt(s.pressure_hpa), opt(s.cloud_cover_pct), opt(s.precipitation_mm) });
    try w.writeAll("  Tide*     ");
    if (s.tide.next_high) |h| try w.print("high {s} ({d} m)   ", .{ hm(h.time), h.height_m });
    if (s.tide.next_low) |l| try w.print("low {s} ({d} m)", .{ hm(l.time), l.height_m });
    try w.writeByte('\n');
    try w.print("  Sun       rise {s}  set {s}\n", .{ hm(s.sun.rise), hm(s.sun.set) });
    try w.print("  Moon      {s}, {d:.0}% lit  rise {s}  set {s}\n", .{ s.moon.phase, s.moon.illumination * 100, hm(s.moon.rise), hm(s.moon.set) });
    try w.writeAll("  Solunar   major ");
    try periods(w, s.solunar.major);
    try w.writeAll("   minor ");
    try periods(w, s.solunar.minor);
    try w.writeByte('\n');

    if (rep.days) |days| {
        try w.writeAll("\n  Date        Wave max  Wind max    Tides*                               Moon     Major periods\n");
        for (days) |d| {
            var wave: ?f64 = null;
            var wind: ?f64 = null;
            for (d.hourly) |h| {
                if (h.wave_height_m) |x| wave = @max(wave orelse x, x);
                if (h.wind_speed_kmh) |x| wind = @max(wind orelse x, x);
            }
            var nb: [2][32]u8 = undefined;
            try w.print("  {s}  {s:>6} m  {s:>5} km/h  ", .{ d.date, num(&nb[0], wave), num(&nb[1], wind) });
            var col: usize = 0;
            for (d.tide.extremes) |e| {
                try w.print("{c} {s}  ", .{ @as(u8, if (e.type == .high) 'H' else 'L'), hm(e.time) });
                col += 9;
            }
            try w.splatByteAll(' ', 37 -| col);
            try w.print("{d:>3.0}% lit  ", .{d.moon.illumination * 100});
            try periods(w, d.solunar.major);
            try w.writeByte('\n');
        }
        if (hourly) for (days) |d| try hours(w, d);
    }
    try w.writeAll("\n  * tide is an estimate from modelled sea level, not for navigation\n");
}

fn hours(w: *Writer, d: snapshot.Day) !void {
    try w.print("\n  {s}   sun {s}-{s}\n", .{ d.date, hm(d.sun.rise), hm(d.sun.set) });
    try w.writeAll("  Hour   Waves              Swell              Wind km/h (gust)      Air °C  hPa     Cloud  Rain  Tide* m\n");
    for (d.hourly) |h| {
        var b: [11][32]u8 = undefined;
        try w.print("  {s}  {s:>5} m {s:>4} s {s:<3}  {s:>5} m {s:>4} s {s:<3}  {s:>5} ({s:>5}) {s:<3}  {s:>6}  {s:>6}  {s:>4}%  {s:>4}  {s:>6}\n", .{
            hm(h.time),
            num(&b[0], h.wave_height_m),
            num(&b[1], h.wave_period_s),
            compass(h.wave_direction_deg),
            num(&b[2], h.swell_height_m),
            num(&b[3], h.swell_period_s),
            compass(h.swell_direction_deg),
            num(&b[4], h.wind_speed_kmh),
            num(&b[5], h.wind_gusts_kmh),
            compass(h.wind_direction_deg),
            num(&b[6], h.air_temp_c),
            num(&b[7], h.pressure_hpa),
            num(&b[8], h.cloud_cover_pct),
            num(&b[9], h.precipitation_mm),
            num(&b[10], h.sea_level_m),
        });
    }
}

fn compass(deg: ?f64) []const u8 {
    const names = [_][]const u8{ "N", "NNE", "NE", "ENE", "E", "ESE", "SE", "SSE", "S", "SSW", "SW", "WSW", "W", "WNW", "NW", "NNW" };
    const d = deg orelse return "?";
    const i: usize = @intFromFloat(@floor(@mod(d + 11.25, 360) / 22.5));
    return names[i % 16];
}

/// "HH:MM" from an ISO local time, or "--".
fn hm(iso: ?[]const u8) []const u8 {
    return if (iso) |s| s[11..16] else "--";
}

/// Optional number: prints "--" for missing data.
const Opt = struct {
    v: ?f64,
    pub fn format(o: Opt, w: *Writer) Writer.Error!void {
        if (o.v) |x| try w.print("{d}", .{x}) else try w.writeAll("--");
    }
};
fn opt(v: ?f64) Opt {
    return .{ .v = v };
}
/// Number as text so it can be padded with `{s:>N}`.
fn num(buf: []u8, v: ?f64) []const u8 {
    return std.fmt.bufPrint(buf, "{f}", .{opt(v)}) catch "?";
}

fn periods(w: *Writer, ps: []const Period) !void {
    if (ps.len == 0) return w.writeAll("--");
    for (ps, 0..) |p, i| {
        if (i > 0) try w.writeAll(", ");
        try w.print("{s}-{s}", .{ hm(p.start), hm(p.end) });
    }
}

const testing = std.testing;

test "compass points" {
    try testing.expectEqualStrings("N", compass(359));
    try testing.expectEqualStrings("NNE", compass(20));
    try testing.expectEqualStrings("SW", compass(225));
    try testing.expectEqualStrings("?", compass(null));
}

test "missing numbers print as --" {
    var buf: [32]u8 = undefined;
    try testing.expectEqualStrings("--", num(&buf, null));
    try testing.expectEqualStrings("0.74", num(&buf, 0.74));
}
