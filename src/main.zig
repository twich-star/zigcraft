//! zigcraft CLI entry point.
//!
//! Subcommands:
//!   help          Show usage and available commands
//!   version       Print zigcraft version
//!   status        Read-only check of local Minecraft installation and prepared cache
//!   protocol      Show local protocol/framing info and prepared protocol version if known
//!   prepare       Local-only extraction of textures + version.json from user's own install
//!   test-server   Minimal TCP status-ping test server (alias: server)

const std = @import("std");
const builtin = @import("builtin");
const zigcraft = @import("zigcraft");

const Io = std.Io;
const Dir = Io.Dir;

const PrepareArgs = struct {
    minecraft_dir: ?[]const u8 = null,
    out_dir: ?[]const u8 = null,
    version: ?[]const u8 = null,
};

const StatusArgs = struct {
    minecraft_dir: ?[]const u8 = null,
};

const TestServerArgs = struct {
    bind: []const u8 = zigcraft.server.default_bind,
    port: u16 = zigcraft.server.default_port,
    protocol_version: ?i32 = null,
    motd: ?[]const u8 = null,
    out_dir: ?[]const u8 = null,
};

const CliError = error{
    MissingFlagValue,
    UnknownFlag,
    InvalidPort,
    InvalidProtocolVersion,
};

const ParsedFlag = union(enum) {
    flag: struct { name: []const u8, value: []const u8 },
    end,
};

/// Supports both `--flag value` and `--flag=value` forms.
fn nextFlag(args: []const []const u8, idx: *usize) CliError!ParsedFlag {
    if (idx.* >= args.len) return .end;
    const a = args[idx.*];
    idx.* += 1;
    if (!std.mem.startsWith(u8, a, "--")) return error.UnknownFlag;

    if (std.mem.indexOfScalar(u8, a, '=')) |eq| {
        const name = a[2..eq];
        const val = a[eq + 1 ..];
        return .{ .flag = .{ .name = name, .value = val } };
    }

    const name = a[2..];
    if (idx.* >= args.len) return error.MissingFlagValue;
    const val = args[idx.*];
    idx.* += 1;
    return .{ .flag = .{ .name = name, .value = val } };
}

fn parsePrepareArgs(args: []const []const u8) !PrepareArgs {
    var out: PrepareArgs = .{};
    var i: usize = 0;
    while (true) {
        switch (try nextFlag(args, &i)) {
            .end => break,
            .flag => |f| {
                if (std.mem.eql(u8, f.name, "version")) {
                    out.version = f.value;
                } else if (std.mem.eql(u8, f.name, "minecraft-dir")) {
                    out.minecraft_dir = f.value;
                } else if (std.mem.eql(u8, f.name, "out-dir")) {
                    out.out_dir = f.value;
                } else {
                    return error.UnknownFlag;
                }
            },
        }
    }
    return out;
}

fn parseStatusArgs(args: []const []const u8) !StatusArgs {
    var out: StatusArgs = .{};
    var i: usize = 0;
    while (true) {
        switch (try nextFlag(args, &i)) {
            .end => break,
            .flag => |f| {
                if (std.mem.eql(u8, f.name, "minecraft-dir")) {
                    out.minecraft_dir = f.value;
                } else {
                    return error.UnknownFlag;
                }
            },
        }
    }
    return out;
}

fn parseTestServerArgs(args: []const []const u8) !TestServerArgs {
    var out: TestServerArgs = .{};
    var i: usize = 0;
    while (true) {
        switch (try nextFlag(args, &i)) {
            .end => break,
            .flag => |f| {
                if (std.mem.eql(u8, f.name, "port")) {
                    out.port = std.fmt.parseInt(u16, f.value, 10) catch return error.InvalidPort;
                    if (out.port == 0) return error.InvalidPort;
                } else if (std.mem.eql(u8, f.name, "bind") or std.mem.eql(u8, f.name, "host")) {
                    out.bind = f.value;
                } else if (std.mem.eql(u8, f.name, "protocol")) {
                    out.protocol_version = std.fmt.parseInt(i32, f.value, 10) catch return error.InvalidProtocolVersion;
                } else if (std.mem.eql(u8, f.name, "motd")) {
                    out.motd = f.value;
                } else if (std.mem.eql(u8, f.name, "out-dir")) {
                    out.out_dir = f.value;
                } else {
                    return error.UnknownFlag;
                }
            },
        }
    }
    return out;
}

fn printStdout(io: Io, comptime fmt: []const u8, args: anytype) !void {
    var buf: [4096]u8 = undefined;
    var fw = Io.File.stdout().writer(io, &buf);
    try fw.interface.print(fmt, args);
    try fw.interface.flush();
}

