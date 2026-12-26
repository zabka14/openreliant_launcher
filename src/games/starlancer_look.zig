//! The look of StarLancer's original installer, on disc 1: pictures, sounds and a layout, in the
//! resources of the library that its setup program used. The library is read as data, and never
//! loaded or run.
//!
//! The names were seen on the French disc 1 alone. **Unverified:** that the other releases have them.
//! A disc without them leaves the launcher as it is.

const std = @import("std");

const look = @import("../core/look.zig");
const Color = look.Color;
const Placements = look.Placements;
const Rect = look.Rect;
const Scene = look.Scene;
const Slot = look.Slot;

pub const described: look.Description = .{
    .medium = 0,
    .library = "SETUPENU.DLL",
    .pictures = "PNG",
    .backgrounds = backgrounds,
    .buttons = "BUTTON_MAIN",
    .button_size = button_size,
    .clear = .{ 255, 0, 255 },
    .click = "BUTTONCLICK.WAV",
    .music = "500.WAV",
    .layout = .{ .kind = "TEXT", .name = "LAYOUTFILE" },
    .place = place,
};

const backgrounds: std.EnumArray(Scene, []const u8) = .init(.{
    .home = "SCREEN_AUTORUN",
    .prepare = "SCREEN_INSTALL",
    .installing = "SCREEN_FILECOPY",
    .installed = "SCREEN_COMPLETE",
    .other = "SCREEN_WELCOME",
});

const button_size = [2]u32{ 155, 50 };

/// The size of the backgrounds, which the layout counts in.
const page_width = 640;
const page_height = 480;

/// Reads the layout.
///
/// **Unverified:** the form of this text. What is known is that it gives, page by page, the
/// background, the rectangles of the texts, the places of the buttons, and the colours. This reader
/// takes only what a line says without doubt, whatever stands between its words and numbers:
///
/// - a line with the name of a background starts its page. What stands between a `[` line and the
///   background's isn't used;
/// - a line with four numbers is a rectangle, of the slot that a word in it is for: a title, a text,
///   the progress or a button. A button can have two numbers, its place;
/// - a line with three numbers up to 255 and the word "color" or "colour" is a colour, of the title or
///   of a text;
/// - whether a rectangle is two corners, or a corner and a size, is told by the ones that can only be
///   one of them. When none tells, or when they disagree, no rectangle is used.
///
/// A slot without a rectangle has the neutral look's own place.
fn place(text: []const u8) Placements {
    const form: ?Form = .of(text);
    var pages: Pages = .{ .text = text };
    var placements: Placements = .initFill(.{});
    while (pages.next()) |line| {
        const scene = line.scene orelse continue;
        const placement = placements.getPtr(scene);
        const slot = slotOf(line.text) orelse continue;
        const numbers: Numbers = .of(line.text);
        switch (numbers.count) {
            3 => if (hasWord(line.text, "color") or hasWord(line.text, "colour")) {
                const color = numbers.color() orelse continue;
                switch (slot) {
                    .title => if (placement.title == null) {
                        placement.title = color;
                    },
                    .text => if (placement.text == null) {
                        placement.text = color;
                    },
                    .content, .progress, .buttons => {},
                }
            },
            2, 4 => {
                const rect = numbers.rect(slot, form orelse continue) orelse continue;
                const known = placement.slots.getPtr(slot);
                // A page has several texts and buttons, whose slot holds them all.
                known.* = if (known.*) |other| around(other, rect) else rect;
            },
            else => {},
        }
    }
    return placements;
}

/// The lines of the layout, with the page each is in.
const Pages = struct {
    text: []const u8,
    /// The scene that the launcher has for the page, if any.
    scene: ?Scene = null,

    const Line = struct { text: []const u8, scene: ?Scene };

    /// The next line that isn't a page's start.
    fn next(pages: *Pages) ?Line {
        while (pages.text.len > 0) {
            const end = std.mem.findAny(u8, pages.text, "\r\n") orelse pages.text.len;
            const line = std.mem.trim(u8, pages.text[0..end], " \t");
            pages.text = pages.text[@min(end + 1, pages.text.len)..];
            if (line.len == 0) continue;
            const background = backgroundIn(line);
            if (line[0] == '[' or background != null) {
                pages.scene = if (background) |name| sceneOf(name) else null;
                continue;
            }
            return .{ .text = line, .scene = pages.scene };
        }
        return null;
    }

    /// The name of a background in `line`, of the ones the launcher uses or not.
    fn backgroundIn(line: []const u8) ?[]const u8 {
        var words = wordsOf(line);
        while (words.next()) |word| if (std.ascii.startsWithIgnoreCase(word, "SCREEN_")) return word;
        return null;
    }

    fn sceneOf(name: []const u8) ?Scene {
        for (std.enums.values(Scene)) |scene| if (std.ascii.eqlIgnoreCase(backgrounds.get(scene), name)) return scene;
        return null;
    }
};

const separators = blk: {
    var list: []const u8 = "";
    for (0..256) |byte| if (!std.ascii.isAlphanumeric(byte) and byte != '_') {
        list = list ++ .{@as(u8, byte)};
    };
    break :blk list;
};

