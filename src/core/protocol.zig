//! Minecraft Java Edition wire primitives implemented from public protocol format rules.
//!
//! Clean-room note: written from the publicly documented VarInt/VarLong encodings and
//! TCP packet framing (length-prefixed frames, big-endian integers). Contains no
//! Mojang or decompiled code.

const std = @import("std");
const Allocator = std.mem.Allocator;
const Reader = std.Io.Reader;
const Writer = std.Io.Writer;

pub const max_varint_bytes: usize = 5;
pub const max_varlong_bytes: usize = 10;

/// Default maximum uncompressed frame size accepted from a peer (2 MiB).
pub const default_max_frame_size: usize = 2 * 1024 * 1024;

/// Default maximum string byte length accepted on the wire.
pub const default_max_string_bytes: usize = 32767;

pub const NextState = enum(i32) {
    status = 1,
    login = 2,
};

pub const ProtocolError = error{
    VarIntTooBig,
    VarLongTooBig,
    StringTooLong,
    FrameTooBig,
    InvalidLength,
};

/// Writes a 32-bit signed VarInt (LEB128 over two's complement bits).
pub fn writeVarInt(w: *Writer, value: i32) Writer.Error!void {
    var v: u32 = @bitCast(value);
    while (true) {
        if ((v & 0xFFFFFF80) == 0) {
            try w.writeByte(@intCast(v));
            return;
        }
        try w.writeByte(@intCast((v & 0x7F) | 0x80));
        v >>= 7;
    }
}

/// Reads a 32-bit signed VarInt. Rejects encodings longer than 5 bytes.
pub fn readVarInt(r: *Reader) (Reader.Error || ProtocolError)!i32 {
    var result: u32 = 0;
    var i: usize = 0;
    while (i < max_varint_bytes) : (i += 1) {
        const byte = try r.takeByte();
        const shift: u5 = @intCast(i * 7);
        result |= (@as(u32, byte & 0x7F) << shift);
        if ((byte & 0x80) == 0) {
            return @bitCast(result);
        }
    }
    return error.VarIntTooBig;
}

/// Writes a 64-bit signed VarLong (LEB128 over two's complement bits).
pub fn writeVarLong(w: *Writer, value: i64) Writer.Error!void {
    var v: u64 = @bitCast(value);
    while (true) {
        if ((v & 0xFFFFFFFFFFFFFF80) == 0) {
            try w.writeByte(@intCast(v));
            return;
        }
        try w.writeByte(@intCast((v & 0x7F) | 0x80));
        v >>= 7;
    }
}

/// Reads a 64-bit signed VarLong. Rejects encodings longer than 10 bytes.
pub fn readVarLong(r: *Reader) (Reader.Error || ProtocolError)!i64 {
    var result: u64 = 0;
    var i: usize = 0;
    while (i < max_varlong_bytes) : (i += 1) {
        const byte = try r.takeByte();
        const shift: u6 = @intCast(i * 7);
        result |= (@as(u64, byte & 0x7F) << shift);
        if ((byte & 0x80) == 0) {
            return @bitCast(result);
        }
    }
    return error.VarLongTooBig;
}

/// Writes a length-prefixed UTF-8 string (VarInt byte length + bytes).
pub fn writeString(w: *Writer, s: []const u8) (Writer.Error || ProtocolError)!void {
    if (s.len > default_max_string_bytes) return error.StringTooLong;
    try writeVarInt(w, @intCast(s.len));
    try w.writeAll(s);
}

/// Reads a length-prefixed string into freshly allocated memory. Caller owns result.
pub fn readStringAlloc(allocator: Allocator, r: *Reader, max_bytes: usize) (Allocator.Error || Reader.Error || ProtocolError)![]u8 {
    const len_i = try readVarInt(r);
    if (len_i < 0) return error.InvalidLength;
    const len: usize = @intCast(len_i);
    if (len > max_bytes) return error.StringTooLong;
    const buf = try allocator.alloc(u8, len);
    errdefer allocator.free(buf);
    try r.readSliceAll(buf);
    return buf;
}

