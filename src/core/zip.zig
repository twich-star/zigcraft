//! Minimal, defensive ZIP archive reader (PKWARE APPNOTE structure).
//!
//! Reads End of Central Directory -> Central Directory headers -> Local File Header data offset,
//! so streaming archives that use data descriptors (like Java jar files) are handled correctly.
//! Supports method 0 (stored) and method 8 (raw deflate via std.compress.flate) and verifies CRC-32.
//!
//! Zip Slip protections and per-entry uncompressed size caps are enforced.
//! Written from scratch from public ZIP format specifications.

const std = @import("std");
const Allocator = std.mem.Allocator;
const Reader = std.Io.Reader;
const flate = std.compress.flate;

pub const ZipError = error{
    EndRecordNotFound,
    UnsupportedMultiDisk,
    Zip64EndRecordUnsupported,
    CorruptCentralDirectory,
    CorruptLocalHeader,
    CorruptZip64Extra,
    TooManyEntries,
    EncryptedEntryUnsupported,
    UnsupportedCompressionMethod,
    EntryTooLarge,
    TruncatedEntryData,
    SizeMismatch,
    InflateFailed,
    CrcMismatch,
    UnsafeEntryPath,
    EntryNotFound,
};

pub const method_store: u16 = 0;
pub const method_deflate: u16 = 8;

pub const max_entry_uncompressed_bytes: usize = 256 * 1024 * 1024; // 256 MiB per entry cap
pub const max_entries_per_archive: usize = 1_000_000;

pub const Entry = struct {
    /// Borrowed slice into the archive byte buffer (must outlive `Entry`).
    name: []const u8,
    flags: u16,
    method: u16,
    crc32: u32,
    compressed_size: u64,
    uncompressed_size: u64,
    local_header_offset: u64,
};

const eocd_sig = 0x06054b50;
const central_sig = 0x02014b50;
const local_sig = 0x04034b50;
const zip64_extra_id: u16 = 0x0001;

/// Input specification for `writeArchiveAlloc`.
pub const WriteEntry = struct {
    name: []const u8,
    data: []const u8,
    /// `method_store` (0) or `method_deflate` (8).
    method: u16 = method_deflate,
};

fn compressRawDeflateAlloc(allocator: Allocator, data: []const u8) ![]u8 {
    // Worst-case raw deflate bound: uncompressed blocks (5 bytes per 16383 bytes) + slack.
    const bound = data.len + (data.len / 16383 + 1) * 5 + 64;
    const out_buf = try allocator.alloc(u8, bound);
    defer allocator.free(out_buf);

    var ow = std.Io.Writer.fixed(out_buf);
    var window: [flate.max_window_len]u8 = undefined;
    var comp = flate.Compress.init(&ow, &window, .raw, .default) catch return error.CompressionFailed;
    comp.writer.writeAll(data) catch return error.CompressionFailed;
    comp.finish() catch return error.CompressionFailed;

    return allocator.dupe(u8, out_buf[0..ow.end]);
}