fn printStderr(io: Io, comptime fmt: []const u8, args: anytype) void {
    var buf: [4096]u8 = undefined;
    var fw = Io.File.stderr().writer(io, &buf);
    fw.interface.print(fmt, args) catch return;
    fw.interface.flush() catch {};
}

const help_text =
    \\zigcraft 0.0.1 - clean-room voxel game client & server written from scratch in Zig
    \\Compatible target: Minecraft Java Edition (BYO owned copy; unofficial fan project).
    \\
    \\Usage:
    \\  zigcraft <command> [options]
    \\
    \\Commands:
    \\  help                              Show this help message
    \\  version                           Print version information
    \\  status [--minecraft-dir <dir>]    Read-only check of your local .minecraft install
    \\  protocol [--out-dir <dir>]        Show wire-protocol info and local prepared protocol version
    \\  prepare [options]                 Extract textures + version.json from YOUR OWN install
    \\      --version <id>                Version id under versions/ (auto-detected if omitted)
    \\      --minecraft-dir <dir>         Override path to .minecraft (read-only)
    \\      --out-dir <dir>               Output cache outside any git repo
    \\                                    (default: %APPDATA%\zigcraft\prepared or ~/.local/share/zigcraft/prepared)
    \\  test-server [options]             Local TCP status-ping test server (alias: server)
    \\      --port <port>                 TCP port (default: 25565)
    \\      --bind <ip>                   Bind address (default: 127.0.0.1; use 0.0.0.0 for LAN)
    \\      --protocol <num>              Advertised protocol version (default: local manifest or 0)
    \\      --motd <text>                 Status description text
    \\
    \\Legal & clean-room notes:
    \\  - zigcraft never downloads or ships Minecraft jars, textures, or decompiled code.
    \\  - `prepare` reads your own installed files and writes ONLY to your local output folder.
    \\  - Never commit prepared assets to git. Run tools/check_public_tree.ps1 before pushing.
    \\
;

fn readPreparedProtocolVersion(io: Io, allocator: std.mem.Allocator, out_dir: []const u8) ?i32 {
    const p = Dir.path.join(allocator, &.{ out_dir, zigcraft.assets.manifest_filename }) catch return null;
    defer allocator.free(p);
    const raw = Dir.cwd().readFileAlloc(io, p, allocator, .limited(1024 * 1024)) catch return null;
    defer allocator.free(raw);

    var parsed = std.json.parseFromSlice(std.json.Value, allocator, raw, .{}) catch return null;
    defer parsed.deinit();
    if (parsed.value != .object) return null;
    const pv = parsed.value.object.get("protocol_version") orelse return null;
    return switch (pv) {
        .integer => |i| std.math.cast(i32, i),
        else => null,
    };
}

