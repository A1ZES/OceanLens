//! Open-Meteo weather + marine fetch. Both endpoints are free and need no key.

const std = @import("std");
const Io = std.Io;
const Allocator = std.mem.Allocator;

pub const weather_vars = "temperature_2m,wind_speed_10m,wind_gusts_10m,wind_direction_10m,pressure_msl,cloud_cover,precipitation";
pub const marine_vars = "wave_height,wave_period,wave_direction,swell_wave_height,swell_wave_period,swell_wave_direction,sea_surface_temperature,sea_level_height_msl";

pub const Weather = struct {
    utc_offset_seconds: i32,
    timezone: []const u8,
    hourly: struct {
        time: []i64,
        temperature_2m: []?f64,
        wind_speed_10m: []?f64,
        wind_gusts_10m: []?f64,
        wind_direction_10m: []?f64,
        pressure_msl: []?f64,
        cloud_cover: []?f64,
        precipitation: []?f64,
    },
    // polar day/night comes back as sunrise == sunset (local midnight)
    daily: struct { sunrise: []i64, sunset: []i64 },
};

pub const Marine = struct {
    latitude: f64,
    longitude: f64,
    hourly: struct {
        time: []i64,
        wave_height: []?f64,
        wave_period: []?f64,
        wave_direction: []?f64,
        swell_wave_height: []?f64,
        swell_wave_period: []?f64,
        swell_wave_direction: []?f64,
        sea_surface_temperature: []?f64,
        sea_level_height_msl: []?f64,
    },
};

pub const Data = struct { weather: Weather, marine: Marine };
pub const Result = union(enum) { ok: Data, failure: Failure };

/// Failure with a message ready to show the user.
pub const Failure = struct { msg: []const u8 };

pub const timeout_s = 20;

fn url(arena: Allocator, host: []const u8, path: []const u8, vars: []const u8, lat: f64, lon: f64, days: u8) ![]const u8 {
    // timezone=auto: Open-Meteo resolves the spot's zone and returns its UTC offset;
    // unixtime keeps all time math in plain integers.
    return std.fmt.allocPrint(arena, "https://{s}{s}?latitude={d:.4}&longitude={d:.4}&hourly={s}&timezone=auto&timeformat=unixtime&forecast_days={d}", .{ host, path, lat, lon, vars, days });
}

const Fetched = union(enum) { body: []const u8, failure: Failure };

fn get(client: *std.http.Client, arena: Allocator, name: []const u8, u: []const u8) Fetched {
    var body: Io.Writer.Allocating = .init(arena);
    const res = client.fetch(.{
        .location = .{ .url = u },
        .response_writer = &body.writer,
        .headers = .{ .user_agent = .{ .override = "oceanlens" } },
    }) catch |err| return .{ .failure = .{
        .msg = std.fmt.allocPrint(arena, "network error contacting the {s} API ({t}). Check your connection.", .{ name, err }) catch "network error",
    } };
    if (res.status != .ok) {
        // Open-Meteo errors look like {"error":true,"reason":"..."}
        const reason = if (std.json.parseFromSliceLeaky(struct { reason: []const u8 }, arena, body.written(), .{ .ignore_unknown_fields = true })) |e| e.reason else |_| "no details";
        return .{ .failure = .{
            .msg = std.fmt.allocPrint(arena, "{s} API returned HTTP {d}: {s}", .{ name, @backingInt(res.status), reason }) catch "API error",
        } };
    }
    return .{ .body = body.written() };
}

fn parse(comptime T: type, arena: Allocator, name: []const u8, f: Fetched) union(enum) { ok: T, failure: Failure } {
    const body = switch (f) {
        .body => |b| b,
        .failure => |e| return .{ .failure = e },
    };
    const v = std.json.parseFromSliceLeaky(T, arena, body, .{ .ignore_unknown_fields = true }) catch |err| return .{ .failure = .{
        .msg = std.fmt.allocPrint(arena, "unexpected response from the {s} API ({t})", .{ name, err }) catch "bad response",
    } };
    return .{ .ok = v };
}

