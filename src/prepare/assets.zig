//! Local-only Minecraft asset preparation.
//!
//! Reads a user's OWN installed `.minecraft` directory (never downloads jars or assets,
//! never modifies the official install, never contacts Mojang/Microsoft servers) and
//! extracts textures (`assets/minecraft/textures/**/*.png`) plus `version.json` from the
//! user's local client jar into a local zigcraft data directory OUTSIDE this repository.
//!
//! Safety guarantees:
//!   - Refuses to write into `.minecraft` itself.
//!   - Refuses to write into any directory inside a git working tree unless explicitly overridden.
//!   - Rejects unsafe ZIP entry paths (Zip Slip, absolute paths, drive letters, `..`).
//!   - Caps per-entry decompressed size and verifies CRC-32 of every extracted file.

const std = @import("std");
const builtin = @import("builtin");
const Allocator = std.mem.Allocator;
const Io = std.Io;
const Dir = std.Io.Dir;
const Value = std.json.Value;

const zip = @import("../core/zip.zig");

pub const default_max_jar_bytes: usize = 1024 * 1024 * 1024; // 1 GiB read cap
pub const texture_prefix = "assets/minecraft/textures/";
pub const manifest_filename = "zigcraft-local-manifest.json";

pub const PrepareOptions = struct {
    minecraft_dir: ?[]const u8 = null,
    out_dir: ?[]const u8 = null,
    version: ?[]const u8 = null,
    environ: *const std.process.Environ.Map,
    os_tag: std.Target.Os.Tag = builtin.os.tag,
    allow_in_repo_output: bool = false,
};

pub const PrepareReport = struct {
    version: []u8,
    minecraft_dir: []u8,
    out_dir: []u8,
    version_root: []u8,
    manifest_path: []u8,
    jar_path: []u8,
    protocol_version: ?i64,
    data_version: ?i64,
    version_id: []u8,
    textures_extracted: usize,
    bytes_written: u64,

    pub fn deinit(self: *PrepareReport, allocator: Allocator) void {
        allocator.free(self.version);
        allocator.free(self.minecraft_dir);
        allocator.free(self.out_dir);
        allocator.free(self.version_root);
        allocator.free(self.manifest_path);
        allocator.free(self.jar_path);
        allocator.free(self.version_id);
        self.* = undefined;
    }
};

pub const InstallStatus = struct {
    minecraft_dir: []u8,
    prepared_default_dir: []u8,
    minecraft_dir_exists: bool,
    versions_dir_exists: bool,
    launcher_profiles_exists: bool,
    version_folder_count: usize,
    resolved_version: ?[]u8,
    version_json_exists: bool,
    jar_exists: bool,
    jar_size_bytes: u64,
    existing_manifest_exists: bool,

    pub fn deinit(self: *InstallStatus, allocator: Allocator) void {
        allocator.free(self.minecraft_dir);
        allocator.free(self.prepared_default_dir);
        if (self.resolved_version) |v| allocator.free(v);
        self.* = undefined;
    }
};

fn envOrNull(environ: *const std.process.Environ.Map, key: []const u8) ?[]const u8 {
    return environ.get(key);
}

/// Returns the platform default `.minecraft` path (read-only target).
pub fn defaultMinecraftDir(
    allocator: Allocator,
    environ: *const std.process.Environ.Map,
    os_tag: std.Target.Os.Tag,
) ![]u8 {
    switch (os_tag) {
        .windows => {
            if (envOrNull(environ, "APPDATA")) |appdata| {
                return Dir.path.join(allocator, &.{ appdata, ".minecraft" });
            }
            if (envOrNull(environ, "USERPROFILE")) |profile| {
                return Dir.path.join(allocator, &.{ profile, "AppData", "Roaming", ".minecraft" });
            }
            return error.EnvironmentNotSet;
        },
        .macos, .ios, .tvos, .visionos => {
            const home = envOrNull(environ, "HOME") orelse return error.EnvironmentNotSet;
            return Dir.path.join(allocator, &.{ home, "Library", "Application Support", "minecraft" });
        },
        else => {
            const home = envOrNull(environ, "HOME") orelse return error.EnvironmentNotSet;
            return Dir.path.join(allocator, &.{ home, ".minecraft" });
        },
    }
}

/// Returns the platform default local prepared-cache directory (outside any repository).
pub fn defaultPreparedDir(
    allocator: Allocator,
    environ: *const std.process.Environ.Map,
    os_tag: std.Target.Os.Tag,
) ![]u8 {
    switch (os_tag) {
        .windows => {
            const appdata = envOrNull(environ, "APPDATA") orelse return error.EnvironmentNotSet;
            return Dir.path.join(allocator, &.{ appdata, "zigcraft", "prepared" });
        },
        .macos, .ios, .tvos, .visionos => {
            const home = envOrNull(environ, "HOME") orelse return error.EnvironmentNotSet;
            return Dir.path.join(allocator, &.{ home, "Library", "Application Support", "zigcraft", "prepared" });
        },
        else => {
            if (envOrNull(environ, "XDG_DATA_HOME")) |xdg| {
                if (xdg.len > 0) return Dir.path.join(allocator, &.{ xdg, "zigcraft", "prepared" });
            }
            const home = envOrNull(environ, "HOME") orelse return error.EnvironmentNotSet;
            return Dir.path.join(allocator, &.{ home, ".local", "share", "zigcraft", "prepared" });
        },
    }
}

