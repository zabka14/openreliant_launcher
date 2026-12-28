//! What an installation is started with, when the player wants something else than a plain start. A
//! game's description lists its options, each a field that the form draws (`field.zig`), and turns the
//! ones that were chosen into the engine's arguments.

const std = @import("std");
const Allocator = std.mem.Allocator;

const fields = @import("field.zig");
const Field = fields.Field;
const Value = fields.Value;
const stand_in = @import("stand_in.zig");
const strings = @import("strings.zig");

/// How long an option stays as the player set it.
pub const Lasts = enum {
    /// Until the player changes it: the launcher's settings keep it with the installation.
    installation,
    /// For the next start alone. It is forgotten once the game runs, or when the launcher closes.
    start,

    /// The heading of such options, which is their field's group.
    pub fn heading(lasts: Lasts) []const u8 {
        return switch (lasts) {
            .installation => strings.launch_options.every_start,
            .start => strings.launch_options.next_start,
        };
    }
};

pub const Option = struct {
    field: Field,
    lasts: Lasts,
    /// Whether its text names mods, as `words.names` reads them, so that a list of the installed mods
    /// can fill it.
    names_mods: bool = false,
    /// The option that makes this one count for nothing while it is on.
    idle_with: ?*const Option = null,
    /// Why the option can't be set to this text, in words for the player, or null when it can.
    refuse: ?*const fn (text: []const u8) ?[]const u8 = null,

    /// Whether the description makes sense, for the tests of each game. No game has an option that is
    /// a path yet, and the screen has no dialog for one.
    pub fn isValid(option: *const Option) bool {
        return option.field.isValid() and option.field.kind != .path and
            std.mem.eql(u8, option.field.group, option.lasts.heading());
    }

    /// `value` as it is kept: a text without the spaces around it.
    fn clean(value: Value) Value {
        return switch (value) {
            .text => |text| .{ .text = std.mem.trim(u8, text, " \t") },
            else => value,
        };
    }

    /// Why the option can't be set to `value`, or null when it can.
    pub fn refusal(option: *const Option, value: Value) ?[]const u8 {
        const refuse = option.refuse orelse return null;
        const text = switch (clean(value)) {
            .text => |text| text,
            else => return null,
        };
        return if (text.len > 0) refuse(text) else null;
    }

    const yes = "yes";
    const no = "no";

    /// `value` as the launcher's settings have it.
    pub fn write(arena: Allocator, value: Value) Allocator.Error![]const u8 {
        return switch (value) {
            .toggle => |on| if (on) yes else no,
            .range => |number| std.fmt.allocPrint(arena, "{d}", .{number}),
            .choice, .text, .path => |text| text,
        };
    }

    /// What the launcher's settings say of the option, or null when it can't be set to that.
    pub fn read(option: *const Option, text: []const u8) ?Value {
        const value: Value = switch (option.field.kind) {
            .toggle => .{ .toggle = std.ascii.eqlIgnoreCase(text, yes) },
            .choice => |choice| if (choice.labelOf(text) != null) .{ .choice = text } else return null,
            .range => |range| .{ .range = std.math.clamp(std.fmt.parseInt(i32, text, 10) catch return null, range.min, range.max) },
            .text => .{ .text = text },
            .path => .{ .path = text },
        };
        return if (option.refusal(value) == null) value else null;
    }
};

/// An option that isn't at its default.
pub const Chosen = struct {
    option: *const Option,
    value: Value,
};

/// What `option` is set to.
pub fn valueOf(chosen: []const Chosen, option: *const Option) Value {
    for (chosen) |one| if (one.option == option) return one.value;
    return option.field.default();
}

/// `chosen` with `option` set to `value`, in `arena`, in the order of the game's `options`.
pub fn with(arena: Allocator, options: []const *const Option, chosen: []const Chosen, option: *const Option, value: Value) Allocator.Error![]const Chosen {
    var changed: std.ArrayList(Chosen) = .empty;
    for (options) |other| {
        const own = if (other == option) try dupe(arena, Option.clean(value)) else valueOf(chosen, other);
        if (!own.eql(other.field.default())) try changed.append(arena, .{ .option = other, .value = own });
    }
    return changed.items;
}

/// The ones of `chosen` that stay for as long as `lasts`, in `arena`.
pub fn only(arena: Allocator, chosen: []const Chosen, lasts: Lasts) Allocator.Error![]const Chosen {
    var kept: std.ArrayList(Chosen) = .empty;
    for (chosen) |one| if (one.option.lasts == lasts) try kept.append(arena, one);
    return kept.items;
}

