//! Builds the snapshot: raw Open-Meteo data + local moon/tide/time-zone math.
//! The struct field names below are the JSON keys.

const std = @import("std");
const Allocator = std.mem.Allocator;
const core = @import("core");
const moon = core.moon;
const tide = core.tide;
const tz = core.tz;
const meteo = @import("meteo.zig");

// ---- output shapes ----

pub const Vector = struct { height_m: ?f64, period_s: ?f64, direction_deg: ?f64 };
pub const Wind = struct { speed_kmh: ?f64, gusts_kmh: ?f64, direction_deg: ?f64 };
pub const TidePoint = struct { type: tide.Kind, time: []const u8, height_m: f64 };
pub const Period = struct { start: []const u8, end: []const u8, event: []const u8 };
pub const Solunar = struct { major: []Period, minor: []Period };
pub const Sun = struct { rise: ?[]const u8, set: ?[]const u8 };
pub const Moon = struct {
    phase: []const u8,
    illumination: f64,
    age_days: f64,
    rise: ?[]const u8,
    set: ?[]const u8,
    overhead: ?[]const u8,
    underfoot: ?[]const u8,
};

pub const Snapshot = struct {
    location: struct {
        lat: f64,
        lon: f64,
        /// Centre of the marine model grid cell actually used (~5 km).
        marine_grid_lat: f64,
        marine_grid_lon: f64,
        /// Distance from the requested point to that cell. Inside estuaries and
        /// bays the nearest sea cell can be several km away, on open coast.
        marine_grid_distance_km: f64,
        timezone: []const u8,
        /// Offset in effect now; each time string carries its own offset.
        utc_offset_s: i32,
    },
    time: []const u8,
    waves: Vector,
    swell: Vector,
    wind: Wind,
    water_temp_c: ?f64,
    air_temp_c: ?f64,
    pressure_hpa: ?f64,
    cloud_cover_pct: ?f64,
    precipitation_mm: ?f64,
    tide: struct {
        estimate: bool = true,
        level_m: ?f64,
        next_high: ?TidePoint,
        next_low: ?TidePoint,
    },
    sun: Sun,
    moon: Moon,
    solunar: Solunar,
};

pub const Hour = struct {
    time: []const u8,
    wave_height_m: ?f64,
    wave_period_s: ?f64,
    wave_direction_deg: ?f64,
    swell_height_m: ?f64,
    swell_period_s: ?f64,
    swell_direction_deg: ?f64,
    wind_speed_kmh: ?f64,
    wind_gusts_kmh: ?f64,
    wind_direction_deg: ?f64,
    water_temp_c: ?f64,
    air_temp_c: ?f64,
    pressure_hpa: ?f64,
    cloud_cover_pct: ?f64,
    precipitation_mm: ?f64,
    sea_level_m: ?f64,
};

pub const Day = struct {
    date: []const u8,
    tide: struct { estimate: bool = true, extremes: []TidePoint },
    sun: Sun,
    moon: Moon,
    solunar: Solunar,
    hourly: []Hour,
};

pub const Report = struct { snapshot: Snapshot, days: ?[]Day };

pub const BuildError = error{ NoMarineData, NoWeatherData, OutOfMemory };

// ---- building ----

