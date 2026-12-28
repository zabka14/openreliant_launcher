//! Finding the mod in a folder: one that the player gave, or what an archive of theirs held. People
//! pack a mod in many ways: its folder alone, a folder in a folder, its files at the top, or an archive
//! of the game's beside a readme.

const std = @import("std");
const Allocator = std.mem.Allocator;
const Io = std.Io;

const hog = @import("hog.zig");
const mods = @import("mods.zig");
const Description = mods.Description;
const stand_in = @import("stand_in.zig");

/// How far down a mod is looked for, and among how many files and folders.
const max_depth = 8;
const max_entries = 20_000;

/// What people write beside a mod, and a system leaves in an archive. None makes a folder a mod.
const documents = [_][]const u8{ ".txt", ".md", ".pdf", ".html", ".htm", ".url", ".rtf", ".doc", ".docx" };
const system_folder = "__MACOSX";

pub const Mod = struct {
    /// From the folder that was looked in, with the system's separators. Empty for that folder itself.
    path: []const u8,
    kind: mods.Kind,
    /// Whether it is a folder with others in it, which the game leaves out.
    has_folders: bool = false,

    /// What it is sure to be: an archive, or a folder with a manifest.
    sure: bool = true,
};

pub const Found = union(enum) {
    none,
    one: Mod,
    /// More than one, or it can't be told which of them is the mod.
    several: []const Mod,
};

/// Looks for the mod in `folder`, which is open for iteration. The result is in `arena`. Links are left
/// out, but for those to files directly in a mod.
pub fn find(arena: Allocator, io: Io, description: *const Description, folder: Io.Dir) !Found {
    var search: Search = .{ .arena = arena, .io = io, .description = description };
    try search.look(folder, "", 0);
    return switch (search.found.items.len) {
        0 => .none,
        1 => .{ .one = search.found.items[0] },
        else => .{ .several = search.found.items },
    };
}

const Search = struct {
    arena: Allocator,
    io: Io,
    description: *const Description,
    found: std.ArrayList(Mod) = .empty,
    seen: usize = 0,

    fn look(search: *Search, folder: Io.Dir, path: []const u8, depth: usize) !void {
        const arena = search.arena;
        const description = search.description;
        var archives: std.ArrayList([]const u8) = .empty;
        var folders: std.ArrayList([]const u8) = .empty;
        var has_manifest = false;
        var has_files = false;
        var entries = folder.iterate();
        while (try entries.next(search.io)) |entry| {
            search.seen += 1;
            if (search.seen > max_entries) return error.TooManyFiles;
            if (std.mem.startsWith(u8, entry.name, ".")) continue;
            if (entry.kind == .directory) {
                if (!std.mem.eql(u8, entry.name, system_folder)) try folders.append(arena, try arena.dupe(u8, entry.name));
                continue;
            }
            const kind = mods.kindOf(search.io, folder, entry) catch |err| switch (err) {
                error.Canceled => |canceled| return canceled,
                else => continue,
            };
            if (kind != .file) continue;
            if (std.ascii.eqlIgnoreCase(entry.name, description.manifest)) {
                has_manifest = true;
            } else if (description.isArchive(entry.name)) {
                try archives.append(arena, try arena.dupe(u8, entry.name));
            } else if (isContent(description, entry.name)) has_files = true;
        }

        const own: Mod = .{ .path = path, .kind = .folder, .has_folders = folders.items.len > 0, .sure = has_manifest };
        if (has_manifest) return search.found.append(arena, own);
        const before = search.found.items.len;
        for (archives.items) |name| try search.found.append(arena, .{ .path = try join(arena, path, name), .kind = .archive });
        if (depth < max_depth) for (folders.items) |name| {
            const inside = folder.openDir(search.io, name, .{ .iterate = true, .follow_symlinks = false }) catch |err| switch (err) {
                error.Canceled => |canceled| return canceled,
                else => continue,
            };
            defer inside.close(search.io);
            try search.look(inside, try join(arena, path, name), depth + 1);
        };
        if (!has_files) return;
        // Beside a mod, the files are what comes with it, such as a picture. Beside folders that may be
        // the mod or a part of it, nothing tells.
        for (search.found.items[before..]) |mod| if (mod.sure) return;
        try search.found.insert(arena, before, own);
    }

    fn join(arena: Allocator, path: []const u8, name: []const u8) Allocator.Error![]const u8 {
        return if (path.len == 0) name else std.fs.path.join(arena, &.{ path, name });
    }
};