fn dupe(arena: Allocator, value: Value) Allocator.Error!Value {
    return switch (value) {
        .toggle, .range => value,
        inline .choice, .text, .path => |text, tag| @unionInit(Value, @tagName(tag), try arena.dupe(u8, text)),
    };
}

/// The longest text of an option that a summary has whole, in bytes.
const max_summary = 48;

/// The ones of `chosen` that stay for as long as `lasts`, in a few words, or null when there is none.
pub fn summary(arena: Allocator, chosen: []const Chosen, lasts: Lasts) Allocator.Error!?[]const u8 {
    var text: std.ArrayList(u8) = .empty;
    for (try only(arena, chosen, lasts)) |one| {
        if (text.items.len > 0) try text.appendSlice(arena, strings.launch_options.between);
        const label = one.option.field.label;
        const value = switch (one.value) {
            .toggle => |on| {
                try text.appendSlice(arena, if (on) label else try strings.fill(arena, strings.launch_options.off, .{ .option = label }));
                continue;
            },
            .choice => |value| one.option.field.kind.choice.labelOf(value) orelse value,
            else => try Option.write(arena, one.value),
        };
        const shown = if (value.len <= max_summary) value else try std.mem.concat(arena, u8, &.{ cut(value), strings.launch_options.more });
        try text.appendSlice(arena, try strings.fill(arena, strings.launch_options.set, .{ .option = label, .value = shown }));
    }
    return if (text.items.len > 0) text.items else null;
}

/// The start of a long `text`, without half of a character.
fn cut(text: []const u8) []const u8 {
    var end: usize = max_summary;
    // The bytes that go on with a character.
    while (end > 0 and text[end] & 0xC0 == 0x80) end -= 1;
    return text[0..end];
}

const testing = std.testing;
const quick = &stand_in.quick;
const level = &stand_in.level;
const more = &stand_in.more;

test "only what differs from a plain start is chosen, in the game's order" {
    var memory: std.heap.ArenaAllocator = .init(testing.allocator);
    defer memory.deinit();
    const arena = memory.allocator();
    const all = stand_in.game.launch_options;
    var chosen: []const Chosen = &.{};
    chosen = try with(arena, all, chosen, more, .{ .text = "  --a b " });
    chosen = try with(arena, all, chosen, quick, .{ .toggle = true });
    chosen = try with(arena, all, chosen, level, .{ .text = "2" });
    try testing.expectEqualDeep(@as([]const Chosen, &.{
        .{ .option = quick, .value = .{ .toggle = true } },
        .{ .option = more, .value = .{ .text = "--a b" } },
        .{ .option = level, .value = .{ .text = "2" } },
    }), chosen);
    try testing.expectEqualDeep(@as([]const Chosen, &.{.{ .option = level, .value = .{ .text = "2" } }}), try only(arena, chosen, .start));

    chosen = try with(arena, all, chosen, quick, .{ .toggle = false });
    chosen = try with(arena, all, chosen, level, .{ .text = " " });
    try testing.expectEqual(1, chosen.len);
    try testing.expect(valueOf(chosen, quick).eql(.{ .toggle = false }));
    try testing.expectEqualStrings("--a b", valueOf(chosen, more).text);
}

test "a value the game refuses says why" {
    try testing.expect(level.refusal(.{ .text = "none" }) != null);
    try testing.expectEqual(null, level.refusal(.{ .text = " 3 " }));
    try testing.expectEqual(null, level.refusal(.{ .text = "" }));
    try testing.expectEqual(null, more.refusal(.{ .text = "none" }));
    // Written by hand in the launcher's settings.
    try testing.expectEqual(null, level.read("none"));
    try testing.expectEqualStrings("3", level.read("3").?.text);
    try testing.expect(quick.read("Yes").?.toggle);
}

test summary {
    var memory: std.heap.ArenaAllocator = .init(testing.allocator);
    defer memory.deinit();
    const arena = memory.allocator();
    try testing.expectEqual(null, try summary(arena, &.{}, .installation));
    // The character after it goes over the length that is shown.
    const long = &@as([max_summary - 1]u8, @splat('a'));
    const chosen: []const Chosen = &.{
        .{ .option = quick, .value = .{ .toggle = true } },
        .{ .option = more, .value = .{ .text = long ++ "\u{e9}b" } },
        .{ .option = level, .value = .{ .text = "2" } },
    };
    try testing.expectEqualStrings("Quick start, More: " ++ long ++ "...", (try summary(arena, chosen, .installation)).?);
    try testing.expectEqualStrings("Level: 2", (try summary(arena, chosen, .start)).?);
}
