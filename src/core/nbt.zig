//! NBT (Named Binary Tag) binary reader and writer — Java Edition big-endian format.
//!
//! Implemented from the public NBT format specification:
//!   - 1-byte tag type id (0..12), TAG_End has no name/payload inside compounds
//!   - Named root tag: type byte, u16 BE name length + name bytes, payload
//!   - Numeric primitives in big-endian; strings prefixed with u16 BE byte length
//!   - Lists: 1-byte element type + i32 BE length + unlabelled payloads
//!   - Compounds: sequence of (type byte, u16 name, payload) terminated by TAG_End (0x00)
//!
//! Clean-room note: no Mojang or OpenJDK source code was used.

const std = @import("std");
const Allocator = std.mem.Allocator;
const Reader = std.Io.Reader;
const Writer = std.Io.Writer;

pub const TagType = enum(u8) {
    end = 0,
    byte = 1,
    short = 2,
    int = 3,
    long = 4,
    float = 5,
    double = 6,
    byte_array = 7,
    string = 8,
    list = 9,
    compound = 10,
    int_array = 11,
    long_array = 12,

    pub fn fromByte(b: u8) NbtError!TagType {
        return std.enums.fromInt(TagType, b) orelse error.InvalidTagType;
    }
};

pub const NbtError = error{
    InvalidTagType,
    UnexpectedEndTag,
    InvalidListElementType,
    ListElementTypeMismatch,
    NegativeLength,
    ListTooLarge,
    ArrayTooLarge,
    DepthLimitExceeded,
    StringTooLong,
    TrailingBytes,
};

pub const NbtReadError = Allocator.Error || Reader.Error || NbtError;
pub const NbtWriteError = Writer.Error || NbtError;

pub const Limits = struct {
    max_depth: usize = 64,
    max_list_items: usize = 262_144,
    max_array_bytes: usize = 64 * 1024 * 1024,
};

pub const List = struct {
    element_type: TagType,
    items: []Tag,
};

pub const NamedTag = struct {
    name: []u8,
    value: Tag,

    pub fn deinit(self: *NamedTag, allocator: Allocator) void {
        allocator.free(self.name);
        self.value.deinit(allocator);
        self.* = undefined;
    }
};

pub const Tag = union(TagType) {
    end: void,
    byte: i8,
    short: i16,
    int: i32,
    long: i64,
    float: f32,
    double: f64,
    byte_array: []u8,
    string: []u8,
    list: List,
    compound: []NamedTag,
    int_array: []i32,
    long_array: []i64,

    pub fn tagType(self: Tag) TagType {
        return std.meta.activeTag(self);
    }

    /// Frees all heap memory owned by this tag (recursively).
    pub fn deinit(self: *Tag, allocator: Allocator) void {
        switch (self.*) {
            .end => {},
            .byte, .short, .int, .long, .float, .double => {},
            .byte_array, .string => |s| allocator.free(s),
            .int_array => |a| allocator.free(a),
            .long_array => |a| allocator.free(a),
            .list => |lst| {
                for (lst.items) |*item| item.deinit(allocator);
                allocator.free(lst.items);
            },
            .compound => |entries| {
                for (entries) |*entry| entry.deinit(allocator);
                allocator.free(entries);
            },
        }
        self.* = undefined;
    }
};

/// Looks up a direct child by name in a compound payload (returns null if absent).
pub fn compoundGet(compound: []const NamedTag, key: []const u8) ?Tag {
    for (compound) |entry| {
        if (std.mem.eql(u8, entry.name, key)) return entry.value;
    }
    return null;
}

fn readStringAlloc(allocator: Allocator, r: *Reader) NbtReadError![]u8 {
    const len = try r.takeInt(u16, .big);
    const buf = try allocator.alloc(u8, len);
    errdefer allocator.free(buf);
    try r.readSliceAll(buf);
    return buf;
}

fn readNamedHeader(allocator: Allocator, r: *Reader) NbtReadError!struct { tag_type: TagType, name: []u8 } {
    const tt = try TagType.fromByte(try r.takeByte());
    const name = try readStringAlloc(allocator, r);
    return .{ .tag_type = tt, .name = name };
}

