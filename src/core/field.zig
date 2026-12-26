//! Something the player can set, as data: the settings a game keeps in its file, and the options it
//! is installed or started with. A game's description lists them, and one form draws any list of
//! them (`src/ui/form.zig`).

const std = @import("std");

pub const Field = struct {
    /// What the program calls it. No other field of its list has it.
    id: []const u8,
    /// The heading it goes under. The fields of a group follow each other in their list.
    group: []const u8,
    label: []const u8,
    /// A short line about what it does.
    explanation: []const u8 = "",
    kind: Kind,

    /// What it takes, with its default.
    pub const Kind = union(enum) {
        toggle: bool,
        choice: Choice,
        range: Range,
        /// Free text, on one line.
        text: []const u8,
        path: Path,
    };

    pub const Choice = struct {
        options: []const Option,
        /// The `value` of one of the options.
        default: []const u8,

        /// The label of the option `value`, or null when there is no such option.
        pub fn labelOf(choice: Choice, value: []const u8) ?[]const u8 {
            for (choice.options) |option| if (std.mem.eql(u8, option.value, value)) return option.label;
            return null;
        }
    };

    pub const Option = struct { value: []const u8, label: []const u8 };

    /// A whole number, both ends included.
    pub const Range = struct {
        min: i32,
        max: i32,
        default: i32,
        /// Shown after the number, such as a percent sign.
        unit: []const u8 = "",
    };

    /// What the player can choose for it, which starts empty.
    pub const Path = enum { file, folder, either };

    pub fn default(field: Field) Value {
        return switch (field.kind) {
            .toggle => |on| .{ .toggle = on },
            .choice => |choice| .{ .choice = choice.default },
            .range => |range| .{ .range = range.default },
            .text => |words| .{ .text = words },
            .path => .{ .path = "" },
        };
    }

    /// Whether the description makes sense, for the tests of each game.
    pub fn isValid(field: Field) bool {
        if (field.id.len == 0 or field.group.len == 0 or field.label.len == 0) return false;
        return switch (field.kind) {
            .toggle, .text, .path => true,
            .choice => |choice| choice.labelOf(choice.default) != null,
            .range => |range| range.min < range.max and range.default >= range.min and range.default <= range.max,
        };
    }
};

/// What a field is set to.
pub const Value = union(std.meta.Tag(Field.Kind)) {
    toggle: bool,
    /// The `value` of the option chosen.
    choice: []const u8,
    range: i32,
    text: []const u8,
    /// Empty when nothing is chosen.
    path: []const u8,

    pub fn eql(value: Value, other: Value) bool {
        if (std.meta.activeTag(value) != other) return false;
        return switch (value) {
            .toggle => |on| on == other.toggle,
            .range => |number| number == other.range,
            inline .choice, .text, .path => |words, tag| std.mem.eql(u8, words, @field(other, @tagName(tag))),
        };
    }
};

test Field {
    const options: []const Field.Option = &.{ .{ .value = "0", .label = "Low" }, .{ .value = "1", .label = "High" } };
    var field: Field = .{ .id = "detail", .group = "Display", .label = "Detail", .kind = .{ .choice = .{ .options = options, .default = "1" } } };
    try std.testing.expect(field.isValid());
    try std.testing.expect(field.default().eql(.{ .choice = "1" }));
    try std.testing.expect(!field.default().eql(.{ .text = "1" }));
    field.kind.choice.default = "2";
    try std.testing.expect(!field.isValid());
    field.kind = .{ .range = .{ .min = 0, .max = 10, .default = 11 } };
    try std.testing.expect(!field.isValid());
}
