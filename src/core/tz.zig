//! Daylight-saving aware UTC offsets.
//!
//! Open-Meteo returns one fixed `utc_offset_seconds` for the whole response,
//! even when a clock change falls inside the forecast. This module recovers the
//! correct offset for every instant from the IANA zone name it also returns.
//!
//! shortcut: hard-coded rule families (EU, North America, south-east Australia,
//! New Zealand) cover the main fishing coasts; any other zone keeps a fixed
//! offset. Upgrade to a real tz database (TZif) if users fish elsewhere with DST
//! (Chile, Paraguay, Israel, Egypt, Morocco, ...).

const std = @import("std");

pub const Rule = enum { none, eu, north_america, australia, new_zealand };

pub const Zone = struct {
    std_offset: i32,
    rule: Rule,

    /// `current_offset` is the offset in effect at `now` (what Open-Meteo reports).
    pub fn init(name: []const u8, current_offset: i32, now: i64) Zone {
        const rule = ruleFor(name);
        // If `now` is in summer time, standard time is one hour less.
        const summer = isSummer(rule, current_offset - 3600, now);
        return .{ .std_offset = if (summer) current_offset - 3600 else current_offset, .rule = rule };
    }

    pub fn fixed(offset: i32) Zone {
        return .{ .std_offset = offset, .rule = .none };
    }

    pub fn offsetAt(z: Zone, t: i64) i32 {
        return if (isSummer(z.rule, z.std_offset, t)) z.std_offset + 3600 else z.std_offset;
    }

    /// Unix time of local midnight starting the local day that contains `t`.
    pub fn dayStart(z: Zone, t: i64) i64 {
        const local_midnight = @divFloor(t + z.offsetAt(t), 86400) * 86400;
        // the offset at midnight can differ from the offset at `t` on switch days
        return local_midnight - z.offsetAt(local_midnight - z.offsetAt(t));
    }

    /// Start of the next local day (days are 23 or 25 h long on switch days).
    pub fn nextDay(z: Zone, day_start: i64) i64 {
        return z.dayStart(day_start + 26 * 3600);
    }
};

const eu_exceptions = [_][]const u8{
    "Europe/Moscow",  "Europe/Minsk",     "Europe/Istanbul",   "Europe/Kaliningrad",
    "Europe/Samara",  "Europe/Volgograd", "Europe/Kirov",      "Europe/Astrakhan",
    "Europe/Saratov", "Europe/Ulyanovsk", "Europe/Simferopol",
};
const eu_extra = [_][]const u8{ "Atlantic/Azores", "Atlantic/Madeira", "Atlantic/Canary", "Atlantic/Faroe", "Africa/Ceuta" };

// North American zones that observe US/Canada DST. Not exhaustive inland, but
// covers the coasts and big cities. (Phoenix, Regina, Mexico do not observe DST.)
const north_america = [_][]const u8{
    "America/New_York",   "America/Chicago",              "America/Denver",              "America/Los_Angeles",
    "America/Anchorage",  "America/Juneau",               "America/Sitka",               "America/Nome",
    "America/Metlakatla", "America/Yakutat",              "America/Adak",                "America/Detroit",
    "America/Boise",      "America/Toronto",              "America/Vancouver",           "America/Halifax",
    "America/St_Johns",   "America/Moncton",              "America/Glace_Bay",           "America/Goose_Bay",
    "America/Winnipeg",   "America/Edmonton",             "America/Nassau",              "America/Port-au-Prince",
    "Atlantic/Bermuda",   "America/Indiana/Indianapolis", "America/Kentucky/Louisville", "America/Tijuana",
};
const australia = [_][]const u8{
    "Australia/Sydney",   "Australia/Melbourne", "Australia/Hobart",      "Australia/Canberra",
    "Australia/ACT",      "Australia/NSW",       "Australia/Victoria",    "Australia/Tasmania",
    "Australia/Adelaide", "Australia/South",     "Australia/Broken_Hill",
};

pub fn ruleFor(name: []const u8) Rule {
    if (contains(&eu_extra, name)) return .eu;
    if (std.mem.startsWith(u8, name, "Europe/") and !contains(&eu_exceptions, name)) return .eu;
    if (contains(&north_america, name)) return .north_america;
    if (contains(&australia, name)) return .australia;
    if (std.mem.eql(u8, name, "Pacific/Auckland") or std.mem.eql(u8, name, "NZ")) return .new_zealand;
    return .none;
}