pub fn build(arena: Allocator, data: meteo.Data, lat: f64, lon: f64, now: i64, n_days: ?u8) BuildError!Report {
    const w = data.weather.hourly;
    const m = data.marine.hourly;
    const off_now = data.weather.utc_offset_seconds;
    const zone = tz.Zone.init(data.weather.timezone, off_now, now);

    // Inland or out-of-coverage spots get all-null marine series.
    if (allNull(m.wave_height) or allNull(m.sea_level_height_msl)) return error.NoMarineData;
    const wi = hourIndex(w.time, now) orelse return error.NoWeatherData;
    const mi = hourIndex(m.time, now) orelse return error.NoMarineData;
    if (m.wave_height[mi] == null) return error.NoMarineData;

    const extremes = try tide.findExtremes(arena, m.time, m.sea_level_height_msl);
    const today = zone.dayStart(now);
    const tomorrow = zone.nextDay(today);

    const snap: Snapshot = .{
        .location = .{
            .lat = lat,
            .lon = lon,
            .marine_grid_lat = round(data.marine.latitude, 4),
            .marine_grid_lon = round(data.marine.longitude, 4),
            .marine_grid_distance_km = round(distanceKm(lat, lon, data.marine.latitude, data.marine.longitude), 1),
            .timezone = data.weather.timezone,
            .utc_offset_s = off_now,
        },
        .time = try isoLocal(arena, w.time[wi], zone),
        .waves = .{ .height_m = r(m.wave_height[mi], 2), .period_s = r(m.wave_period[mi], 1), .direction_deg = r(m.wave_direction[mi], 0) },
        .swell = .{ .height_m = r(m.swell_wave_height[mi], 2), .period_s = r(m.swell_wave_period[mi], 1), .direction_deg = r(m.swell_wave_direction[mi], 0) },
        .wind = .{ .speed_kmh = r(w.wind_speed_10m[wi], 1), .gusts_kmh = r(w.wind_gusts_10m[wi], 1), .direction_deg = r(w.wind_direction_10m[wi], 0) },
        .water_temp_c = r(m.sea_surface_temperature[mi], 1),
        .air_temp_c = r(w.temperature_2m[wi], 1),
        .pressure_hpa = r(w.pressure_msl[wi], 1),
        .cloud_cover_pct = r(w.cloud_cover[wi], 0),
        .precipitation_mm = r(w.precipitation[wi], 1),
        .tide = .{
            .level_m = r(m.sea_level_height_msl[mi], 2),
            .next_high = try tidePoint(arena, tide.next(extremes, .high, now), zone),
            .next_low = try tidePoint(arena, tide.next(extremes, .low, now), zone),
        },
        .sun = try sunFor(arena, data.weather, today, tomorrow, zone),
        .moon = try moonFor(arena, now, today, tomorrow, lat, lon, zone),
        .solunar = try solunarFor(arena, moon.events(today, tomorrow, lat, lon), zone),
    };

    const days: ?[]Day = if (n_days) |n| blk: {
        const out = try arena.alloc(Day, n);
        var start = today;
        for (out) |*d| {
            const end = zone.nextDay(start);
            defer start = end;

            var pts: std.ArrayList(TidePoint) = .empty;
            for (extremes) |e| if (e.time >= start and e.time < end) {
                try pts.append(arena, (try tidePoint(arena, e, zone)).?);
            };
            var hours: std.ArrayList(Hour) = .empty;
            for (w.time, 0..) |ts, i| if (ts >= start and ts < end) {
                const j = hourIndex(m.time, ts);
                try hours.append(arena, .{
                    .time = try isoLocal(arena, ts, zone),
                    .wave_height_m = at(m.wave_height, j, 2),
                    .wave_period_s = at(m.wave_period, j, 1),
                    .wave_direction_deg = at(m.wave_direction, j, 0),
                    .swell_height_m = at(m.swell_wave_height, j, 2),
                    .swell_period_s = at(m.swell_wave_period, j, 1),
                    .swell_direction_deg = at(m.swell_wave_direction, j, 0),
                    .wind_speed_kmh = r(w.wind_speed_10m[i], 1),
                    .wind_gusts_kmh = r(w.wind_gusts_10m[i], 1),
                    .wind_direction_deg = r(w.wind_direction_10m[i], 0),
                    .water_temp_c = at(m.sea_surface_temperature, j, 1),
                    .air_temp_c = r(w.temperature_2m[i], 1),
                    .pressure_hpa = r(w.pressure_msl[i], 1),
                    .cloud_cover_pct = r(w.cloud_cover[i], 0),
                    .precipitation_mm = r(w.precipitation[i], 1),
                    .sea_level_m = at(m.sea_level_height_msl, j, 2),
                });
            };
            const noon = start + @divTrunc(end - start, 2);
            d.* = .{
                .date = (try isoLocal(arena, start, zone))[0..10],
                .tide = .{ .extremes = pts.items },
                .sun = try sunFor(arena, data.weather, start, end, zone),
                .moon = try moonFor(arena, noon, start, end, lat, lon, zone), // phase at local noon
                .solunar = try solunarFor(arena, moon.events(start, end, lat, lon), zone),
                .hourly = hours.items,
            };
        }
        break :blk out;
    } else null;

    return .{ .snapshot = snap, .days = days };
}