/// Encodes `payload` as a length-prefixed frame (VarInt byte length + payload).
pub fn encodeFrame(allocator: Allocator, payload: []const u8) (Allocator.Error || Writer.Error || ProtocolError)![]u8 {
    if (payload.len > default_max_frame_size) return error.FrameTooBig;
    var out: Writer.Allocating = .init(allocator);
    defer out.deinit();
    try writeVarInt(&out.writer, @intCast(payload.len));
    try out.writer.writeAll(payload);
    return out.toOwnedSlice();
}

/// Writes a length-prefixed frame directly to `w`.
pub fn writeFrame(w: *Writer, payload: []const u8) (Writer.Error || ProtocolError)!void {
    if (payload.len > default_max_frame_size) return error.FrameTooBig;
    try writeVarInt(w, @intCast(payload.len));
    try w.writeAll(payload);
}

/// Reads one length-prefixed frame from `r`. Returns `null` on clean EOF at frame boundary.
/// Caller owns the returned slice.
pub fn readFrameAlloc(allocator: Allocator, r: *Reader, max_frame_size: usize) (Allocator.Error || Reader.Error || ProtocolError)!?[]u8 {
    const len_i = readVarInt(r) catch |err| switch (err) {
        error.EndOfStream => return null,
        else => |e| return e,
    };
    if (len_i <= 0) return error.InvalidLength;
    const len: usize = @intCast(len_i);
    if (len > max_frame_size) return error.FrameTooBig;
    const buf = try allocator.alloc(u8, len);
    errdefer allocator.free(buf);
    try r.readSliceAll(buf);
    return buf;
}

/// Builds a complete handshake packet (including outer VarInt frame length).
///
/// Wire layout (public protocol spec):
///   packet_id = 0x00 (VarInt)
///   protocol_version (VarInt)
///   server_address (String)
///   server_port (u16 big-endian)
///   next_state (VarInt: 1 = status, 2 = login)
pub fn encodeHandshake(
    allocator: Allocator,
    protocol_version: i32,
    host: []const u8,
    port: u16,
    next_state: NextState,
) (Allocator.Error || Writer.Error || ProtocolError)![]u8 {
    var payload_buf: [2048]u8 = undefined;
    if (host.len + 32 > payload_buf.len) return error.StringTooLong;
    var pw = Writer.fixed(&payload_buf);
    try writeVarInt(&pw, 0x00);
    try writeVarInt(&pw, protocol_version);
    if (host.len > default_max_string_bytes) return error.StringTooLong;
    try writeVarInt(&pw, @intCast(host.len));
    try pw.writeAll(host);
    try pw.writeInt(u16, port, .big);
    try writeVarInt(&pw, @backingInt(next_state));
    return encodeFrame(allocator, pw.buffered());
}

/// Status request packet (frame length 1, packet id 0x00).
pub const status_request_frame = [_]u8{ 0x01, 0x00 };

/// Encodes a Ping Request packet (frame length 9, packet id 0x01, i64 big-endian payload).
pub fn encodePingRequest(payload_value: i64) [10]u8 {
    var buf: [10]u8 = undefined;
    buf[0] = 0x09;
    buf[1] = 0x01;
    std.mem.writeInt(i64, buf[2..10], payload_value, .big);
    return buf;
}

test "VarInt canonical encodings from public specification" {
    const Case = struct { value: i32, bytes: []const u8 };
    const cases = [_]Case{
        .{ .value = 0, .bytes = &.{0x00} },
        .{ .value = 1, .bytes = &.{0x01} },
        .{ .value = 2, .bytes = &.{0x02} },
        .{ .value = 127, .bytes = &.{0x7F} },
        .{ .value = 128, .bytes = &.{ 0x80, 0x01 } },
        .{ .value = 255, .bytes = &.{ 0xFF, 0x01 } },
        .{ .value = 25565, .bytes = &.{ 0xDD, 0xC7, 0x01 } },
        .{ .value = 2097151, .bytes = &.{ 0xFF, 0xFF, 0x7F } },
        .{ .value = 2147483647, .bytes = &.{ 0xFF, 0xFF, 0xFF, 0xFF, 0x07 } },
        .{ .value = -1, .bytes = &.{ 0xFF, 0xFF, 0xFF, 0xFF, 0x0F } },
        .{ .value = -2147483648, .bytes = &.{ 0x80, 0x80, 0x80, 0x80, 0x08 } },
    };

    for (cases) |c| {
        var buf: [16]u8 = undefined;
        var w = Writer.fixed(&buf);
        try writeVarInt(&w, c.value);
        try std.testing.expectEqualSlices(u8, c.bytes, w.buffered());

        var r = Reader.fixed(c.bytes);
        try std.testing.expectEqual(c.value, try readVarInt(&r));
    }
}

