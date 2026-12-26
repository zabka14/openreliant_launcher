//! The releases of an engine, as GitHub lists them: what its answer holds, and the archive of a
//! release for a machine.

const std = @import("std");
const builtin = @import("builtin");
const Allocator = std.mem.Allocator;

const engines = @import("engines.zig");
const Engine = engines.Engine;
const Version = engines.Version;
const stand_in = @import("stand_in.zig");

/// A system and an architecture, by the names the archives have.
pub const Target = struct {
    os: Os,
    arch: Arch,

    pub const Os = enum { windows, macos, linux };
    pub const Arch = enum { x86_64, aarch64 };

    /// The launcher's own.
    pub const host: Target = .{
        .os = switch (builtin.os.tag) {
            .windows => .windows,
            .macos => .macos,
            .linux => .linux,
            else => @compileError("the engines have no releases for this system"),
        },
        .arch = switch (builtin.cpu.arch) {
            .x86_64 => .x86_64,
            .aarch64 => .aarch64,
            else => @compileError("the engines have no releases for this architecture"),
        },
    };

    pub fn extension(target: Target) []const u8 {
        return switch (target.os) {
            .windows => ".zip",
            .macos, .linux => ".tar.gz",
        };
    }

    /// The name of the file that a system runs the program `name` from.
    pub fn programFile(target: Target, arena: Allocator, name: []const u8) Allocator.Error![]const u8 {
        return std.mem.concat(arena, u8, &.{ name, if (target.os == .windows) ".exe" else "" });
    }

    pub fn format(target: Target, writer: *std.Io.Writer) std.Io.Writer.Error!void {
        try writer.print("{t}-{t}", .{ target.os, target.arch });
    }
};

/// What an archive is, by the name of its file without an extension, which is also that of the
/// folder in it: `<program>-v<version>-<system>-<architecture>`.
pub const Name = struct {
    version: Version,
    target: Target,

    /// Null when `text` isn't the name of an archive of `engine`. The version keeps parts of `text`.
    pub fn parse(engine: *const Engine, text: []const u8) ?Name {
        const rest = std.mem.cutPrefix(u8, std.mem.cutPrefix(u8, text, engine.program) orelse return null, "-v") orelse return null;
        const before_arch, const arch = std.mem.cutScalarLast(u8, rest, '-') orelse return null;
        const version, const os = std.mem.cutScalarLast(u8, before_arch, '-') orelse return null;
        return .{
            .version = Version.parse(version) catch return null,
            .target = .{
                .os = std.meta.stringToEnum(Target.Os, os) orelse return null,
                .arch = std.meta.stringToEnum(Target.Arch, arch) orelse return null,
            },
        };
    }

    pub fn write(name: Name, arena: Allocator, engine: *const Engine) Allocator.Error![]const u8 {
        return std.fmt.allocPrint(arena, "{s}-v{f}-{f}", .{ engine.program, name.version, name.target });
    }
};

pub const Release = struct {
    version: Version,
    prerelease: bool,
    /// Its page, for the player.
    page: []const u8,
    /// What it changes, in Markdown.
    notes: []const u8,
    files: []const File,

    pub const File = struct {
        name: []const u8,
        size: u64,
        url: []const u8,
    };

    /// The archive for `target`. A release can be out before its files are, and then has none yet.
    pub fn archive(release: *const Release, arena: Allocator, engine: *const Engine, target: Target) Allocator.Error!?File {
        const name: Name = .{ .version = release.version, .target = target };
        return release.find(engine, try std.mem.concat(arena, u8, &.{ try name.write(arena, engine), target.extension() }));
    }

    /// The file that gives the SHA-256 digest of each archive.
    pub fn checksums(release: *const Release, arena: Allocator, engine: *const Engine) Allocator.Error!?File {
        return release.find(engine, try std.fmt.allocPrint(arena, "{s}-v{f}-sha256sums.txt", .{ engine.program, release.version }));
    }

    /// The file `name`, when it is in the repository declared for the engine.
    fn find(release: *const Release, engine: *const Engine, name: []const u8) ?File {
        for (release.files) |file| {
            if (std.mem.eql(u8, file.name, name)) return if (isFrom(engine.repository, file.url)) file else null;
        }
        return null;
    }
};

/// Whether `url` is a file of a release of `repository`.
fn isFrom(repository: []const u8, url: []const u8) bool {
    const path = std.mem.cutPrefix(u8, url, "https://github.com/") orelse return false;
    if (path.len < repository.len or !std.ascii.eqlIgnoreCase(path[0..repository.len], repository)) return false;
    return std.mem.startsWith(u8, path[repository.len..], "/releases/download/") and std.mem.find(u8, path, "..") == null;
}

/// The type GitHub answers with, to ask for.
pub const media_type = "application/vnd.github+json";

/// More than any answer takes: a release's notes can hold every change since the last one.
pub const longest_answer = 16 * 1024 * 1024;

