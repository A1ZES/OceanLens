//! Moon phase, illumination, rise/set and transits, computed locally.
//!
//! Position: truncated lunar theory from Meeus, "Astronomical Algorithms"
//! (2nd ed.), ch. 47 (largest terms only, error ~0.01 deg). Sun: low-precision
//! formula from ch. 25. Rise/set use the standard altitude
//! h0 = 0.7275 * parallax - 34' (refraction + topocentric parallax).
//! That is accurate to about a minute or two, plenty for fishing.

const std = @import("std");
const math = std.math;

const deg = math.pi / 180.0;

fn sinD(x: f64) f64 {
    return @sin(x * deg);
}
fn cosD(x: f64) f64 {
    return @cos(x * deg);
}
/// Wrap to [0, 360).
fn rev(x: f64) f64 {
    return @mod(x, 360.0);
}
/// Wrap to [-180, 180).
fn wrap180(x: f64) f64 {
    return @mod(x + 180.0, 360.0) - 180.0;
}

pub fn julianDay(unix: f64) f64 {
    return unix / 86400.0 + 2440587.5;
}

pub const Ecliptic = struct {
    lon: f64, // degrees
    lat: f64, // degrees
    dist_km: f64,
};

// Periodic terms: multiples of D, M, M', F and the coefficient.
const Term = struct { d: i8, m: i8, mp: i8, f: i8, c: f64 };

// Longitude (1e-6 deg) — Meeus table 47.A, |coef| >= 2000.
const lon_terms = [_]Term{
    .{ .d = 0, .m = 0, .mp = 1, .f = 0, .c = 6288774 }, .{ .d = 2, .m = 0, .mp = -1, .f = 0, .c = 1274027 },
    .{ .d = 2, .m = 0, .mp = 0, .f = 0, .c = 658314 },  .{ .d = 0, .m = 0, .mp = 2, .f = 0, .c = 213618 },
    .{ .d = 0, .m = 1, .mp = 0, .f = 0, .c = -185116 }, .{ .d = 0, .m = 0, .mp = 0, .f = 2, .c = -114332 },
    .{ .d = 2, .m = 0, .mp = -2, .f = 0, .c = 58793 },  .{ .d = 2, .m = -1, .mp = -1, .f = 0, .c = 57066 },
    .{ .d = 2, .m = 0, .mp = 1, .f = 0, .c = 53322 },   .{ .d = 2, .m = -1, .mp = 0, .f = 0, .c = 45758 },
    .{ .d = 0, .m = 1, .mp = -1, .f = 0, .c = -40923 }, .{ .d = 1, .m = 0, .mp = 0, .f = 0, .c = -34720 },
    .{ .d = 0, .m = 1, .mp = 1, .f = 0, .c = -30383 },  .{ .d = 2, .m = 0, .mp = 0, .f = -2, .c = 15327 },
    .{ .d = 0, .m = 0, .mp = 1, .f = 2, .c = -12528 },  .{ .d = 0, .m = 0, .mp = 1, .f = -2, .c = 10980 },
    .{ .d = 4, .m = 0, .mp = -1, .f = 0, .c = 10675 },  .{ .d = 0, .m = 0, .mp = 3, .f = 0, .c = 10034 },
    .{ .d = 4, .m = 0, .mp = -2, .f = 0, .c = 8548 },   .{ .d = 2, .m = 1, .mp = -1, .f = 0, .c = -7888 },
    .{ .d = 2, .m = 1, .mp = 0, .f = 0, .c = -6766 },   .{ .d = 1, .m = 0, .mp = -1, .f = 0, .c = -5163 },
    .{ .d = 1, .m = 1, .mp = 0, .f = 0, .c = 4987 },    .{ .d = 2, .m = -1, .mp = 1, .f = 0, .c = 4036 },
    .{ .d = 2, .m = 0, .mp = 2, .f = 0, .c = 3994 },    .{ .d = 4, .m = 0, .mp = 0, .f = 0, .c = 3861 },
    .{ .d = 2, .m = 0, .mp = -3, .f = 0, .c = 3665 },   .{ .d = 0, .m = 1, .mp = -2, .f = 0, .c = -2689 },
    .{ .d = 2, .m = 0, .mp = -1, .f = 2, .c = -2602 },  .{ .d = 2, .m = -1, .mp = -2, .f = 0, .c = 2390 },
    .{ .d = 1, .m = 0, .mp = 1, .f = 0, .c = -2348 },   .{ .d = 2, .m = -2, .mp = 0, .f = 0, .c = 2236 },
    .{ .d = 0, .m = 1, .mp = 2, .f = 0, .c = -2120 },   .{ .d = 0, .m = 2, .mp = 0, .f = 0, .c = -2069 },
};

