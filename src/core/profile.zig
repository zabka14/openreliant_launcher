//! A game's settings file in the form Windows gave them, read and changed by the rules OpenReliant
//! has for them, so that the launcher and the game always read the same file the same way. A change
//! touches one line, and leaves the rest of the file byte for byte.
//!
//! These aren't the rules of the launcher's own file (`ini.zig`): there are no comments, so
//! `; a=b` is a key called `; a`; a byte order mark is part of the first line, and hides a section
//! there; the first section of a name and the first line of a key count alone; and a value may
//! stand between quotes.

const std = @import("std");
const Allocator = std.mem.Allocator;

const ini = @import("ini.zig");

pub const SetError = Allocator.Error || error{
    /// The section, the key or the value can't be written so that it reads back the same.
    Unwritable,
};

pub const Document = struct {
    gpa: Allocator,
    bytes: std.ArrayList(u8) = .empty,

    /// An empty file.
    pub fn init(gpa: Allocator) Document {
        return .{ .gpa = gpa };
    }

    /// The file whose contents are `source`, which is copied.
    pub fn parse(gpa: Allocator, source: []const u8) Allocator.Error!Document {
        var document: Document = .init(gpa);
        try document.bytes.appendSlice(gpa, source);
        return document;
    }

    pub fn deinit(document: *Document) void {
        document.bytes.deinit(document.gpa);
        document.* = undefined;
    }

    /// The file's contents, until the next change.
    pub fn text(document: *const Document) []const u8 {
        return document.bytes.items;
    }

    /// The value of `key` in `section`, until the next change.
    pub fn get(document: *const Document, section: []const u8, key: []const u8) ?[]const u8 {
        const found = document.find(section, key).entry orelse return null;
        return found.value;
    }

    /// Gives `key` in `section` the value `value`, adding the key, and the section, where the file
    /// doesn't have them. A line that has this value already stays as it is.
    pub fn set(document: *Document, section: []const u8, key: []const u8, value: []const u8) SetError!void {
        if (!isPlain(section) or std.mem.findScalar(u8, section, ']') != null) return error.Unwritable;
        if (!isKey(key)) return error.Unwritable;
        if (!isOneLine(value)) return error.Unwritable;
        const place = document.find(section, key);
        if (place.entry) |entry| if (std.mem.eql(u8, entry.value, value)) return;

        const gpa = document.gpa;
        const quote = if (std.mem.eql(u8, unquoted(value), value)) "" else "\"";
        const line = try std.mem.concat(gpa, u8, &.{ key, "=", quote, value, quote });
        defer gpa.free(line);
        if (place.entry) |entry| return document.bytes.replaceRange(gpa, entry.start, entry.end - entry.start, line);

        const newline = document.lineEnding();
        const bytes = document.bytes.items;
        const written = if (place.section_end == null) written: {
            const separate = if (bytes.len > 0 and bytes[bytes.len - 1] != '\n') newline else "";
            break :written try std.mem.concat(gpa, u8, &.{ separate, "[", section, "]", newline, line, newline });
        } else try std.mem.concat(gpa, u8, &.{ newline, line });
        defer gpa.free(written);
        try document.bytes.insertSlice(gpa, place.section_end orelse bytes.len, written);
    }

    /// Takes the line of `key` out of `section`. The section's heading stays.
    pub fn remove(document: *Document, section: []const u8, key: []const u8) Allocator.Error!void {
        const entry = document.find(section, key).entry orelse return;
        try document.bytes.replaceRange(document.gpa, entry.start, entry.next - entry.start, "");
    }

    /// The lines of `section` that have a key, in the file's order, until the next change. A key may
    /// come again, and the first one counts.
    pub fn entries(document: *const Document, section: []const u8) Entries {
        return .{ .bytes = document.bytes.items, .section = section };
    }

    pub const Entry = struct {
        key: []const u8,
        value: []const u8,
        /// Where the line starts, where it ends without its line ending, and where the next starts.
        start: usize,
        end: usize,
        next: usize,
    };

    pub const Entries = struct {
        bytes: []const u8,
        section: []const u8,
        at: usize = 0,
        /// The end of the section's last line that isn't blank, once its heading is found.
        section_end: ?usize = null,

        pub fn next(found: *Entries) ?Entry {
            while (found.at < found.bytes.len) {
                const start = found.at;
                const after = if (std.mem.findScalarPos(u8, found.bytes, start, '\n')) |at| at + 1 else found.bytes.len;
                found.at = after;
                const end = start + std.mem.trimEnd(u8, std.mem.trimEnd(u8, found.bytes[start..after], "\n"), "\r").len;
                const line = std.mem.trim(u8, found.bytes[start..end], " \t");
                if (line.len == 0) continue;
                if (line[0] == '[') {
                    const name = ini.heading(line) orelse continue;
                    if (found.section_end != null) {
                        found.at = found.bytes.len;
                    } else if (std.ascii.eqlIgnoreCase(name, found.section)) found.section_end = end;
                    continue;
                }
                if (found.section_end == null) continue;
                found.section_end = end;
                const key, const value = std.mem.cutScalar(u8, line, '=') orelse continue;
                return .{
                    .key = std.mem.trimEnd(u8, key, " \t"),
                    .value = unquoted(value),
                    .start = start,
                    .end = end,
                    .next = after,
                };
            }
            return null;
        }
    };

    fn find(document: *const Document, section: []const u8, key: []const u8) struct { entry: ?Entry, section_end: ?usize } {
        var lines = document.entries(section);
        while (lines.next()) |entry| if (std.ascii.eqlIgnoreCase(entry.key, key)) {
            return .{ .entry = entry, .section_end = lines.section_end };
        };
        return .{ .entry = null, .section_end = lines.section_end };
    }

    fn lineEnding(document: *const Document) []const u8 {
        const at = std.mem.findScalar(u8, document.bytes.items, '\n') orelse return "\r\n";
        return if (at > 0 and document.bytes.items[at - 1] == '\r') "\r\n" else "\n";
    }
};