/// Writes a new ZIP archive into memory with uncompressed-size, CRC-32, and central directory
/// metadata filled in. Supports stored (method 0) and deflate (method 8) entries.
/// Useful for tests, synthetic fixtures, and packaging original local resource packs.
/// Caller owns the returned slice.
pub fn writeArchiveAlloc(allocator: Allocator, specs: []const WriteEntry) ![]u8 {
    if (specs.len > std.math.maxInt(u16)) return error.TooManyEntries;

    var comp_blobs: std.ArrayList([]u8) = .empty;
    defer {
        for (comp_blobs.items) |b| allocator.free(b);
        comp_blobs.deinit(allocator);
    }

    var out: std.ArrayList(u8) = .empty;
    defer out.deinit(allocator);

    var offsets = try allocator.alloc(u32, specs.len);
    defer allocator.free(offsets);

    // Local file headers + payloads.
    for (specs, 0..) |s, i| {
        if (!isSafeRelativePath(s.name)) return error.UnsafeEntryPath;
        if (s.method != method_store and s.method != method_deflate) return error.UnsupportedCompressionMethod;

        const comp_data = switch (s.method) {
            method_store => try allocator.dupe(u8, s.data),
            method_deflate => try compressRawDeflateAlloc(allocator, s.data),
            else => unreachable,
        };
        try comp_blobs.append(allocator, comp_data);

        if (comp_data.len > std.math.maxInt(u32) or s.data.len > std.math.maxInt(u32) or out.items.len > std.math.maxInt(u32)) {
            return error.EntryTooLarge;
        }

        offsets[i] = @intCast(out.items.len);
        var hdr: [30]u8 = @splat(0);
        writeLe32(&hdr, 0, local_sig);
        writeLe16(&hdr, 4, 20); // version needed to extract
        writeLe16(&hdr, 8, s.method);
        writeLe32(&hdr, 14, std.hash.Crc32.hash(s.data));
        writeLe32(&hdr, 18, @intCast(comp_data.len));
        writeLe32(&hdr, 22, @intCast(s.data.len));
        writeLe16(&hdr, 26, @intCast(s.name.len));
        writeLe16(&hdr, 28, 0); // extra length
        try out.appendSlice(allocator, &hdr);
        try out.appendSlice(allocator, s.name);
        try out.appendSlice(allocator, comp_data);
    }

    if (out.items.len > std.math.maxInt(u32)) return error.EntryTooLarge;
    const cd_offset: u32 = @intCast(out.items.len);

    for (specs, 0..) |s, i| {
        const comp_len: u32 = @intCast(comp_blobs.items[i].len);
        var hdr: [46]u8 = @splat(0);
        writeLe32(&hdr, 0, central_sig);
        writeLe16(&hdr, 4, 20); // version made by
        writeLe16(&hdr, 6, 20); // version needed
        writeLe16(&hdr, 10, s.method);
        writeLe32(&hdr, 16, std.hash.Crc32.hash(s.data));
        writeLe32(&hdr, 20, comp_len);
        writeLe32(&hdr, 24, @intCast(s.data.len));
        writeLe16(&hdr, 28, @intCast(s.name.len));
        writeLe32(&hdr, 42, offsets[i]);
        try out.appendSlice(allocator, &hdr);
        try out.appendSlice(allocator, s.name);
    }

    const cd_size: u32 = @intCast(out.items.len - cd_offset);
    var eocd: [22]u8 = @splat(0);
    writeLe32(&eocd, 0, eocd_sig);
    writeLe16(&eocd, 8, @intCast(specs.len));
    writeLe16(&eocd, 10, @intCast(specs.len));
    writeLe32(&eocd, 12, cd_size);
    writeLe32(&eocd, 16, cd_offset);
    writeLe16(&eocd, 20, 0); // comment length
    try out.appendSlice(allocator, &eocd);

    return out.toOwnedSlice(allocator);
}

fn readU16(buf: []const u8, off: usize) u16 {
    return std.mem.readInt(u16, buf[off..][0..2], .little);
}

fn readU32(buf: []const u8, off: usize) u32 {
    return std.mem.readInt(u32, buf[off..][0..4], .little);
}

fn readU64(buf: []const u8, off: usize) u64 {
    return std.mem.readInt(u64, buf[off..][0..8], .little);
}

fn hasBounds(buf: []const u8, off: u64, len: u64) bool {
    if (off > buf.len) return false;
    return len <= buf.len - off;
}

/// Returns true only for non-empty relative slash-separated paths with no traversal,
/// backslashes, drive letters, control characters, or empty/dot segments.
pub fn isSafeRelativePath(name: []const u8) bool {
    if (name.len == 0) return false;
    if (name[0] == '/' or name[0] == '\\') return false;

    var trimmed = name;
    if (trimmed.len > 0 and trimmed[trimmed.len - 1] == '/') {
        trimmed = trimmed[0 .. trimmed.len - 1];
        if (trimmed.len == 0) return false;
    }

    var it = std.mem.splitScalar(u8, trimmed, '/');
    while (it.next()) |seg| {
        if (seg.len == 0) return false;
        if (std.mem.eql(u8, seg, ".") or std.mem.eql(u8, seg, "..")) return false;
        for (seg) |c| {
            if (c < 0x20 or c == 0x7F) return false;
            if (c == '\\' or c == ':') return false;
        }
    }
    return true;
}