fn moonFor(arena: Allocator, at_time: i64, start: i64, end: i64, lat: f64, lon: f64, zone: tz.Zone) !Moon {
    const p = moon.phase(@floatFromInt(at_time));
    const ev = moon.events(start, end, lat, lon);
    return .{
        .phase = p.name,
        .illumination = round(p.illumination, 3),
        .age_days = round(p.age_days, 1),
        .rise = try isoOpt(arena, ev.rise, zone),
        .set = try isoOpt(arena, ev.set, zone),
        .overhead = try isoOpt(arena, ev.overhead, zone),
        .underfoot = try isoOpt(arena, ev.underfoot, zone),
    };
}

/// Solunar theory: major periods (~2 h) centre on the Moon overhead and
/// underfoot; minor periods (~1 h) centre on moonrise and moonset.
fn solunarFor(arena: Allocator, ev: moon.Events, zone: tz.Zone) !Solunar {
    const Spec = struct { t: i64, half: i64, major: bool, name: []const u8 };
    var specs: std.ArrayList(Spec) = .empty;
    const all = [_]struct { ?i64, i64, bool, []const u8 }{
        .{ ev.overhead, 3600, true, "moon overhead" },
        .{ ev.underfoot, 3600, true, "moon underfoot" },
        .{ ev.rise, 1800, false, "moonrise" },
        .{ ev.set, 1800, false, "moonset" },
    };
    for (all) |x| if (x[0]) |t| try specs.append(arena, .{ .t = t, .half = x[1], .major = x[2], .name = x[3] });
    // sort by instant, not by string: offsets can differ within a switch day
    std.mem.sort(Spec, specs.items, {}, struct {
        fn lt(_: void, a: Spec, b: Spec) bool {
            return a.t < b.t;
        }
    }.lt);

    var major: std.ArrayList(Period) = .empty;
    var minor: std.ArrayList(Period) = .empty;
    for (specs.items) |s| try (if (s.major) &major else &minor).append(arena, .{
        .start = try isoLocal(arena, s.t - s.half, zone),
        .end = try isoLocal(arena, s.t + s.half, zone),
        .event = s.name,
    });
    return .{ .major = major.items, .minor = minor.items };
}

fn tidePoint(arena: Allocator, e: ?tide.Extreme, zone: tz.Zone) !?TidePoint {
    const x = e orelse return null;
    return .{ .type = x.kind, .time = try isoLocal(arena, x.time, zone), .height_m = round(x.height, 2) };
}

/// Great-circle distance (haversine, mean Earth radius).
fn distanceKm(lat1: f64, lon1: f64, lat2: f64, lon2: f64) f64 {
    const rad = std.math.pi / 180.0;
    const dlat = (lat2 - lat1) * rad;
    const dlon = (lon2 - lon1) * rad;
    const a = std.math.pow(f64, @sin(dlat / 2), 2) + @cos(lat1 * rad) * @cos(lat2 * rad) * std.math.pow(f64, @sin(dlon / 2), 2);
    return 2 * 6371.0 * std.math.asin(@sqrt(a));
}

test "distanceKm" {
    try testing.expectApproxEqAbs(0, distanceKm(38.5, -8.9, 38.5, -8.9), 1e-9);
    // one degree of latitude is ~111.2 km
    try testing.expectApproxEqAbs(111.2, distanceKm(38, -9, 39, -9), 0.1);
}

fn allNull(xs: []const ?f64) bool {
    for (xs) |x| if (x != null) return false;
    return true;
}