fn wordsOf(line: []const u8) std.mem.TokenIterator(u8, .any) {
    return std.mem.tokenizeAny(u8, line, separators);
}

fn hasWord(line: []const u8, part: []const u8) bool {
    return std.ascii.findIgnoreCase(line, part) != null;
}

fn slotOf(line: []const u8) ?Slot {
    for ([_]struct { []const u8, Slot }{ .{ "progress", .progress }, .{ "button", .buttons }, .{ "title", .title }, .{ "text", .text } }) |known| {
        const word, const slot = known;
        if (hasWord(line, word)) return slot;
    }
    return null;
}

/// The numbers of a line that aren't part of a word.
const Numbers = struct {
    values: [4]i32 = undefined,
    /// More than 4 when there are too many to be any of what is known.
    count: usize = 0,

    fn of(line: []const u8) Numbers {
        var numbers: Numbers = .{};
        var words = wordsOf(line);
        while (words.next()) |word| {
            const value = std.fmt.parseInt(i32, word, 10) catch continue;
            // The sign was taken for what splits words.
            const at = @intFromPtr(word.ptr) - @intFromPtr(line.ptr);
            const negative = at > 0 and line[at - 1] == '-';
            if (numbers.count < numbers.values.len) numbers.values[numbers.count] = if (negative) -value else value;
            numbers.count += 1;
        }
        return numbers;
    }

    fn color(numbers: Numbers) ?Color {
        var result: Color = undefined;
        for (&result, numbers.values[0..3]) |*part, value| part.* = std.math.cast(u8, value) orelse return null;
        return result;
    }

    /// The rectangle that the numbers are for `slot`, when it is one in the page.
    fn rect(numbers: Numbers, slot: Slot, form: Form) ?Rect {
        const v = numbers.values;
        const width, const height = if (numbers.count == 2) size: {
            if (slot != .buttons) return null;
            break :size .{ button_size[0], button_size[1] };
        } else switch (form) {
            .corners => .{ @as(i64, v[2]) - v[0], @as(i64, v[3]) - v[1] },
            .size => .{ v[2], v[3] },
        };
        if (!fits(v[0], v[1], width, height)) return null;
        return .{ .x = @floatFromInt(v[0]), .y = @floatFromInt(v[1]), .width = @floatFromInt(width), .height = @floatFromInt(height) };
    }
};

fn fits(x: i64, y: i64, width: i64, height: i64) bool {
    return x >= 0 and y >= 0 and width > 0 and height > 0 and x + width <= page_width and y + height <= page_height;
}

/// What the four numbers of a rectangle are.
const Form = enum {
    /// Left, top, right and bottom.
    corners,
    /// Left, top, width and height.
    size,

    /// The one that the rectangles of `text` can only be, or null when it isn't told.
    fn of(text: []const u8) ?Form {
        var known: ?Form = null;
        var pages: Pages = .{ .text = text };
        while (pages.next()) |line| {
            if (slotOf(line.text) == null) continue;
            const numbers: Numbers = .of(line.text);
            if (numbers.count != 4) continue;
            const v = numbers.values;
            const corners = fits(v[0], v[1], @as(i64, v[2]) - v[0], @as(i64, v[3]) - v[1]);
            const size = fits(v[0], v[1], v[2], v[3]);
            if (corners == size) continue;
            const told: Form = if (corners) .corners else .size;
            if (known) |other| if (other != told) return null;
            known = told;
        }
        return known;
    }
};

fn around(a: Rect, b: Rect) Rect {
    const x = @min(a.x, b.x);
    const y = @min(a.y, b.y);
    return .{ .x = x, .y = y, .width = @max(a.x + a.width, b.x + b.width) - x, .height = @max(a.y + a.height, b.y + b.height) - y };
}

const testing = std.testing;

// Made up for the tests: the original's form isn't known.
const corners_layout =
    \\[Page1]
    \\Background = SCREEN_AUTORUN
    \\Title = 20, 10, 620, 60
    \\TextColor = 200, 210, 220
    \\Text = 20 70 620 200
    \\Button1 = 400, 300
    \\Button2 = 400, 360
    \\[Page2]
    \\Background = SCREEN_LICENSE
    \\Title = 1, 2, 300, 40
    \\[Page3]
    \\SCREEN_FILECOPY
    \\TitleColour(255, 255, 0)
    \\ProgressRect(20, 400, 600, 420)
    \\Text = 20, 70, 9999, 200
    \\Text = 20, 70, 100
    \\
;