/// Parses the End of Central Directory and iterates central directory headers.
/// `archive` must remain valid and unmodified for the lifetime of the returned `Entry.name` slices.
pub fn listEntries(allocator: Allocator, archive: []const u8) (Allocator.Error || ZipError)![]Entry {
    if (archive.len < 22) return error.EndRecordNotFound;

    // Scan backwards through at most 64 KiB + 22 bytes for EOCD whose comment length matches EOF.
    const max_back = @min(archive.len, 22 + std.math.maxInt(u16));
    var eocd_off: ?usize = null;
    var pos: usize = archive.len - 22 + 1;
    while (pos > archive.len - max_back) {
        pos -= 1;
        if (archive[pos] == 'P' and archive[pos + 1] == 'K' and readU32(archive, pos) == eocd_sig) {
            const comment_len = readU16(archive, pos + 20);
            if (pos + 22 + @as(usize, comment_len) == archive.len) {
                eocd_off = pos;
                break;
            }
        }
    }

    const eocd = eocd_off orelse return error.EndRecordNotFound;
    const disk_number = readU16(archive, eocd + 4);
    const cd_disk = readU16(archive, eocd + 6);
    if (disk_number != 0 or cd_disk != 0) return error.UnsupportedMultiDisk;

    const entry_count_u16 = readU16(archive, eocd + 10);
    const cd_size_u32 = readU32(archive, eocd + 12);
    const cd_offset_u32 = readU32(archive, eocd + 16);
    if (entry_count_u16 == std.math.maxInt(u16) or cd_size_u32 == std.math.maxInt(u32) or cd_offset_u32 == std.math.maxInt(u32)) {
        return error.Zip64EndRecordUnsupported;
    }

    const cd_offset: u64 = cd_offset_u32;
    const cd_size: u64 = cd_size_u32;
    if (!hasBounds(archive, cd_offset, cd_size)) return error.CorruptCentralDirectory;

    var entries: std.ArrayList(Entry) = .empty;
    errdefer entries.deinit(allocator);

    var cur: u64 = cd_offset;
    const cd_end: u64 = cd_offset + cd_size;
    while (cur < cd_end) {
        if (entries.items.len >= max_entries_per_archive) return error.TooManyEntries;
        if (!hasBounds(archive, cur, 46)) return error.CorruptCentralDirectory;
        const p: usize = @intCast(cur);
        if (readU32(archive, p) != central_sig) return error.CorruptCentralDirectory;

        const flags = readU16(archive, p + 8);
        const method = readU16(archive, p + 10);
        const crc = readU32(archive, p + 16);
        var comp_size: u64 = readU32(archive, p + 20);
        var uncomp_size: u64 = readU32(archive, p + 24);
        const fn_len: u64 = readU16(archive, p + 28);
        const extra_len: u64 = readU16(archive, p + 30);
        const comment_len: u64 = readU16(archive, p + 32);
        var local_off: u64 = readU32(archive, p + 42);

        const total_len = 46 + fn_len + extra_len + comment_len;
        if (!hasBounds(archive, cur, total_len)) return error.CorruptCentralDirectory;

        const name = archive[p + 46 .. p + 46 + @as(usize, @intCast(fn_len))];

        // If any size/offset overflowed 32 bits, resolve via ZIP64 extended information extra field.
        if (uncomp_size == std.math.maxInt(u32) or comp_size == std.math.maxInt(u32) or local_off == std.math.maxInt(u32)) {
            const extra_start = p + 46 + @as(usize, @intCast(fn_len));
            const extra = archive[extra_start .. extra_start + @as(usize, @intCast(extra_len))];
            var ei: usize = 0;
            var found_z64 = false;
            while (ei + 4 <= extra.len) {
                const field_id = readU16(extra, ei);
                const field_size: usize = readU16(extra, ei + 2);
                if (ei + 4 + field_size > extra.len) return error.CorruptZip64Extra;
                if (field_id == zip64_extra_id) {
                    found_z64 = true;
                    var sub: usize = ei + 4;
                    const sub_end: usize = ei + 4 + field_size;
                    if (uncomp_size == std.math.maxInt(u32)) {
                        if (sub + 8 > sub_end) return error.CorruptZip64Extra;
                        uncomp_size = readU64(extra, sub);
                        sub += 8;
                    }
                    if (comp_size == std.math.maxInt(u32)) {
                        if (sub + 8 > sub_end) return error.CorruptZip64Extra;
                        comp_size = readU64(extra, sub);
                        sub += 8;
                    }
                    if (local_off == std.math.maxInt(u32)) {
                        if (sub + 8 > sub_end) return error.CorruptZip64Extra;
                        local_off = readU64(extra, sub);
                    }
                    break;
                }
                ei += 4 + field_size;
            }
            if (!found_z64) return error.CorruptZip64Extra;
        }

        try entries.append(allocator, .{
            .name = name,
            .flags = flags,
            .method = method,
            .crc32 = crc,
            .compressed_size = comp_size,
            .uncompressed_size = uncomp_size,
            .local_header_offset = local_off,
        });

        cur += total_len;
    }

    return entries.toOwnedSlice(allocator);
}

