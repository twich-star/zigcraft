//! Minimal local TCP server for exercising protocol framing end-to-end (handshake + status ping).
//!
//! Clean-room implementation from the public protocol specification:
//!   - Handshake packet (serverbound id 0x00): protocol_version VarInt, host String, port u16 BE, next_state VarInt
//!   - Status Request (serverbound id 0x00 in status state) -> Status Response (clientbound id 0x00, JSON String)
//!   - Ping Request (serverbound id 0x01, i64 BE payload) -> Pong Response (clientbound id 0x01, echoed i64 BE)
//!
//! This is a Milestone 0 protocol test tool, not a full game server. It binds to 127.0.0.1 by default.

const std = @import("std");
const Allocator = std.mem.Allocator;
const Io = std.Io;
const protocol = @import("../core/protocol.zig");

pub const default_port: u16 = 25565;
pub const default_bind = "127.0.0.1";

pub const ServerOptions = struct {
    bind_address: []const u8 = default_bind,
    port: u16 = default_port,
    protocol_version: i32 = 0,
    version_name: []const u8 = "zigcraft Test Server",
    motd: []const u8 = "zigcraft local test server (Milestone 0 - status ping ready)",
    max_players: i32 = 20,
};

const PlayerSample = struct {
    name: []const u8,
    id: []const u8,
};

const StatusJson = struct {
    version: struct {
        name: []const u8,
        protocol: i32,
    },
    players: struct {
        max: i32,
        online: i32,
        sample: []const PlayerSample,
    },
    description: struct {
        text: []const u8,
    },
};

/// Builds the JSON payload used in a Status Response packet.
pub fn buildStatusJson(allocator: Allocator, options: ServerOptions) ![]u8 {
    const status = StatusJson{
        .version = .{ .name = options.version_name, .protocol = options.protocol_version },
        .players = .{ .max = options.max_players, .online = 0, .sample = &.{} },
        .description = .{ .text = options.motd },
    };
    var aw: std.Io.Writer.Allocating = .init(allocator);
    defer aw.deinit();
    try std.json.Stringify.value(status, .{}, &aw.writer);
    return aw.toOwnedSlice();
}

/// Encodes a complete Status Response frame (length prefix + packet id 0x00 + JSON string).
pub fn encodeStatusResponseFrame(allocator: Allocator, options: ServerOptions) ![]u8 {
    const json_bytes = try buildStatusJson(allocator, options);
    defer allocator.free(json_bytes);

    var pw: std.Io.Writer.Allocating = .init(allocator);
    defer pw.deinit();
    try protocol.writeVarInt(&pw.writer, 0x00);
    try protocol.writeString(&pw.writer, json_bytes);
    return protocol.encodeFrame(allocator, pw.written());
}

/// Encodes a Pong Response frame echoing the 8-byte ping payload.
pub fn encodePongFrame(payload_value: i64) [10]u8 {
    // On the wire, Pong Response has identical framing to Ping Request: len 9, id 0x01, i64 BE.
    return protocol.encodePingRequest(payload_value);
}

/// Encodes a Login Disconnect frame (clientbound login packet id 0x00 + JSON reason string).
pub fn encodeLoginDisconnectFrame(allocator: Allocator, reason: []const u8) ![]u8 {
    var text_aw: std.Io.Writer.Allocating = .init(allocator);
    defer text_aw.deinit();
    try std.json.Stringify.value(struct { text: []const u8 }{ .text = reason }, .{}, &text_aw.writer);

    var pw: std.Io.Writer.Allocating = .init(allocator);
    defer pw.deinit();
    try protocol.writeVarInt(&pw.writer, 0x00);
    try protocol.writeString(&pw.writer, text_aw.written());
    return protocol.encodeFrame(allocator, pw.written());
}

const ConnState = enum { handshaking, status, login };

pub const HandledAction = union(enum) {
    handshake: protocol.NextState,
    status_response: []u8, // owned
    pong: [10]u8,
    login_disconnect: []u8, // owned
    ignore,
    close,
};

/// Pure state-machine transition for one serverbound packet payload (no framing inside `payload`).
/// Useful for deterministic offline unit tests of protocol handling.
pub fn handlePayload(
    allocator: Allocator,
    state: *ConnState,
    payload: []const u8,
    options: ServerOptions,
) !HandledAction {
    var r = std.Io.Reader.fixed(payload);
    const packet_id = try protocol.readVarInt(&r);

    switch (state.*) {
        .handshaking => {
            if (packet_id != 0x00) return .close;
            const protocol_version = try protocol.readVarInt(&r);
            const host = try protocol.readStringAlloc(allocator, &r, 255);
            defer allocator.free(host);
            const port = try r.takeInt(u16, .big);
            const next_state_i = try protocol.readVarInt(&r);
            _ = protocol_version;
            _ = port;

            switch (next_state_i) {
                1 => {
                    state.* = .status;
                    return .{ .handshake = .status };
                },
                2 => {
                    state.* = .login;
                    return .{ .handshake = .login };
                },
                else => return .close,
            }
        },
        .status => {
            switch (packet_id) {
                0x00 => return .{ .status_response = try encodeStatusResponseFrame(allocator, options) },
                0x01 => {
                    const value = try r.takeInt(i64, .big);
                    return .{ .pong = encodePongFrame(value) };
                },
                else => return .close,
            }
        },
        .login => {
            if (packet_id == 0x00) {
                return .{ .login_disconnect = try encodeLoginDisconnectFrame(
                    allocator,
                    "zigcraft Milestone 0 test server: gameplay login is not implemented yet. Use server-list ping to test status.",
                ) };
            }
            return .close;
        },
    }
}

