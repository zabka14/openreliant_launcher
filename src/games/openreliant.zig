//! OpenReliant, the engine of the games in this part.

const std = @import("std");

const engines = @import("../core/engines.zig");
const Mods = @import("../core/mods.zig").Description;

pub const engine: engines.Engine = .{
    .id = "openreliant",
    .name = "OpenReliant",
    .program = "openreliant",
    .repository = "OpenReliant/openreliant",
    // The first that reads every disc image and release the launcher offers to install from, and
    // that installs a translation.
    .minimum = std.SemanticVersion.parse("1.1.0-rc.3") catch unreachable,
    .systems = &.{
        .{ .os = .windows, .major = 10, .name = "Windows 10" },
        .{ .os = .macos, .major = 15, .name = "macOS 15" },
    },
    .log = "openreliant.log",
    .report = "https://github.com/OpenReliant/openreliant/issues/new/choose",
    .issues = "https://github.com/OpenReliant/openreliant/issues",
};

/// How OpenReliant keeps the mods of a game it plays.
pub const mods: Mods = .{
    .folder = "mods",
    .archive_extension = ".hog",
    .checksum_extension = ".sha256",
    .manifest = "mod.ini",
    .manifest_layout = .{
        .section = "Mod",
        .name = "Name",
        .version = "Version",
        .author = "Author",
        .description = "Description",
        .url = "Url",
        .engine = "OpenReliant",
        .requires = "Requires",
        .files_section = "Text",
        .files = &.{ "Strings", "Itac", "Subtitles" },
    },
    .picture = "mod.png",
    .own_files = &.{"license.txt"},
    // Scripts, shaders and documentation.
    .own_extensions = &.{ ".luau", ".frag", ".glsl", ".md" },
    .order_section = "OpenReliantMods",
    .downloaded_section = "OpenReliantInstalledMods",
    .repositories = .{
        .section = "OpenReliantModRepositories",
        .default = .{ .name = "openreliant-mods", .url = "https://mods.openreliant.space/mods.json" },
    },
    .most_listed = 255,
    .saved_folder = "storage",
    .saved_extension = ".data",
};

test engine {
    // What releases print, and what a build from the sources does.
    try std.testing.expectEqualStrings("1.1.0-rc.9", engine.versionIn("openreliant 1.1.0-rc.9\n").?);
    try std.testing.expectEqualStrings("1.1.0+12.gabc1234.dirty", engine.versionIn("openreliant 1.1.0+12.gabc1234.dirty\n").?);
    for ([_]struct { []const u8, bool }{
        .{ "1.0.2", false },      .{ "1.1.0-rc.2", false }, .{ "1.1.0-rc.3", true },
        .{ "1.1.0-rc.10", true }, .{ "1.1.0", true },       .{ "1.0.2+12.gabc1234", false },
        .{ "1.2.0-rc.1", true },
    }) |case| {
        const text, const supported = case;
        try std.testing.expectEqual(supported, engine.supports(try .parse(text)));
    }
}