/// Validates a version id or jar name fragment (no path traversal or separators).
pub fn isSafeVersionId(s: []const u8) bool {
    if (s.len == 0 or s.len > 128) return false;
    if (std.mem.eql(u8, s, ".") or std.mem.eql(u8, s, "..")) return false;
    for (s) |c| {
        if (c < 0x20 or c == 0x7F) return false;
        if (c == '/' or c == '\\' or c == ':' or c == ' ') return false;
    }
    return true;
}

fn fileExists(io: Io, path: []const u8) bool {
    Dir.cwd().access(io, path, .{}) catch return false;
    return true;
}

fn isDirPath(io: Io, path: []const u8) bool {
    const st = Dir.cwd().statFile(io, path, .{}) catch return false;
    return st.kind == .directory;
}

fn pathSegmentEql(a: []const u8, b: []const u8) bool {
    if (builtin.os.tag == .windows) return std.ascii.eqlIgnoreCase(a, b);
    return std.mem.eql(u8, a, b);
}

/// True if `child` is `parent` itself or nested underneath `parent` on path boundaries.
pub fn isPathInsideOrEqual(child: []const u8, parent: []const u8) bool {
    var p = parent;
    while (p.len > 1 and (p[p.len - 1] == '/' or p[p.len - 1] == '\\')) {
        if (p.len == 3 and p[1] == ':') break; // keep Windows drive root "C:\" intact
        p = p[0 .. p.len - 1];
    }
    if (p.len == 0 or child.len < p.len) return false;
    if (!pathSegmentEql(child[0..p.len], p)) return false;
    if (child.len == p.len) return true;
    if (p[p.len - 1] == '/' or p[p.len - 1] == '\\') return true;
    const next = child[p.len];
    return next == '/' or next == '\\';
}

fn absolutePathAlloc(io: Io, allocator: Allocator, p: []const u8) ![]u8 {
    var cwd_buf: [8192]u8 = undefined;
    const cwd_len = try Dir.cwd().realPath(io, &cwd_buf);
    return Dir.path.resolveAlloc(allocator, &.{ cwd_buf[0..cwd_len], p });
}

/// Walks upward from `start_path` to detect any ancestor `.git` directory/file.
fn insideGitWorkTree(io: Io, allocator: Allocator, start_path: []const u8) !bool {
    var cur = try allocator.dupe(u8, start_path);
    defer allocator.free(cur);

    var iterations: usize = 0;
    while (iterations < 256) : (iterations += 1) {
        const git_marker = try Dir.path.join(allocator, &.{ cur, ".git" });
        defer allocator.free(git_marker);
        if (fileExists(io, git_marker)) return true;

        const parent = Dir.path.dirname(cur) orelse return false;
        if (std.mem.eql(u8, parent, cur)) return false;

        const next_cur = try allocator.dupe(u8, parent);
        allocator.free(cur);
        cur = next_cur;
    }
    return false;
}

fn readSmallJsonAlloc(io: Io, allocator: Allocator, path: []const u8, max_bytes: usize) ![]u8 {
    return Dir.cwd().readFileAlloc(io, path, allocator, .limited(max_bytes));
}

fn jsonIntegerField(v: Value, key: []const u8) ?i64 {
    if (v != .object) return null;
    const field = v.object.get(key) orelse return null;
    return switch (field) {
        .integer => |i| i,
        .number_string => |s| std.fmt.parseInt(i64, s, 10) catch null,
        else => null,
    };
}

fn jsonStringField(v: Value, key: []const u8) ?[]const u8 {
    if (v != .object) return null;
    const field = v.object.get(key) orelse return null;
    return switch (field) {
        .string => |s| s,
        else => null,
    };
}

fn versionMetadataExists(io: Io, allocator: Allocator, mc_dir: []const u8, version_id: []const u8) !bool {
    if (!isSafeVersionId(version_id)) return false;
    const ver_dir = try Dir.path.join(allocator, &.{ mc_dir, "versions", version_id });
    defer allocator.free(ver_dir);

    // Check <version>.json presence first.
    const json_name = try std.fmt.allocPrint(allocator, "{s}.json", .{version_id});
    defer allocator.free(json_name);
    const json_path = try Dir.path.join(allocator, &.{ ver_dir, json_name });
    defer allocator.free(json_path);
    return fileExists(io, json_path);
}

