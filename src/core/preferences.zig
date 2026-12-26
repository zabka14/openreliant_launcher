//! What the player chose for the launcher itself: whether it looks for updates, how it takes them,
//! and what it does when the game starts. The settings keep it, in the launcher's own section. This
//! is the one place that reads it and writes it, so a key that is changed there holds at once.

const std = @import("std");

const fields = @import("field.zig");
const Field = fields.Field;
const Value = fields.Value;
const settings_file = @import("settings.zig");
const Settings = settings_file.Settings;
const strings = @import("strings.zig");

/// What the window does when the game starts.
pub const WhilePlaying = enum {
    stay,
    minimize,
    /// It goes away, and the launcher ends with the game. A launcher that is gone couldn't say why
    /// the game crashed, so it waits out of sight.
    close,
};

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
    while_playing: WhilePlaying = .minimize,
    /// Whether the launcher starts the game as it opens, when everything is in order.
    start_game: bool = false,
    /// Whether the launcher takes the look of the game's original installer, once it has read one from
    /// the player's disc (`look.zig`).
    disc_look: bool = true,

    pub const key = struct {
        pub const check_updates = "CheckUpdates";
        pub const automatic_updates = "AutomaticUpdates";
        pub const prereleases = "Prereleases";
        pub const older_versions = "OlderVersions";
        pub const while_playing = "WhilePlaying";
        pub const start_game = "StartGame";
        pub const disc_look = "DiscLook";
    };

    pub const Name = std.meta.FieldEnum(Preferences);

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
        if (T == WhilePlaying) {
            inline for (comptime std.enums.values(WhilePlaying)) |choice| if (std.ascii.eqlIgnoreCase(text, @tagName(choice))) return choice;
            return null;
        }
        if (std.ascii.eqlIgnoreCase(text, "yes")) return true;
        return if (std.ascii.eqlIgnoreCase(text, "no")) false else null;
    }

    /// The value of the field that `list` has for `name`.
    pub fn get(preferences: Preferences, name: Name) Value {
        return switch (name) {
            inline else => |which| valueOf(@field(preferences, @tagName(which))),
        };
    }

    fn valueOf(value: anytype) Value {
        return switch (@TypeOf(value)) {
            bool => .{ .toggle = value },
            u8 => .{ .range = value },
            WhilePlaying => .{ .choice = @tagName(value) },
            else => comptime unreachable,
        };
    }

    /// Writes `value`, of the kind that `list` has for `name`, in `settings`. They hold it from then
    /// on, and keep it once they are saved.
    pub fn set(settings: *Settings, name: Name, value: Value) !void {
        var buffer: [16]u8 = undefined;
        const text = switch (value) {
            .toggle => |on| if (on) "yes" else "no",
            .range => |number| std.fmt.bufPrint(&buffer, "{d}", .{number}) catch unreachable,
            .choice => |choice| choice,
            .text, .path => unreachable,
        };
        try settings.file.set(settings_file.own_section, switch (name) {
            inline else => |which| @field(key, @tagName(which)),
        }, text);
    }
};

/// The most versions that the player can choose to keep on the screen. The file takes more.
const most_versions = 10;

/// The preferences as the screen shows them, in its order.
pub const list: []const Field = &.{
    row(.while_playing, strings.preferences.groups.playing),
    row(.start_game, strings.preferences.groups.playing),
    row(.check_updates, strings.preferences.groups.updates),
    row(.automatic_updates, strings.preferences.groups.updates),
    row(.prereleases, strings.preferences.groups.updates),
    row(.older_versions, strings.preferences.groups.updates),
    row(.disc_look, strings.preferences.groups.appearance),
};

fn row(comptime name: Preferences.Name, comptime group: []const u8) Field {
    const words = @field(strings.preferences, @tagName(name));
    const default = @field(@as(Preferences, .{}), @tagName(name));
    return .{
        .id = @tagName(name),
        .group = group,
        .label = words.label,
        .explanation = words.explanation,
        .kind = switch (@TypeOf(default)) {
            bool => .{ .toggle = default },
            u8 => .{ .range = .{ .min = 0, .max = most_versions, .default = default } },
            WhilePlaying => .{ .choice = .{ .options = &while_playing_options, .default = @tagName(default) } },
            else => comptime unreachable,
        },
    };
}

const while_playing_options = options: {
    const choices = std.enums.values(WhilePlaying);
    var options: [choices.len]Field.Option = undefined;
    for (&options, choices) |*option, choice| option.* = .{ .value = @tagName(choice), .label = @field(strings.preferences.while_playing, @tagName(choice)) };
    break :options options;
};

/// The preference that a field of `list` is for.
pub fn nameOf(field: *const Field) Preferences.Name {
    return std.meta.stringToEnum(Preferences.Name, field.id).?;
}

const testing = std.testing;

test "the preferences have their defaults until the settings say otherwise" {
    var settings: Settings = try .load(testing.allocator, testing.io, null);
    defer settings.deinit();
    try testing.expectEqual(Preferences{
        .check_updates = true,
        .automatic_updates = false,
        .prereleases = false,
        .older_versions = 1,
        .while_playing = .minimize,
        .start_game = false,
    }, Preferences.of(&settings));

    settings.file.deinit();
    settings.file = try .parse(testing.allocator, "[Launcher]\nCheckUpdates=no\nAutomaticUpdates=Yes\nPrereleases=maybe\nOlderVersions=3\nWhilePlaying=Close\nStartGame=yes\n");
    try testing.expectEqual(Preferences{
        .check_updates = false,
        .automatic_updates = true,
        .older_versions = 3,
        .while_playing = .close,
        .start_game = true,
    }, Preferences.of(&settings));
    try settings.file.set("Launcher", "OlderVersions", "-1");
    try settings.file.set("Launcher", "WhilePlaying", "dance");
    try testing.expectEqual(1, Preferences.of(&settings).older_versions);
    try testing.expectEqual(.minimize, Preferences.of(&settings).while_playing);
}

test "the screen has every preference, and what it sets is read back" {
    var settings: Settings = try .load(testing.allocator, testing.io, null);
    defer settings.deinit();
    try testing.expectEqual(std.enums.values(Preferences.Name).len, list.len);
    for (list) |*field| {
        try testing.expect(field.isValid());
        const name = nameOf(field);
        try testing.expect(Preferences.of(&settings).get(name).eql(field.default()));
        const other: Value = switch (field.kind) {
            .toggle => |on| .{ .toggle = !on },
            .range => |range| .{ .range = range.max },
            .choice => |choice| .{ .choice = choice.options[0].value },
            .text, .path => unreachable,
        };
        try testing.expect(!other.eql(field.default()));
        try Preferences.set(&settings, name, other);
        try testing.expect(Preferences.of(&settings).get(name).eql(other));
    }
    try testing.expectEqualStrings("[Launcher]\nWhilePlaying=stay\nStartGame=yes\nCheckUpdates=no\nAutomaticUpdates=yes\nPrereleases=yes\nOlderVersions=10\nDiscLook=no\n", settings.file.text());
}
