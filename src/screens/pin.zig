//! The row that chooses whether an installation follows updates or stays on a version of the engine:
//! for the installation shown, and for the next install.

const std = @import("std");

const engines = @import("../core/engines.zig");
const Field = @import("../core/field.zig").Field;
const Launcher = @import("../core/launcher.zig").Launcher;
const strings = @import("../core/strings.zig");
const form = @import("../ui/form.zig");
const gui = @import("../ui/gui.zig");

pub const Choice = union(enum) {
    follow,
    stay: engines.Version,
};

/// Whose version it is.
pub const For = enum { shown, next_install };

/// What stands for a version in the field is the version itself. These stand for the rest.
const follow = "##follow";
const own = "##own";

/// The row, or null when there is nothing to choose. `heading` is for a form with others.
pub fn row(launcher: *const Launcher, what: For, heading: []const u8) ?form.Row {
    const arena = gui.frameArena();
    const words = strings.pin;
    const versions = launcher.keptVersions(arena) catch @panic("out of memory");
    const pinned = switch (what) {
        .shown => launcher.pinnedVersion(),
        .next_install => launcher.install_version,
    };
    if (versions.len == 0 and pinned == null) return null;
    const playing = switch (what) {
        .shown => launcher.engine(),
        // What the install takes while no version is chosen for it.
        .next_install => if (pinned == null) launcher.installer() else null,
    };
    const copy: ?engines.Installed = if (playing) |installed| if (installed.kind == .external) installed else null else null;

    var options: std.ArrayList(Field.Option) = .empty;
    if (copy) |installed| add(&options, own, gui.fill(words.own, .{ .version = print(installed.version) }));
    // The next install takes the player's own copy as the installation shown has it.
    if (copy == null or what == .shown) {
        const used = launcher.engines.inUse(launcher.game.engine);
        add(&options, follow, if (used) |installed| gui.fill(words.follow_now, .{ .version = print(installed.version) }) else words.follow);
    }
    if (pinned) |version| if (launcher.engines.at(launcher.game.engine, version) == null) {
        add(&options, print(version), gui.fill(words.stay_gone, .{ .version = print(version) }));
    };
    for (versions) |installed| add(&options, print(installed.version), gui.fill(words.stay, .{ .version = print(installed.version) }));

    const field = arena.create(Field) catch @panic("out of memory");
    field.* = .{
        .id = "##engine-version",
        .group = heading,
        .label = gui.fill(words.label, .{ .engine = launcher.game.engine.name }),
        .explanation = words.explanation,
        .kind = .{ .choice = .{ .options = options.items, .default = options.items[0].value } },
    };
    const value = if (pinned) |version| print(version) else options.items[0].value;
    return .{ .field = field, .value = .{ .choice = value }, .enabled = launcher.canPick() };
}

/// What the player chose in the row, by the value the form gives.
pub fn chosen(value: []const u8) Choice {
    return .{ .stay = engines.Version.parse(value) catch return .follow };
}

fn add(options: *std.ArrayList(Field.Option), value: []const u8, label: []const u8) void {
    options.append(gui.frameArena(), .{ .value = value, .label = label }) catch @panic("out of memory");
}

fn print(version: engines.Version) []const u8 {
    return gui.print("{f}", .{version});
}