fn versionMtime(io: Io, allocator: Allocator, mc_dir: []const u8, version_id: []const u8) i96 {
    const json_name = std.fmt.allocPrint(allocator, "{s}.json", .{version_id}) catch return 0;
    defer allocator.free(json_name);
    const json_path = Dir.path.join(allocator, &.{ mc_dir, "versions", version_id, json_name }) catch return 0;
    defer allocator.free(json_path);
    const st = Dir.cwd().statFile(io, json_path, .{}) catch return 0;
    return st.mtime.nanoseconds;
}

/// Picks a version to use when `--version` was not supplied:
///   1. Profiles in `launcher_profiles.json` (preferring most recent `lastUsed`) that exist on disk.
///   2. Most recently modified version folder in `versions/` containing `<id>.json`.
/// Caller owns returned string.
pub fn resolveVersion(
    allocator: Allocator,
    io: Io,
    mc_dir: []const u8,
    requested: ?[]const u8,
) ![]u8 {
    if (requested) |req| {
        if (!isSafeVersionId(req)) return error.InvalidVersionId;
        return allocator.dupe(u8, req);
    }

    // 1. launcher_profiles.json
    const profiles_path = try Dir.path.join(allocator, &.{ mc_dir, "launcher_profiles.json" });
    defer allocator.free(profiles_path);
    if (fileExists(io, profiles_path)) {
        if (readSmallJsonAlloc(io, allocator, profiles_path, 16 * 1024 * 1024)) |raw| {
            defer allocator.free(raw);
            var parsed = std.json.parseFromSlice(Value, allocator, raw, .{ .allocate = .alloc_always }) catch null;
            if (parsed) |*p| {
                defer p.deinit();
                if (jsonFieldObject(p.value, "profiles")) |profiles| {
                    var best_id: ?[]const u8 = null;
                    var best_last_used: i64 = std.math.minInt(i64);
                    for (profiles.values()) |pv| {
                        const last_id = jsonStringField(pv, "lastVersionId") orelse continue;
                        if (!try versionMetadataExists(io, allocator, mc_dir, last_id)) continue;
                        const lu = jsonIntegerField(pv, "lastUsed") orelse 0;
                        if (best_id == null or lu >= best_last_used) {
                            best_id = last_id;
                            best_last_used = lu;
                        }
                    }
                    if (best_id) |bid| return allocator.dupe(u8, bid);
                }
            }
        } else |_| {}
    }

    // 2. Scan versions/ directory for newest <id>.json by modification time.
    const versions_path = try Dir.path.join(allocator, &.{ mc_dir, "versions" });
    defer allocator.free(versions_path);
    var vdir = Dir.cwd().openDir(io, versions_path, .{ .iterate = true }) catch return error.NoInstalledVersionFound;
    defer vdir.close(io);

    var best_name: ?[]u8 = null;
    defer if (best_name) |bn| allocator.free(bn);
    var best_mtime: i96 = std.math.minInt(i96);

    var it = vdir.iterate();
    while (try it.next(io)) |entry| {
        if (entry.kind != .directory) continue;
        if (!isSafeVersionId(entry.name)) continue;
        if (!try versionMetadataExists(io, allocator, mc_dir, entry.name)) continue;
        const mt = versionMtime(io, allocator, mc_dir, entry.name);
        if (best_name == null or mt > best_mtime) {
            const dup = try allocator.dupe(u8, entry.name);
            if (best_name) |bn| allocator.free(bn);
            best_name = dup;
            best_mtime = mt;
        }
    }

    if (best_name) |bn| {
        const result = bn;
        best_name = null; // ownership transferred
        return result;
    }
    return error.NoInstalledVersionFound;
}

const JsonObjectMap = @TypeOf(@as(Value, undefined).object);

fn jsonFieldObject(v: Value, key: []const u8) ?JsonObjectMap {
    if (v != .object) return null;
    const f = v.object.get(key) orelse return null;
    if (f != .object) return null;
    return f.object;
}