/// Finds an entry by exact name (first match) or returns null.
pub fn findEntry(entries: []const Entry, name: []const u8) ?Entry {
    for (entries) |e| {
        if (std.mem.eql(u8, e.name, name)) return e;
    }
    return null;
}

/// Locates an entry and extracts its uncompressed payload with CRC and size verification.
/// Caller owns the returned slice. `archive` is only borrowed for the call duration.
pub fn extractAlloc(allocator: Allocator, archive: []const u8, entry: Entry) (Allocator.Error || ZipError)![]u8 {
    return extractByName(allocator, archive, entry.name);
}

/// Extracts `name` from `archive` (must exist, be uncompressed/encrypted-safe, and within size caps).
pub fn extractByName(allocator: Allocator, archive: []const u8, name: []const u8) (Allocator.Error || ZipError)![]u8 {
    const entries = try listEntries(allocator, archive);
    defer allocator.free(entries);
    const entry = findEntry(entries, name) orelse return error.EntryNotFound;
    return extractEntryAlloc(allocator, archive, entry);
}

/// Extracts one specific `entry` from `archive`.
pub fn extractEntryAlloc(allocator: Allocator, archive: []const u8, entry: Entry) (Allocator.Error || ZipError)![]u8 {
    if (!isSafeRelativePath(entry.name)) return error.UnsafeEntryPath;
    if ((entry.flags & 0x0001) != 0) return error.EncryptedEntryUnsupported;
    if (entry.uncompressed_size > max_entry_uncompressed_bytes) return error.EntryTooLarge;

    if (!hasBounds(archive, entry.local_header_offset, 30)) return error.CorruptLocalHeader;
    const lp: usize = @intCast(entry.local_header_offset);
    if (readU32(archive, lp) != local_sig) return error.CorruptLocalHeader;

    const local_fn_len: u64 = readU16(archive, lp + 26);
    const local_extra_len: u64 = readU16(archive, lp + 28);
    const data_off = entry.local_header_offset + 30 + local_fn_len + local_extra_len;
    if (!hasBounds(archive, data_off, entry.compressed_size)) return error.TruncatedEntryData;

    const data_start: usize = @intCast(data_off);
    const comp_len: usize = @intCast(entry.compressed_size);
    const comp_bytes = archive[data_start .. data_start + comp_len];
    const expected_len: usize = @intCast(entry.uncompressed_size);

    switch (entry.method) {
        method_store => {
            if (comp_len != expected_len) return error.SizeMismatch;
            const out = try allocator.dupe(u8, comp_bytes);
            if (std.hash.Crc32.hash(out) != entry.crc32) {
                allocator.free(out);
                return error.CrcMismatch;
            }
            return out;
        },
        method_deflate => {
            const out = try allocator.alloc(u8, expected_len);
            errdefer allocator.free(out);

            var in_reader = Reader.fixed(comp_bytes);
            var window: [flate.max_window_len]u8 = undefined;
            var d = flate.Decompress.init(&in_reader, .raw, &window);

            d.reader.readSliceAll(out) catch |err| switch (err) {
                error.EndOfStream => return error.SizeMismatch,
                error.ReadFailed => return error.InflateFailed,
            };

            // Confirm the deflate stream actually ends here (no undeclared extra output).
            if (d.reader.takeByte()) |_| {
                return error.SizeMismatch;
            } else |err| switch (err) {
                error.EndOfStream => {},
                error.ReadFailed => return error.InflateFailed,
            }

            if (std.hash.Crc32.hash(out) != entry.crc32) return error.CrcMismatch;
            return out;
        },
        else => return error.UnsupportedCompressionMethod,
    }
}