// Distance (1e-3 km) — Meeus table 47.A, |coef| >= 6000.
const dist_terms = [_]Term{
    .{ .d = 0, .m = 0, .mp = 1, .f = 0, .c = -20905355 }, .{ .d = 2, .m = 0, .mp = -1, .f = 0, .c = -3699111 },
    .{ .d = 2, .m = 0, .mp = 0, .f = 0, .c = -2955968 },  .{ .d = 0, .m = 0, .mp = 2, .f = 0, .c = -569925 },
    .{ .d = 0, .m = 1, .mp = 0, .f = 0, .c = 48888 },     .{ .d = 2, .m = 0, .mp = -2, .f = 0, .c = 246158 },
    .{ .d = 2, .m = -1, .mp = -1, .f = 0, .c = -152138 }, .{ .d = 2, .m = 0, .mp = 1, .f = 0, .c = -170733 },
    .{ .d = 2, .m = -1, .mp = 0, .f = 0, .c = -204586 },  .{ .d = 0, .m = 1, .mp = -1, .f = 0, .c = -129620 },
    .{ .d = 1, .m = 0, .mp = 0, .f = 0, .c = 108743 },    .{ .d = 0, .m = 1, .mp = 1, .f = 0, .c = 104755 },
    .{ .d = 2, .m = 0, .mp = 0, .f = -2, .c = 10321 },    .{ .d = 0, .m = 0, .mp = 1, .f = -2, .c = 79661 },
    .{ .d = 4, .m = 0, .mp = -1, .f = 0, .c = -34782 },   .{ .d = 0, .m = 0, .mp = 3, .f = 0, .c = -23210 },
    .{ .d = 4, .m = 0, .mp = -2, .f = 0, .c = -21636 },   .{ .d = 2, .m = 1, .mp = -1, .f = 0, .c = 24208 },
    .{ .d = 2, .m = 1, .mp = 0, .f = 0, .c = 30824 },     .{ .d = 1, .m = 0, .mp = -1, .f = 0, .c = -8379 },
    .{ .d = 1, .m = 1, .mp = 0, .f = 0, .c = -16675 },    .{ .d = 2, .m = -1, .mp = 1, .f = 0, .c = -12831 },
    .{ .d = 2, .m = 0, .mp = 2, .f = 0, .c = -10445 },    .{ .d = 4, .m = 0, .mp = 0, .f = 0, .c = -11650 },
    .{ .d = 2, .m = 0, .mp = -3, .f = 0, .c = 14403 },    .{ .d = 0, .m = 1, .mp = -2, .f = 0, .c = -7003 },
    .{ .d = 2, .m = -1, .mp = -2, .f = 0, .c = 10056 },   .{ .d = 1, .m = 0, .mp = 1, .f = 0, .c = 6322 },
    .{ .d = 2, .m = -2, .mp = 0, .f = 0, .c = -9884 },
};

// Latitude (1e-6 deg) — Meeus table 47.B, |coef| >= 1700.
const lat_terms = [_]Term{
    .{ .d = 0, .m = 0, .mp = 0, .f = 1, .c = 5128122 }, .{ .d = 0, .m = 0, .mp = 1, .f = 1, .c = 280602 },
    .{ .d = 0, .m = 0, .mp = 1, .f = -1, .c = 277693 }, .{ .d = 2, .m = 0, .mp = 0, .f = -1, .c = 173237 },
    .{ .d = 2, .m = 0, .mp = -1, .f = 1, .c = 55413 },  .{ .d = 2, .m = 0, .mp = -1, .f = -1, .c = 46271 },
    .{ .d = 2, .m = 0, .mp = 0, .f = 1, .c = 32573 },   .{ .d = 0, .m = 0, .mp = 2, .f = 1, .c = 17198 },
    .{ .d = 2, .m = 0, .mp = 1, .f = -1, .c = 9266 },   .{ .d = 0, .m = 0, .mp = 2, .f = -1, .c = 8822 },
    .{ .d = 2, .m = -1, .mp = 0, .f = -1, .c = 8216 },  .{ .d = 2, .m = 0, .mp = -2, .f = -1, .c = 4324 },
    .{ .d = 2, .m = 0, .mp = 1, .f = 1, .c = 4200 },    .{ .d = 2, .m = 1, .mp = 0, .f = -1, .c = -3359 },
    .{ .d = 2, .m = -1, .mp = -1, .f = 1, .c = 2463 },  .{ .d = 2, .m = -1, .mp = 0, .f = 1, .c = 2211 },
    .{ .d = 2, .m = -1, .mp = -1, .f = -1, .c = 2065 }, .{ .d = 0, .m = 1, .mp = -1, .f = -1, .c = -1870 },
    .{ .d = 4, .m = 0, .mp = -1, .f = -1, .c = 1828 },  .{ .d = 0, .m = 1, .mp = 0, .f = 1, .c = -1794 },
};