/// Reads a complete named NBT root (type byte + name + payload).
pub fn readRoot(allocator: Allocator, r: *Reader, limits: Limits) NbtReadError!NamedTag {
    const header = try readNamedHeader(allocator, r);
    errdefer allocator.free(header.name);
    if (header.tag_type == .end) return error.UnexpectedEndTag;
    const value = try readPayload(allocator, r, header.tag_type, 0, limits);
    return .{ .name = header.name, .value = value };
}

/// Reads a complete named NBT root and verifies no trailing bytes remain.
pub fn readRootExact(allocator: Allocator, bytes: []const u8, limits: Limits) NbtReadError!NamedTag {
    var r = Reader.fixed(bytes);
    var root = try readRoot(allocator, &r, limits);
    errdefer root.deinit(allocator);
    if (r.seek != r.end) return error.TrailingBytes;
    return root;
}

pub fn readPayload(allocator: Allocator, r: *Reader, tt: TagType, depth: usize, limits: Limits) NbtReadError!Tag {
    if (depth >= limits.max_depth) return error.DepthLimitExceeded;

    switch (tt) {
        .end => return error.UnexpectedEndTag,
        .byte => return .{ .byte = @bitCast(try r.takeByte()) },
        .short => return .{ .short = try r.takeInt(i16, .big) },
        .int => return .{ .int = try r.takeInt(i32, .big) },
        .long => return .{ .long = try r.takeInt(i64, .big) },
        .float => return .{ .float = @bitCast(try r.takeInt(u32, .big)) },
        .double => return .{ .double = @bitCast(try r.takeInt(u64, .big)) },
        .byte_array => {
            const len = try readNonNegativeLen(r, limits.max_array_bytes, error.ArrayTooLarge);
            const buf = try allocator.alloc(u8, len);
            errdefer allocator.free(buf);
            try r.readSliceAll(buf);
            return .{ .byte_array = buf };
        },
        .string => {
            return .{ .string = try readStringAlloc(allocator, r) };
        },
        .int_array => {
            const len = try readNonNegativeLen(r, limits.max_array_bytes / 4, error.ArrayTooLarge);
            const buf = try allocator.alloc(i32, len);
            errdefer allocator.free(buf);
            for (buf) |*slot| slot.* = try r.takeInt(i32, .big);
            return .{ .int_array = buf };
        },
        .long_array => {
            const len = try readNonNegativeLen(r, limits.max_array_bytes / 8, error.ArrayTooLarge);
            const buf = try allocator.alloc(i64, len);
            errdefer allocator.free(buf);
            for (buf) |*slot| slot.* = try r.takeInt(i64, .big);
            return .{ .long_array = buf };
        },
        .list => {
            const elem_tt = try TagType.fromByte(try r.takeByte());
            const count = try readNonNegativeLen(r, limits.max_list_items, error.ListTooLarge);
            if (elem_tt == .end and count != 0) return error.InvalidListElementType;

            const items = try allocator.alloc(Tag, count);
            var initialized: usize = 0;
            errdefer {
                for (items[0..initialized]) |*it| it.deinit(allocator);
                allocator.free(items);
            }
            for (items) |*slot| {
                slot.* = try readPayload(allocator, r, elem_tt, depth + 1, limits);
                initialized += 1;
            }
            return .{ .list = .{ .element_type = elem_tt, .items = items } };
        },
        .compound => {
            var entries: std.ArrayList(NamedTag) = .empty;
            errdefer {
                for (entries.items) |*e| e.deinit(allocator);
                entries.deinit(allocator);
            }
            while (true) {
                const child_tt = try TagType.fromByte(try r.takeByte());
                if (child_tt == .end) break;
                if (entries.items.len >= limits.max_list_items) return error.ListTooLarge;

                const child_name = try readStringAlloc(allocator, r);
                errdefer allocator.free(child_name);
                const child_val = try readPayload(allocator, r, child_tt, depth + 1, limits);
                errdefer {
                    var tmp = child_val;
                    tmp.deinit(allocator);
                }
                try entries.append(allocator, .{ .name = child_name, .value = child_val });
            }
            return .{ .compound = try entries.toOwnedSlice(allocator) };
        },
    }
}

