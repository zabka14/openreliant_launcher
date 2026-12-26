//! OpenReliant, the engine of the games in this part.

const std = @import("std");

const engines = @import("../core/engines.zig");

pub const engine: engines.Engine = .{
    .id = "openreliant",
    .name = "OpenReliant",
    .program = "openreliant",
    .repository = "OpenReliant/openreliant",
    // The first that reads every disc image and release the launcher offers to install from, and
    // that installs a translation.
    .minimum = std.SemanticVersion.parse("1.1.0-rc.3") catch unreachable,
    .log = "openreliant.log",
    .report = "https://github.com/OpenReliant/openreliant/issues/new/choose",
    .issues = "https://github.com/OpenReliant/openreliant/issues",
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