/// The value that `written`, the text after an equals sign, stands for.
fn unquoted(written: []const u8) []const u8 {
    const value = std.mem.trim(u8, written, " \t");
    if (value.len < 2 or value[0] != value[value.len - 1]) return value;
    return switch (value[0]) {
        '"', '\'' => value[1 .. value.len - 1],
        else => value,
    };
}

fn isOneLine(words: []const u8) bool {
    return std.mem.findAny(u8, words, "\r\n\x00") == null;
}

/// Whether `name` can be a key: one that can't wouldn't read back the same.
pub fn isKey(name: []const u8) bool {
    return isPlain(name) and name.len > 0 and name[0] != '[' and std.mem.findScalar(u8, name, '=') == null;
}

/// Whether a name stays the same once written on a line and read back.
fn isPlain(name: []const u8) bool {
    return isOneLine(name) and std.mem.trim(u8, name, " \t").len == name.len;
}

const testing = std.testing;

/// Shaped like the file a game leaves, with keys of the player's own and of later versions.
const sample =
    "[Sound]\r\nLoud=127\r\n  Music = 80 \r\n; Music=3\r\n\r\n" ++
    "[Device]\r\nGlow=110\r\nXres=640\r\n\r\n" ++
    "[Later]\r\nSomeKey = \"kept as it is\"\r\n\r\n" ++
    "[sound]\r\nMusic=1\r\nQuiet=2\r\n" ++
    "[Names]\r\nname00=J\xf6rg\r\n";

fn expectChange(source: []const u8, section: []const u8, key: []const u8, value: []const u8, expected: []const u8) !void {
    var document: Document = try .parse(testing.allocator, source);
    defer document.deinit();
    try document.set(section, key, value);
    try testing.expectEqualStrings(expected, document.text());
    try testing.expectEqualStrings(value, document.get(section, key).?);
}

test "the first section of a name and the first line of a key count" {
    var document: Document = try .parse(testing.allocator, "Loud=0\n[Sound] ; words\nLoud=1\nloud=2\nno equals\n[broken\n[Other]\nLoud=3\n[SOUND]\nLoud=4\nQuiet=5\n");
    defer document.deinit();
    try testing.expectEqualStrings("1", document.get("sound", "LOUD").?);
    try testing.expectEqualStrings("3", document.get("Other", "Loud").?);
    try testing.expectEqual(null, document.get("Sound", "Quiet"));
    try testing.expectEqual(null, document.get("", "Loud"));
    try testing.expectEqual(null, document.get("Missing", "Loud"));
}

test "a value loses the spaces around it and one pair of quotes" {
    for ([_][2][]const u8{
        .{ "a = 1 ", "1" },              .{ "a=\t\" 1 \"\r", " 1 " },
        .{ "a='1'", "1" },               .{ "a=\"1'", "\"1'" },
        .{ "a=\"", "\"" },               .{ "a=\"\"1\"\"", "\"1\"" },
        .{ "a=b=c", "b=c" },             .{ "a=", "" },
        .{ "a=1 ; words", "1 ; words" },
    }) |case| {
        const line, const expected = case;
        const source = try std.mem.concat(testing.allocator, u8, &.{ "[S]\n", line, "\n" });
        defer testing.allocator.free(source);
        var document: Document = try .parse(testing.allocator, source);
        defer document.deinit();
        try testing.expectEqualStrings(expected, document.get("S", "a").?);
    }
}

