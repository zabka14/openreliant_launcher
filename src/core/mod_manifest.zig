//! What a mod says of itself in its manifest, a file in the form of the game's settings
//! (`profile.zig`). A mod isn't trusted: what is shown of its words has a limit.

const std = @import("std");
const Allocator = std.mem.Allocator;

const Version = @import("engines.zig").Version;
const profile = @import("profile.zig");

/// Where a game's manifests have what.
pub const Layout = struct {
    /// The section that describes the mod, and its keys.
    section: []const u8,
    name: []const u8,
    version: []const u8,
    author: []const u8,
    description: []const u8,
    url: []const u8,
    /// The oldest version of the engine that the mod runs on.
    engine: []const u8,
    /// The mods it needs, split by commas.
    requires: []const u8,
    /// The section whose keys name files of the mod's own, which replace none of the game's.
    files_section: []const u8,
    files: []const []const u8,
};

/// The longest words shown, in bytes, and the longest description, which is the game's.
const max_words = 200;
const max_description = 8192;

/// A value the manifest doesn't give, or gives empty, is null.
pub const Manifest = struct {
    name: ?[]const u8 = null,
    version: ?[]const u8 = null,
    author: ?[]const u8 = null,
    description: ?[]const u8 = null,
    /// As it is written: check it before opening it.
    url: ?[]const u8 = null,
    /// Null too when what is written isn't a version, which the game ignores.
    engine: ?Version = null,
    /// The mods it needs, by their names without an extension, each once.
    requires: []const []const u8 = &.{},
    /// The mod's own files that `Layout.files` names.
    files: []const []const u8 = &.{},

    /// Reads `text`. What it keeps is in `arena`, and what it needs meanwhile in `gpa`.
    pub fn read(gpa: Allocator, arena: Allocator, layout: Layout, text: []const u8) Allocator.Error!Manifest {
        var document: profile.Document = try .parse(gpa, text);
        defer document.deinit();
        const source: Source = .{ .document = &document, .section = layout.section };
        return .{
            .name = try source.words(arena, layout.name, max_words),
            .version = try source.words(arena, layout.version, max_words),
            .author = try source.words(arena, layout.author, max_words),
            .description = try source.words(arena, layout.description, max_description),
            .url = if (source.value(layout.url)) |url| try arena.dupe(u8, url) else null,
            .engine = if (source.value(layout.engine)) |written| try keep(arena, parseVersion(written)) else null,
            .requires = try requirements(arena, source.value(layout.requires) orelse ""),
            .files = files: {
                var files: std.ArrayList([]const u8) = .empty;
                const named: Source = .{ .document = &document, .section = layout.files_section };
                for (layout.files) |key| if (named.value(key)) |file| try files.append(arena, try arena.dupe(u8, file));
                break :files files.items;
            },
        };
    }

    const Source = struct {
        document: *const profile.Document,
        section: []const u8,

        fn value(source: Source, key: []const u8) ?[]const u8 {
            const found = source.document.get(source.section, key) orelse return null;
            return if (found.len > 0) found else null;
        }

        fn words(source: Source, arena: Allocator, key: []const u8, most: usize) Allocator.Error!?[]const u8 {
            return try arena.dupe(u8, cut(source.value(key) orelse return null, most));
        }
    };

    fn requirements(arena: Allocator, written: []const u8) Allocator.Error![]const []const u8 {
        var names: std.ArrayList([]const u8) = .empty;
        var seen: std.StringHashMapUnmanaged(void) = .empty;
        var parts = std.mem.tokenizeScalar(u8, written, ',');
        while (parts.next()) |part| {
            const name = std.mem.trim(u8, part, " \t");
            if (name.len == 0 or (try seen.getOrPut(arena, try std.ascii.allocLowerString(arena, name))).found_existing) continue;
            try names.append(arena, try arena.dupe(u8, name));
        }
        return names.items;
    }
};

/// `text` in at most `most` bytes, without cutting a character.
pub fn cut(text: []const u8, most: usize) []const u8 {
    if (text.len <= most) return text;
    var end = most;
    // The bytes that go on with a character start with the bits 10.
    while (end > 0 and text[end] & 0xc0 == 0x80) end -= 1;
    return text[0..end];
}