const Args = struct { D: f64, M: f64, Mp: f64, F: f64, E: f64 };

fn sumTerms(terms: []const Term, a: Args, comptime useSin: bool) f64 {
    var s: f64 = 0;
    for (terms) |tm| {
        const arg = @as(f64, @floatFromInt(tm.d)) * a.D + @as(f64, @floatFromInt(tm.m)) * a.M +
            @as(f64, @floatFromInt(tm.mp)) * a.Mp + @as(f64, @floatFromInt(tm.f)) * a.F;
        // terms with the Sun's anomaly M scale with Earth's orbit eccentricity
        const e: f64 = switch (@abs(tm.m)) {
            0 => 1,
            1 => a.E,
            else => a.E * a.E,
        };
        s += tm.c * e * (if (useSin) sinD(arg) else cosD(arg));
    }
    return s;
}

/// Geocentric ecliptic position of the Moon (mean equinox of date, no nutation).
pub fn moonPosition(jd: f64) Ecliptic {
    const T = (jd - 2451545.0) / 36525.0;
    const Lp = rev(218.3164477 + 481267.88123421 * T);
    const a: Args = .{
        .D = rev(297.8501921 + 445267.1114034 * T),
        .M = rev(357.5291092 + 35999.0502909 * T),
        .Mp = rev(134.9633964 + 477198.8675055 * T),
        .F = rev(93.2720950 + 483202.0175233 * T),
        .E = 1 - 0.002516 * T - 0.0000074 * T * T,
    };
    const A1 = rev(119.75 + 131.849 * T);
    const A2 = rev(53.09 + 479264.290 * T);
    const A3 = rev(313.45 + 481266.484 * T);

    var sl = sumTerms(&lon_terms, a, true);
    sl += 3958 * sinD(A1) + 1962 * sinD(Lp - a.F) + 318 * sinD(A2);
    var sb = sumTerms(&lat_terms, a, true);
    sb += -2235 * sinD(Lp) + 382 * sinD(A3) + 175 * sinD(A1 - a.F) + 175 * sinD(A1 + a.F) +
        127 * sinD(Lp - a.Mp) - 115 * sinD(Lp + a.Mp);
    const sr = sumTerms(&dist_terms, a, false);

    return .{
        .lon = rev(Lp + sl / 1e6),
        .lat = sb / 1e6,
        .dist_km = 385000.56 + sr / 1000,
    };
}

/// Apparent-ish geocentric longitude of the Sun, degrees (Meeus ch. 25, low precision).
pub fn sunLongitude(jd: f64) f64 {
    const T = (jd - 2451545.0) / 36525.0;
    const L0 = 280.46646 + 36000.76983 * T;
    const M = 357.52911 + 35999.05029 * T;
    const C = (1.914602 - 0.004817 * T) * sinD(M) + 0.019993 * sinD(2 * M) + 0.000289 * sinD(3 * M);
    return rev(L0 + C);
}

pub const Phase = struct {
    /// Moon minus Sun ecliptic longitude, 0..360: 0 new, 90 first quarter, 180 full.
    elongation: f64,
    /// Illuminated fraction of the disc, 0..1.
    illumination: f64,
    /// Days since new moon (approx., from elongation).
    age_days: f64,
    name: []const u8,
};

const synodic_month = 29.530588853;
const sun_dist_km = 149597870.7;