/// Read-only inspection of the local Minecraft install and default prepared cache.
pub fn inspectInstall(
    allocator: Allocator,
    io: Io,
    environ: *const std.process.Environ.Map,
    os_tag: std.Target.Os.Tag,
    custom_mc_dir: ?[]const u8,
) !InstallStatus {
    const mc_dir = if (custom_mc_dir) |d|
        try allocator.dupe(u8, d)
    else
        try defaultMinecraftDir(allocator, environ, os_tag);
    errdefer allocator.free(mc_dir);

    const prepared_dir = try defaultPreparedDir(allocator, environ, os_tag);
    errdefer allocator.free(prepared_dir);

    const versions_path = try Dir.path.join(allocator, &.{ mc_dir, "versions" });
    defer allocator.free(versions_path);
    const profiles_path = try Dir.path.join(allocator, &.{ mc_dir, "launcher_profiles.json" });
    defer allocator.free(profiles_path);

    var folder_count: usize = 0;
    if (Dir.cwd().openDir(io, versions_path, .{ .iterate = true })) |vdir_const| {
        var vdir = vdir_const;
        defer vdir.close(io);
        var it = vdir.iterate();
        while (try it.next(io)) |entry| {
            if (entry.kind != .directory) continue;
            if (!isSafeVersionId(entry.name)) continue;
            if (try versionMetadataExists(io, allocator, mc_dir, entry.name)) folder_count += 1;
        }
    } else |_| {}

    const mc_exists = isDirPath(io, mc_dir);
    const resolved: ?[]u8 = if (mc_exists)
        (resolveVersion(allocator, io, mc_dir, null) catch null)
    else
        null;
    errdefer if (resolved) |r| allocator.free(r);

    var json_exists = false;
    var jar_exists = false;
    var jar_size: u64 = 0;
    if (resolved) |rv| {
        if (Dir.path.join(allocator, &.{ mc_dir, "versions", rv })) |vdir_path| {
            defer allocator.free(vdir_path);
            const json_name = std.fmt.allocPrint(allocator, "{s}.json", .{rv}) catch null;
            if (json_name) |jn| {
                defer allocator.free(jn);
                const jp = Dir.path.join(allocator, &.{ vdir_path, jn }) catch null;
                if (jp) |jpath| {
                    defer allocator.free(jpath);
                    json_exists = fileExists(io, jpath);
                }
            }
            const jar_name = std.fmt.allocPrint(allocator, "{s}.jar", .{rv}) catch null;
            if (jar_name) |jrn| {
                defer allocator.free(jrn);
                const jar_p = Dir.path.join(allocator, &.{ vdir_path, jrn }) catch null;
                if (jar_p) |jpath| {
                    defer allocator.free(jpath);
                    if (Dir.cwd().statFile(io, jpath, .{})) |st| {
                        jar_exists = st.kind == .file;
                        jar_size = st.size;
                    } else |_| {}
                }
            }
        } else |_| {}
    }

    const manifest_path = try Dir.path.join(allocator, &.{ prepared_dir, manifest_filename });
    defer allocator.free(manifest_path);

    return .{
        .minecraft_dir = mc_dir,
        .prepared_default_dir = prepared_dir,
        .minecraft_dir_exists = mc_exists,
        .versions_dir_exists = isDirPath(io, versions_path),
        .launcher_profiles_exists = fileExists(io, profiles_path),
        .version_folder_count = folder_count,
        .resolved_version = resolved,
        .version_json_exists = json_exists,
        .jar_exists = jar_exists,
        .jar_size_bytes = jar_size,
        .existing_manifest_exists = fileExists(io, manifest_path),
    };
}

const Manifest = struct {
    format_version: u32,
    tool: []const u8,
    version: []const u8,
    version_id: []const u8,
    protocol_version: ?i64,
    data_version: ?i64,
    textures_extracted: usize,
    bytes_written: u64,
    source_jar_name: []const u8,
    source: []const u8,
};

