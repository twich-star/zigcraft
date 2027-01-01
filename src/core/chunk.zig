//! Block, chunk, and region coordinate math for a 16x16-column, 32x32-chunk-per-region voxel layout.
//!
//! Written from scratch using mathematical floor division so negative world coordinates
//! behave consistently (e.g. block x = -1 lies in chunk x = -1, local x = 15).

const std = @import("std");

pub const chunk_side: i32 = 16;
pub const section_height: i32 = 16;
pub const region_chunk_span: i32 = 32;
pub const region_block_span: i32 = chunk_side * region_chunk_span; // 512

pub fn floorDiv(a: i32, b: i32) i32 {
    return @divFloor(a, b);
}

pub fn floorMod(a: i32, b: i32) i32 {
    return @mod(a, b);
}

/// Block world coordinate -> containing chunk coordinate.
pub fn blockToChunk(block_coord: i32) i32 {
    return @divFloor(block_coord, chunk_side);
}

/// Block world coordinate -> local coordinate inside the chunk (0..15).
pub fn blockToLocal(block_coord: i32) u4 {
    return @intCast(@mod(block_coord, chunk_side));
}

/// Chunk coordinate -> containing region coordinate (32 chunks per region side).
pub fn chunkToRegion(chunk_coord: i32) i32 {
    return @divFloor(chunk_coord, region_chunk_span);
}

/// Block world coordinate -> containing region coordinate directly.
pub fn blockToRegion(block_coord: i32) i32 {
    return @divFloor(block_coord, region_block_span);
}

/// First chunk coordinate (inclusive) in the given region column.
pub fn regionFirstChunk(region_coord: i32) i32 {
    return region_coord * region_chunk_span;
}

/// Exclusive end chunk coordinate for a region column.
pub fn regionEndChunkExclusive(region_coord: i32) i32 {
    return (region_coord + 1) * region_chunk_span;
}

pub const ChunkPos = struct {
    x: i32,
    z: i32,

    /// Packs signed 32-bit chunk X and Z into a single 64-bit key (X in high bits).
    pub fn pack(self: ChunkPos) i64 {
        const ux: u64 = @as(u64, @bitCast(@as(i64, self.x))) << 32;
        const uz: u64 = @as(u32, @bitCast(self.z));
        return @bitCast(ux | uz);
    }

    pub fn unpack(key: i64) ChunkPos {
        const uk: u64 = @bitCast(key);
        const x_bits: u32 = @intCast(uk >> 32);
        const z_bits: u32 = @intCast(uk & 0xFFFFFFFF);
        return .{
            .x = @bitCast(x_bits),
            .z = @bitCast(z_bits),
        };
    }
};

pub const BlockPos = struct {
    x: i32,
    y: i32,
    z: i32,

    pub fn chunkX(self: BlockPos) i32 {
        return blockToChunk(self.x);
    }

    pub fn chunkZ(self: BlockPos) i32 {
        return blockToChunk(self.z);
    }

    pub fn localX(self: BlockPos) u4 {
        return blockToLocal(self.x);
    }

    pub fn localZ(self: BlockPos) u4 {
        return blockToLocal(self.z);
    }

    pub fn sectionY(self: BlockPos) i32 {
        return @divFloor(self.y, section_height);
    }
};

/// Index of a block inside a 16x16x16 section using YZX order (Y outer, Z middle, X inner).
/// This matches the indexing order used by paletted block-state bit arrays.
pub fn sectionBlockIndex(local_x: u4, local_y: u4, local_z: u4) u12 {
    return (@as(u12, local_y) << 8) | (@as(u12, local_z) << 4) | @as(u12, local_x);
}

/// Returns `r.<rx>.<rz>.mca` region file name (allocates).
pub fn regionFileName(allocator: std.mem.Allocator, region_x: i32, region_z: i32) std.mem.Allocator.Error![]u8 {
    return std.fmt.allocPrint(allocator, "r.{d}.{d}.mca", .{ region_x, region_z });
}

test "block to chunk and local coordinates at negative boundaries" {
    try std.testing.expectEqual(@as(i32, 0), blockToChunk(0));
    try std.testing.expectEqual(@as(i32, 0), blockToChunk(15));
    try std.testing.expectEqual(@as(i32, 1), blockToChunk(16));
    try std.testing.expectEqual(@as(i32, -1), blockToChunk(-1));
    try std.testing.expectEqual(@as(i32, -1), blockToChunk(-16));
    try std.testing.expectEqual(@as(i32, -2), blockToChunk(-17));

    try std.testing.expectEqual(@as(u4, 0), blockToLocal(0));
    try std.testing.expectEqual(@as(u4, 15), blockToLocal(-1));
    try std.testing.expectEqual(@as(u4, 15), blockToLocal(-17));
    try std.testing.expectEqual(@as(u4, 0), blockToLocal(-16));
}

test "region coordinate math at boundaries" {
    try std.testing.expectEqual(@as(i32, 0), chunkToRegion(0));
    try std.testing.expectEqual(@as(i32, 0), chunkToRegion(31));
    try std.testing.expectEqual(@as(i32, 1), chunkToRegion(32));
    try std.testing.expectEqual(@as(i32, -1), chunkToRegion(-1));
    try std.testing.expectEqual(@as(i32, -1), chunkToRegion(-32));
    try std.testing.expectEqual(@as(i32, -2), chunkToRegion(-33));

    try std.testing.expectEqual(@as(i32, 0), blockToRegion(511));
    try std.testing.expectEqual(@as(i32, 1), blockToRegion(512));
    try std.testing.expectEqual(@as(i32, -1), blockToRegion(-512));
    try std.testing.expectEqual(@as(i32, -2), blockToRegion(-513));

    try std.testing.expectEqual(@as(i32, -64), regionFirstChunk(-2));
    try std.testing.expectEqual(@as(i32, -32), regionEndChunkExclusive(-2));

    const alloc = std.testing.allocator;
    const name = try regionFileName(alloc, -1, 3);
    defer alloc.free(name);
    try std.testing.expectEqualStrings("r.-1.3.mca", name);
}

test "ChunkPos pack/unpack roundtrip" {
    const cases = [_]ChunkPos{
        .{ .x = 0, .z = 0 },
        .{ .x = -1, .z = -1 },
        .{ .x = std.math.maxInt(i32), .z = std.math.minInt(i32) },
        .{ .x = std.math.minInt(i32), .z = std.math.maxInt(i32) },
        .{ .x = 1234567, .z = -7654321 },
    };
    for (cases) |c| {
        const u = ChunkPos.unpack(c.pack());
        try std.testing.expectEqual(c.x, u.x);
        try std.testing.expectEqual(c.z, u.z);
    }
}

test "section block index YZX layout" {
    try std.testing.expectEqual(@as(u12, 0), sectionBlockIndex(0, 0, 0));
    try std.testing.expectEqual(@as(u12, 15), sectionBlockIndex(15, 0, 0));
    try std.testing.expectEqual(@as(u12, 16), sectionBlockIndex(0, 0, 1));
    try std.testing.expectEqual(@as(u12, 256), sectionBlockIndex(0, 1, 0));
    try std.testing.expectEqual(@as(u12, 4095), sectionBlockIndex(15, 15, 15));
}