pub fn phase(unix: f64) Phase {
    const jd = julianDay(unix);
    const m = moonPosition(jd);
    const elong = rev(m.lon - sunLongitude(jd));
    // geocentric elongation (with latitude), then phase angle (Meeus 48.2/48.3)
    const psi = math.acos(cosD(m.lat) * cosD(elong));
    const i = math.atan2(sun_dist_km * @sin(psi), m.dist_km - sun_dist_km * @cos(psi));
    return .{
        .elongation = elong,
        .illumination = (1 + @cos(i)) / 2,
        .age_days = elong / 360.0 * synodic_month,
        .name = phaseName(elong),
    };
}

fn phaseName(elong: f64) []const u8 {
    const names = [_][]const u8{
        "new moon",  "waxing crescent", "first quarter", "waxing gibbous",
        "full moon", "waning gibbous",  "last quarter",  "waning crescent",
    };
    const idx: usize = @intFromFloat(@floor(rev(elong + 22.5) / 45.0));
    return names[idx % 8];
}

const Horizontal = struct { alt: f64, hour_angle: f64, parallax: f64 };

/// Moon altitude (degrees, geocentric) and local hour angle at a place.
fn horizontal(unix: f64, lat: f64, lon: f64) Horizontal {
    const jd = julianDay(unix);
    const T = (jd - 2451545.0) / 36525.0;
    const m = moonPosition(jd);
    const eps = 23.4392911 - 0.0130042 * T;
    const ra = math.atan2(sinD(m.lon) * cosD(eps) - @tan(m.lat * deg) * sinD(eps), cosD(m.lon)) / deg;
    const dec = math.asin(sinD(m.lat) * cosD(eps) + cosD(m.lat) * sinD(eps) * sinD(m.lon)) / deg;
    const gmst = 280.46061837 + 360.98564736629 * (jd - 2451545.0) + 0.000387933 * T * T;
    const H = wrap180(gmst + lon - ra);
    const alt = math.asin(sinD(lat) * sinD(dec) + cosD(lat) * cosD(dec) * cosD(H)) / deg;
    return .{ .alt = alt, .hour_angle = H, .parallax = math.asin(6378.14 / m.dist_km) / deg };
}

pub const Events = struct {
    // Unix seconds (UTC); null when the event does not happen in the window
    // (the Moon skips one rise and one set roughly each month).
    rise: ?i64 = null,
    set: ?i64 = null,
    /// Upper transit: Moon highest ("overhead").
    overhead: ?i64 = null,
    /// Lower transit: Moon lowest ("underfoot").
    underfoot: ?i64 = null,
};

const step_s = 600; // scan step: the Moon's altitude changes < 3 deg in 10 min

/// Rise, set and transits in [start, end). A local day is usually 24 h,
/// but 23 or 25 h on daylight-saving switch days.
pub fn events(start: i64, end: i64, lat: f64, lon: f64) Events {
    var ev: Events = .{};
    var t0 = start;
    var prev = sample(t0, lat, lon);
    while (t0 < end) : (t0 += step_s) {
        const t1 = t0 + step_s;
        const cur = sample(t1, lat, lon);
        if (prev.rs < 0 and cur.rs >= 0 and ev.rise == null) ev.rise = refine(t0, t1, lat, lon, .rs);
        if (prev.rs >= 0 and cur.rs < 0 and ev.set == null) ev.set = refine(t0, t1, lat, lon, .rs);
        // hour-angle crossings; the |x| < 90 guard skips the ±180 wrap jump
        if (crosses(prev.upper, cur.upper) and ev.overhead == null) ev.overhead = refine(t0, t1, lat, lon, .upper);
        if (crosses(prev.lower, cur.lower) and ev.underfoot == null) ev.underfoot = refine(t0, t1, lat, lon, .lower);
        prev = cur;
    }
    inline for (.{ "rise", "set", "overhead", "underfoot" }) |f| {
        if (@field(ev, f)) |x| if (x >= end) {
            @field(ev, f) = null;
        };
    }
    return ev;
}

fn crosses(a: f64, b: f64) bool {
    return a < 0 and b >= 0 and @abs(a) < 90 and @abs(b) < 90;
}

const Sample = struct { rs: f64, upper: f64, lower: f64 };
const Which = enum { rs, upper, lower };