/// Index of the last hourly sample at or before `t`.
fn hourIndex(times: []const i64, t: i64) ?usize {
    var found: ?usize = null;
    for (times, 0..) |ts, i| {
        if (ts > t) break;
        found = i;
    }
    // too far past the series means there is no sample for "now"
    if (found) |i| if (t - times[i] >= 3600) return null;
    return found;
}

fn at(xs: []const ?f64, i: ?usize, digits: u8) ?f64 {
    return r(xs[i orelse return null], digits);
}

fn r(x: ?f64, digits: u8) ?f64 {
    return round(x orelse return null, digits);
}

fn round(x: f64, digits: u8) f64 {
    const p = std.math.pow(f64, 10, @floatFromInt(digits));
    return @round(x * p) / p;
}

/// "2026-11-28T06:41+00:00" in the spot's local time, with the offset in effect at `t`.
pub fn isoLocal(arena: Allocator, t: i64, zone: tz.Zone) ![]const u8 {
    const off = zone.offsetAt(t);
    const local: u64 = @intCast(t + off);
    const es: std.time.epoch.EpochSeconds = .{ .secs = local };
    const yd = es.getEpochDay().calculateYearDay();
    const md = yd.calculateMonthDay();
    const ds = es.getDaySeconds();
    const a = @abs(off);
    return std.fmt.allocPrint(arena, "{d:0>4}-{d:0>2}-{d:0>2}T{d:0>2}:{d:0>2}{c}{d:0>2}:{d:0>2}", .{
        yd.year,              md.month.numeric(),      md.day_index + 1,
        ds.getHoursIntoDay(), ds.getMinutesIntoHour(), @as(u8, if (off < 0) '-' else '+'),
        a / 3600,             (a % 3600) / 60,
    });
}

/// Sunrise/sunset of the local day [start, end); both null during polar day/night.
fn sunFor(arena: Allocator, w: meteo.Weather, start: i64, end: i64, zone: tz.Zone) !Sun {
    for (w.daily.sunrise, w.daily.sunset) |rise, set| {
        if (rise != set and rise >= start and rise < end)
            return .{ .rise = try isoLocal(arena, rise, zone), .set = try isoLocal(arena, set, zone) };
    }
    return .{ .rise = null, .set = null };
}

fn isoOpt(arena: Allocator, t: ?i64, zone: tz.Zone) !?[]const u8 {
    return if (t) |x| try isoLocal(arena, x, zone) else null;
}

const testing = std.testing;

test "isoLocal formats offsets, including negative and half-hour zones" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    try testing.expectEqualStrings("2026-11-28T00:00+00:00", try isoLocal(a, 1795824000, .fixed(0)));
    try testing.expectEqualStrings("2026-11-27T19:00-05:00", try isoLocal(a, 1795824000, .fixed(-5 * 3600)));
    try testing.expectEqualStrings("2026-11-28T05:30+05:30", try isoLocal(a, 1795824000, .fixed(5 * 3600 + 1800)));
}

test "hourIndex picks the current hour and rejects stale data" {
    const times = [_]i64{ 0, 3600, 7200 };
    try testing.expectEqual(1, hourIndex(&times, 3600 + 1799));
    try testing.expectEqual(2, hourIndex(&times, 7200 + 3599));
    try testing.expectEqual(null, hourIndex(&times, 7200 + 3600));
    try testing.expectEqual(null, hourIndex(&times, -1));
}