/// Where GitHub gives the engine's latest release or, with `prereleases`, its last ones of any kind.
pub fn address(arena: Allocator, engine: *const Engine, prereleases: bool) Allocator.Error![]const u8 {
    const which = if (prereleases) "?per_page=20" else "/latest";
    return std.fmt.allocPrint(arena, "https://api.github.com/repos/{s}/releases{s}", .{ engine.repository, which });
}

/// The newest release in GitHub's answer, one release or a list of them. Pre-releases count only
/// with `prereleases`. Null when there is none. What it returns is in `arena`, or in `answer`.
pub fn newest(arena: Allocator, answer: []const u8, prereleases: bool) error{ OutOfMemory, BadAnswer }!?Release {
    const text = std.mem.trimStart(u8, answer, " \r\n\t");
    const list: []const Listed = if (std.mem.startsWith(u8, text, "["))
        try parse([]const Listed, arena, text)
    else
        try arena.dupe(Listed, &.{try parse(Listed, arena, text)});
    var found: ?Release = null;
    for (list) |listed| {
        if (listed.draft or (listed.prerelease and !prereleases)) continue;
        const version = Version.parse(std.mem.cutPrefix(u8, listed.tag_name, "v") orelse continue) catch continue;
        // A pre-release says so in its version too.
        if (version.pre != null and !prereleases) continue;
        if (found) |best| if (version.order(best.version) != .gt) continue;
        const files = try arena.alloc(Release.File, listed.assets.len);
        var count: usize = 0;
        for (listed.assets) |asset| {
            // One that is being sent isn't whole.
            if (!std.mem.eql(u8, asset.state, "uploaded")) continue;
            files[count] = .{ .name = asset.name, .size = asset.size, .url = asset.browser_download_url };
            count += 1;
        }
        found = .{
            .version = version,
            .prerelease = listed.prerelease,
            .page = listed.html_url,
            .notes = listed.body orelse "",
            .files = files[0..count],
        };
    }
    return found;
}

/// The parts of GitHub's answer that count here.
const Listed = struct {
    tag_name: []const u8,
    draft: bool = false,
    prerelease: bool = false,
    html_url: []const u8 = "",
    body: ?[]const u8 = null,
    assets: []const Asset = &.{},

    const Asset = struct {
        name: []const u8,
        size: u64,
        state: []const u8 = "uploaded",
        browser_download_url: []const u8,
    };
};

fn parse(comptime T: type, arena: Allocator, answer: []const u8) error{ OutOfMemory, BadAnswer }!T {
    return std.json.parseFromSliceLeaky(T, arena, answer, .{ .ignore_unknown_fields = true }) catch |err| switch (err) {
        error.OutOfMemory => |e| e,
        else => error.BadAnswer,
    };
}

pub const Digest = [std.crypto.hash.sha2.Sha256.digest_length]u8;

/// The digest of the file `name` in `list`, written as `sha256sum` does: a line for each file, with
/// its digest, two spaces and its name.
pub fn digestIn(list: []const u8, name: []const u8) ?Digest {
    var lines = std.mem.tokenizeAny(u8, list, "\r\n");
    while (lines.next()) |line| {
        const written, const rest = std.mem.cutScalar(u8, line, ' ') orelse continue;
        // The second space is a star for a file read as binary.
        if (rest.len == 0 or (rest[0] != ' ' and rest[0] != '*') or !std.mem.eql(u8, rest[1..], name)) continue;
        var digest: Digest = undefined;
        const read = std.fmt.hexToBytes(&digest, written) catch return null;
        return if (read.len == digest.len) digest else null;
    }
    return null;
}

const testing = std.testing;
const test_engine = &stand_in.engine;

fn testFile(comptime name: []const u8) []const u8 {
    return "{\"name\":\"" ++ name ++ "\",\"size\":10,\"state\":\"uploaded\",\"label\":null," ++
        "\"browser_download_url\":\"https://github.com/stand-in/engine/releases/download/v1.1.0/" ++ name ++ "\"}";
}

test "a release gives the archive of each system" {
    var memory: std.heap.ArenaAllocator = .init(testing.allocator);
    defer memory.deinit();
    const arena = memory.allocator();
    const answer = comptime "{\"tag_name\":\"v1.1.0\",\"draft\":false,\"prerelease\":false,\"id\":7," ++
        "\"html_url\":\"https://github.com/stand-in/engine/releases/tag/v1.1.0\",\"body\":\"New\\nthings\",\"assets\":[" ++
        testFile("engine-v1.1.0-linux-aarch64.tar.gz") ++ "," ++ testFile("engine-v1.1.0-linux-x86_64.tar.gz") ++ "," ++
        testFile("engine-v1.1.0-macos-aarch64.tar.gz") ++ "," ++ testFile("engine-v1.1.0-windows-x86_64.zip") ++ "," ++
        testFile("engine-v1.1.0-sha256sums.txt") ++ "]}";
    const release = (try newest(arena, answer, false)).?;
    try testing.expectFmt("1.1.0", "{f}", .{release.version});
    try testing.expectEqualStrings("New\nthings", release.notes);
    for ([_]struct { Target, ?[]const u8 }{
        .{ .{ .os = .linux, .arch = .x86_64 }, "engine-v1.1.0-linux-x86_64.tar.gz" },
        .{ .{ .os = .linux, .arch = .aarch64 }, "engine-v1.1.0-linux-aarch64.tar.gz" },
        .{ .{ .os = .macos, .arch = .aarch64 }, "engine-v1.1.0-macos-aarch64.tar.gz" },
        .{ .{ .os = .windows, .arch = .x86_64 }, "engine-v1.1.0-windows-x86_64.zip" },
        // Not there yet.
        .{ .{ .os = .windows, .arch = .aarch64 }, null },
    }) |case| {
        const target, const expected = case;
        const file = try release.archive(arena, test_engine, target);
        if (expected) |name| try testing.expectEqualStrings(name, file.?.name) else try testing.expectEqual(null, file);
    }
    try testing.expectEqualStrings("engine-v1.1.0-sha256sums.txt", (try release.checksums(arena, test_engine)).?.name);
}

