//! zigcraft launcher entry point (placeholder).
//!
//! Planned: install zigcraft builds, prepare resources from your own Minecraft copy.
//! For now it only prints usage.

const std = @import("std");

pub fn main(init: std.process.Init) !u8 {
    _ = init;
    std.debug.print("zigcraft-launcher: launcher is under construction\n", .{});
    std.debug.print("Usage: zigcraft-launcher [command]\n", .{});
    std.debug.print("Commands:\n  help  Show this help\n", .{});
    return 0;
}