test "VarInt rejects overlong encodings" {
    var r1 = Reader.fixed(&.{ 0x80, 0x80, 0x80, 0x80, 0x80, 0x00 });
    try std.testing.expectError(error.VarIntTooBig, readVarInt(&r1));

    // Truncated VarInt surfaces EndOfStream from the reader.
    var r2 = Reader.fixed(&.{0x80});
    try std.testing.expectError(error.EndOfStream, readVarInt(&r2));
}

test "VarLong roundtrips edge values and rejects overlong" {
    const values = [_]i64{ 0, 1, 127, 128, -1, std.math.maxInt(i64), std.math.minInt(i64), 123456789012345 };
    for (values) |v| {
        var buf: [16]u8 = undefined;
        var w = Writer.fixed(&buf);
        try writeVarLong(&w, v);
        var r = Reader.fixed(w.buffered());
        try std.testing.expectEqual(v, try readVarLong(&r));
    }

    var r_over = Reader.fixed(&.{ 0x80, 0x80, 0x80, 0x80, 0x80, 0x80, 0x80, 0x80, 0x80, 0x80, 0x00 });
    try std.testing.expectError(error.VarLongTooBig, readVarLong(&r_over));
}

test "handshake golden bytes (protocol 47, localhost:25565, status)" {
    const alloc = std.testing.allocator;
    const frame = try encodeHandshake(alloc, 47, "localhost", 25565, .status);
    defer alloc.free(frame);

    const expected = [_]u8{
        0x0F, 0x00, 0x2F, 0x09, 'l', 'o', 'c', 'a', 'l', 'h', 'o', 's', 't', 0x63, 0xDD, 0x01,
    };
    try std.testing.expectEqualSlices(u8, &expected, frame);
}

test "frame encode and readFrameAlloc roundtrip and limits" {
    const alloc = std.testing.allocator;
    const payload = "hello frame";
    const frame = try encodeFrame(alloc, payload);
    defer alloc.free(frame);

    var r = Reader.fixed(frame);
    const got = (try readFrameAlloc(alloc, &r, 64)).?;
    defer alloc.free(got);
    try std.testing.expectEqualStrings(payload, got);

    // Clean EOF on next frame returns null.
    try std.testing.expect((try readFrameAlloc(alloc, &r, 64)) == null);

    // Oversized frame is rejected before allocating.
    var r_big = Reader.fixed(&.{ 0x81, 0x80, 0x80, 0x01 }); // 2097153
    try std.testing.expectError(error.FrameTooBig, readFrameAlloc(alloc, &r_big, 1024));

    // Negative frame length is rejected.
    var r_neg = Reader.fixed(&.{ 0xFF, 0xFF, 0xFF, 0xFF, 0x0F });
    try std.testing.expectError(error.InvalidLength, readFrameAlloc(alloc, &r_neg, 1024));
}

test "string roundtrip and length cap" {
    const alloc = std.testing.allocator;
    var aw: Writer.Allocating = .init(alloc);
    defer aw.deinit();
    try writeString(&aw.writer, "zigcraft-\xC3\xA9");
    var r = Reader.fixed(aw.written());
    const s = try readStringAlloc(alloc, &r, 64);
    defer alloc.free(s);
    try std.testing.expectEqualStrings("zigcraft-\xC3\xA9", s);

    var r_cap = Reader.fixed(&.{ 10, 'a' });
    try std.testing.expectError(error.StringTooLong, readStringAlloc(alloc, &r_cap, 4));
}

test "ping request encoding is big-endian" {
    const pkt = encodePingRequest(0x0102030405060708);
    try std.testing.expectEqualSlices(u8, &.{ 0x09, 0x01, 1, 2, 3, 4, 5, 6, 7, 8 }, &pkt);
}