test place {
    const placements = place(corners_layout);
    const home = placements.get(.home);
    try testing.expectEqual(Rect{ .x = 20, .y = 10, .width = 600, .height = 50 }, home.slots.get(.title).?);
    try testing.expectEqual(Rect{ .x = 20, .y = 70, .width = 600, .height = 130 }, home.slots.get(.text).?);
    // One place for all the buttons.
    try testing.expectEqual(Rect{ .x = 400, .y = 300, .width = 155, .height = 110 }, home.slots.get(.buttons).?);
    try testing.expectEqual(null, home.slots.get(.content));
    try testing.expectEqual(Color{ 200, 210, 220 }, home.text.?);
    try testing.expectEqual(null, home.title);
    const installing = placements.get(.installing);
    try testing.expectEqual(Rect{ .x = 20, .y = 400, .width = 580, .height = 20 }, installing.slots.get(.progress).?);
    try testing.expectEqual(Color{ 255, 255, 0 }, installing.title.?);
    try testing.expectEqual(null, installing.slots.get(.text));
    for ([_]Scene{ .prepare, .installed, .other }) |scene| {
        for (std.enums.values(Slot)) |slot| try testing.expectEqual(null, placements.get(scene).slots.get(slot));
    }
}

test "rectangles are used only when the layout tells what their numbers are" {
    const start = "SCREEN_WELCOME\nTitle 10 20 100 40\n";
    // Two corners as well as a corner and a size.
    try testing.expectEqual(null, place(start).get(.other).slots.get(.title));
    const sized = place(start ++ "Text 200 300 150 60\n").get(.other).slots;
    try testing.expectEqual(Rect{ .x = 10, .y = 20, .width = 100, .height = 40 }, sized.get(.title).?);
    const cornered = place(start ++ "Text 400 300 600 460\n").get(.other).slots;
    try testing.expectEqual(Rect{ .x = 10, .y = 20, .width = 90, .height = 20 }, cornered.get(.title).?);
    const both = place(start ++ "Text 200 300 150 60\nText 400 300 600 460\n").get(.other).slots;
    try testing.expectEqual(null, both.get(.title));
}

test "a layout in another form gives nothing, and never crashes" {
    var random: std.Random.DefaultPrng = .init(26);
    const r = random.random();
    for ([_][]const u8{ "", "\n\n", "no pages at all", "\x00\xff\xfe binary", "Title 1 2 3 4", "SCREEN_WELCOME Title 1 2 3 4" }) |text| {
        for (std.enums.values(Scene)) |scene| try testing.expectEqual(null, place(text).get(scene).slots.get(.title));
    }
    for (0..5_000) |_| {
        var text: [corners_layout.len]u8 = corners_layout.*;
        for (0..r.intRangeAtMost(usize, 1, 20)) |_| text[r.uintLessThan(usize, text.len)] = if (r.boolean()) r.int(u8) else "0123456789-,[\n"[r.uintLessThan(usize, 14)];
        const placements = place(&text);
        for (std.enums.values(Scene)) |scene| for (std.enums.values(Slot)) |slot| {
            const rect = placements.get(scene).slots.get(slot) orelse continue;
            try testing.expect(rect.x >= 0 and rect.y >= 0 and rect.x + rect.width <= page_width and rect.y + rect.height <= page_height);
        };
    }
}

test "a disc with these names gives the whole look" {
    const disc_image = @import("../core/disc_image.zig");
    const resources = @import("../core/pe_resources.zig");
    const wave = @import("../core/wave.zig");
    const io = testing.io;
    var memory: std.heap.ArenaAllocator = .init(testing.allocator);
    defer memory.deinit();
    const arena = memory.allocator();
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    var members: std.ArrayList(resources.Member) = .empty;
    for (std.enums.values(Scene), 0..) |scene, index| {
        const color: Color = .{ @intCast(10 * index), 0, 0 };
        try members.append(arena, .{ .kind = "PNG", .name = backgrounds.get(scene), .data = try look.stand_in.picture(arena, page_width, page_height, color) });
    }
    try members.appendSlice(arena, &.{
        .{ .kind = "PNG", .name = "BUTTON_MAIN", .data = try look.stand_in.picture(arena, 6 * button_size[0], button_size[1], .{ 1, 2, 3 }) },
        .{ .kind = "WAVE", .name = "BUTTONCLICK.WAV", .data = wave.sample },
        .{ .kind = "WAVE", .name = "500.WAV", .data = wave.sample },
        .{ .kind = "TEXT", .name = "LAYOUTFILE", .data = corners_layout },
    });
    try tmp.dir.writeFile(io, .{ .sub_path = "one.nrg", .data = try disc_image.build(arena, .nero, &.{
        .{ .name = "SETUPENU.DLL", .data = try resources.build(arena, members.items) },
    }) });
    const path = try tmp.dir.realPathFileAlloc(io, "one.nrg", arena);

    var wardrobe: look.Wardrobe = try .init(testing.allocator, io, null, "test-game", &described, null);
    defer wardrobe.deinit();
    for (0..2_000) |_| {
        try wardrobe.update(path, true);
        if (!wardrobe.isReading()) break;
        try io.sleep(.fromMilliseconds(5), .awake);
    }
    const found = wardrobe.look.?;
    for (std.enums.values(Scene), 0..) |scene, index| {
        try testing.expectEqual(10 * index, found.backgrounds.get(scene).?.picture.rgba[0]);
    }
    try testing.expect(found.backgrounds.get(.home).?.placement.slots.get(.title) != null);
    try testing.expectEqual(button_size[0], found.button.?.width);
    try testing.expect(found.click != null and found.music != null);
}