test "the newest release is the one with the highest version, pre-releases apart" {
    var memory: std.heap.ArenaAllocator = .init(testing.allocator);
    defer memory.deinit();
    const arena = memory.allocator();
    const answer =
        \\[{"tag_name":"v1.2.0","draft":true},
        \\ {"tag_name":"nightly"},
        \\ {"tag_name":"v1.1.0-rc.9","prerelease":true},
        \\ {"tag_name":"v1.1.0-rc.10","prerelease":true},
        \\ {"tag_name":"v1.0.1"},
        \\ {"tag_name":"v1.1.0-rc.2"},
        \\ {"tag_name":"v1.0.2","body":null}]
    ;
    try testing.expectFmt("1.1.0-rc.10", "{f}", .{(try newest(arena, answer, true)).?.version});
    try testing.expectFmt("1.0.2", "{f}", .{(try newest(arena, answer, false)).?.version});
    try testing.expectEqual(null, try newest(arena, "[]", true));
    for ([_][]const u8{ "", "  ", "{", "{}", "null", "<html>", "[1]" }) |bad| try testing.expectError(error.BadAnswer, newest(arena, bad, true));
}

test "a file from elsewhere, or not whole yet, isn't the release's" {
    var memory: std.heap.ArenaAllocator = .init(testing.allocator);
    defer memory.deinit();
    const arena = memory.allocator();
    const name = "engine-v1.1.0-windows-x86_64.zip";
    for ([_]struct { []const u8, []const u8 }{
        .{ "uploaded", "https://github.com/other/engine/releases/download/v1.1.0/" },
        .{ "uploaded", "https://github.com/stand-in/engine/releases/download/../../../other/" },
        .{ "uploaded", "https://github.com.example.test/stand-in/engine/releases/download/v1.1.0/" },
        .{ "uploaded", "http://github.com/stand-in/engine/releases/download/v1.1.0/" },
        .{ "starter", "https://github.com/stand-in/engine/releases/download/v1.1.0/" },
    }) |case| {
        const state, const folder = case;
        const answer = try std.mem.concat(arena, u8, &.{
            "{\"tag_name\":\"v1.1.0\",\"assets\":[{\"size\":1,\"name\":\"", name, "\",\"state\":\"", state, "\",\"browser_download_url\":\"", folder, name, "\"}]}",
        });
        const release = (try newest(arena, answer, false)).?;
        try testing.expectEqual(null, try release.archive(arena, test_engine, .{ .os = .windows, .arch = .x86_64 }));
    }
}

test Name {
    var memory: std.heap.ArenaAllocator = .init(testing.allocator);
    defer memory.deinit();
    const name = Name.parse(test_engine, "engine-v1.1.0-rc.9-linux-aarch64").?;
    try testing.expectFmt("1.1.0-rc.9", "{f}", .{name.version});
    try testing.expectEqual(Target{ .os = .linux, .arch = .aarch64 }, name.target);
    try testing.expectEqualStrings("engine-v1.1.0-rc.9-linux-aarch64", try name.write(memory.allocator(), test_engine));
    for ([_][]const u8{
        "",                          "engine",                    "engine-v1.1.0",            "engine-v1.1.0-linux",
        "other-v1.1.0-linux-x86_64", "engine-1.1.0-linux-x86_64", "engine-v1.1-linux-x86_64", "engine-v1.1.0-haiku-x86_64",
        "engine-v1.1.0-linux-m68k",
    }) |text| try testing.expectEqual(null, Name.parse(test_engine, text));
}

test digestIn {
    const one = "2cf24dba5fb0a30e26e83b2ac5b9e29e1b161e5c1fa7425e73043362938b9824";
    const list = one ++ "  one.zip\n" ++ "ABCD  short.zip\n" ++ one ++ " *binary.zip\r\n";
    const digest = digestIn(list, "one.zip").?;
    try testing.expectEqualStrings(one, &std.fmt.bytesToHex(digest, .lower));
    try testing.expectEqual(digest, digestIn(list, "binary.zip").?);
    try testing.expectEqual(null, digestIn(list, "short.zip"));
    try testing.expectEqual(null, digestIn(list, "ne.zip"));
    try testing.expectEqual(null, digestIn("<html>\n", "one.zip"));
}
