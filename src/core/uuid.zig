//! UUID formatting and parsing (16-byte big-endian network order, canonical 8-4-4-4-12 text).

const std = @import("std");

pub const UuidError = error{
    InvalidUuidLength,
    InvalidUuidFormat,
    InvalidHexCharacter,
};

const hex_digits = "0123456789abcdef";

/// Formats 16 raw bytes into canonical lowercase hyphenated form into `buf[0..36]`.
pub fn format(bytes: [16]u8, buf: *[36]u8) []const u8 {
    var out_i: usize = 0;
    for (bytes, 0..) |b, i| {
        switch (i) {
            4, 6, 8, 10 => {
                buf[out_i] = '-';
                out_i += 1;
            },
            else => {},
        }
        buf[out_i] = hex_digits[b >> 4];
        buf[out_i + 1] = hex_digits[b & 0x0F];
        out_i += 2;
    }
    return buf[0..36];
}

/// Allocating convenience wrapper around `format`. Caller owns result.
pub fn formatAlloc(allocator: std.mem.Allocator, bytes: [16]u8) std.mem.Allocator.Error![]u8 {
    var buf: [36]u8 = undefined;
    const s = format(bytes, &buf);
    return allocator.dupe(u8, s);
}

fn hexVal(c: u8) UuidError!u8 {
    return switch (c) {
        '0'...'9' => c - '0',
        'a'...'f' => c - 'a' + 10,
        'A'...'F' => c - 'A' + 10,
        else => error.InvalidHexCharacter,
    };
}

/// Parses a 36-character hyphenated or 32-character undelimited UUID string.
pub fn parse(text: []const u8) UuidError![16]u8 {
    var raw: [32]u8 = undefined;
    if (text.len == 36) {
        if (text[8] != '-' or text[13] != '-' or text[18] != '-' or text[23] != '-') {
            return error.InvalidUuidFormat;
        }
        var j: usize = 0;
        for (text, 0..) |c, i| {
            if (i == 8 or i == 13 or i == 18 or i == 23) continue;
            raw[j] = c;
            j += 1;
        }
    } else if (text.len == 32) {
        raw = text[0..32].*;
    } else {
        return error.InvalidUuidLength;
    }

    var out: [16]u8 = undefined;
    for (0..16) |i| {
        const hi = try hexVal(raw[i * 2]);
        const lo = try hexVal(raw[i * 2 + 1]);
        out[i] = (hi << 4) | lo;
    }
    return out;
}

/// Converts a u128 integer to its big-endian 16-byte representation.
pub fn fromInt(v: u128) [16]u8 {
    var out: [16]u8 = undefined;
    std.mem.writeInt(u128, &out, v, .big);
    return out;
}

/// Converts big-endian 16-byte representation to a u128 integer.
pub fn toInt(bytes: [16]u8) u128 {
    return std.mem.readInt(u128, &bytes, .big);
}

test "uuid format and parse roundtrip" {
    const bytes = [16]u8{ 0x12, 0x34, 0x56, 0x78, 0x9a, 0xbc, 0x4d, 0xef, 0x81, 0x23, 0x45, 0x67, 0x89, 0xab, 0xcd, 0xef };
    var buf: [36]u8 = undefined;
    const s = format(bytes, &buf);
    try std.testing.expectEqualStrings("12345678-9abc-4def-8123-456789abcdef", s);
    try std.testing.expectEqual(bytes, try parse(s));
    try std.testing.expectEqual(bytes, try parse("123456789abc4def8123456789abcdef"));
    try std.testing.expectEqual(bytes, try parse("12345678-9ABC-4DEF-8123-456789ABCDEF"));
}

test "uuid integer conversion and invalid inputs" {
    const max_bytes = fromInt(std.math.maxInt(u128));
    const expected_ff: [16]u8 = @splat(0xFF);
    try std.testing.expectEqual(expected_ff, max_bytes);
    try std.testing.expectEqual(std.math.maxInt(u128), toInt(max_bytes));

    try std.testing.expectError(error.InvalidUuidLength, parse("short"));
    try std.testing.expectError(error.InvalidUuidFormat, parse("12345678-9abc-4def-8123x456789abcdef"));
    try std.testing.expectError(error.InvalidHexCharacter, parse("zzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzz"));
}