fn sample(unix: i64, lat: f64, lon: f64) Sample {
    const h = horizontal(@floatFromInt(unix), lat, lon);
    return .{
        .rs = h.alt - (0.7275 * h.parallax - 34.0 / 60.0),
        .upper = h.hour_angle,
        .lower = wrap180(h.hour_angle - 180),
    };
}

/// Bisection to 1 second on a bracket where the chosen function changes sign.
fn refine(lo_in: i64, hi_in: i64, lat: f64, lon: f64, comptime which: Which) i64 {
    var lo = lo_in;
    var hi = hi_in;
    const f_lo = @field(sample(lo, lat, lon), @tagName(which));
    while (hi - lo > 1) {
        const mid = lo + @divFloor(hi - lo, 2);
        const f_mid = @field(sample(mid, lat, lon), @tagName(which));
        if ((f_mid >= 0) == (f_lo >= 0)) lo = mid else hi = mid;
    }
    return hi;
}

const testing = std.testing;

test "Meeus example 47.a: position 1992-04-12 0h TD" {
    const m = moonPosition(2448724.5);
    try testing.expectApproxEqAbs(133.162655, m.lon, 0.01);
    try testing.expectApproxEqAbs(-3.229126, m.lat, 0.01);
    try testing.expectApproxEqAbs(368409.7, m.dist_km, 20);
}

test "phase near known full and new moons" {
    // full moon 2024-01-25 17:54 UTC, new moon 2024-04-08 18:21 UTC (total eclipse)
    const full = phase(1706205240);
    try testing.expectEqualStrings("full moon", full.name);
    try testing.expect(full.illumination > 0.99);
    const new = phase(1712600460);
    try testing.expectEqualStrings("new moon", new.name);
    try testing.expect(new.illumination < 0.01);
    try testing.expect(new.age_days < 0.2 or new.age_days > 29.3);
}

test "phase names around the cycle" {
    try testing.expectEqualStrings("first quarter", phaseName(90));
    try testing.expectEqualStrings("waxing gibbous", phaseName(135));
    try testing.expectEqualStrings("last quarter", phaseName(270));
    try testing.expectEqualStrings("new moon", phaseName(359));
    try testing.expectEqualStrings("waning crescent", phaseName(320));
}

test "rise, set and transit match timeanddate.com for Setúbal, 2026-11-28/29" {
    // Published (local = UTC in Nov): 28th rise 21:32 set 11:31 transit 03:59;
    // 29th rise 22:47 set 12:08 transit 04:56.
    const Ref = struct { day: i64, rise: i64, set: i64, overhead: i64 };
    const refs = [_]Ref{
        .{ .day = 1795824000, .rise = 21 * 60 + 32, .set = 11 * 60 + 31, .overhead = 3 * 60 + 59 },
        .{ .day = 1795824000 + 86400, .rise = 22 * 60 + 47, .set = 12 * 60 + 8, .overhead = 4 * 60 + 56 },
    };
    for (refs) |ref| {
        const ev = events(ref.day, ref.day + 86400, 38.5244, -8.8882);
        try testing.expect(@abs(@divTrunc(ev.rise.? - ref.day, 60) - ref.rise) <= 2);
        try testing.expect(@abs(@divTrunc(ev.set.? - ref.day, 60) - ref.set) <= 2);
        try testing.expect(@abs(@divTrunc(ev.overhead.? - ref.day, 60) - ref.overhead) <= 2);
    }
}

test "a day with no moonrise: Sydney 2026-11-29 (timeanddate.com: no rise, set 10:06 AEDT)" {
    const day: i64 = 1795824000 + 13 * 3600; // 2026-11-29 00:00 AEDT (+11) = 11-28 13:00 UTC
    const ev = events(day, day + 86400, -33.8688, 151.2093);
    try testing.expectEqual(null, ev.rise);
    try testing.expect(@abs(@divTrunc(ev.set.? - day, 60) - (10 * 60 + 6)) <= 2);
}

test "events are ordered sensibly and inside the day" {
    const start: i64 = 1795824000; // 2026-11-28 00:00 UTC
    const ev = events(start, start + 86400, 38.48, -8.89);
    inline for (.{ ev.rise, ev.set, ev.overhead, ev.underfoot }) |e| {
        if (e) |x| try testing.expect(x >= start and x < start + 86400);
    }
    // a transit and an anti-transit are ~12.4 h apart, so at least one is in any day
    try testing.expect(ev.overhead != null or ev.underfoot != null);
}