/// The version `written` as mods and catalogues write one, such as `1.1` or `1.1.0`, or null when it
/// isn't one: strict, but for the last number, which is 0 when it is left out.
pub fn parseVersion(written: []const u8) ?Version {
    var buffer: [64]u8 = undefined;
    const full = if (std.mem.countScalar(u8, written, '.') == 1)
        std.fmt.bufPrint(&buffer, "{s}.0", .{written}) catch return null
    else
        written;
    return Version.parse(full) catch null;
}

/// `version` with its words in `arena`.
pub fn keep(arena: Allocator, version: ?Version) Allocator.Error!?Version {
    var kept = version orelse return null;
    if (kept.pre) |pre| kept.pre = try arena.dupe(u8, pre);
    if (kept.build) |build| kept.build = try arena.dupe(u8, build);
    return kept;
}

const testing = std.testing;

const test_layout: Layout = .{
    .section = "Mod",
    .name = "Name",
    .version = "Version",
    .author = "Author",
    .description = "Description",
    .url = "Url",
    .engine = "Engine",
    .requires = "Requires",
    .files_section = "Text",
    .files = &.{ "Strings", "Subtitles" },
};

test Manifest {
    var memory: std.heap.ArenaAllocator = .init(testing.allocator);
    defer memory.deinit();
    const arena = memory.allocator();
    const manifest: Manifest = try .read(testing.allocator, arena, test_layout, "[Mod]\r\nNAME = \"A mod\"\r\nVersion=1.2\r\nAuthor=\r\nDescription=New ships; and guns\r\nEngine=1.1\r\n" ++
        "Requires= base-pack ,, Coyote,coyote,\t\r\n[text]\r\nStrings=words.txt\r\nOther=no.txt\r\n");
    try testing.expectEqualStrings("A mod", manifest.name.?);
    try testing.expectEqualStrings("1.2", manifest.version.?);
    try testing.expectEqual(null, manifest.author);
    try testing.expectEqualStrings("New ships; and guns", manifest.description.?);
    try testing.expectEqual(null, manifest.url);
    try testing.expectFmt("1.1.0", "{f}", .{manifest.engine.?});
    try testing.expectEqualDeep(@as([]const []const u8, &.{ "base-pack", "Coyote" }), manifest.requires);
    try testing.expectEqualDeep(@as([]const []const u8, &.{"words.txt"}), manifest.files);

    const empty: Manifest = try .read(testing.allocator, arena, test_layout, "Name=Above any section\n[Mod]\nEngine=soon\n");
    try testing.expectEqualDeep(Manifest{}, empty);
}

test "words too long to show are cut between two characters" {
    var memory: std.heap.ArenaAllocator = .init(testing.allocator);
    defer memory.deinit();
    const letters: [200][2]u8 = @splat("\u{e9}".*);
    const text = try std.mem.concat(memory.allocator(), u8, &.{ "[Mod]\nName=a", @ptrCast(&letters), "\n" });
    const manifest: Manifest = try .read(testing.allocator, memory.allocator(), test_layout, text);
    try testing.expectEqual(199, manifest.name.?.len);
    try testing.expect(std.unicode.utf8ValidateSlice(manifest.name.?));
}

test parseVersion {
    for ([_]struct { []const u8, []const u8 }{
        .{ "1.1", "1.1.0" },
        .{ "1.1.0-rc.4", "1.1.0-rc.4" },
        .{ "0.18.0", "0.18.0" },
        .{ "1.2.3+build", "1.2.3+build" },
    }) |case| try testing.expectFmt(case[1], "{f}", .{parseVersion(case[0]).?});
    const long: [80]u8 = @splat('1');
    for ([_][]const u8{ "", "1", "v1.0", "1.2.3.4", "1.02", "soon", "1.", "99999999999999999999999.1", &long ++ ".1" }) |written| {
        try testing.expectEqual(null, parseVersion(written));
    }
}