/// Extracts textures and version.json from the user's own local installation into local cache.
/// Never modifies `minecraft_dir`.
pub fn prepare(allocator: Allocator, io: Io, options: PrepareOptions) !PrepareReport {
    const mc_raw = if (options.minecraft_dir) |d|
        try allocator.dupe(u8, d)
    else
        try defaultMinecraftDir(allocator, options.environ, options.os_tag);
    defer allocator.free(mc_raw);

    const out_raw = if (options.out_dir) |d|
        try allocator.dupe(u8, d)
    else
        try defaultPreparedDir(allocator, options.environ, options.os_tag);
    defer allocator.free(out_raw);

    // Canonicalize to absolute, lexically normalized paths so relative `--out-dir` values and
    // trailing slashes cannot bypass containment or git-worktree checks.
    const mc_dir = try absolutePathAlloc(io, allocator, mc_raw);
    defer allocator.free(mc_dir);
    const out_dir = try absolutePathAlloc(io, allocator, out_raw);
    defer allocator.free(out_dir);

    if (isPathInsideOrEqual(out_dir, mc_dir)) return error.RefusingToWriteInsideMinecraftDir;
    if (isPathInsideOrEqual(mc_dir, out_dir)) return error.OutputDirWouldContainMinecraftDir;

    if (!options.allow_in_repo_output) {
        if (try insideGitWorkTree(io, allocator, out_dir)) return error.RefusingToWriteInsideGitRepo;
    }

    const version = try resolveVersion(allocator, io, mc_dir, options.version);
    defer allocator.free(version);

    const version_dir = try Dir.path.join(allocator, &.{ mc_dir, "versions", version });
    defer allocator.free(version_dir);
    if (!isDirPath(io, version_dir)) return error.VersionNotInstalled;

    // Verify <version>.json exists and read optional "jar" override for the jar filename.
    const version_json_filename = try std.fmt.allocPrint(allocator, "{s}.json", .{version});
    defer allocator.free(version_json_filename);
    const version_json_path = try Dir.path.join(allocator, &.{ version_dir, version_json_filename });
    defer allocator.free(version_json_path);
    if (!fileExists(io, version_json_path)) return error.VersionJsonNotFound;

    const jar_name = blk: {
        const raw_meta = readSmallJsonAlloc(io, allocator, version_json_path, 32 * 1024 * 1024) catch
            return error.VersionJsonUnreadable;
        defer allocator.free(raw_meta);
        if (std.json.parseFromSlice(Value, allocator, raw_meta, .{})) |parsed_val| {
            var pv = parsed_val;
            defer pv.deinit();
            if (jsonStringField(pv.value, "jar")) |custom_jar| {
                if (isSafeVersionId(custom_jar)) {
                    break :blk try std.fmt.allocPrint(allocator, "{s}.jar", .{custom_jar});
                }
            }
            break :blk try std.fmt.allocPrint(allocator, "{s}.jar", .{version});
        } else |_| {
            return error.VersionJsonInvalid;
        }
    };
    defer allocator.free(jar_name);

    const jar_path = try Dir.path.join(allocator, &.{ version_dir, jar_name });
    defer allocator.free(jar_path);

    const jar_bytes = Dir.cwd().readFileAlloc(io, jar_path, allocator, .limited(default_max_jar_bytes)) catch |err| switch (err) {
        error.FileNotFound => return error.ClientJarNotFound,
        else => |e| return e,
    };
    defer allocator.free(jar_bytes);

    // Extract version.json (inside jar root) for protocol_version / data_version.
    const jar_version_json = zip.extractByName(allocator, jar_bytes, "version.json") catch |err| switch (err) {
        error.EntryNotFound => return error.VersionJsonMissingInJar,
        else => |e| return e,
    };
    defer allocator.free(jar_version_json);

    var parsed_vj = std.json.parseFromSlice(Value, allocator, jar_version_json, .{}) catch
        return error.VersionJsonInvalid;
    defer parsed_vj.deinit();

    const protocol_version = jsonIntegerField(parsed_vj.value, "protocol_version");
    const data_version = jsonIntegerField(parsed_vj.value, "data_version");
    const id_str = jsonStringField(parsed_vj.value, "id") orelse version;
    const version_id = try allocator.dupe(u8, id_str);
    errdefer allocator.free(version_id);

    const out_version_root = try Dir.path.join(allocator, &.{ out_dir, version });
    defer allocator.free(out_version_root);
    try Dir.cwd().createDirPath(io, out_version_root);

    // Write version.json from jar verbatim.
    const out_version_json_path = try Dir.path.join(allocator, &.{ out_version_root, "version.json" });
    defer allocator.free(out_version_json_path);
    try Dir.cwd().writeFile(io, .{ .sub_path = out_version_json_path, .data = jar_version_json });
    var bytes_written: u64 = jar_version_json.len;

    // Extract texture PNGs into <out_dir>/<version>/assets/minecraft/textures/...
    const entries = try zip.listEntries(allocator, jar_bytes);
    defer allocator.free(entries);

    var texture_count: usize = 0;
    for (entries) |entry| {
        if (entry.name.len == 0 or entry.name[entry.name.len - 1] == '/') continue; // directory entry
        if (!std.mem.startsWith(u8, entry.name, texture_prefix)) continue;
        if (!std.mem.endsWith(u8, entry.name, ".png")) continue;
        if (!zip.isSafeRelativePath(entry.name)) continue; // skip malicious paths safely

        const data = try zip.extractEntryAlloc(allocator, jar_bytes, entry);
        defer allocator.free(data);

        const dest_path = try Dir.path.join(allocator, &.{ out_version_root, entry.name });
        defer allocator.free(dest_path);
        if (Dir.path.dirname(dest_path)) |parent| {
            try Dir.cwd().createDirPath(io, parent);
        }
        try Dir.cwd().writeFile(io, .{ .sub_path = dest_path, .data = data });

        texture_count += 1;
        bytes_written += data.len;
    }

    const manifest_path = try Dir.path.join(allocator, &.{ out_dir, manifest_filename });
    errdefer allocator.free(manifest_path);

    const manifest = Manifest{
        .format_version = 1,
        .tool = "zigcraft prepare (local-only asset preparation)",
        .version = version,
        .version_id = version_id,
        .protocol_version = protocol_version,
        .data_version = data_version,
        .textures_extracted = texture_count,
        .bytes_written = bytes_written,
        .source_jar_name = jar_name,
        .source = "user's own local Minecraft installation (never redistributed)",
    };

    var mw: std.Io.Writer.Allocating = .init(allocator);
    defer mw.deinit();
    try std.json.Stringify.value(manifest, .{ .whitespace = .indent_2 }, &mw.writer);
    try mw.writer.writeByte('\n');
    try Dir.cwd().writeFile(io, .{ .sub_path = manifest_path, .data = mw.written() });

    return .{
        .version = try allocator.dupe(u8, version),
        .minecraft_dir = try allocator.dupe(u8, mc_dir),
        .out_dir = try allocator.dupe(u8, out_dir),
        .version_root = try allocator.dupe(u8, out_version_root),
        .manifest_path = manifest_path,
        .jar_path = try allocator.dupe(u8, jar_path),
        .protocol_version = protocol_version,
        .data_version = data_version,
        .version_id = version_id,
        .textures_extracted = texture_count,
        .bytes_written = bytes_written,
    };
}