fn contains(list: []const []const u8, name: []const u8) bool {
    for (list) |x| if (std.mem.eql(u8, x, name)) return true;
    return false;
}

fn isSummer(rule: Rule, std_off: i32, t: i64) bool {
    const y = yearOf(t);
    const h = 3600;
    const dst_off = std_off + 3600;
    return switch (rule) {
        .none => false,
        // EU switches at 01:00 UTC everywhere: last Sunday of March / October.
        .eu => t >= lastSunday(y, 3) + 1 * h and t < lastSunday(y, 10) + 1 * h,
        // 2nd Sunday March 02:00 local standard -> 1st Sunday November 02:00 local daylight.
        .north_america => t >= nthSunday(y, 3, 2) + 2 * h - std_off and t < nthSunday(y, 11, 1) + 2 * h - dst_off,
        // Southern hemisphere: summer spans New Year.
        .australia => t >= nthSunday(y, 10, 1) + 2 * h - std_off or t < nthSunday(y, 4, 1) + 3 * h - dst_off,
        .new_zealand => t >= lastSunday(y, 9) + 2 * h - std_off or t < nthSunday(y, 4, 1) + 3 * h - dst_off,
    };
}

// ---- calendar helpers (proleptic Gregorian, unix days) ----

/// Days since 1970-01-01 (H. Hinnant's days_from_civil).
fn daysFromCivil(y_in: i64, m: i64, d: i64) i64 {
    const y = if (m <= 2) y_in - 1 else y_in;
    const era = @divFloor(y, 400);
    const yoe = y - era * 400;
    const mp = @mod(m + 9, 12);
    const doy = @divFloor(153 * mp + 2, 5) + d - 1;
    const doe = yoe * 365 + @divFloor(yoe, 4) - @divFloor(yoe, 100) + doy;
    return era * 146097 + doe - 719468;
}

fn yearOf(t: i64) i64 {
    // good to within the year; the rule windows are months away from New Year
    const days = @divFloor(t, 86400);
    var y = 1970 + @divFloor(days * 400, 146097);
    while (daysFromCivil(y + 1, 1, 1) <= days) y += 1;
    while (daysFromCivil(y, 1, 1) > days) y -= 1;
    return y;
}

/// 0 = Sunday.
fn weekday(days: i64) i64 {
    return @mod(days + 4, 7); // 1970-01-01 was a Thursday
}

/// Unix seconds at 00:00 UTC of the n-th Sunday of a month.
fn nthSunday(y: i64, m: i64, n: i64) i64 {
    const first = daysFromCivil(y, m, 1);
    const first_sun = first + @mod(7 - weekday(first), 7);
    return (first_sun + 7 * (n - 1)) * 86400;
}

/// Unix seconds at 00:00 UTC of the last Sunday of a month.
fn lastSunday(y: i64, m: i64) i64 {
    const next_first = if (m == 12) daysFromCivil(y + 1, 1, 1) else daysFromCivil(y, m + 1, 1);
    const last = next_first - 1;
    return (last - weekday(last)) * 86400;
}

const testing = std.testing;

fn utc(y: i64, m: i64, d: i64, hh: i64, mm: i64) i64 {
    return daysFromCivil(y, m, d) * 86400 + hh * 3600 + mm * 60;
}

test "calendar helpers" {
    try testing.expectEqual(0, daysFromCivil(1970, 1, 1));
    try testing.expectEqual(2026, yearOf(utc(2026, 1, 1, 0, 0)));
    try testing.expectEqual(2025, yearOf(utc(2026, 1, 1, 0, 0) - 1));
    try testing.expectEqual(utc(2026, 3, 29, 0, 0), lastSunday(2026, 3));
    try testing.expectEqual(utc(2026, 10, 25, 0, 0), lastSunday(2026, 10));
    try testing.expectEqual(utc(2026, 3, 8, 0, 0), nthSunday(2026, 3, 2));
    try testing.expectEqual(utc(2026, 11, 1, 0, 0), nthSunday(2026, 11, 1));
    try testing.expectEqual(utc(2026, 4, 5, 0, 0), nthSunday(2026, 4, 1));
}

