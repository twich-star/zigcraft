//! zigcraft library root — public modules shared by the CLI, tests, and future client/server binaries.
//!
//! Clean-room project: no Mojang, Microsoft, or OpenJDK code is included or linked.

const std = @import("std");

pub const version = "0.0.1";
pub const version_string = "zigcraft " ++ version;
pub const homepage = "https://github.com/twich-star/zigcraft";
pub const license = "MIT";

pub const protocol = @import("core/protocol.zig");
pub const nbt = @import("core/nbt.zig");
pub const uuid = @import("core/uuid.zig");
pub const chunk = @import("core/chunk.zig");
pub const zip = @import("core/zip.zig");
pub const assets = @import("prepare/assets.zig");
pub const server = @import("net/server.zig");

test {
    std.testing.refAllDecls(@This());
}