fn readNonNegativeLen(r: *Reader, cap: usize, comptime too_large_err: NbtError) NbtReadError!usize {
    const raw = try r.takeInt(i32, .big);
    if (raw < 0) return error.NegativeLength;
    const n: usize = @intCast(raw);
    if (n > cap) return too_large_err;
    return n;
}

fn writeString(w: *Writer, s: []const u8) NbtWriteError!void {
    if (s.len > std.math.maxInt(u16)) return error.StringTooLong;
    try w.writeInt(u16, @intCast(s.len), .big);
    try w.writeAll(s);
}

pub fn writeRoot(w: *Writer, root: NamedTag) NbtWriteError!void {
    if (root.value == .end) return error.UnexpectedEndTag;
    try w.writeByte(@backingInt(root.value.tagType()));
    try writeString(w, root.name);
    try writePayload(w, root.value);
}

pub fn writePayload(w: *Writer, tag: Tag) NbtWriteError!void {
    switch (tag) {
        .end => return error.UnexpectedEndTag,
        .byte => |v| try w.writeByte(@bitCast(v)),
        .short => |v| try w.writeInt(i16, v, .big),
        .int => |v| try w.writeInt(i32, v, .big),
        .long => |v| try w.writeInt(i64, v, .big),
        .float => |v| try w.writeInt(u32, @bitCast(v), .big),
        .double => |v| try w.writeInt(u64, @bitCast(v), .big),
        .byte_array => |a| {
            if (a.len > std.math.maxInt(i32)) return error.ArrayTooLarge;
            try w.writeInt(i32, @intCast(a.len), .big);
            try w.writeAll(a);
        },
        .string => |s| try writeString(w, s),
        .int_array => |a| {
            if (a.len > std.math.maxInt(i32)) return error.ArrayTooLarge;
            try w.writeInt(i32, @intCast(a.len), .big);
            for (a) |v| try w.writeInt(i32, v, .big);
        },
        .long_array => |a| {
            if (a.len > std.math.maxInt(i32)) return error.ArrayTooLarge;
            try w.writeInt(i32, @intCast(a.len), .big);
            for (a) |v| try w.writeInt(i64, v, .big);
        },
        .list => |lst| {
            if (lst.items.len > std.math.maxInt(i32)) return error.ListTooLarge;
            if (lst.element_type == .end and lst.items.len != 0) return error.InvalidListElementType;
            try w.writeByte(@backingInt(lst.element_type));
            try w.writeInt(i32, @intCast(lst.items.len), .big);
            for (lst.items) |item| {
                if (item.tagType() != lst.element_type) return error.ListElementTypeMismatch;
                try writePayload(w, item);
            }
        },
        .compound => |entries| {
            for (entries) |entry| {
                if (entry.value == .end) return error.UnexpectedEndTag;
                try w.writeByte(@backingInt(entry.value.tagType()));
                try writeString(w, entry.name);
                try writePayload(w, entry.value);
            }
            try w.writeByte(@backingInt(TagType.end));
        },
    }
}

/// Encodes a named root tag into a freshly allocated byte buffer. Caller owns result.
pub fn encodeAlloc(allocator: Allocator, root: NamedTag) (Allocator.Error || NbtWriteError)![]u8 {
    var aw: Writer.Allocating = .init(allocator);
    defer aw.deinit();
    try writeRoot(&aw.writer, root);
    return aw.toOwnedSlice();
}

