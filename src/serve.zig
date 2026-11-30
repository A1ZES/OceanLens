//! `oceanlens --serve`: a local web page with a map; clicking a spot shows its conditions.

const std = @import("std");
const builtin = @import("builtin");
const Io = std.Io;
const Allocator = std.mem.Allocator;
const cli = @import("cli.zig");
const main = @import("main.zig");

const page = @embedFile("map.html");

const Ctx = struct { io: Io, arena: Allocator, env: *const std.process.Environ.Map };

pub fn run(io: Io, arena: Allocator, env: *const std.process.Environ.Map) !u8 {
    // localhost only: nothing else on the network can reach it
    const address = Io.net.IpAddress.parse("127.0.0.1", 0) catch unreachable;
    var server = try address.listen(io, .{ .reuse_address = true });
    const url = try std.fmt.allocPrint(arena, "http://127.0.0.1:{d}/", .{server.socket.address.getPort()});
    std.debug.print("OceanLens map: {s}  (Ctrl+C to stop)\n", .{url});
    if (io.concurrent(openBrowser, .{ io, url })) |f| _ = f else |_| {} // leaked on purpose: fire and forget

    var ctx: Ctx = .{ .io = io, .arena = arena, .env = env };
    var group: Io.Group = .init;
    defer group.cancel(io);
    while (true) {
        const stream = server.accept(io) catch |err| {
            std.log.err("accept failed: {t}", .{err});
            continue;
        };
        // concurrent, so an idle browser connection never blocks the next click
        group.concurrent(io, handle, .{ &ctx, stream }) catch handle(&ctx, stream);
    }
}

fn handle(ctx: *Ctx, stream: Io.net.Stream) void {
    defer stream.close(ctx.io);
    var rb: [8192]u8 = undefined;
    var wb: [4096]u8 = undefined;
    var r = stream.reader(ctx.io, &rb);
    var w = stream.writer(ctx.io, &wb);
    var http = std.http.Server.init(&r.interface, &w.interface);
    var req = http.receiveHead() catch return;
    serveRequest(ctx, &req) catch |err| std.log.err("serving {s}: {t}", .{ req.head.target, err });
}

fn serveRequest(ctx: *Ctx, req: *std.http.Server.Request) !void {
    const target = req.head.target;
    if (std.mem.eql(u8, target, "/")) return send(req, .ok, "text/html; charset=utf-8", page);
    const prefix = "/report?";
    if (!std.mem.startsWith(u8, target, prefix)) return send(req, .not_found, "text/plain", "not found");

    var argv: [5][]const u8 = undefined;
    var args = switch (cli.parse(queryArgs(target[prefix.len..], &argv))) {
        .run => |a| a,
        else => return send(req, .bad_request, "text/plain", "lat and lon must be numbers in range, days 1-16"),
    };
    args.pretty = true;
    // shortcut: one process-wide arena, never freed (a fetch that timed out may still use it); fine for a personal session, give each request its own arena if this ever runs for days
    switch (try main.report(ctx.io, ctx.arena, ctx.env, args)) {
        .ok => |text| try send(req, .ok, "text/plain; charset=utf-8", text),
        .failure => |f| try send(req, switch (f.code) {
            2 => .bad_request,
            3 => .unprocessable_entity,
            else => .bad_gateway,
        }, "text/plain; charset=utf-8", f.msg),
    }
}

fn send(req: *std.http.Server.Request, status: std.http.Status, content_type: []const u8, body: []const u8) !void {
    try req.respond(body, .{
        .status = status,
        .keep_alive = false,
        .extra_headers = &.{.{ .name = "content-type", .value = content_type }},
    });
}

/// "lat=1.5&lon=-2&days=3" -> argv for cli.parse, so the query gets the same validation
/// as the command line. Missing lat/lon stay empty and fail it.
fn queryArgs(query: []const u8, out: *[5][]const u8) []const []const u8 {
    out.* = .{ "", "", "", "", "" };
    var n: usize = 2;
    var it = std.mem.splitScalar(u8, query, '&');
    while (it.next()) |kv| {
        if (std.mem.startsWith(u8, kv, "lat=")) out[0] = kv[4..];
        if (std.mem.startsWith(u8, kv, "lon=")) out[1] = kv[4..];
        if (std.mem.startsWith(u8, kv, "days=") and n <= 3) {
            out[n] = "--days";
            out[n + 1] = kv[5..];
            n += 2;
        }
        if (std.mem.eql(u8, kv, "hourly=1") and n <= 4) {
            out[n] = "--hourly";
            n += 1;
        }
    }
    return out[0..n];
}

fn openBrowser(io: Io, url: []const u8) void {
    var buf: [64]u8 = undefined;
    const app = std.fmt.bufPrint(&buf, "--app={s}", .{url}) catch return;
    // Edge ships with Windows; --app opens a plain window with no tabs or address bar.
    // "start" is needed because msedge is found via App Paths, not PATH.
    const argv: []const []const u8 = switch (builtin.os.tag) {
        .windows => &.{ "cmd", "/c", "start", "", "msedge", app },
        .macos => &.{ "open", url },
        else => &.{ "xdg-open", url },
    };
    var child = std.process.spawn(io, .{ .argv = argv, .stdin = .ignore, .stdout = .ignore, .stderr = .ignore }) catch return;
    _ = child.wait(io) catch {};
}

test "query string to arguments" {
    var b: [5][]const u8 = undefined;
    const r = cli.parse(queryArgs("lon=-8.89&x=1&lat=38.48", &b)).run;
    try std.testing.expectEqual(38.48, r.lat);
    try std.testing.expectEqual(-8.89, r.lon);
    try std.testing.expectEqual(null, r.days);
    try std.testing.expectEqual(7, cli.parse(queryArgs("lat=1&lon=2&days=7", &b)).run.days.?);
    const h = cli.parse(queryArgs("hourly=1&lat=1&lon=2&days=3", &b)).run;
    try std.testing.expect(h.hourly);
    try std.testing.expectEqual(3, h.days.?);
    // repeated keys can't overflow the buffer
    _ = queryArgs("lat=1&lon=2&days=1&days=2&days=3&hourly=1&hourly=1", &b);
    for ([_][]const u8{ "", "lat=--serve&lon=1", "lat=1&lon=2&days=17", "lat=1&lon=2&days=--serve", "lat=1&lon=2&days=" }) |q|
        try std.testing.expect(cli.parse(queryArgs(q, &b)) == .invalid);
}