pub fn main(init: std.process.Init) !u8 {
    const io = init.io;
    const gpa = init.gpa;
    const arena = init.arena.allocator();

    var it = try std.process.Args.Iterator.initAllocator(init.minimal.args, arena);
    defer it.deinit();
    _ = it.next(); // skip executable path

    var args_list: std.ArrayList([]const u8) = .empty;
    while (it.next()) |a| {
        // Iterator buffer is reused between next() calls on Windows: copy into arena.
        try args_list.append(arena, try arena.dupe(u8, a));
    }
    const args = args_list.items;

    if (args.len == 0) {
        try printStdout(io, "{s}", .{help_text});
        return 0;
    }

    const cmd = args[0];
    const rest = args[1..];

    if (std.mem.eql(u8, cmd, "help") or std.mem.eql(u8, cmd, "--help") or std.mem.eql(u8, cmd, "-h")) {
        try printStdout(io, "{s}", .{help_text});
        return 0;
    }

    if (std.mem.eql(u8, cmd, "version") or std.mem.eql(u8, cmd, "--version") or std.mem.eql(u8, cmd, "-V")) {
        try printStdout(io, "{s} (MIT, clean-room Zig {s})\n", .{ zigcraft.version_string, builtin.zig_version_string });
        return 0;
    }

    if (std.mem.eql(u8, cmd, "status")) {
        const sargs = parseStatusArgs(rest) catch |err| {
            printStderr(io, "zigcraft status: argument error: {t}\nRun 'zigcraft help' for usage.\n", .{err});
            return 1;
        };
        var st = zigcraft.assets.inspectInstall(gpa, io, init.environ_map, builtin.os.tag, sargs.minecraft_dir) catch |err| {
            printStderr(io, "zigcraft status: failed to inspect install: {t}\n", .{err});
            return 1;
        };
        defer st.deinit(gpa);

        try printStdout(io, "zigcraft local installation status (read-only check)\n", .{});
        try printStdout(io, "  .minecraft directory       : {s}\n", .{st.minecraft_dir});
        try printStdout(io, "  .minecraft exists          : {s}\n", .{if (st.minecraft_dir_exists) "yes" else "no"});
        try printStdout(io, "  versions/ exists           : {s}\n", .{if (st.versions_dir_exists) "yes" else "no"});
        try printStdout(io, "  launcher_profiles.json     : {s}\n", .{if (st.launcher_profiles_exists) "present" else "not found"});
        try printStdout(io, "  detected version folders   : {d}\n", .{st.version_folder_count});
        if (st.resolved_version) |rv| {
            try printStdout(io, "  resolved version           : {s}\n", .{rv});
            try printStdout(io, "  <version>.json present     : {s}\n", .{if (st.version_json_exists) "yes" else "no"});
            try printStdout(io, "  client jar present         : {s} ({d} bytes)\n", .{ if (st.jar_exists) "yes" else "no", st.jar_size_bytes });
        } else {
            try printStdout(io, "  resolved version           : none detected (install & run Minecraft Java Edition, or pass --version)\n", .{});
        }
        try printStdout(io, "  default local cache folder : {s}\n", .{st.prepared_default_dir});
        try printStdout(io, "  cached manifest present    : {s}\n", .{if (st.existing_manifest_exists) "yes" else "no"});
        try printStdout(io, "\nNothing was modified. Run 'zigcraft prepare' to prepare local assets for your account.\n", .{});
        return 0;
    }

    if (std.mem.eql(u8, cmd, "protocol")) {
        var out_dir: ?[]const u8 = null;
        var i: usize = 0;
        while (true) {
            switch (nextFlag(rest, &i) catch |err| {
                printStderr(io, "zigcraft protocol: argument error: {t}\n", .{err});
                return 1;
            }) {
                .end => break,
                .flag => |f| {
                    if (std.mem.eql(u8, f.name, "out-dir")) {
                        out_dir = f.value;
                    } else {
                        printStderr(io, "zigcraft protocol: unknown flag --{s}\n", .{f.name});
                        return 1;
                    }
                },
            }
        }

        const effective_dir = if (out_dir) |d|
            try gpa.dupe(u8, d)
        else
            zigcraft.assets.defaultPreparedDir(gpa, init.environ_map, builtin.os.tag) catch try gpa.dupe(u8, ".");
        defer gpa.free(effective_dir);

        const local_proto = readPreparedProtocolVersion(io, arena, effective_dir);
        try printStdout(io,
            \\zigcraft wire protocol summary (clean-room)
            \\  Framing            : VarInt length prefix + uncompressed packet body (handshake/status)
            \\  VarInt             : little-endian base-128 over two's complement (max 5 bytes for i32)
            \\  VarLong            : little-endian base-128 over two's complement (max 10 bytes for i64)
            \\  Endianness         : big-endian for fixed-width integers (port u16 BE, ping payload i64 BE)
            \\  Next-state values  : 1 = status (server list ping), 2 = login
            \\  Packet IDs (status): 0x00 = request/response, 0x01 = ping/pong (both directions)
            \\
        , .{});
        if (local_proto) |pv| {
            try printStdout(io, "  Local manifest     : {s} (protocol_version = {d})\n", .{ effective_dir, pv });
        } else {
            try printStdout(io, "  Local manifest     : none found in {s} (run 'zigcraft prepare' to read protocol_version from your install)\n", .{effective_dir});
        }
        return 0;
    }

    if (std.mem.eql(u8, cmd, "prepare")) {
        const pargs = parsePrepareArgs(rest) catch |err| {
            printStderr(io, "zigcraft prepare: argument error: {t}\nRun 'zigcraft help' for usage.\n", .{err});
            return 1;
        };

        var report = zigcraft.assets.prepare(gpa, io, .{
            .minecraft_dir = pargs.minecraft_dir,
            .out_dir = pargs.out_dir,
            .version = pargs.version,
            .environ = init.environ_map,
            .os_tag = builtin.os.tag,
        }) catch |err| {
            switch (err) {
                error.VersionNotInstalled => printStderr(io, "zigcraft prepare: requested version is not installed in .minecraft/versions.\nRun 'zigcraft status' to see detected versions.\n", .{}),
                error.ClientJarNotFound => printStderr(io, "zigcraft prepare: client jar not found. Launch this Minecraft version once in the official launcher, then re-run.\n", .{}),
                error.VersionJsonNotFound => printStderr(io, "zigcraft prepare: <version>.json metadata not found for the selected version.\n", .{}),
                error.VersionJsonMissingInJar => printStderr(io, "zigcraft prepare: version.json is missing from inside the client jar (corrupt/incomplete jar?).\n", .{}),
                error.NoInstalledVersionFound => printStderr(io, "zigcraft prepare: no installed Minecraft Java Edition versions found.\nInstall and run Minecraft once, or pass --minecraft-dir / --version.\n", .{}),
                error.RefusingToWriteInsideMinecraftDir, error.OutputDirWouldContainMinecraftDir => printStderr(io, "zigcraft prepare: refusing to write inside .minecraft (official game files must never be modified). Choose an external --out-dir.\n", .{}),
                error.RefusingToWriteInsideGitRepo => printStderr(io, "zigcraft prepare: refusing to write inside a git working tree so proprietary assets can never be committed.\nChoose a local cache outside git (default: %APPDATA%\\zigcraft\\prepared or ~/.local/share/zigcraft/prepared).\n", .{}),
                else => printStderr(io, "zigcraft prepare: failed: {t}\n", .{err}),
            }
            return 1;
        };
        defer report.deinit(gpa);

        try printStdout(io, "Local asset preparation complete!\n", .{});
        try printStdout(io, "  Version            : {s} (id: {s})\n", .{ report.version, report.version_id });
        if (report.protocol_version) |pv| {
            try printStdout(io, "  Protocol version   : {d}\n", .{pv});
        } else {
            try printStdout(io, "  Protocol version   : unknown (not present in version.json)\n", .{});
        }
        if (report.data_version) |dv| {
            try printStdout(io, "  Data version       : {d}\n", .{dv});
        }
        try printStdout(io, "  Textures extracted : {d} PNG files\n", .{report.textures_extracted});
        try printStdout(io, "  Bytes written      : {d}\n", .{report.bytes_written});
        try printStdout(io, "  Output folder      : {s}\n", .{report.version_root});
        try printStdout(io, "  Manifest           : {s}\n", .{report.manifest_path});
        try printStdout(io, "\nReminder: these files came from your own game install. Keep them local — never commit or redistribute them.\n", .{});
        return 0;
    }

    if (std.mem.eql(u8, cmd, "test-server") or std.mem.eql(u8, cmd, "server")) {
        const targs = parseTestServerArgs(rest) catch |err| {
            printStderr(io, "zigcraft test-server: argument error: {t}\nRun 'zigcraft help' for usage.\n", .{err});
            return 1;
        };

        var protocol_version: i32 = targs.protocol_version orelse 0;
        if (targs.protocol_version == null) {
            const out_dir = if (targs.out_dir) |d|
                try arena.dupe(u8, d)
            else
                zigcraft.assets.defaultPreparedDir(arena, init.environ_map, builtin.os.tag) catch null;
            if (out_dir) |od| {
                if (readPreparedProtocolVersion(io, arena, od)) |pv| protocol_version = pv;
            }
        }

        var opts = zigcraft.server.ServerOptions{
            .bind_address = targs.bind,
            .port = targs.port,
            .protocol_version = protocol_version,
        };
        if (targs.motd) |m| opts.motd = m;

        zigcraft.server.runTestServer(io, arena, opts) catch |err| {
            printStderr(io, "zigcraft test-server: failed to run server on {s}:{d}: {t}\n", .{ opts.bind_address, opts.port, err });
            return 1;
        };
        return 0;
    }

    printStderr(io, "Unknown command: {s}\nRun 'zigcraft help' for available commands.\n", .{cmd});
    return 1;
}