test "NBT golden encoding matches public spec layout (TAG_Compound hello world)" {
    const alloc = std.testing.allocator;
    var arena_state = std.heap.ArenaAllocator.init(alloc);
    defer arena_state.deinit();
    const a = arena_state.allocator();

    const entries = try a.alloc(NamedTag, 1);
    entries[0] = .{
        .name = try a.dupe(u8, "name"),
        .value = .{ .string = try a.dupe(u8, "Bananrama") },
    };
    const root = NamedTag{
        .name = try a.dupe(u8, "hello world"),
        .value = .{ .compound = entries },
    };

    const bytes = try encodeAlloc(alloc, root);
    defer alloc.free(bytes);

    const expected = [_]u8{
        0x0A, // TAG_Compound
        0x00, 0x0B, // name length = 11
        'h',  'e',
        'l',  'l',
        'o',  ' ',
        'w',  'o',
        'r',  'l',
        'd',
        0x08, // TAG_String
        0x00, 0x04, // name length = 4
        'n',  'a',
        'm',  'e',
        0x00, 0x09, // value length = 9
        'B',  'a',
        'n',  'a',
        'n',  'r',
        'a',  'm',
        'a',
        0x00, // TAG_End
    };
    try std.testing.expectEqualSlices(u8, &expected, bytes);

    var decoded = try readRootExact(alloc, bytes, .{});
    defer decoded.deinit(alloc);
    try std.testing.expectEqualStrings("hello world", decoded.name);
    const name_val = compoundGet(decoded.value.compound, "name").?;
    try std.testing.expectEqualStrings("Bananrama", name_val.string);
}

test "NBT all tag types roundtrip with nested lists and compounds" {
    const alloc = std.testing.allocator;
    var arena_state = std.heap.ArenaAllocator.init(alloc);
    defer arena_state.deinit();
    const a = arena_state.allocator();

    const long_list_items = try a.alloc(Tag, 2);
    long_list_items[0] = .{ .long = -9999999999 };
    long_list_items[1] = .{ .long = 9999999999 };

    const nested_items = try a.alloc(Tag, 1);
    nested_items[0] = .{ .list = .{
        .element_type = .long,
        .items = long_list_items,
    } };

    const inner_entries = try a.alloc(NamedTag, 0);

    const list_bytes = try a.alloc(u8, 4);
    @memcpy(list_bytes, &[_]u8{ 0x00, 0x7F, 0x80, 0xFF });
    const ints = try a.alloc(i32, 3);
    @memcpy(ints, &[_]i32{ 0, -2147483648, 2147483647 });
    const longs = try a.alloc(i64, 2);
    @memcpy(longs, &[_]i64{ std.math.minInt(i64), std.math.maxInt(i64) });

    const outer_entries = try a.alloc(NamedTag, 12);
    const names = [_][]const u8{ "b", "s", "i", "l", "f", "d", "ba", "str", "lst", "cmp", "ia", "la" };
    for (names, 0..) |n, i| outer_entries[i].name = try a.dupe(u8, n);
    outer_entries[0].value = .{ .byte = -42 };
    outer_entries[1].value = .{ .short = -30000 };
    outer_entries[2].value = .{ .int = -123456789 };
    outer_entries[3].value = .{ .long = -9876543210123 };
    outer_entries[4].value = .{ .float = 3.5 };
    outer_entries[5].value = .{ .double = -0.125 };
    outer_entries[6].value = .{ .byte_array = list_bytes };
    outer_entries[7].value = .{ .string = try a.dupe(u8, "zigcraft \xE2\x9B\x8F") };
    outer_entries[8].value = .{ .list = .{ .element_type = .list, .items = nested_items } };
    outer_entries[9].value = .{ .compound = inner_entries };
    outer_entries[10].value = .{ .int_array = ints };
    outer_entries[11].value = .{ .long_array = longs };

    const root = NamedTag{ .name = try a.dupe(u8, "root"), .value = .{ .compound = outer_entries } };

    const encoded = try encodeAlloc(alloc, root);
    defer alloc.free(encoded);

    var decoded = try readRootExact(alloc, encoded, .{});
    defer decoded.deinit(alloc);

    const c = decoded.value.compound;
    try std.testing.expectEqual(@as(usize, 12), c.len);
    try std.testing.expectEqual(@as(i8, -42), compoundGet(c, "b").?.byte);
    try std.testing.expectEqual(@as(i16, -30000), compoundGet(c, "s").?.short);
    try std.testing.expectEqual(@as(i32, -123456789), compoundGet(c, "i").?.int);
    try std.testing.expectEqual(@as(i64, -9876543210123), compoundGet(c, "l").?.long);
    try std.testing.expectEqual(@as(f32, 3.5), compoundGet(c, "f").?.float);
    try std.testing.expectEqual(@as(f64, -0.125), compoundGet(c, "d").?.double);
    try std.testing.expectEqualSlices(u8, &.{ 0x00, 0x7F, 0x80, 0xFF }, compoundGet(c, "ba").?.byte_array);
    try std.testing.expectEqualStrings("zigcraft \xE2\x9B\x8F", compoundGet(c, "str").?.string);
    const lst = compoundGet(c, "lst").?.list;
    try std.testing.expectEqual(TagType.list, lst.element_type);
    try std.testing.expectEqual(@as(usize, 1), lst.items.len);
    const inner_longs = lst.items[0].list.items;
    try std.testing.expectEqual(@as(i64, -9999999999), inner_longs[0].long);
    try std.testing.expectEqual(@as(i64, 9999999999), inner_longs[1].long);
    try std.testing.expectEqual(@as(usize, 0), compoundGet(c, "cmp").?.compound.len);
    try std.testing.expectEqualSlices(i32, &.{ 0, -2147483648, 2147483647 }, compoundGet(c, "ia").?.int_array);
    try std.testing.expectEqualSlices(i64, &.{ std.math.minInt(i64), std.math.maxInt(i64) }, compoundGet(c, "la").?.long_array);

    const re_encoded = try encodeAlloc(alloc, decoded);
    defer alloc.free(re_encoded);
    try std.testing.expectEqualSlices(u8, encoded, re_encoded);
}