fn hexToBytes(comptime hex: []const u8) [hex.len / 2]u8 {
    var out: [hex.len / 2]u8 = undefined;
    for (0..out.len) |i| {
        out[i] = std.fmt.parseInt(u8, hex[i * 2 .. i * 2 + 2], 16) catch unreachable;
    }
    return out;
}

const TestEntrySpec = struct {
    name: []const u8,
    method: u16,
    crc32: u32,
    comp: []const u8,
    uncomp_size: usize,
};

fn writeLe16(buf: []u8, off: usize, v: u16) void {
    std.mem.writeInt(u16, buf[off..][0..2], v, .little);
}

fn writeLe32(buf: []u8, off: usize, v: u32) void {
    std.mem.writeInt(u32, buf[off..][0..4], v, .little);
}

/// Test helper: constructs a synthetic ZIP archive (stored + deflate entries) without external files.
fn buildSyntheticZip(allocator: Allocator, specs: []const TestEntrySpec) ![]u8 {
    var out: std.ArrayList(u8) = .empty;
    defer out.deinit(allocator);

    var offsets = try allocator.alloc(u32, specs.len);
    defer allocator.free(offsets);

    // Local file headers + data.
    for (specs, 0..) |s, i| {
        offsets[i] = @intCast(out.items.len);
        var hdr: [30]u8 = @splat(0);
        writeLe32(&hdr, 0, local_sig);
        writeLe16(&hdr, 4, 20); // version needed
        writeLe32(&hdr, 14, s.crc32);
        writeLe32(&hdr, 18, @intCast(s.comp.len));
        writeLe32(&hdr, 22, @intCast(s.uncomp_size));
        writeLe16(&hdr, 26, @intCast(s.name.len));
        writeLe16(&hdr, 28, 0);
        try out.appendSlice(allocator, &hdr);
        try out.appendSlice(allocator, s.name);
        try out.appendSlice(allocator, s.comp);
    }

    const cd_offset: u32 = @intCast(out.items.len);
    for (specs, 0..) |s, i| {
        var hdr: [46]u8 = @splat(0);
        writeLe32(&hdr, 0, central_sig);
        writeLe16(&hdr, 4, 20);
        writeLe16(&hdr, 6, 20);
        writeLe16(&hdr, 10, s.method);
        writeLe32(&hdr, 16, s.crc32);
        writeLe32(&hdr, 20, @intCast(s.comp.len));
        writeLe32(&hdr, 24, @intCast(s.uncomp_size));
        writeLe16(&hdr, 28, @intCast(s.name.len));
        writeLe32(&hdr, 42, offsets[i]);
        try out.appendSlice(allocator, &hdr);
        try out.appendSlice(allocator, s.name);
    }
    const cd_size: u32 = @intCast(out.items.len - cd_offset);

    var eocd: [22]u8 = @splat(0);
    writeLe32(&eocd, 0, eocd_sig);
    writeLe16(&eocd, 8, @intCast(specs.len));
    writeLe16(&eocd, 10, @intCast(specs.len));
    writeLe32(&eocd, 12, cd_size);
    writeLe32(&eocd, 16, cd_offset);
    writeLe16(&eocd, 20, 0);
    try out.appendSlice(allocator, &eocd);

    return out.toOwnedSlice(allocator);
}

test "ZIP reader extracts stored and real deflate entries with verified CRC32" {
    const alloc = std.testing.allocator;
    const json_text = "{\"id\":\"test\",\"protocol_version\":768,\"data_version\":4189}";
    const deflated = hexToBytes("ab56ca4c51b2522a492d2e51d2512a28ca2fc94fcecf892f4b2d2acecccf53b23237b3d0514a492c49440899185a58d60200");
    const png_fake = "fake-png-payload";

    const specs = [_]TestEntrySpec{
        .{ .name = "version.json", .method = method_deflate, .crc32 = 0xec166e83, .comp = &deflated, .uncomp_size = json_text.len },
        .{ .name = "assets/minecraft/textures/block/stone.png", .method = method_store, .crc32 = std.hash.Crc32.hash(png_fake), .comp = png_fake, .uncomp_size = png_fake.len },
    };
    const zip = try buildSyntheticZip(alloc, &specs);
    defer alloc.free(zip);

    const entries = try listEntries(alloc, zip);
    defer alloc.free(entries);
    try std.testing.expectEqual(@as(usize, 2), entries.len);

    const j = try extractByName(alloc, zip, "version.json");
    defer alloc.free(j);
    try std.testing.expectEqualStrings(json_text, j);

    const p = try extractByName(alloc, zip, "assets/minecraft/textures/block/stone.png");
    defer alloc.free(p);
    try std.testing.expectEqualStrings(png_fake, p);

    try std.testing.expectError(error.EntryNotFound, extractByName(alloc, zip, "does-not-exist.png"));
}