test "CLI argument parsers handle space and equals syntax and validate values" {
    const testing = std.testing;

    const pa = try parsePrepareArgs(&.{ "--version", "1.21.4", "--minecraft-dir=C:/mc", "--out-dir", "D:/cache" });
    try testing.expectEqualStrings("1.21.4", pa.version.?);
    try testing.expectEqualStrings("C:/mc", pa.minecraft_dir.?);
    try testing.expectEqualStrings("D:/cache", pa.out_dir.?);

    try testing.expectError(error.UnknownFlag, parsePrepareArgs(&.{ "--bogus", "1" }));
    try testing.expectError(error.MissingFlagValue, parsePrepareArgs(&.{"--version"}));

    const ts = try parseTestServerArgs(&.{ "--port", "25577", "--bind", "0.0.0.0", "--protocol=769", "--motd", "Hi" });
    try testing.expectEqual(@as(u16, 25577), ts.port);
    try testing.expectEqualStrings("0.0.0.0", ts.bind);
    try testing.expectEqual(@as(?i32, 769), ts.protocol_version);
    try testing.expectEqualStrings("Hi", ts.motd.?);

    try testing.expectError(error.InvalidPort, parseTestServerArgs(&.{ "--port", "99999" }));
    try testing.expectError(error.InvalidPort, parseTestServerArgs(&.{ "--port", "abc" }));

    const st = try parseStatusArgs(&.{ "--minecraft-dir", "/home/user/.minecraft" });
    try testing.expectEqualStrings("/home/user/.minecraft", st.minecraft_dir.?);
}