/// Whether the file `name` can be what a mod is there for.
fn isContent(description: *const Description, name: []const u8) bool {
    if (!hog.isFileName(name) or description.isChecksumFile(name) or !description.replaces(name, &.{})) return false;
    for (documents) |end| if (std.ascii.endsWithIgnoreCase(name, end)) return false;
    return true;
}

const testing = std.testing;

test "the mod is found however it is packed" {
    const Case = struct { files: []const []const u8, mods: []const []const u8 };
    for ([_]Case{
        .{ .files = &.{ "viper/mod.ini", "viper/a.shp" }, .mods = &.{"viper"} },
        .{ .files = &.{"viper/a.shp"}, .mods = &.{"viper"} },
        // Its files at the top.
        .{ .files = &.{ "MOD.ini", "a.shp", "docs/more.shp" }, .mods = &.{""} },
        .{ .files = &.{ "a.shp", "readme.txt", "docs/readme.txt" }, .mods = &.{""} },
        // With what comes along, and what systems add.
        .{ .files = &.{ "readme.txt", "preview.jpg", "viper-main/viper/mod.ini", "__MACOSX/viper/._a.shp", "__MACOSX/b.shp", ".git/a.shp" }, .mods = &.{"viper-main/viper"} },
        .{ .files = &.{ "viper.PAK", "viper.pak.sum", "preview.jpg" }, .mods = &.{"viper.PAK"} },
        .{ .files = &.{"in/viper.pak"}, .mods = &.{"in/viper.pak"} },
        // Several, or nothing that tells.
        .{ .files = &.{ "one/mod.ini", "two/mod.ini" }, .mods = &.{ "one", "two" } },
        .{ .files = &.{ "one/mod.ini", "two.pak" }, .mods = &.{ "one", "two.pak" } },
        .{ .files = &.{ "one/a.shp", "one/more/b.shp" }, .mods = &.{ "one", "one/more" } },
        // None.
        .{ .files = &.{}, .mods = &.{} },
        .{ .files = &.{ "readme.txt", "license.txt", "notes.md", "mod.png", "viper.pak.sum", ".hidden" }, .mods = &.{} },
        .{ .files = &.{"1/2/3/4/5/6/7/8/9/mod.ini"}, .mods = &.{} },
    }) |case| {
        var memory: std.heap.ArenaAllocator = .init(testing.allocator);
        defer memory.deinit();
        const arena = memory.allocator();
        var tmp = testing.tmpDir(.{ .iterate = true });
        defer tmp.cleanup();
        for (case.files) |file| {
            if (std.fs.path.dirnamePosix(file)) |folder| try tmp.dir.createDirPath(testing.io, folder);
            try tmp.dir.writeFile(testing.io, .{ .sub_path = file, .data = "" });
        }
        const found: []const Mod = switch (try find(arena, testing.io, &stand_in.mods, tmp.dir)) {
            .none => &.{},
            .one => |mod| &.{mod},
            .several => |list| list,
        };
        try testing.expectEqual(case.mods.len, found.len);
        for (case.mods) |expected| {
            for (found) |mod| {
                const path = try arena.dupe(u8, mod.path);
                std.mem.replaceScalar(u8, path, '\\', '/');
                if (!std.mem.eql(u8, path, expected)) continue;
                try testing.expectEqual(if (stand_in.mods.isArchive(path)) mods.Kind.archive else .folder, mod.kind);
                break;
            } else return error.TestExpectedMod;
        }
    }
}

test "a folder with too much in it isn't searched to its end, and links aren't followed" {
    var memory: std.heap.ArenaAllocator = .init(testing.allocator);
    defer memory.deinit();
    const arena = memory.allocator();
    var tmp = testing.tmpDir(.{ .iterate = true });
    defer tmp.cleanup();
    const root = try tmp.dir.realPathFileAlloc(testing.io, ".", arena);
    try tmp.dir.createDirPath(testing.io, "in/deep");
    try stand_in.linkFolder(testing.io, root, try std.fs.path.join(arena, &.{ root, "in", "loop" }));
    const folder = try tmp.dir.openDir(testing.io, "in", .{ .iterate = true });
    defer folder.close(testing.io);
    try testing.expect(try find(arena, testing.io, &stand_in.mods, folder) == .none);
    var search: Search = .{ .arena = arena, .io = testing.io, .description = &stand_in.mods, .seen = max_entries };
    try testing.expectError(error.TooManyFiles, search.look(folder, "", 0));
}