test "Lisbon (EU): switches at 01:00 UTC on 2026-03-29 and 2026-10-25" {
    const z = Zone.init("Europe/Lisbon", 0, utc(2026, 11, 28, 12, 0)); // winter now
    try testing.expectEqual(0, z.std_offset);
    try testing.expectEqual(0, z.offsetAt(utc(2026, 3, 29, 0, 59)));
    try testing.expectEqual(3600, z.offsetAt(utc(2026, 3, 29, 1, 0)));
    try testing.expectEqual(3600, z.offsetAt(utc(2026, 10, 25, 0, 59)));
    try testing.expectEqual(0, z.offsetAt(utc(2026, 10, 25, 1, 0)));
    // same zone when "now" is in summer: Open-Meteo reports +1 h
    const zs = Zone.init("Europe/Lisbon", 3600, utc(2026, 7, 1, 12, 0));
    try testing.expectEqual(0, zs.std_offset);
}

test "New York: 2026-03-08 07:00 UTC and 2026-11-01 06:00 UTC" {
    const z = Zone.init("America/New_York", -5 * 3600, utc(2026, 11, 28, 12, 0));
    try testing.expectEqual(-5 * 3600, z.offsetAt(utc(2026, 3, 8, 6, 59)));
    try testing.expectEqual(-4 * 3600, z.offsetAt(utc(2026, 3, 8, 7, 0)));
    try testing.expectEqual(-4 * 3600, z.offsetAt(utc(2026, 11, 1, 5, 59)));
    try testing.expectEqual(-5 * 3600, z.offsetAt(utc(2026, 11, 1, 6, 0)));
}

test "Sydney: summer spans New Year" {
    // in late November Sydney is on AEDT (+11), standard is +10
    const z = Zone.init("Australia/Sydney", 11 * 3600, utc(2026, 11, 28, 12, 0));
    try testing.expectEqual(10 * 3600, z.std_offset);
    // ends 2026-04-05 03:00 AEDT = 04-04 16:00 UTC; starts 2026-10-04 02:00 AEST = 10-03 16:00 UTC
    try testing.expectEqual(11 * 3600, z.offsetAt(utc(2026, 4, 4, 15, 59)));
    try testing.expectEqual(10 * 3600, z.offsetAt(utc(2026, 4, 4, 16, 0)));
    try testing.expectEqual(10 * 3600, z.offsetAt(utc(2026, 10, 3, 15, 59)));
    try testing.expectEqual(11 * 3600, z.offsetAt(utc(2026, 10, 3, 16, 0)));
    try testing.expectEqual(11 * 3600, z.offsetAt(utc(2027, 1, 15, 0, 0)));
}

test "zones without DST keep a fixed offset" {
    const z = Zone.init("Asia/Tokyo", 9 * 3600, utc(2026, 7, 1, 0, 0));
    try testing.expectEqual(9 * 3600, z.offsetAt(utc(2026, 1, 1, 0, 0)));
    try testing.expectEqual(Rule.none, ruleFor("Europe/Moscow"));
    try testing.expectEqual(Rule.eu, ruleFor("Atlantic/Azores"));
}

test "day boundaries on switch days are 23 h and 25 h long" {
    const z = Zone.init("Europe/Lisbon", 0, utc(2026, 11, 28, 12, 0));
    const spring = z.dayStart(utc(2026, 3, 29, 12, 0));
    try testing.expectEqual(utc(2026, 3, 29, 0, 0), spring); // midnight WET
    try testing.expectEqual(23 * 3600, z.nextDay(spring) - spring);
    const autumn = z.dayStart(utc(2026, 10, 25, 12, 0));
    try testing.expectEqual(utc(2026, 10, 24, 23, 0), autumn); // midnight WEST
    try testing.expectEqual(25 * 3600, z.nextDay(autumn) - autumn);
    // ordinary day
    const d = z.dayStart(utc(2026, 11, 28, 23, 59));
    try testing.expectEqual(utc(2026, 11, 28, 0, 0), d);
    try testing.expectEqual(86400, z.nextDay(d) - d);
}