const Event = union(enum) {
    weather: Fetched,
    marine: Fetched,
    timeout: Io.Cancelable!void,
};

fn sleepTimeout(io: Io) Io.Cancelable!void {
    return io.sleep(.fromSeconds(timeout_s), .awake);
}

/// Fetches both endpoints in parallel. `arena` must be threadsafe and outlive the result.
/// Honours HTTPS_PROXY / HTTP_PROXY / ALL_PROXY from `env`.
pub fn fetch(io: Io, arena: Allocator, env: *const std.process.Environ.Map, lat: f64, lon: f64, days: u8) Result {
    // Client and select live in the arena, not on the stack: after a timeout we
    // return without waiting, and the still-running request keeps using them.
    // No deinit: the process exits right after.
    const client = arena.create(std.http.Client) catch return oom();
    client.* = .{ .allocator = arena, .io = io };
    client.initDefaultProxies(arena, env) catch return .{ .failure = .{ .msg = "invalid proxy setting in HTTPS_PROXY / HTTP_PROXY / ALL_PROXY" } };

    const wu = std.fmt.allocPrint(arena, "{s}&daily=sunrise,sunset", .{url(arena, "api.open-meteo.com", "/v1/forecast", weather_vars, lat, lon, days) catch return oom()}) catch return oom();
    const mu = url(arena, "marine-api.open-meteo.com", "/v1/marine", marine_vars, lat, lon, days) catch return oom();

    const buf = arena.alloc(Event, 3) catch return oom();
    const sel = arena.create(Io.Select(Event)) catch return oom();
    sel.* = .init(io, buf);
    sel.concurrent(.weather, get, .{ client, arena, "weather", wu }) catch return noThreads();
    sel.concurrent(.marine, get, .{ client, arena, "marine", mu }) catch return noThreads();
    sel.concurrent(.timeout, sleepTimeout, .{io}) catch return noThreads();

    var w: ?Fetched = null;
    var m: ?Fetched = null;
    while (w == null or m == null) {
        switch (sel.await() catch return .{ .failure = .{ .msg = "canceled" } }) {
            .weather => |x| w = x,
            .marine => |x| m = x,
            .timeout => return .{ .failure = .{
                .msg = std.fmt.comptimePrint("timed out after {d} s waiting for Open-Meteo", .{timeout_s}),
            } },
        }
    }
    while (sel.cancel()) |_| {} // stop the timeout timer

    const weather = switch (parse(Weather, arena, "weather", w.?)) {
        .ok => |x| x,
        .failure => |e| return .{ .failure = e },
    };
    const marine = switch (parse(Marine, arena, "marine", m.?)) {
        .ok => |x| x,
        .failure => |e| return .{ .failure = e },
    };
    return .{ .ok = .{ .weather = weather, .marine = marine } };
}

fn oom() Result {
    return .{ .failure = .{ .msg = "out of memory" } };
}
fn noThreads() Result {
    return .{ .failure = .{ .msg = "could not start network requests (no threads available)" } };
}

const testing = std.testing;

fn expectNetworkFailure(u: []const u8) !void {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var client: std.http.Client = .{ .allocator = a, .io = testing.io };
    defer client.deinit();
    switch (get(&client, a, "weather", u)) {
        .body => return error.TestExpectedFailure,
        .failure => |f| try testing.expect(std.mem.startsWith(u8, f.msg, "network error contacting the weather API")),
    }
}

test "network down: connection refused becomes a clear failure" {
    // nothing listens on port 1; works offline
    try expectNetworkFailure("http://127.0.0.1:1/v1/forecast");
}

test "network down: unknown host becomes a clear failure" {
    // .invalid is reserved and never resolves (RFC 2606)
    try expectNetworkFailure("https://open-meteo.invalid/v1/forecast");
}

test "API error body is parsed into the message" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const r = parse(struct { x: u8 }, arena.allocator(), "marine", .{ .body = "not json" });
    try testing.expect(r == .failure);
    try testing.expect(std.mem.startsWith(u8, r.failure.msg, "unexpected response from the marine API"));
}
