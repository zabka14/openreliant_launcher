//! Every word the launcher shows, grouped by screen, in American spelling. The screens and the
//! widgets hold none of their own, which `src/architecture.zig` checks, so that a translation can
//! come later without touching them. What belongs to a game, such as its name, comes from the
//! game's description.
//!
//! Where a text has a value in it, the table names the value's place, such as `{version}`, and
//! `fill` puts it in: a translation can then place it elsewhere in the sentence.

const std = @import("std");
const Allocator = std.mem.Allocator;

/// The launcher itself: its window and its command line.
pub const launcher = struct {
    pub const name = "OpenReliant Launcher";
    pub const version = "Version {version}";
    pub const usage =
        \\usage: openreliant-launcher [options]
        \\
        \\  --version              print the version
        \\  --help                 print this
        \\
        \\For development:
        \\  --data-dir <folder>    keep the launcher's files in this folder, not the user's
        \\  --screenshot <file>    draw a screen without showing a window, save it as a .png or
        \\                         .bmp file, and exit; reads and writes no settings unless
        \\                         --data-dir is given too
        \\  --screen <name>        the screen to start on: {screens}
        \\  --size <width>x<height>  the window's size, before the display's scale
        \\  --scale <number>       a scale to use in place of the display's, such as 1.5
        \\
    ;
};

/// Words that several screens share.
pub const common = struct {
    pub const play = "Play";
};

/// The home screen, `src/screens/home.zig`.
pub const home = struct {
    pub const empty = "The game isn't installed yet.";
};

/// `template` with each `{name}` in it replaced by the field of `values` of that name, a string.
/// A name `values` doesn't have stays as it is.
pub fn fill(arena: Allocator, template: []const u8, values: anytype) Allocator.Error![]const u8 {
    var filled: std.ArrayList(u8) = .empty;
    var rest = template;
    while (std.mem.findScalar(u8, rest, '{')) |open| {
        const close = std.mem.findScalarPos(u8, rest, open, '}') orelse break;
        try filled.appendSlice(arena, rest[0..open]);
        const name = rest[open + 1 .. close];
        const value: ?[]const u8 = inline for (comptime std.meta.fieldNames(@TypeOf(values))) |field| {
            if (std.mem.eql(u8, field, name)) break @field(values, field);
        } else null;
        try filled.appendSlice(arena, value orelse rest[open .. close + 1]);
        rest = rest[close + 1 ..];
    }
    try filled.appendSlice(arena, rest);
    return filled.items;
}

test fill {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    try std.testing.expectEqualStrings("Version 1.2", try fill(arena.allocator(), "Version {version}", .{ .version = "1.2" }));
    try std.testing.expectEqualStrings("b, then a.", try fill(arena.allocator(), "{second}, then {first}.", .{ .first = "a", .second = "b" }));
    // A value isn't read for places itself, and what isn't a place stays.
    try std.testing.expectEqualStrings("{b} {other} {", try fill(arena.allocator(), "{a} {other} {", .{ .a = "{b}", .b = "no" }));
}