test "path containment check works on separators" {
    try std.testing.expect(isPathInsideOrEqual("/tmp/mc", "/tmp/mc"));
    try std.testing.expect(isPathInsideOrEqual("/tmp/mc/versions", "/tmp/mc"));
    try std.testing.expect(isPathInsideOrEqual("C:\\mc\\versions", "C:\\mc\\"));
    try std.testing.expect(!isPathInsideOrEqual("/tmp/mc2", "/tmp/mc"));
    try std.testing.expect(!isPathInsideOrEqual("/other", "/tmp/mc"));
}

test "safe version id rejects traversal" {
    try std.testing.expect(isSafeVersionId("1.21.4"));
    try std.testing.expect(isSafeVersionId("fabric-loader-0.16.0-1.21.1"));
    try std.testing.expect(!isSafeVersionId("../evil"));
    try std.testing.expect(!isSafeVersionId("a/b"));
    try std.testing.expect(!isSafeVersionId(""));
}

fn writeRel(io: Io, dir: Dir, rel_path: []const u8, data: []const u8) !void {
    if (Dir.path.dirname(rel_path)) |parent| {
        try dir.createDirPath(io, parent);
    }
    try dir.writeFile(io, .{ .sub_path = rel_path, .data = data });
}

const FakeInstall = struct {
    jar_bytes: []u8,
    version_json_bytes: []u8,
    custom_jar_version_json: []u8,
    version_id: []const u8,

    fn build(allocator: Allocator, version_id: []const u8, custom_jar_name: ?[]const u8) !FakeInstall {
        const version_json = try std.fmt.allocPrint(allocator, "{{\"id\":\"{s}\",\"protocol_version\":768,\"data_version\":4189}}", .{version_id});
        errdefer allocator.free(version_json);

        const fake_stone = [_]u8{ 0x89, 'P', 'N', 'G', 0x0D, 0x0A, 0x1A, 0x0A, 1, 2, 3, 4 };
        const fake_apple = [_]u8{ 0x89, 'P', 'N', 'G', 0x0D, 0x0A, 0x1A, 0x0A, 9, 8, 7 };

        const jar_specs = [_]zip.WriteEntry{
            .{ .name = "version.json", .data = version_json, .method = zip.method_deflate },
            .{ .name = "assets/minecraft/textures/block/stone.png", .data = &fake_stone, .method = zip.method_deflate },
            .{ .name = "assets/minecraft/textures/item/apple.png", .data = &fake_apple, .method = zip.method_store },
            .{ .name = "assets/minecraft/textures/block/stone.png.mcmeta", .data = "{}", .method = zip.method_store },
            .{ .name = "assets/minecraft/textures/block/readme.txt", .data = "not a png", .method = zip.method_store },
            .{ .name = "assets/minecraft/sounds/note/banjo.ogg", .data = "fake-sound", .method = zip.method_deflate },
            .{ .name = "assets/minecraft/lang/en_us.json", .data = "{}", .method = zip.method_store },
        };
        const jar_bytes = try zip.writeArchiveAlloc(allocator, &jar_specs);
        errdefer allocator.free(jar_bytes);

        const custom_vjson = if (custom_jar_name) |cj|
            try std.fmt.allocPrint(allocator, "{{\"id\":\"{s}\",\"jar\":\"{s}\"}}", .{ version_id, cj })
        else
            try std.fmt.allocPrint(allocator, "{{\"id\":\"{s}\"}}", .{version_id});

        return .{
            .jar_bytes = jar_bytes,
            .version_json_bytes = version_json,
            .custom_jar_version_json = custom_vjson,
            .version_id = version_id,
        };
    }

    fn deinit(self: *FakeInstall, allocator: Allocator) void {
        allocator.free(self.jar_bytes);
        allocator.free(self.version_json_bytes);
        allocator.free(self.custom_jar_version_json);
        self.* = undefined;
    }
};

