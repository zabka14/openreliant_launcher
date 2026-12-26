//! What the player chose for the launcher itself: whether it looks for updates, and how it takes
//! them. The settings keep it, in the launcher's own section. This is the one place that reads it, so
//! a key that is changed there holds at once.

const std = @import("std");

const settings_file = @import("settings.zig");
const Settings = settings_file.Settings;

pub const Preferences = struct {
    /// Whether the launcher may go on the network by itself, to look for newer versions. Without it,
    /// it connects only when the player asks for something.
    check_updates: bool = true,
    /// Whether an update of the engine is installed without a click.
    automatic_updates: bool = false,
    /// Whether pre-releases of the engine are offered too.
    prereleases: bool = false,
    /// How many versions of the engine older than the one in use are kept.
    older_versions: u8 = 1,
    /// Whether the launcher takes the look of the game's original installer, once it has read one from
    /// the player's disc (`look.zig`).
    disc_look: bool = true,

    pub const key = struct {
        pub const check_updates = "CheckUpdates";
        pub const automatic_updates = "AutomaticUpdates";
        pub const prereleases = "Prereleases";
        pub const older_versions = "OlderVersions";
        pub const disc_look = "DiscLook";
    };

    /// What `settings` say. A key that is missing or that can't be read has its default.
    pub fn of(settings: *const Settings) Preferences {
        var preferences: Preferences = .{};
        inline for (comptime std.meta.fieldNames(Preferences)) |name| {
            const field = &@field(preferences, name);
            if (settings.file.get(settings_file.own_section, @field(key, name))) |text| field.* = read(@TypeOf(field.*), text) orelse field.*;
        }
        return preferences;
    }

    fn read(comptime T: type, text: []const u8) ?T {
        if (T == u8) return std.fmt.parseInt(u8, text, 10) catch null;
        if (std.ascii.eqlIgnoreCase(text, "yes")) return true;
        return if (std.ascii.eqlIgnoreCase(text, "no")) false else null;
    }
};

const testing = std.testing;

test "the preferences have their defaults until the settings say otherwise" {
    var settings: Settings = try .load(testing.allocator, testing.io, null);
    defer settings.deinit();
    const defaults: Preferences = .of(&settings);
    try testing.expect(defaults.check_updates);
    try testing.expect(!defaults.automatic_updates);
    try testing.expect(!defaults.prereleases);
    try testing.expectEqual(1, defaults.older_versions);

    settings.file.deinit();
    settings.file = try .parse(testing.allocator, "[Launcher]\nCheckUpdates=no\nAutomaticUpdates=Yes\nPrereleases=maybe\nOlderVersions=3\n");
    try testing.expectEqual(Preferences{ .check_updates = false, .automatic_updates = true, .older_versions = 3 }, Preferences.of(&settings));
    try settings.file.set("Launcher", "OlderVersions", "-1");
    try testing.expectEqual(1, Preferences.of(&settings).older_versions);
}
