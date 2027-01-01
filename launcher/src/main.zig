//! zigcraft launcher entry point (placeholder).
//!
//! Planned: install zigcraft builds, prepare resources from your own Minecraft copy.
//! For now it only prints usage.

const std = @import("std");

const Io = std.Io;

fn printStdout(io: Io, comptime fmt: []const u8, args: anytype) !void {
    var buf: [4096]u8 = undefined;
    var fw = Io.File.stdout().writer(io, &buf);
    try fw.interface.print(fmt, args);
    try fw.interface.flush();
}

const help_text =
    \\zigcraft-launcher 0.0.1 - zigcraft launcher (placeholder)
    \\
    \\Planned: install zigcraft builds and prepare resources from your own
    \\Minecraft: Java Edition copy.
    \\
    \\Usage:
    \\  zigcraft-launcher [command]
    \\
    \\Commands:
    \\  help    Show this help message
    \\
;

pub fn main(init: std.process.Init) !u8 {
    try printStdout(init.io, "{s}", .{help_text});
    return 0;
}
