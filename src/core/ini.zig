//! INI files, read and changed without losing anything: `[Section]` headings and `Key=Value` lines,
//! with `;` and `#` starting comments. A change touches the lines of the key it changes, and leaves
//! the rest of the file as it was, byte for byte: the order, the layout, the comments, and the keys
//! and sections the launcher doesn't know. Sections and keys match in any case.

const std = @import("std");
const Allocator = std.mem.Allocator;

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

    /// The names of the file's sections in its order, until the next change. A name comes again where
    /// the file gives its heading again.
    pub fn sections(document: *const Document) Sections {
        return .{ .lines = std.mem.splitScalar(u8, document.bytes.items, '\n') };
    }

    pub const Sections = struct {
        lines: std.mem.SplitIterator(u8, .scalar),

        pub fn next(iterator: *Sections) ?[]const u8 {
            while (iterator.lines.next()) |whole| {
                const line = std.mem.trim(u8, withoutMark(whole), " \t\r");
                if (line.len > 0 and line[0] == '[') return heading(line) orelse continue;
            }
            return null;
        }
    };

    /// The value of `key` in `section`, until the next change. The first one counts where the file
    /// gives several.
    pub fn get(document: *const Document, section: []const u8, key: []const u8) ?[]const u8 {
        const found = document.find(section, key).entry orelse return null;
        return found.value;
    }

    /// Gives `key` in `section` the value `value`, adding the key, and the section, where the file
    /// doesn't have them.
    pub fn set(document: *Document, section: []const u8, key: []const u8, value: []const u8) SetError!void {
        if (!isPlain(section) or std.mem.findScalar(u8, section, ']') != null) return error.Unwritable;
        if (!isPlain(key) or key.len == 0 or std.mem.findScalar(u8, key, '=') != null) return error.Unwritable;
        if (std.mem.findScalar(u8, ";#[", key[0]) != null) return error.Unwritable;
        if (!isPlain(value)) return error.Unwritable;

        const place = document.find(section, key);
        if (place.entry) |entry| {
            if (std.mem.eql(u8, entry.value, value)) return;
            const written = try std.fmt.allocPrint(document.gpa, "{s}={s}", .{ entry.key, value });
            defer document.gpa.free(written);
            return document.bytes.replaceRange(document.gpa, entry.start, entry.end - entry.start, written);
        }

        const newline = document.lineEnding();
        const at = place.section_end orelse document.bytes.items.len;
        const unfinished = at > 0 and document.bytes.items[at - 1] != '\n';
        const before = if (unfinished) newline else "";
        const written = if (place.section_end != null)
            try std.fmt.allocPrint(document.gpa, "{s}{s}={s}{s}", .{ before, key, value, newline })
        else
            try std.fmt.allocPrint(document.gpa, "{s}{s}[{s}]{s}{s}={s}{s}", .{ before, if (at > 0) newline else "", section, newline, key, value, newline });
        defer document.gpa.free(written);
        try document.bytes.insertSlice(document.gpa, at, written);
    }

    /// Takes `key` out of `section`, every time the file gives it.
    pub fn remove(document: *Document, section: []const u8, key: []const u8) Allocator.Error!void {
        while (document.find(section, key).entry) |entry| {
            try document.bytes.replaceRange(document.gpa, entry.start, entry.next - entry.start, "");
        }
    }

    /// Takes `section` out, every time the file gives it: its heading, its keys, and what is between
    /// them. The comments after its last key stay, since they may be about the section that follows.
    pub fn removeSection(document: *Document, section: []const u8) Allocator.Error!void {
        std.debug.assert(section.len > 0);
        while (document.findSection(section)) |found| {
            const start = found.start;
            const end = found.end;
            try document.bytes.replaceRange(document.gpa, start, end - start, "");
            // At the end of the file, the blank lines were between the section and the one before.
            if (start < document.bytes.items.len) continue;
            const kept = std.mem.trimEnd(u8, document.bytes.items, " \t\r\n").len;
            const line_end = std.mem.findScalarPos(u8, document.bytes.items, kept, '\n') orelse continue;
            document.bytes.shrinkRetainingCapacity(if (kept == 0) 0 else line_end + 1);
        }
    }

    /// Where the first part of the file with the heading `section` starts and ends: after the blank
    /// lines that follow its last key.
    fn findSection(document: *const Document, section: []const u8) ?struct { start: usize, end: usize } {
        const bytes = document.bytes.items;
        var found: ?usize = null;
        var end: usize = 0;
        // Whether only blank lines came since the last key.
        var blank = true;
        var start: usize = bytes.len - withoutMark(bytes).len;
        while (start < bytes.len) {
            const next = if (std.mem.findScalarPos(u8, bytes, start, '\n')) |at| at + 1 else bytes.len;
            const line = std.mem.trim(u8, bytes[start..next], " \t\r\n");
            defer start = next;
            const name = if (line.len > 0 and line[0] == '[') heading(line) else null;
            if (name) |given| {
                if (found != null) break;
                if (!std.ascii.eqlIgnoreCase(given, section)) continue;
                found = start;
                end = next;
                blank = true;
            } else if (line.len == 0) {
                if (blank) end = next;
            } else if (line[0] == ';' or line[0] == '#') {
                blank = false;
            } else {
                blank = true;
                end = next;
            }
        }
        return .{ .start = found orelse return null, .end = end };
    }

    const Entry = struct {
        key: []const u8,
        value: []const u8,
        /// Where the line starts, where it ends without its line ending, and where the next starts.
        start: usize,
        end: usize,
        next: usize,
    };

    const Place = struct {
        entry: ?Entry = null,
        /// Where a key added to the section goes: after the last line that isn't blank of the first
        /// part of the file with the section's heading. Null when no heading names the section.
        section_end: ?usize = null,
    };

    fn find(document: *const Document, section: []const u8, key: []const u8) Place {
        const bytes = document.bytes.items;
        var place: Place = .{};
        const first = bytes.len - withoutMark(bytes).len;
        // The keys above the first heading belong to the section named "".
        var inside = section.len == 0;
        var first_part = inside;
        if (inside) place.section_end = first;
        var start: usize = first;
        while (start < bytes.len) {
            const next = if (std.mem.findScalarPos(u8, bytes, start, '\n')) |at| at + 1 else bytes.len;
            const end = start + std.mem.trimEnd(u8, bytes[start..next], "\r\n").len;
            const line = std.mem.trim(u8, bytes[start..end], " \t");
            defer start = next;
            if (line.len == 0) continue;
            if (line[0] == '[') {
                inside = std.ascii.eqlIgnoreCase(heading(line) orelse continue, section);
                first_part = inside and place.section_end == null;
                if (first_part) place.section_end = next;
                continue;
            }
            if (first_part) place.section_end = next;
            if (!inside or line[0] == ';' or line[0] == '#') continue;
            const equals = std.mem.findScalar(u8, line, '=') orelse continue;
            const name = std.mem.trim(u8, line[0..equals], " \t");
            if (!std.ascii.eqlIgnoreCase(name, key)) continue;
            place.entry = .{
                .key = name,
                .value = std.mem.trim(u8, line[equals + 1 ..], " \t"),
                .start = start,
                .end = end,
                .next = next,
            };
            return place;
        }
        return place;
    }

    fn lineEnding(document: *const Document) []const u8 {
        const at = std.mem.findScalar(u8, document.bytes.items, '\n') orelse return "\n";
        return if (at > 0 and document.bytes.items[at - 1] == '\r') "\r\n" else "\n";
    }
};

