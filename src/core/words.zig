//! Text that the player types and that holds several words: arguments for a program, and lists of
//! names. No shell ever reads it.

const std = @import("std");
const Allocator = std.mem.Allocator;

pub const SplitError = Allocator.Error || error{
    /// A double quote opens and nothing closes it.
    OpenQuote,
};

/// The arguments in `text`:
///
/// - spaces and tabs come between them;
/// - what stands between double quotes keeps its spaces, also in the middle of an argument, and `""`
///   alone is an empty argument;
/// - inside double quotes, two double quotes give one;
/// - every other character is itself. A backslash is one, so that a Windows path can end with one
///   before the closing quote, and so are the signs that a shell reads, such as `$`, `%`, `|` and `'`.
pub fn split(arena: Allocator, text: []const u8) SplitError![]const []const u8 {
    var arguments: std.ArrayList([]const u8) = .empty;
    var argument: std.ArrayList(u8) = .empty;
    // Tells an empty argument between quotes from none.
    var started = false;
    var quoted = false;
    var index: usize = 0;
    while (index < text.len) : (index += 1) {
        const byte = text[index];
        if (byte == '"') {
            if (quoted and index + 1 < text.len and text[index + 1] == '"') {
                try argument.append(arena, '"');
                index += 1;
            } else quoted = !quoted;
            started = true;
        } else if (!quoted and (byte == ' ' or byte == '\t')) {
            if (started) try arguments.append(arena, try argument.toOwnedSlice(arena));
            started = false;
        } else {
            try argument.append(arena, byte);
            started = true;
        }
    }
    if (quoted) return error.OpenQuote;
    if (started) try arguments.append(arena, try argument.toOwnedSlice(arena));
    return arguments.items;
}

/// Whether `split` returns `error.OpenQuote`. Each double quote opens or closes, and two in a row do
/// both or neither.
pub fn hasOpenQuote(text: []const u8) bool {
    return std.mem.countScalar(u8, text, '"') % 2 == 1;
}

const separator = ',';

/// The names in `text`, which commas separate, without the spaces around them.
pub fn names(text: []const u8) Names {
    return .{ .parts = std.mem.splitScalar(u8, text, separator) };
}

pub const Names = struct {
    parts: std.mem.SplitIterator(u8, .scalar),

    pub fn next(iterator: *Names) ?[]const u8 {
        while (iterator.parts.next()) |part| {
            const name = std.mem.trim(u8, part, " \t");
            if (name.len > 0) return name;
        }
        return null;
    }

    pub fn count(iterator: Names) usize {
        var rest = iterator;
        var found: usize = 0;
        while (rest.next()) |_| found += 1;
        return found;
    }
};

const testing = std.testing;

test split {
    var memory: std.heap.ArenaAllocator = .init(testing.allocator);
    defer memory.deinit();
    for ([_]struct { []const u8, []const []const u8 }{
        .{ "", &.{} },
        .{ " \t ", &.{} },
        .{ "--fov 80", &.{ "--fov", "80" } },
        .{ "  --a \t --b  ", &.{ "--a", "--b" } },
        .{ "--music \"my songs/one two.ogg\" --x", &.{ "--music", "my songs/one two.ogg", "--x" } },
        // Backslashes are never special, not even before a quote.
        .{ "C:\\Games\\new\\", &.{"C:\\Games\\new\\"} },
        .{ "\"C:\\My Mods\\\" next", &.{ "C:\\My Mods\\", "next" } },
        .{ "\\\\server\\share", &.{"\\\\server\\share"} },
        // Quotes can stand in the middle of an argument, and hold nothing.
        .{ "C:\\\"My Mods\"\\one", &.{"C:\\My Mods\\one"} },
        .{ "\"\"", &.{""} },
        .{ "a \"\" b", &.{ "a", "", "b" } },
        .{ "\"say \"\"hi\"\" now\"", &.{"say \"hi\" now"} },
        .{ "\"\"\"\"", &.{"\""} },
        // What a shell would read.
        .{ "a'b c' $HOME %PATH% | > x & ; `y` * ^z", &.{ "a'b", "c'", "$HOME", "%PATH%", "|", ">", "x", "&", ";", "`y`", "*", "^z" } },
        .{ "Jeu\u{e9} \u{1F680}", &.{ "Jeu\u{e9}", "\u{1F680}" } },
    }) |case| {
        const text, const expected = case;
        try testing.expectEqualDeep(expected, try split(memory.allocator(), text));
        try testing.expect(!hasOpenQuote(text));
    }
    for ([_][]const u8{ "\"", "a \"b c", "\"a\"\"" }) |text| {
        try testing.expectError(error.OpenQuote, split(memory.allocator(), text));
        try testing.expect(hasOpenQuote(text));
    }
}

test names {
    var given = names(" one.hog,two three ,, \t,C:\\Mods\\four");
    try testing.expectEqual(3, given.count());
    for ([_][]const u8{ "one.hog", "two three", "C:\\Mods\\four" }) |name| try testing.expectEqualStrings(name, given.next().?);
    try testing.expectEqual(null, given.next());
    try testing.expectEqual(0, names(" , ").count());
}