/// Serves one connected TCP client until disconnect or close condition.
pub fn serveConnection(
    io: Io,
    allocator: Allocator,
    stream: std.Io.net.Stream,
    options: ServerOptions,
) !void {
    var rbuf: [8192]u8 = undefined;
    var wbuf: [8192]u8 = undefined;
    var sr = stream.reader(io, &rbuf);
    var sw = stream.writer(io, &wbuf);
    const r = &sr.interface;
    const w = &sw.interface;

    var state: ConnState = .handshaking;

    while (true) {
        const frame_opt = protocol.readFrameAlloc(allocator, r, protocol.default_max_frame_size) catch |err| switch (err) {
            error.EndOfStream, error.ReadFailed => return,
            else => |e| return e,
        };
        const frame = frame_opt orelse return; // clean EOF
        defer allocator.free(frame);

        const action = handlePayload(allocator, &state, frame, options) catch return;
        switch (action) {
            .handshake => |next_state| {
                if (next_state == .login) {
                    // Stay in loop to politely reject Login Start with a readable reason.
                }
            },
            .status_response => |bytes| {
                defer allocator.free(bytes);
                try w.writeAll(bytes);
                try w.flush();
            },
            .pong => |p| {
                try w.writeAll(&p);
                try w.flush();
            },
            .login_disconnect => |bytes| {
                defer allocator.free(bytes);
                try w.writeAll(bytes);
                try w.flush();
                return;
            },
            .ignore => {},
            .close => return,
        }
    }
}

/// Runs the blocking accept loop (for the `zigcraft test-server` CLI command).
pub fn runTestServer(io: Io, allocator: Allocator, options: ServerOptions) !void {
    const addr = try std.Io.net.IpAddress.parse(options.bind_address, options.port);
    var server = try addr.listen(io, .{ .reuse_address = true });
    defer server.deinit(io);

    var out_buf: [512]u8 = undefined;
    var out_file = std.Io.File.stdout().writer(io, &out_buf);
    const out = &out_file.interface;
    try out.print(
        "zigcraft test server listening on {s}:{d} (protocol {d}, \"{s}\")\n" ++
            "Implements handshake + status request + ping/pong. Press Ctrl+C to stop.\n",
        .{ options.bind_address, options.port, options.protocol_version, options.version_name },
    );
    try out.flush();

    while (true) {
        const stream = server.accept(io) catch |err| {
            std.debug.print("zigcraft test-server: accept error: {t}\n", .{err});
            continue;
        };
        serveConnection(io, allocator, stream, options) catch |err| {
            std.debug.print("zigcraft test-server: client session ended with error: {t}\n", .{err});
        };
        stream.close(io);
    }
}

test "handshake -> status request -> ping/pong sequence produces valid frames offline" {
    const alloc = std.testing.allocator;
    const opts = ServerOptions{
        .protocol_version = 768,
        .version_name = "zigcraft 0.0.1 (test)",
        .motd = "Hello from zigcraft test",
    };

    var state: ConnState = .handshaking;

    // Build handshake payload (no outer frame).
    const hs = try protocol.encodeHandshake(alloc, 768, "localhost", 25565, .status);
    defer alloc.free(hs);
    var hr = std.Io.Reader.fixed(hs);
    const inner_hs = (try protocol.readFrameAlloc(alloc, &hr, 4096)).?;
    defer alloc.free(inner_hs);

    const h_action = try handlePayload(alloc, &state, inner_hs, opts);
    try std.testing.expectEqual(protocol.NextState.status, h_action.handshake);
    try std.testing.expectEqual(ConnState.status, state);

    // Status request payload is single byte 0x00.
    const s_action = try handlePayload(alloc, &state, &.{0x00}, opts);
    switch (s_action) {
        .status_response => |frame| {
            defer alloc.free(frame);
            var fr = std.Io.Reader.fixed(frame);
            const body = (try protocol.readFrameAlloc(alloc, &fr, 65536)).?;
            defer alloc.free(body);
            var br = std.Io.Reader.fixed(body);
            try std.testing.expectEqual(@as(i32, 0x00), try protocol.readVarInt(&br));
            const json_str = try protocol.readStringAlloc(alloc, &br, 65536);
            defer alloc.free(json_str);

            // Validate JSON is syntactically valid and carries expected fields.
            var parsed = try std.json.parseFromSlice(std.json.Value, alloc, json_str, .{});
            defer parsed.deinit();
            try std.testing.expectEqualStrings("Hello from zigcraft test", parsed.value.object.get("description").?.object.get("text").?.string);
            try std.testing.expectEqual(@as(i64, 768), parsed.value.object.get("version").?.object.get("protocol").?.integer);
        },
        else => return error.UnexpectedTestResult,
    }

    // Ping request: id 0x01 + i64 BE.
    const ping = protocol.encodePingRequest(-1234567890123);
    const p_action = try handlePayload(alloc, &state, ping[1..], opts); // strip outer frame byte 0x09
    switch (p_action) {
        .pong => |pong_frame| {
            try std.testing.expectEqualSlices(u8, &ping, &pong_frame);
        },
        else => return error.UnexpectedTestResult,
    }
}