test "NBT rejects malformed inputs and enforces limits" {
    const alloc = std.testing.allocator;

    // Invalid tag type 99.
    const bad_type = [_]u8{ 99, 0, 0 };
    try std.testing.expectError(error.InvalidTagType, readRootExact(alloc, &bad_type, .{}));

    // Root cannot be TAG_End.
    const end_root = [_]u8{ 0x00, 0x00, 0x00 };
    try std.testing.expectError(error.UnexpectedEndTag, readRootExact(alloc, &end_root, .{}));

    // Negative list length.
    const neg_list = [_]u8{ 0x0A, 0, 1, 'r', 0x09, 0, 1, 'l', 0x01, 0xFF, 0xFF, 0xFF, 0xFF, 0x00 };
    try std.testing.expectError(error.NegativeLength, readRootExact(alloc, &neg_list, .{}));

    // Truncated input surfaces EndOfStream without leaking (std.testing.allocator checks leaks).
    const trunc = [_]u8{ 0x0A, 0, 1, 'r', 0x03, 0, 1, 'x', 0x00 };
    try std.testing.expectError(error.EndOfStream, readRootExact(alloc, &trunc, .{}));

    // Depth limit exceeded by self-nested compound headers.
    var deep: [512]u8 = undefined;
    var idx: usize = 0;
    deep[idx] = 0x0A;
    idx += 1;
    deep[idx] = 0;
    deep[idx + 1] = 1;
    deep[idx + 2] = 'r';
    idx += 3;
    for (0..20) |_| {
        deep[idx] = 0x0A;
        deep[idx + 1] = 0;
        deep[idx + 2] = 1;
        deep[idx + 3] = 'c';
        idx += 4;
    }
    deep[idx] = 0;
    try std.testing.expectError(error.DepthLimitExceeded, readRootExact(alloc, deep[0 .. idx + 1], .{ .max_depth = 4 }));

    // List element type mismatch on write is rejected.
    var wbuf: [64]u8 = undefined;
    var w = Writer.fixed(&wbuf);
    var mismatch_items = [_]Tag{.{ .int = 1 }};
    const bad_tag = Tag{ .list = .{ .element_type = .string, .items = &mismatch_items } };
    try std.testing.expectError(error.ListElementTypeMismatch, writePayload(&w, bad_tag));
}