test "there are no comments, and a byte order mark hides the first section" {
    var document: Document = try .parse(testing.allocator, "\xEF\xBB\xBF[A]\n; x=1\n[B]\n; x=2\n#y=3\n");
    defer document.deinit();
    try testing.expectEqual(null, document.get("A", "; x"));
    try testing.expectEqualStrings("2", document.get("B", "; x").?);
    try testing.expectEqualStrings("3", document.get("B", "#y").?);
    // What is written goes where the game finds it, with the first section left alone.
    try document.set("A", "x", "4");
    try testing.expectEqualStrings("\xEF\xBB\xBF[A]\n; x=1\n[B]\n; x=2\n#y=3\n[A]\nx=4\n", document.text());
}

test "a change touches the key's line alone" {
    try expectChange(sample, "Sound", "Music", "64", "[Sound]\r\nLoud=127\r\nMusic=64\r\n; Music=3\r\n\r\n" ++
        sample[comptime std.mem.find(u8, sample, "[Device]").?..]);
    try expectChange("[S]\na=1", "S", "a", "2", "[S]\na=2");
}

test "setting a value to what it is leaves its line as it was" {
    try expectChange(sample, "sound", "music", "80", sample);
    try expectChange(sample, "Later", "SomeKey", "kept as it is", sample);
}

test "a new key goes after the last line of its section" {
    const device_end = comptime std.mem.find(u8, sample, "Xres=640\r\n").? + "Xres=640\r\n".len;
    try expectChange(sample, "Device", "View", "1", sample[0..device_end] ++ "View=1\r\n" ++ sample[device_end..]);
    try expectChange("[S]\n\n[T]\nb=1", "S", "a", "2", "[S]\na=2\n\n[T]\nb=1");
    try expectChange("[T]\nb=1", "T", "c", "2", "[T]\nb=1\nc=2");
}

test "a new section goes at the end, with the file's line endings" {
    try expectChange(sample, "New", "a", "1", sample ++ "[New]\r\na=1\r\n");
    try expectChange("[S]\na=1", "New", "a", "1", "[S]\na=1\n[New]\na=1\n");
    // Windows' own where the file has none.
    try expectChange("", "New", "a", "1", "[New]\r\na=1\r\n");
    try expectChange("[S]", "S", "a", "1", "[S]\r\na=1");
}

test "a value that would lose its spaces or its quotes goes between quotes" {
    try expectChange("", "S", "a", " 1 ", "[S]\r\na=\" 1 \"\r\n");
    try expectChange("", "S", "a", "'1'", "[S]\r\na=\"'1'\"\r\n");
    try expectChange("", "S", "a", "\"", "[S]\r\na=\"\r\n");
}

test "a key that is removed takes its line alone" {
    var document: Document = try .parse(testing.allocator, "[S]\r\na=1\r\nA=2\r\n\r\n[T]\r\na=3");
    defer document.deinit();
    try document.remove("S", "a");
    try testing.expectEqualStrings("[S]\r\nA=2\r\n\r\n[T]\r\na=3", document.text());
    try document.remove("S", "missing");
    try document.remove("T", "a");
    try testing.expectEqualStrings("[S]\r\nA=2\r\n\r\n[T]\r\n", document.text());
}

test "the entries of a section come in the file's order, until its next heading" {
    var document: Document = try .parse(testing.allocator, "[Mods]\nb.hog=1\n\nwords\n a = 0\nb.hog=0\n[Other]\nx=1\n[Mods]\nc=1\n");
    defer document.deinit();
    var entries = document.entries("mods");
    for ([_][2][]const u8{ .{ "b.hog", "1" }, .{ "a", "0" }, .{ "b.hog", "0" } }) |expected| {
        const entry = entries.next().?;
        try testing.expectEqualStrings(expected[0], entry.key);
        try testing.expectEqualStrings(expected[1], entry.value);
    }
    try testing.expectEqual(null, entries.next());
    var none = document.entries("Missing");
    try testing.expectEqual(null, none.next());
}

test "what wouldn't read back the same is refused" {
    var document: Document = .init(testing.allocator);
    defer document.deinit();
    for ([_][3][]const u8{
        .{ "S", "a", "1\n[T]" }, .{ "S", "a", "1\r" }, .{ "S", "a=b", "1" }, .{ "S", " a", "1" },
        .{ "S", "[a", "1" },     .{ "S", "", "1" },    .{ "S]", "a", "1" },  .{ "S ", "a", "1" },
        .{ "S", "a\n", "1" },
    }) |case| try testing.expectError(error.Unwritable, document.set(case[0], case[1], case[2]));
    try testing.expectEqualStrings("", document.text());
}
