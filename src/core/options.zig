//! What the player can ask of an install beyond its default way, as data: a game's description lists
//! the options it has, and one screen draws them (`src/screens/options.zig`).

const std = @import("std");
const Allocator = std.mem.Allocator;
const testing = std.testing;

const fields = @import("field.zig");
const Field = fields.Field;
const Value = fields.Value;

pub const Option = struct {
    /// How it is shown. Nothing is asked for at its default: a switch that is off, or no path.
    field: Field,
    what: What,

    /// What the option asks for. The rest of the launcher goes by this, whatever the game.
    pub const What = union(enum) {
        /// A switch: the medium at this place in the game's `media` is left out.
        without: usize,
        /// A switch: a medium whose release the launcher doesn't know is accepted.
        unknown_release,
        /// A switch: the player chooses a folder that holds a medium's files, in place of an image.
        folders,
        /// A path: the translation to put over the game's text.
        translation,

        fn kind(what: What) std.meta.Tag(Field.Kind) {
            return switch (what) {
                .without, .unknown_release, .folders => .toggle,
                .translation => .path,
            };
        }
    };

    /// Whether the description makes sense, for the tests of each game.
    pub fn isValid(option: Option) bool {
        return option.field.isValid() and option.field.kind == option.what.kind() and !isSet(option.field.default());
    }
};

fn isSet(value: Value) bool {
    return switch (value) {
        .toggle => |on| on,
        .path => |path| path.len > 0,
        .choice, .range, .text => unreachable,
    };
}

/// A game's options, with what the player set them to.
pub const Options = struct {
    gpa: Allocator,
    list: []const Option,
    /// One for each of `list`. The paths are this struct's own.
    values: []Value,

    pub fn init(gpa: Allocator, list: []const Option) Allocator.Error!Options {
        const values = try gpa.alloc(Value, list.len);
        for (values, list) |*value, option| value.* = option.field.default();
        return .{ .gpa = gpa, .list = list, .values = values };
    }

    pub fn deinit(options: *Options) void {
        options.reset();
        options.gpa.free(options.values);
        options.* = undefined;
    }

    /// Puts every option back to its default.
    pub fn reset(options: *Options) void {
        for (options.values, options.list) |*value, option| {
            options.free(value.*);
            value.* = option.field.default();
        }
    }

    /// Sets the option at `index` of the list, and copies what `value` points at.
    pub fn set(options: *Options, index: usize, value: Value) Allocator.Error!void {
        const own: Value = switch (value) {
            .path => |path| .{ .path = if (path.len > 0) try options.gpa.dupe(u8, path) else "" },
            else => value,
        };
        options.free(options.values[index]);
        options.values[index] = own;
    }

    fn free(options: *Options, value: Value) void {
        if (value == .path and value.path.len > 0) options.gpa.free(value.path);
    }

    /// Whether the option at `index` asks for something.
    pub fn isOn(options: *const Options, index: usize) bool {
        return isSet(options.values[index]);
    }

    /// Whether the player asked for `what`.
    pub fn has(options: *const Options, what: Option.What) bool {
        return if (options.find(what)) |index| options.isOn(index) else false;
    }

    /// Whether the game has an option for `what`.
    pub fn offers(options: *const Options, what: Option.What) bool {
        return options.find(what) != null;
    }

    /// The translation to install, a file or a folder.
    pub fn translation(options: *const Options) ?[]const u8 {
        const index = options.find(.translation) orelse return null;
        return if (options.isOn(index)) options.values[index].path else null;
    }

    fn find(options: *const Options, what: Option.What) ?usize {
        for (options.list, 0..) |option, index| if (std.meta.eql(option.what, what)) return index;
        return null;
    }
};

test Options {
    const toggle: Field = .{ .id = "short", .group = "Discs", .label = "Without disc 2", .kind = .{ .toggle = false } };
    const path: Field = .{ .id = "text", .group = "Text", .label = "Translation", .kind = .{ .path = .either } };
    const list = [_]Option{ .{ .field = toggle, .what = .{ .without = 1 } }, .{ .field = path, .what = .translation } };
    for (list) |option| try testing.expect(option.isValid());
    try testing.expect(!(Option{ .field = path, .what = .folders }).isValid());

    var options: Options = try .init(testing.allocator, &list);
    defer options.deinit();
    try testing.expect(!options.has(.{ .without = 1 }) and options.translation() == null);
    try testing.expect(options.offers(.translation) and !options.offers(.folders) and !options.has(.folders));
    try options.set(0, .{ .toggle = true });
    try testing.expect(options.has(.{ .without = 1 }) and !options.has(.{ .without = 0 }));
    var typed = "/texts/es".*;
    try options.set(1, .{ .path = &typed });
    @memset(&typed, ' ');
    try testing.expectEqualStrings("/texts/es", options.translation().?);
    try options.set(1, .{ .path = "/texts/sk" });
    try testing.expectEqualStrings("/texts/sk", options.translation().?);
    try options.set(1, .{ .path = "" });
    try testing.expectEqual(null, options.translation());
    try options.set(1, .{ .path = "/texts/es" });
    options.reset();
    try testing.expect(!options.isOn(0) and !options.isOn(1));
}