/// Synthetic Open-Meteo response: `hours` hourly samples from `t0`, constant
/// weather, a 12.42 h sine tide, and optionally no marine data (inland).
fn fixture(a: Allocator, t0: i64, hours: usize, tz_name: []const u8, off: i32, inland: bool) !meteo.Data {
    const times = try a.alloc(i64, hours);
    const flat = try a.alloc(?f64, hours);
    const sea = try a.alloc(?f64, hours);
    const none = try a.alloc(?f64, hours);
    for (0..hours) |k| {
        times[k] = t0 + @as(i64, @intCast(k)) * 3600;
        flat[k] = 1.0;
        sea[k] = @cos(2 * std.math.pi * @as(f64, @floatFromInt(k)) / 12.42);
        none[k] = null;
    }
    const marine_series = if (inland) none else flat;
    return .{
        .weather = .{ .utc_offset_seconds = off, .timezone = tz_name, .hourly = .{
            .time = times,
            .temperature_2m = flat,
            .wind_speed_10m = flat,
            .wind_gusts_10m = flat,
            .wind_direction_10m = flat,
            .pressure_msl = flat,
            .cloud_cover = flat,
            .precipitation = flat,
        }, .daily = .{ .sunrise = &.{}, .sunset = &.{} } },
        .marine = .{ .latitude = 38.46, .longitude = -8.87, .hourly = .{
            .time = times,
            .wave_height = marine_series,
            .wave_period = marine_series,
            .wave_direction = marine_series,
            .swell_wave_height = marine_series,
            .swell_wave_period = marine_series,
            .swell_wave_direction = marine_series,
            .sea_surface_temperature = marine_series,
            .sea_level_height_msl = if (inland) none else sea,
        } },
    };
}

test "build: DST spring-forward day in Lisbon has 23 hours and +01:00 after the switch" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const mar28: i64 = 1774656000; // 2026-03-28 00:00 UTC
    // Open-Meteo reports the offset in effect now (WET, 0) for the whole series
    const data = try fixture(a, mar28, 96, "Europe/Lisbon", 0, false);
    const rep = try build(a, data, 38.48, -8.89, mar28 + 12 * 3600, 3);
    const days = rep.days.?;

    try testing.expectEqualStrings("2026-03-28", days[0].date);
    try testing.expectEqual(24, days[0].hourly.len);
    try testing.expectEqualStrings("2026-03-29", days[1].date);
    try testing.expectEqual(23, days[1].hourly.len);
    try testing.expectEqualStrings("2026-03-29T00:00+00:00", days[1].hourly[0].time);
    try testing.expectEqualStrings("2026-03-29T02:00+01:00", days[1].hourly[1].time); // 01:00 skipped
    try testing.expectEqualStrings("2026-03-30", days[2].date);
    try testing.expectEqualStrings("2026-03-30T00:00+01:00", days[2].hourly[0].time);
    try testing.expectEqualStrings("2026-03-28T12:00+00:00", rep.snapshot.time);
    try testing.expect(rep.snapshot.tide.next_high != null and rep.snapshot.tide.next_low != null);
}

test "sunFor picks the day's pair and treats polar night as none" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const d0: i64 = 1795996800; // 2026-11-30 00:00 UTC
    var w = (try fixture(a, d0, 48, "Europe/Lisbon", 0, false)).weather;
    var rise = [_]i64{ d0 + 7 * 3600 + 38 * 60, d0 + 86400 + 7 * 3600 + 39 * 60 };
    var set = [_]i64{ d0 + 17 * 3600 + 15 * 60, d0 + 86400 + 17 * 3600 + 15 * 60 };
    w.daily = .{ .sunrise = &rise, .sunset = &set };
    const s = try sunFor(a, w, d0 + 86400, d0 + 2 * 86400, .fixed(0));
    try testing.expectEqualStrings("2026-12-01T07:39+00:00", s.rise.?);
    try testing.expectEqualStrings("2026-12-01T17:15+00:00", s.set.?);

    var polar = [_]i64{d0};
    w.daily = .{ .sunrise = &polar, .sunset = &polar };
    try testing.expectEqual(null, (try sunFor(a, w, d0, d0 + 86400, .fixed(0))).rise);
}

test "build: inland spot is an error, not a partial snapshot" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const data = try fixture(a, 1795824000, 48, "Europe/Madrid", 3600, true);
    try testing.expectError(error.NoMarineData, build(a, data, 40.42, -3.70, 1795824000 + 3600, null));
}

test "build: data that does not cover now is an error" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const data = try fixture(a, 1795824000, 24, "Europe/Lisbon", 0, false);
    try testing.expectError(error.NoWeatherData, build(a, data, 38.48, -8.89, 1795824000 + 48 * 3600, null));
}