test "ZIP reader rejects CRC corruption, unsafe paths, and truncated archives" {
    const alloc = std.testing.allocator;
    const payload = "abc";
    const bad_crc_specs = [_]TestEntrySpec{
        .{ .name = "version.json", .method = method_store, .crc32 = 0xDEADBEEF, .comp = payload, .uncomp_size = payload.len },
    };
    const bad_zip = try buildSyntheticZip(alloc, &bad_crc_specs);
    defer alloc.free(bad_zip);
    try std.testing.expectError(error.CrcMismatch, extractByName(alloc, bad_zip, "version.json"));

    // Unsafe path entry must be rejected on extraction.
    const unsafe_specs = [_]TestEntrySpec{
        .{ .name = "../escape.txt", .method = method_store, .crc32 = std.hash.Crc32.hash(payload), .comp = payload, .uncomp_size = payload.len },
    };
    const unsafe_zip = try buildSyntheticZip(alloc, &unsafe_specs);
    defer alloc.free(unsafe_zip);
    try std.testing.expectError(error.UnsafeEntryPath, extractByName(alloc, unsafe_zip, "../escape.txt"));

    // Truncated archive has no EOCD.
    try std.testing.expectError(error.EndRecordNotFound, listEntries(alloc, unsafe_zip[0 .. unsafe_zip.len - 5]));
}

test "ZIP writer and reader roundtrip deflate and stored entries" {
    const alloc = std.testing.allocator;

    // Compressible repetitive text plus binary-ish bytes.
    var repetitive: [8192]u8 = undefined;
    for (&repetitive, 0..) |*b, i| b.* = @intCast('a' + (i % 7));

    const specs = [_]WriteEntry{
        .{ .name = "version.json", .data = "{\"id\":\"roundtrip\",\"protocol_version\":770}", .method = method_deflate },
        .{ .name = "assets/minecraft/textures/block/stone.png", .data = &repetitive, .method = method_deflate },
        .{ .name = "raw.txt", .data = "stored uncompressed", .method = method_store },
        .{ .name = "empty.txt", .data = "", .method = method_deflate },
    };
    const archive = try writeArchiveAlloc(alloc, &specs);
    defer alloc.free(archive);

    const got1 = try extractByName(alloc, archive, "version.json");
    defer alloc.free(got1);
    try std.testing.expectEqualStrings(specs[0].data, got1);

    const got2 = try extractByName(alloc, archive, "assets/minecraft/textures/block/stone.png");
    defer alloc.free(got2);
    try std.testing.expectEqualSlices(u8, &repetitive, got2);

    const got3 = try extractByName(alloc, archive, "raw.txt");
    defer alloc.free(got3);
    try std.testing.expectEqualStrings("stored uncompressed", got3);

    const got4 = try extractByName(alloc, archive, "empty.txt");
    defer alloc.free(got4);
    try std.testing.expectEqual(@as(usize, 0), got4.len);

    try std.testing.expectError(error.UnsafeEntryPath, writeArchiveAlloc(alloc, &.{.{
        .name = "../bad.png",
        .data = "x",
    }}));
}

test "path safety guard covers traversal and absolute paths" {
    try std.testing.expect(isSafeRelativePath("assets/minecraft/textures/block/stone.png"));
    try std.testing.expect(isSafeRelativePath("version.json"));
    try std.testing.expect(!isSafeRelativePath("../secret"));
    try std.testing.expect(!isSafeRelativePath("assets/../../secret"));
    try std.testing.expect(!isSafeRelativePath("a//b"));
    try std.testing.expect(!isSafeRelativePath("/abs/path"));
    try std.testing.expect(!isSafeRelativePath("C:/windows/file"));
    try std.testing.expect(!isSafeRelativePath("C:\\windows\\file"));
    try std.testing.expect(!isSafeRelativePath("a\\b"));
    try std.testing.expect(!isSafeRelativePath(""));
    try std.testing.expect(!isSafeRelativePath("./dot"));
}