/// The section a line that starts with `[` names, or null when nothing closes it.
pub fn heading(line: []const u8) ?[]const u8 {
    const close = std.mem.findScalar(u8, line, ']') orelse return null;
    return std.mem.trim(u8, line[1..close], " \t");
}

/// `bytes` without the byte order mark that some editors start a file with, which is no part of its
/// first line.
fn withoutMark(bytes: []const u8) []const u8 {
    return if (std.mem.startsWith(u8, bytes, "\xEF\xBB\xBF")) bytes[3..] else bytes;
}

/// Whether `word` stays the same once written on a line and read back.
fn isPlain(word: []const u8) bool {
    return std.mem.findAny(u8, word, "\r\n\x00") == null and std.mem.trim(u8, word, " \t").len == word.len;
}

const testing = std.testing;

const sample =
    \\; The player's own note.
    \\[Launcher]
    \\  Color = teal
    \\Later=kept
    \\
    \\[Unknown]
    \\Color=red
    \\
;

test "a value is read from its section, in any case" {
    var document: Document = try .parse(testing.allocator, sample);
    defer document.deinit();
    try testing.expectEqualStrings("teal", document.get("launcher", "COLOR").?);
    try testing.expectEqualStrings("red", document.get("Unknown", "Color").?);
    try testing.expectEqual(null, document.get("Launcher", "Missing"));
    try testing.expectEqual(null, document.get("Missing", "Color"));
}

test "the sections are listed in the file's order" {
    var document: Document = try .parse(testing.allocator, "\xEF\xBB\xBF[A]\r\nx=1\r\n; [no]\r\n [ B b ] \r\n[broken\r\n[a]");
    defer document.deinit();
    var sections = document.sections();
    for ([_][]const u8{ "A", "B b", "a" }) |name| try testing.expectEqualStrings(name, sections.next().?);
    try testing.expectEqual(null, sections.next());
}