test "serveConnection handles real TCP loopback status and ping then closes cleanly on EOF" {
    const alloc = std.testing.allocator;
    const io = std.testing.io;

    const bind_addr = try std.Io.net.IpAddress.parse("127.0.0.1", 0);
    var server = try bind_addr.listen(io, .{ .reuse_address = true });
    defer server.deinit(io);
    const port = server.socket.address.getPort();

    const opts = ServerOptions{ .protocol_version = 768, .version_name = "zigcraft loopback test", .motd = "loopback ok" };

    const ServerThreadCtx = struct {
        io: std.Io,
        alloc: std.mem.Allocator,
        server: *std.Io.net.Server,
        opts: ServerOptions,

        fn run(ctx: *@This()) void {
            const s = ctx.server.accept(ctx.io) catch return;
            defer s.close(ctx.io);
            serveConnection(ctx.io, ctx.alloc, s, ctx.opts) catch {};
        }
    };
    var ctx: ServerThreadCtx = .{ .io = io, .alloc = alloc, .server = &server, .opts = opts };
    const th = try std.Thread.spawn(.{}, ServerThreadCtx.run, .{&ctx});
    defer th.join();

    const connect_addr = try std.Io.net.IpAddress.parse("127.0.0.1", port);
    const client = try connect_addr.connect(io, .{ .mode = .stream });
    // Runs before `th.join()` (LIFO) on any early error return, so the server's blocking
    // read wakes with EOF and `th.join()` never deadlocks.
    defer client.close(io);

    var rbuf: [8192]u8 = undefined;
    var wbuf: [4096]u8 = undefined;
    var sr = client.reader(io, &rbuf);
    var sw = client.writer(io, &wbuf);

    const hs = try protocol.encodeHandshake(alloc, 768, "localhost", port, .status);
    defer alloc.free(hs);
    try sw.interface.writeAll(hs);
    try sw.interface.writeAll(&protocol.status_request_frame);
    try sw.interface.flush();

    // `readFrameAlloc` already strips the VarInt length prefix; the result is packet id + payload.
    const payload = (try protocol.readFrameAlloc(alloc, &sr.interface, 65536)).?;
    defer alloc.free(payload);
    var br = std.Io.Reader.fixed(payload);
    try std.testing.expectEqual(@as(i32, 0x00), try protocol.readVarInt(&br));
    const json_str = try protocol.readStringAlloc(alloc, &br, 65536);
    defer alloc.free(json_str);

    var parsed = try std.json.parseFromSlice(std.json.Value, alloc, json_str, .{});
    defer parsed.deinit();
    try std.testing.expectEqualStrings("loopback ok", parsed.value.object.get("description").?.object.get("text").?.string);

    // Ping/pong.
    const ping = protocol.encodePingRequest(0x1122334455667788);
    try sw.interface.writeAll(&ping);
    try sw.interface.flush();
    var pong: [10]u8 = undefined;
    try sr.interface.readSliceAll(&pong);
    const expected_pong = encodePongFrame(0x1122334455667788);
    try std.testing.expectEqualSlices(u8, &expected_pong, &pong);
}

test "login next_state transitions to login and rejects login start politely" {
    const alloc = std.testing.allocator;
    const opts = ServerOptions{};
    var state: ConnState = .handshaking;

    const hs = try protocol.encodeHandshake(alloc, 768, "localhost", 25565, .login);
    defer alloc.free(hs);
    var hr = std.Io.Reader.fixed(hs);
    const inner_hs = (try protocol.readFrameAlloc(alloc, &hr, 4096)).?;
    defer alloc.free(inner_hs);

    const h_action = try handlePayload(alloc, &state, inner_hs, opts);
    try std.testing.expectEqual(protocol.NextState.login, h_action.handshake);

    const l_action = try handlePayload(alloc, &state, &.{0x00}, opts);
    switch (l_action) {
        .login_disconnect => |bytes| {
            defer alloc.free(bytes);
            try std.testing.expect(bytes.len > 10);
        },
        else => return error.UnexpectedTestResult,
    }
}