test "inspectInstall and prepare extract textures + version.json from synthetic install read-only" {
    const allocator = std.testing.allocator;
    const io = std.testing.io;

    var tmp = std.testing.tmpDir(.{ .iterate = true });
    defer tmp.cleanup();

    var base_buf: [8192]u8 = undefined;
    const base_len = try tmp.dir.realPath(io, &base_buf);
    const base = base_buf[0..base_len];

    const mc_rel = "mc";
    const out_rel = "prepared-cache";

    var fake = try FakeInstall.build(allocator, "1.21.4", null);
    defer fake.deinit(allocator);

    // Synthetic .minecraft layout.
    try writeRel(io, tmp.dir, mc_rel ++ "/versions/1.21.4/1.21.4.json", fake.custom_jar_version_json);
    try writeRel(io, tmp.dir, mc_rel ++ "/versions/1.21.4/1.21.4.jar", fake.jar_bytes);
    try writeRel(io, tmp.dir, mc_rel ++ "/launcher_profiles.json",
        \\{"profiles":{"prof1":{"lastVersionId":"1.21.4","lastUsed":1700000000000}}}
    );
    // Another older version folder that should not win over launcher_profiles.json.
    try writeRel(io, tmp.dir, mc_rel ++ "/versions/1.20.1/1.20.1.json", "{\"id\":\"1.20.1\"}");

    var environ = std.process.Environ.Map.init(allocator);
    defer environ.deinit();
    try environ.put("APPDATA", base);
    try environ.put("HOME", base);

    const mc_abs = try Dir.path.join(allocator, &.{ base, mc_rel });
    defer allocator.free(mc_abs);
    const out_abs = try Dir.path.join(allocator, &.{ base, out_rel });
    defer allocator.free(out_abs);

    // 1. Read-only inspection finds version and jar.
    var st = try inspectInstall(allocator, io, &environ, builtin.os.tag, mc_abs);
    defer st.deinit(allocator);
    try std.testing.expect(st.minecraft_dir_exists);
    try std.testing.expect(st.versions_dir_exists);
    try std.testing.expect(st.launcher_profiles_exists);
    try std.testing.expectEqual(@as(usize, 2), st.version_folder_count);
    try std.testing.expectEqualStrings("1.21.4", st.resolved_version.?);
    try std.testing.expect(st.version_json_exists);
    try std.testing.expect(st.jar_exists);
    try std.testing.expectEqual(@as(u64, fake.jar_bytes.len), st.jar_size_bytes);
    try std.testing.expect(!st.existing_manifest_exists);

    // 2. Default output path helpers produce expected platform layout.
    const def_mc = try defaultMinecraftDir(allocator, &environ, .windows);
    defer allocator.free(def_mc);
    const expected_def_mc = try Dir.path.join(allocator, &.{ base, ".minecraft" });
    defer allocator.free(expected_def_mc);
    try std.testing.expectEqualStrings(expected_def_mc, def_mc);

    const def_prep = try defaultPreparedDir(allocator, &environ, .windows);
    defer allocator.free(def_prep);
    const expected_def_prep = try Dir.path.join(allocator, &.{ base, "zigcraft", "prepared" });
    defer allocator.free(expected_def_prep);
    try std.testing.expectEqualStrings(expected_def_prep, def_prep);

    const def_prep_linux = try defaultPreparedDir(allocator, &environ, .linux);
    defer allocator.free(def_prep_linux);
    const expected_linux = try Dir.path.join(allocator, &.{ base, ".local", "share", "zigcraft", "prepared" });
    defer allocator.free(expected_linux);
    try std.testing.expectEqualStrings(expected_linux, def_prep_linux);

    // 3. Refuse writing inside .minecraft and inside a .git working tree (when not overridden).
    const inside_mc_out = try Dir.path.join(allocator, &.{ mc_abs, "prepared" });
    defer allocator.free(inside_mc_out);
    try std.testing.expectError(error.RefusingToWriteInsideMinecraftDir, prepare(allocator, io, .{
        .minecraft_dir = mc_abs,
        .out_dir = inside_mc_out,
        .environ = &environ,
    }));

    try tmp.dir.createDirPath(io, "fake-repo/.git");
    const fake_repo_out = try Dir.path.join(allocator, &.{ base, "fake-repo", "cache" });
    defer allocator.free(fake_repo_out);
    try std.testing.expectError(error.RefusingToWriteInsideGitRepo, prepare(allocator, io, .{
        .minecraft_dir = mc_abs,
        .out_dir = fake_repo_out,
        .environ = &environ,
    }));

    // 4. Happy path prepare (explicitly overriding git-worktree refusal only if outer checkout
    // happens to wrap the temp dir; out_abs itself has no .git ancestor except outer repo).
    var report = try prepare(allocator, io, .{
        .minecraft_dir = mc_abs,
        .out_dir = out_abs,
        .environ = &environ,
        .allow_in_repo_output = true,
    });
    defer report.deinit(allocator);

    try std.testing.expectEqualStrings("1.21.4", report.version);
    try std.testing.expectEqual(@as(?i64, 768), report.protocol_version);
    try std.testing.expectEqual(@as(?i64, 4189), report.data_version);
    try std.testing.expectEqual(@as(usize, 2), report.textures_extracted);

    // Extracted files match jar contents byte-for-byte.
    const stone_path = try Dir.path.join(allocator, &.{ out_abs, "1.21.4", "assets", "minecraft", "textures", "block", "stone.png" });
    defer allocator.free(stone_path);
    const stone_data = try Dir.cwd().readFileAlloc(io, stone_path, allocator, .limited(1024));
    defer allocator.free(stone_data);
    try std.testing.expectEqualSlices(u8, &.{ 0x89, 'P', 'N', 'G', 0x0D, 0x0A, 0x1A, 0x0A, 1, 2, 3, 4 }, stone_data);

    const apple_path = try Dir.path.join(allocator, &.{ out_abs, "1.21.4", "assets", "minecraft", "textures", "item", "apple.png" });
    defer allocator.free(apple_path);
    const apple_data = try Dir.cwd().readFileAlloc(io, apple_path, allocator, .limited(1024));
    defer allocator.free(apple_data);
    try std.testing.expectEqualSlices(u8, &.{ 0x89, 'P', 'N', 'G', 0x0D, 0x0A, 0x1A, 0x0A, 9, 8, 7 }, apple_data);

    const out_vj_path = try Dir.path.join(allocator, &.{ out_abs, "1.21.4", "version.json" });
    defer allocator.free(out_vj_path);
    const out_vj = try Dir.cwd().readFileAlloc(io, out_vj_path, allocator, .limited(4096));
    defer allocator.free(out_vj);
    try std.testing.expectEqualStrings(fake.version_json_bytes, out_vj);

    // Non-target assets must NOT be extracted.
    const skipped_txt = try Dir.path.join(allocator, &.{ out_abs, "1.21.4", "assets", "minecraft", "textures", "block", "readme.txt" });
    defer allocator.free(skipped_txt);
    try std.testing.expect(!fileExists(io, skipped_txt));
    const skipped_ogg = try Dir.path.join(allocator, &.{ out_abs, "1.21.4", "assets", "minecraft", "sounds", "note", "banjo.ogg" });
    defer allocator.free(skipped_ogg);
    try std.testing.expect(!fileExists(io, skipped_ogg));

    // Manifest written and contains expected protocol version.
    try std.testing.expect(fileExists(io, report.manifest_path));
    const manifest_raw = try Dir.cwd().readFileAlloc(io, report.manifest_path, allocator, .limited(64 * 1024));
    defer allocator.free(manifest_raw);
    var mp = try std.json.parseFromSlice(Value, allocator, manifest_raw, .{});
    defer mp.deinit();
    try std.testing.expectEqual(@as(i64, 768), jsonIntegerField(mp.value, "protocol_version").?);
    try std.testing.expectEqual(@as(i64, 2), jsonIntegerField(mp.value, "textures_extracted").?);

    // Source .minecraft files are untouched (byte-identical).
    const orig_jar = try tmp.dir.readFileAlloc(io, mc_rel ++ "/versions/1.21.4/1.21.4.jar", allocator, .limited(4 * 1024 * 1024));
    defer allocator.free(orig_jar);
    try std.testing.expectEqualSlices(u8, fake.jar_bytes, orig_jar);
    const orig_vj = try tmp.dir.readFileAlloc(io, mc_rel ++ "/versions/1.21.4/1.21.4.json", allocator, .limited(4096));
    defer allocator.free(orig_vj);
    try std.testing.expectEqualStrings(fake.custom_jar_version_json, orig_vj);

    // 5. Custom jar name from <version>.json "jar" field is honored, and error cases return clean errors.
    try tmp.dir.createDirPath(io, "mc/versions/custom/inner");
    try writeRel(io, tmp.dir, "mc/versions/custom/custom.json", "{\"id\":\"custom\",\"jar\":\"inner-client\"}");
    // Jar in wrong place first -> ClientJarNotFound (custom-client expected as inner-client.jar).
    try std.testing.expectError(error.ClientJarNotFound, prepare(allocator, io, .{
        .minecraft_dir = mc_abs,
        .out_dir = out_abs,
        .version = "custom",
        .environ = &environ,
        .allow_in_repo_output = true,
    }));
    // Now place jar at inner-client.jar -> succeeds.
    try writeRel(io, tmp.dir, "mc/versions/custom/inner-client.jar", fake.jar_bytes);
    var rep2 = try prepare(allocator, io, .{
        .minecraft_dir = mc_abs,
        .out_dir = out_abs,
        .version = "custom",
        .environ = &environ,
        .allow_in_repo_output = true,
    });
    defer rep2.deinit(allocator);
    try std.testing.expectEqual(@as(usize, 2), rep2.textures_extracted);

    // Traversal version id rejected.
    try std.testing.expectError(error.InvalidVersionId, prepare(allocator, io, .{
        .minecraft_dir = mc_abs,
        .out_dir = out_abs,
        .version = "../../evil",
        .environ = &environ,
        .allow_in_repo_output = true,
    }));
}