test "changing a value changes its line alone" {
    var document: Document = try .parse(testing.allocator, sample);
    defer document.deinit();
    try document.set("Launcher", "Color", "blue");
    try testing.expectEqualStrings(
        \\; The player's own note.
        \\[Launcher]
        \\Color=blue
        \\Later=kept
        \\
        \\[Unknown]
        \\Color=red
        \\
    , document.text());
}

test "setting a value to what it is changes nothing" {
    var document: Document = try .parse(testing.allocator, sample);
    defer document.deinit();
    try document.set("Launcher", "Color", "teal");
    try testing.expectEqualStrings(sample, document.text());
}

test "a new key goes at the end of its section, before the blank lines" {
    var document: Document = try .parse(testing.allocator, sample);
    defer document.deinit();
    try document.set("Launcher", "Size", "2");
    try testing.expectEqualStrings(
        \\; The player's own note.
        \\[Launcher]
        \\  Color = teal
        \\Later=kept
        \\Size=2
        \\
        \\[Unknown]
        \\Color=red
        \\
    , document.text());
}

test "a new section goes at the end of the file" {
    var document: Document = try .parse(testing.allocator, "[A]\nx=1");
    defer document.deinit();
    try document.set("B", "y", "2");
    try testing.expectEqualStrings("[A]\nx=1\n\n[B]\ny=2\n", document.text());

    var empty: Document = .init(testing.allocator);
    defer empty.deinit();
    try empty.set("A", "x", "1");
    try testing.expectEqualStrings("[A]\nx=1\n", empty.text());
}

test "the file's own line endings are kept" {
    var document: Document = try .parse(testing.allocator, "[A]\r\nx=1\r\n");
    defer document.deinit();
    try document.set("A", "x", "2");
    try document.set("A", "y", "3");
    try document.set("B", "z", "4");
    try testing.expectEqualStrings("[A]\r\nx=2\r\ny=3\r\n\r\n[B]\r\nz=4\r\n", document.text());
}

test "a byte order mark is kept, and hides nothing" {
    var document: Document = try .parse(testing.allocator, "\xEF\xBB\xBF[A]\nx=1\n");
    defer document.deinit();
    try document.set("A", "x", "2");
    try testing.expectEqualStrings("\xEF\xBB\xBF[A]\nx=2\n", document.text());
}

test "a key can be removed" {
    var document: Document = try .parse(testing.allocator, sample);
    defer document.deinit();
    try document.remove("Launcher", "color");
    try document.remove("Launcher", "missing");
    try testing.expectEqual(null, document.get("Launcher", "Color"));
    try testing.expectEqualStrings("kept", document.get("Launcher", "Later").?);
    try testing.expectEqualStrings("red", document.get("Unknown", "Color").?);
}

test "a section can be removed, and the rest stays as it was" {
    var document: Document = try .parse(testing.allocator, "\xEF\xBB\xBF[A]\r\nx=1\r\n\r\n; a's\r\n[D]\r\n\r\n[B]\r\n; b's\r\ny=2\r\n\r\n; c's\r\n[C]\r\nz=3\r\n\r\n[b]\r\ny=4");
    defer document.deinit();
    try document.removeSection("B");
    try testing.expectEqualStrings("\xEF\xBB\xBF[A]\r\nx=1\r\n\r\n; a's\r\n[D]\r\n\r\n; c's\r\n[C]\r\nz=3\r\n", document.text());
    try document.removeSection("missing");
    try document.removeSection("D");
    try document.removeSection("A");
    try testing.expectEqualStrings("\xEF\xBB\xBF; a's\r\n; c's\r\n[C]\r\nz=3\r\n", document.text());
}

test "removing a section that was added gives the file back" {
    for ([_][]const u8{ "", sample }) |text| {
        var document: Document = try .parse(testing.allocator, text);
        defer document.deinit();
        try document.set("New", "x", "1");
        try document.set("New", "y", "2");
        try document.removeSection("New");
        try testing.expectEqualStrings(text, document.text());
    }
}

test "what wouldn't read back the same is refused" {
    var document: Document = .init(testing.allocator);
    defer document.deinit();
    try testing.expectError(error.Unwritable, document.set("A", "x", "one\n[B]"));
    try testing.expectError(error.Unwritable, document.set("A", "x", " padded"));
    try testing.expectError(error.Unwritable, document.set("A", "x=y", "1"));
    try testing.expectError(error.Unwritable, document.set("A", ";x", "1"));
    try testing.expectError(error.Unwritable, document.set("A", "", "1"));
    try testing.expectError(error.Unwritable, document.set("A]", "x", "1"));
    try testing.expectEqualStrings("", document.text());
    // A value may hold what starts a comment elsewhere, and an equals sign.
    try document.set("A", "x", "C:\\Games\\a;b=c");
    try testing.expectEqualStrings("C:\\Games\\a;b=c", document.get("A", "x").?);
}
