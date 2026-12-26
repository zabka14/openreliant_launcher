//! What a game's settings are, from its file and its description: what each is set to, what differs
//! from its default, and what the player's choices change in the file. The rules are those of the
//! engine's own settings screen, so that the two never disagree about a file.
//!
//! The original look is a line of its own, under which many settings are something else as long as
//! they have no line. Choosing a look writes it alone, and takes out the lines of the settings that
//! it sets. A setting changed after that has a line only while it differs from the look.

const std = @import("std");
const builtin = @import("builtin");
const Allocator = std.mem.Allocator;

const Version = @import("engines.zig").Version;
const fields = @import("field.zig");
const Field = fields.Field;
const Value = fields.Value;
const game_settings = @import("game_settings.zig");
const Description = game_settings.Description;
const Look = game_settings.Look;
const Setting = game_settings.Setting;
const profile = @import("profile.zig");
const Document = profile.Document;

/// What the machine can do, which the platform says.
pub const Machine = struct {
    system: std.Target.Os.Tag = builtin.os.tag,
    /// The sizes the player's display offers, in pixels, without repeats.
    sizes: []const [2]u32 = &.{},
    /// Whether the display is in HDR. Null when nothing says.
    hdr: ?bool = null,
};

pub const Sheet = struct {
    description: *const Description,
    document: *const Document,
    /// The version of the engine that plays the game. Null when it isn't known, which leaves no
    /// setting out.
    version: ?Version,

    /// What the player asks for. Its words must outlive the call alone.
    pub const Wish = union(enum) {
        set: struct { setting: *const Setting, value: Value },
        /// Puts a setting back to its default, or to what the original look makes of it.
        reset: *const Setting,
        reset_all,
        look: Look,
        /// Another key of the section that `Description.others` names.
        other: struct { key: []const u8, value: []const u8 },
    };

    pub const Reading = struct {
        /// What the game plays with, or the nearest to it that the setting offers.
        value: Value,
        refused: ?Refused = null,
    };

    /// A value of the file that the setting doesn't offer.
    pub const Refused = struct {
        written: []const u8,
        /// Whether the game uses it all the same.
        used: bool,
    };

    /// Whether the engine that plays the game knows `setting`.
    pub fn offers(sheet: Sheet, setting: *const Setting) bool {
        const since = setting.since orelse return true;
        const version = sheet.version orelse return true;
        return version.order(since) != .lt;
    }

    pub fn read(sheet: Sheet, setting: *const Setting) Reading {
        const written = sheet.document.get(setting.section, setting.key) orelse return .{ .value = sheet.unset(setting) };
        return switch (setting.understand(written)) {
            .taken => |value| .{ .value = value },
            .ignored => .{ .value = sheet.unset(setting), .refused = .{ .written = written, .used = false } },
            .past => |value| .{ .value = value, .refused = .{ .written = written, .used = true } },
        };
    }

    /// The look that lies under the settings.
    pub fn base(sheet: Sheet) Look {
        const looks = sheet.description.looks orelse return .modern;
        const written = sheet.document.get(looks.section, looks.key) orelse return .modern;
        const number = std.fmt.parseInt(i32, written, 10) catch return .modern;
        return if (number != 0) .original else .modern;
    }

    /// The look that the settings are, whatever those it leaves alone. Null when they are neither.
    pub fn look(sheet: Sheet) ?Look {
        const under = sheet.base();
        for (sheet.description.settings) |*setting| {
            if (setting.role != .owned or !sheet.offers(setting)) continue;
            const now = sheet.read(setting);
            if (now.refused) |refused| if (refused.used) return null;
            if (!now.value.eql(inLook(setting, under))) return null;
        }
        return under;
    }

    /// What `setting` is in a look that nothing changed.
    fn inLook(setting: *const Setting, wanted: Look) Value {
        return switch (wanted) {
            .modern => setting.field.default(),
            .original => setting.original orelse setting.field.default(),
        };
    }

    /// What `setting` is without a line of its own.
    fn unset(sheet: Sheet, setting: *const Setting) Value {
        return if (sheet.base() == .original and !sheet.isWoken(setting)) inLook(setting, .original) else setting.field.default();
    }

    /// Whether a line makes `setting` its default again under the original look.
    fn isWoken(sheet: Sheet, setting: *const Setting) bool {
        for (setting.original_until) |key| {
            const written = sheet.document.get(setting.section, key) orelse continue;
            for (sheet.description.settings) |*other| {
                if (!std.mem.eql(u8, other.key, key) or !std.mem.eql(u8, other.section, setting.section)) continue;
                if (other.understand(written) != .ignored) return true;
            }
        }
        return false;
    }

    /// Whether `setting` isn't what it is in the look under it, so that it can be put back.
    pub fn isChanged(sheet: Sheet, setting: *const Setting) bool {
        const now = sheet.read(setting);
        return now.refused != null or !now.value.eql(inLook(setting, sheet.base()));
    }

    /// Whether `reset_all` changes something.
    pub fn isAnyChanged(sheet: Sheet) bool {
        if (sheet.base() == .original) return true;
        for (sheet.description.settings) |*setting| if (sheet.offers(setting) and sheet.isChanged(setting)) return true;
        return false;
    }

    /// The file with what `wish` changes in it. A value that a setting doesn't take stays until the
    /// player changes that setting: by itself, by a look that owns it, or with all of them.
    pub fn apply(sheet: Sheet, gpa: Allocator, wish: Wish) profile.SetError!Document {
        var to: Document = try .parse(gpa, sheet.document.text());
        errdefer to.deinit();
        switch (wish) {
            .set => |asked| {
                const now = sheet.read(asked.setting);
                if (now.refused == null and now.value.eql(asked.value)) return to;
                if (asked.setting.drops_line and asked.value.eql(sheet.unset(asked.setting))) {
                    try removeAll(&to, asked.setting.section, asked.setting.key);
                } else try put(&to, asked.setting, asked.value);
                try sheet.settle(&to, asked.setting);
            },
            .reset => |setting| {
                // The lines that wake it under the original look go together, or it would stay awake.
                if (sheet.base() == .original) for (setting.original_until) |key| try removeAll(&to, setting.section, key);
                try removeAll(&to, setting.section, setting.key);
                if (!std.mem.eql(u8, to.text(), sheet.document.text())) try sheet.settle(&to, setting);
            },
            .reset_all => {
                for (sheet.description.settings) |*setting| if (sheet.offers(setting)) try removeAll(&to, setting.section, setting.key);
                if (sheet.description.looks) |looks| try removeAll(&to, looks.section, looks.key);
            },
            .look => |wanted| try sheet.choose(&to, wanted, .asked),
            .other => |other| try to.set(sheet.description.others.?.section, other.key, other.value),
        }
        return to;
    }

    /// After `changed` was changed in `to`: when the settings are a look now, the file is that look
    /// alone, as if the player had chosen it.
    fn settle(sheet: Sheet, to: *Document, changed: *const Setting) profile.SetError!void {
        if (changed.role != .owned and changed.role != .kept) return;
        if (sheet.over(to).look()) |now| try sheet.choose(to, now, .reached);
    }

    /// Makes `to` the look `wanted` alone, with the settings that no look changes. What sounded or
    /// looked as `sheet` has it, and isn't the look's, stays as it is.
    fn choose(sheet: Sheet, to: *Document, wanted: Look, how: enum { asked, reached }) profile.SetError!void {
        const looks = sheet.description.looks orelse return;
        const settings = sheet.description.settings;
        // The lines go in the order the engine writes them.
        if (how == .asked) for (settings) |*setting| {
            if (setting.role != .owned or setting.drops_line or !sheet.offers(setting)) continue;
            const target = inLook(setting, wanted);
            const now = sheet.over(to).read(setting);
            if (now.refused != null or !now.value.eql(target)) try put(to, setting, target);
        };
        if (wanted == .original) {
            if (!sheet.isAsleep()) for (settings) |*setting| {
                if (setting.role != .carried or !sheet.offers(setting)) continue;
                const now = sheet.read(setting);
                if (how == .asked or now.refused == null) try put(to, setting, now.value);
            };
            try to.set(looks.section, looks.key, "1");
        } else try removeAll(to, looks.section, looks.key);
        for (settings) |*setting| {
            if (!setting.drops_line or !sheet.offers(setting)) continue;
            const now = sheet.over(to).read(setting);
            switch (setting.role) {
                .owned => if (how == .asked or now.refused == null) try removeAll(to, setting.section, setting.key),
                .kept => if (now.refused == null) {
                    if (now.value.eql(setting.field.default())) try removeAll(to, setting.section, setting.key) else try put(to, setting, now.value);
                },
                .apart, .carried => {},
            }
        }
    }

    /// Whether the original look rules what it carries, with no line that wakes it.
    fn isAsleep(sheet: Sheet) bool {
        if (sheet.base() != .original) return false;
        for (sheet.description.settings) |*setting| {
            if (setting.role == .carried and setting.original_until.len > 0 and !sheet.isWoken(setting)) return true;
        }
        return false;
    }

    fn over(sheet: Sheet, document: *const Document) Sheet {
        return .{ .description = sheet.description, .document = document, .version = sheet.version };
    }

    /// The pages of the settings screen, in their order. In `arena`.
    pub fn pages(sheet: Sheet, arena: Allocator) Allocator.Error![]const []const u8 {
        var list: std.ArrayList([]const u8) = .empty;
        for (sheet.description.settings) |*setting| {
            if (list.items.len == 0 or !std.mem.eql(u8, list.items[list.items.len - 1], setting.page)) try list.append(arena, setting.page);
        }
        return list.items;
    }

    /// The labels of the settings that the engine is too old for. In `arena`.
    pub fn unknownToEngine(sheet: Sheet, arena: Allocator) Allocator.Error![]const []const u8 {
        var list: std.ArrayList([]const u8) = .empty;
        for (sheet.description.settings) |*setting| if (!sheet.offers(setting)) try list.append(arena, setting.field.label);
        return list.items;
    }

    /// The rows of a page, whose words and fields are in `arena` or the description's.
    pub fn rows(sheet: Sheet, arena: Allocator, page: []const u8, machine: Machine) Allocator.Error![]const Row {
        var list: std.ArrayList(Row) = .empty;
        for (sheet.description.settings) |*setting| {
            if (!std.mem.eql(u8, setting.page, page) or !sheet.offers(setting)) continue;
            if (setting.not_on == machine.system) continue;
            if (setting.role == .owned and list.items.len == 0) if (sheet.description.looks) |*looks| try list.append(arena, .{
                .what = .look,
                .field = &looks.field,
                .value = .{ .choice = if (sheet.look()) |now| @tagName(now) else switch (sheet.base()) {
                    .modern => looks.custom,
                    .original => looks.custom_original,
                } },
            });
            const now = sheet.read(setting);
            try list.append(arena, .{
                .what = .{ .setting = setting },
                .field = try fieldOn(arena, setting, machine),
                .value = try dupe(arena, now.value),
                .refused = if (now.refused) |refused| .{ .written = try arena.dupe(u8, refused.written), .used = refused.used } else null,
                .put_back = if (sheet.isChanged(setting)) inLook(setting, sheet.base()) else null,
                .lacks = sheet.lacked(setting),
                .no_hdr = setting.needs_hdr and machine.hdr == false,
                .note = if (sheet.base() == .original) setting.original_note else null,
            });
        }
        if (sheet.description.others) |*others| if (std.mem.eql(u8, others.page, page)) try sheet.addOthers(arena, others, &list);
        return list.items;
    }

    fn addOthers(sheet: Sheet, arena: Allocator, others: *const Description.Others, list: *std.ArrayList(Row)) Allocator.Error!void {
        const first = list.items.len;
        var entries = sheet.document.entries(others.section);
        next: while (entries.next()) |entry| {
            if (entry.key.len == 0 or sheet.knows(others, entry.key)) continue;
            // The first line of a key counts alone.
            for (list.items[first..]) |before| if (std.ascii.eqlIgnoreCase(before.what.other, entry.key)) continue :next;
            const key = try arena.dupe(u8, entry.key);
            const field = try arena.create(Field);
            field.* = .{
                // A key of the section can have the name of a setting that is in another one.
                .id = try std.mem.concat(arena, u8, &.{ others.section, "/", key }),
                .group = others.group,
                .label = key,
                .explanation = if (list.items.len == first) others.explanation else "",
                .kind = .{ .text = "" },
            };
            try list.append(arena, .{ .what = .{ .other = key }, .field = field, .value = .{ .text = try arena.dupe(u8, entry.value) } });
        }
    }

    /// Whether `key` of the section `others` names has a row elsewhere, or none on purpose.
    fn knows(sheet: Sheet, others: *const Description.Others, key: []const u8) bool {
        for (others.hidden) |hidden| if (std.ascii.eqlIgnoreCase(hidden, key)) return true;
        if (sheet.description.looks) |looks| if (std.ascii.eqlIgnoreCase(looks.key, key) and std.ascii.eqlIgnoreCase(looks.section, others.section)) return true;
        for (sheet.description.settings) |setting| {
            if (std.ascii.eqlIgnoreCase(setting.key, key) and std.ascii.eqlIgnoreCase(setting.section, others.section)) return true;
        }
        return false;
    }

    /// What `setting` needs and doesn't have, or a setting it needs doesn't. Null when it has all.
    fn lacked(sheet: Sheet, setting: *const Setting) ?[]const u8 {
        for (setting.needs) |need| {
            const other = for (sheet.description.settings) |*other| {
                if (std.mem.eql(u8, other.field.id, need.id)) break other;
            } else unreachable;
            if (sheet.read(other).value.eql(need.not)) return need.words;
            if (sheet.lacked(other)) |words| return words;
        }
        return null;
    }
};

/// A row of the settings screen.
pub const Row = struct {
    what: union(enum) {
        look,
        setting: *const Setting,
        /// A key the launcher doesn't know.
        other: []const u8,
    },
    field: *const Field,
    value: Value,
    refused: ?Sheet.Refused = null,
    /// What a reset makes of it. Null when it is that already.
    put_back: ?Value = null,
    /// What it needs, as the player reads it, and doesn't have: it does nothing until then.
    lacks: ?[]const u8 = null,
    /// Whether it does nothing because the display isn't in HDR.
    no_hdr: bool = false,
    /// What the player must know of it now.
    note: ?[]const u8 = null,

    /// What to ask for when the player gives the row `value`.
    pub fn wish(row: Row, value: Value) Sheet.Wish {
        return switch (row.what) {
            .look => .{ .look = std.meta.stringToEnum(Look, value.choice).? },
            .setting => |setting| .{ .set = .{ .setting = setting, .value = value } },
            .other => |key| .{ .other = .{ .key = key, .value = value.text } },
        };
    }
};

fn put(to: *Document, setting: *const Setting, value: Value) profile.SetError!void {
    var buffer: [32]u8 = undefined;
    try to.set(setting.section, setting.key, Setting.write(&buffer, value));
}

/// Takes every line of a key out, since the one after the first would count next.
fn removeAll(to: *Document, section: []const u8, key: []const u8) Allocator.Error!void {
    while (to.get(section, key) != null) try to.remove(section, key);
}

fn dupe(arena: Allocator, value: Value) Allocator.Error!Value {
    return switch (value) {
        .toggle, .range => value,
        inline .choice, .text, .path => |words, tag| @unionInit(Value, @tagName(tag), try arena.dupe(u8, words)),
    };
}

/// The setting's field, with the options that the machine adds.
fn fieldOn(arena: Allocator, setting: *const Setting, machine: Machine) Allocator.Error!*const Field {
    if (!setting.display_sizes or machine.sizes.len == 0) return &setting.field;
    var options: std.ArrayList(Field.Option) = .empty;
    try options.appendSlice(arena, setting.field.kind.choice.options);
    for (machine.sizes) |size| {
        const words = try std.fmt.allocPrint(arena, "{d}x{d}", .{ size[0], size[1] });
        try options.append(arena, .{ .value = words, .label = words });
    }
    const field = try arena.create(Field);
    field.* = setting.field;
    field.kind.choice.options = options.items;
    return field;
}

const testing = std.testing;

fn sizeRule(_: *[32]u8, written: []const u8) ?[]const u8 {
    return if (std.mem.findScalar(u8, written, 'x') != null or std.mem.endsWith(u8, written, "%")) written else null;
}

const on: Field.Kind = .{ .toggle = true };
const level: Field.Kind = .{ .choice = .{ .default = "2", .options = &.{ .{ .value = "0", .label = "Low" }, .{ .value = "2", .label = "High" } } } };

fn testSetting(page: []const u8, key: []const u8, kind: Field.Kind) Setting {
    return .{ .page = page, .section = "Own", .key = key, .takes = .whole, .field = .{ .id = key, .group = "Group", .label = key, .kind = kind } };
}

/// Settings of each role, in the order the lines are written.
const test_settings = blk: {
    var size = testSetting("Screen", "Size", .{ .choice = .{ .default = "100%", .options = &.{.{ .value = "100%", .label = "Whole" }} } });
    size.takes = .{ .rule = &sizeRule };
    size.display_sizes = true;
    var rate = testSetting("Screen", "Rate", .{ .range = .{ .min = 0, .max = 240, .default = 60 } });
    rate.drops_line = true;
    var detail = testSetting("Look", "Detail", level);
    detail.section = "Device";
    detail.takes = .{ .digits = .stands };
    detail.role = .owned;
    var glow = testSetting("Look", "Glow", on);
    glow.role = .owned;
    glow.original = .{ .toggle = false };
    glow.drops_line = true;
    var rays = testSetting("Look", "Rays", on);
    rays.role = .owned;
    rays.original = .{ .toggle = false };
    rays.drops_line = true;
    rays.since = .{ .major = 1, .minor = 2, .patch = 0 };
    rays.needs = &.{.{ .id = "Glow", .not = .{ .toggle = false }, .words = "glow" }};
    rays.needs_hdr = true;
    var beams = testSetting("Look", "Beams", on);
    beams.needs = &.{.{ .id = "Rays", .not = .{ .toggle = false }, .words = "rays" }};
    beams.not_on = .macos;
    var scale = testSetting("Look", "Scale", .{ .range = .{ .min = 50, .max = 100, .default = 80 } });
    scale.role = .kept;
    scale.drops_line = true;
    var space = testSetting("Sound", "Space", .{ .choice = .{ .default = "auto", .options = &.{ .{ .value = "auto", .label = "Auto" }, .{ .value = "off", .label = "Off" } } } });
    space.takes = .words;
    space.role = .carried;
    space.original = .{ .choice = "off" };
    space.original_until = &.{ "Space", "Echo" };
    space.original_note = "Changes the mixer.";
    var echo = testSetting("Sound", "Echo", on);
    echo.role = .carried;
    echo.original = .{ .toggle = false };
    echo.original_until = &.{ "Space", "Echo" };
    var even = testSetting("Sound", "Even", on);
    even.role = .carried;
    even.original = .{ .toggle = false };
    break :blk [_]Setting{ size, rate, detail, glow, rays, beams, scale, space, echo, even };
};
const test_description: Description = .{
    .file = "game.ini",
    .settings = &test_settings,
    .looks = .{
        .section = "Own",
        .key = "Original",
        .custom = "Custom",
        .custom_original = "Custom, from Original",
        .field = .{ .id = "look", .group = "Group", .label = "Look", .kind = .{ .choice = .{ .default = "modern", .options = &.{ .{ .value = "original", .label = "Original" }, .{ .value = "modern", .label = "Modern" } } } } },
    },
    .others = .{ .section = "Own", .page = "Sound", .group = "Others", .explanation = "More", .hidden = &.{"Seen"} },
};

fn find(id: []const u8) *const Setting {
    for (&test_settings) |*setting| if (std.mem.eql(u8, setting.field.id, id)) return setting;
    unreachable;
}

fn sheetOf(document: *const Document) Sheet {
    return .{ .description = &test_description, .document = document, .version = null };
}

fn setTo(id: []const u8, value: Value) Sheet.Wish {
    return .{ .set = .{ .setting = find(id), .value = value } };
}

fn expectApplied(before: []const u8, wish: Sheet.Wish, expected: []const u8) !void {
    var document: Document = try .parse(testing.allocator, before);
    defer document.deinit();
    var changed = try sheetOf(&document).apply(testing.allocator, wish);
    defer changed.deinit();
    try testing.expectEqualStrings(expected, changed.text());
}

fn expectReading(text: []const u8, id: []const u8, expected: Sheet.Reading) !void {
    var document: Document = try .parse(testing.allocator, text);
    defer document.deinit();
    try testing.expectEqualDeep(expected, sheetOf(&document).read(find(id)));
}

fn expectLook(text: []const u8, expected: ?Look) !void {
    var document: Document = try .parse(testing.allocator, text);
    defer document.deinit();
    try testing.expectEqual(expected, sheetOf(&document).look());
}

test "a setting without a line is its default, or what the original look makes of it" {
    try expectReading("", "Glow", .{ .value = .{ .toggle = true } });
    try expectReading("[Own]\nOriginal=1\n", "Glow", .{ .value = .{ .toggle = false } });
    try expectReading("[Own]\nOriginal=1\n", "Scale", .{ .value = .{ .range = 80 } });
    // The look comes first wherever its line is, and one the game doesn't take changes nothing.
    try expectReading("[Own]\nGlow=1\nOriginal=2\n", "Glow", .{ .value = .{ .toggle = true } });
    try expectReading("[Own]\nOriginal=yes\n", "Glow", .{ .value = .{ .toggle = true } });
    try expectReading("[Own]\nOriginal=0\n", "Glow", .{ .value = .{ .toggle = true } });
}

test "a value the setting doesn't take is told apart" {
    try expectReading("[Own]\nGlow=maybe\n", "Glow", .{ .value = .{ .toggle = true }, .refused = .{ .written = "maybe", .used = false } });
    try expectReading("[Own]\nOriginal=1\nGlow=maybe\n", "Glow", .{ .value = .{ .toggle = false }, .refused = .{ .written = "maybe", .used = false } });
    try expectReading("[Device]\nDetail=7\n", "Detail", .{ .value = .{ .choice = "2" }, .refused = .{ .written = "7", .used = true } });
    // One that isn't among the options can still be one the game takes.
    try expectReading("[Own]\nSize=123x45\n", "Size", .{ .value = .{ .choice = "123x45" } });
}

test "under the original look, a line of one of two settings wakes both" {
    try expectReading("[Own]\nOriginal=1\n", "Space", .{ .value = .{ .choice = "off" } });
    try expectReading("[Own]\nOriginal=1\nEcho=0\n", "Space", .{ .value = .{ .choice = "auto" } });
    try expectReading("[Own]\nOriginal=1\nSpace=off\n", "Echo", .{ .value = .{ .toggle = true } });
    // Not one the game doesn't take, and not another setting's.
    try expectReading("[Own]\nOriginal=1\nEcho=loud\n", "Space", .{ .value = .{ .choice = "off" } });
    try expectReading("[Own]\nOriginal=1\nEven=1\n", "Space", .{ .value = .{ .choice = "off" } });
}

test "the settings are a look when all that it owns are as it has them" {
    try expectLook("", .modern);
    try expectLook("[Own]\nOriginal=1\n", .original);
    try expectLook("[Own]\nGlow=0\n", null);
    // The look under them counts, even when every setting is as in the other one.
    try expectLook("[Own]\nOriginal=1\nGlow=1\nRays=1\n", null);
    // What a look keeps doesn't count, nor what isn't its own.
    try expectLook("[Own]\nScale=50\nRate=30\nEven=0\nBeams=0\n", .modern);
    try expectLook("[Own]\nGlow=maybe\n", .modern);
    try expectLook("[Device]\nDetail=7\n", null);
}

test "choosing the original look writes it alone, with the sound as it was" {
    try expectApplied(
        "[Own]\nGlow=0\nEven=0\nScale=60\nRate=30\nFuture=x\n[Device]\nDetail=0\n",
        .{ .look = .original },
        "[Own]\nEven=0\nScale=60\nRate=30\nFuture=x\nSpace=auto\nEcho=1\nOriginal=1\n[Device]\nDetail=2\n",
    );
    // With the original's sound, there is nothing to keep.
    try expectApplied("[Own]\nOriginal=1\nGlow=1\n", .{ .look = .original }, "[Own]\nOriginal=1\n");
}

test "choosing the modern look takes the original's line out" {
    try expectApplied(
        "[Own]\nOriginal=1\nGlow=1\nSpace=off\nScale=80\n",
        .{ .look = .modern },
        "[Own]\nSpace=off\n",
    );
}

test "a setting of a look has a line only while it differs from the look" {
    try expectApplied("", setTo("Glow", .{ .toggle = false }), "[Own]\r\nGlow=0\r\n");
    try expectApplied("[Own]\nGlow=0\nRays=0\n", setTo("Glow", .{ .toggle = true }), "[Own]\nRays=0\n");
    try expectApplied("[Own]\nOriginal=1\n", setTo("Glow", .{ .toggle = true }), "[Own]\nOriginal=1\nGlow=1\n");
    try expectApplied("[Own]\nOriginal=1\nGlow=1\nRays=1\n", setTo("Glow", .{ .toggle = false }), "[Own]\nOriginal=1\nRays=1\n");
    // The game's own keep their line.
    try expectApplied("[Device]\nDetail=0\n", setTo("Detail", .{ .choice = "2" }), "[Device]\nDetail=2\n");
}

test "a setting changed back to a look leaves the file as that look alone" {
    try expectApplied(
        "[Own]\nOriginal=1\nGlow=1\nRays=0\nScale=80\nEcho=1\n",
        setTo("Glow", .{ .toggle = false }),
        "[Own]\nOriginal=1\nEcho=1\nSpace=auto\nEven=0\n",
    );
    // A value that the player didn't touch stays, even one the game leaves out.
    try expectApplied("[Own]\nGlow=0\nRays=maybe\nScale=7\n", setTo("Glow", .{ .toggle = true }), "[Own]\nRays=maybe\nScale=7\n");
}

test "a look the player chose replaces the values that the game leaves out" {
    try expectApplied("[Own]\nRays=maybe\nScale=7\n[Device]\nDetail=7\n", .{ .look = .modern }, "[Own]\nScale=7\n[Device]\nDetail=2\n");
}

test "a setting that no look has is written even when it is its default" {
    try expectApplied("[Own]\nEven=0\n", setTo("Even", .{ .toggle = true }), "[Own]\nEven=1\n");
    try expectApplied("[Own]\nSize=50%\n", setTo("Size", .{ .choice = "100%" }), "[Own]\nSize=100%\n");
    // Unless the game takes the line out itself.
    try expectApplied("[Own]\nRate=30\n", setTo("Rate", .{ .range = 60 }), "[Own]\n");
}

test "a setting that is so already keeps its line as it is written" {
    try expectApplied("[Own]\n Glow = 00 \n", setTo("Glow", .{ .toggle = false }), "[Own]\n Glow = 00 \n");
    // The player can choose what the game plays with in place of a value it doesn't take.
    try expectApplied("[Own]\nEcho=loud\n", setTo("Echo", .{ .toggle = true }), "[Own]\nEcho=1\n");
}

test "one setting goes back to its default, and the others stay" {
    try expectApplied("[Own]\nEven=0\nEcho=0\n", .{ .reset = find("Even") }, "[Own]\nEcho=0\n");
    try expectApplied("[Own]\nEven=what\n", .{ .reset = find("Even") }, "[Own]\n");
    // A second line of the key would count next.
    try expectApplied("[Own]\nEven=0\nEven=0\n", .{ .reset = find("Even") }, "[Own]\n");
    try expectApplied("[Own]\n Even = 1\n", .{ .reset = find("Echo") }, "[Own]\n Even = 1\n");
    try expectApplied("[Own]\nOriginal=1\nGlow=1\nRays=1\n", .{ .reset = find("Glow") }, "[Own]\nOriginal=1\nRays=1\n");
    // Both, since either wakes the other.
    try expectApplied("[Own]\nOriginal=1\nSpace=auto\nEcho=1\nEven=1\n", .{ .reset = find("Space") }, "[Own]\nOriginal=1\nEven=1\n");
    try expectApplied("[Own]\nSpace=off\nEcho=0\n", .{ .reset = find("Space") }, "[Own]\nEcho=0\n");
}

test "all the settings go back to their defaults, and other keys stay" {
    try expectApplied(
        "[Own]\nOriginal=1\nGlow=1\nScale=7\nFuture=x\nSeen=1.0\n[Keys]\nFire=1\n[Device]\nDetail=0\nXres=640\n",
        .reset_all,
        "[Own]\nFuture=x\nSeen=1.0\n[Keys]\nFire=1\n[Device]\nXres=640\n",
    );
}

test "what can be put back is what differs from the look" {
    var document: Document = try .parse(testing.allocator, "[Own]\nOriginal=1\nGlow=1\nRays=0\nEcho=1\nSize=100%\nEven=what\n");
    defer document.deinit();
    const sheet = sheetOf(&document);
    for ([_]struct { []const u8, bool }{
        .{ "Glow", true },  .{ "Rays", false },  .{ "Echo", true }, .{ "Size", false },
        .{ "Space", true }, .{ "Scale", false }, .{ "Even", true },
    }) |case| try testing.expectEqual(case[1], sheet.isChanged(find(case[0])));
    var empty: Document = .init(testing.allocator);
    defer empty.deinit();
    try testing.expect(!sheetOf(&empty).isAnyChanged());
    try empty.set("Own", "Original", "1");
    try testing.expect(sheetOf(&empty).isAnyChanged());
}

test "an engine that doesn't know a setting isn't offered it" {
    var memory: std.heap.ArenaAllocator = .init(testing.allocator);
    defer memory.deinit();
    const arena = memory.allocator();
    var document: Document = try .parse(arena, "[Own]\nRays=0\nGlow=0\n");
    var sheet = sheetOf(&document);
    for ([_]struct { ?[]const u8, bool }{ .{ null, true }, .{ "1.1.9", false }, .{ "1.2.0-rc.1", false }, .{ "1.2.0", true }, .{ "1.2.0+3.gabc", true } }) |case| {
        sheet.version = if (case[0]) |text| try .parse(text) else null;
        try testing.expectEqual(case[1], sheet.offers(find("Rays")));
        var shown = false;
        for (try sheet.rows(arena, "Look", .{ .system = .linux })) |row| {
            if (row.what == .setting and row.what.setting == find("Rays")) shown = true;
        }
        try testing.expectEqual(case[1], shown);
        try testing.expectEqual(@as(usize, if (case[1]) 0 else 1), (try sheet.unknownToEngine(arena)).len);
    }
    // Its line is left alone, and doesn't count in the look.
    sheet.version = try .parse("1.1.0");
    const changed = try sheet.apply(arena, setTo("Glow", .{ .toggle = true }));
    try testing.expectEqualStrings("[Own]\nRays=0\n", changed.text());
    try testing.expectEqual(.modern, sheet.over(&changed).look().?);
}

test "a page has its rows, with what the player must know of each" {
    var memory: std.heap.ArenaAllocator = .init(testing.allocator);
    defer memory.deinit();
    const arena = memory.allocator();
    var document: Document = try .parse(arena, "[Own]\nOriginal=1\nGlow=maybe\nRays=1\n");
    const sheet = sheetOf(&document);
    try testing.expectEqualDeep(@as([]const []const u8, &.{ "Screen", "Look", "Sound" }), try sheet.pages(arena));

    const looks = try sheet.rows(arena, "Look", .{ .system = .linux, .hdr = false });
    try testing.expectEqual(6, looks.len);
    try testing.expectEqualStrings("Custom, from Original", looks[0].value.choice);
    try testing.expectEqual(Look.modern, looks[0].wish(.{ .choice = "modern" }).look);
    try testing.expectEqualStrings("maybe", looks[2].refused.?.written);
    try testing.expectEqual(false, looks[2].put_back.?.toggle);
    // Rays need glow, and beams need rays, which need glow.
    try testing.expectEqual(null, looks[2].lacks);
    try testing.expectEqualStrings("glow", looks[3].lacks.?);
    try testing.expectEqualStrings("glow", looks[4].lacks.?);
    try testing.expect(looks[3].no_hdr and !looks[4].no_hdr);
    try testing.expect(!(try sheet.rows(arena, "Look", .{ .hdr = null }))[3].no_hdr);
    try testing.expectEqual(5, (try sheet.rows(arena, "Look", .{ .system = .macos })).len);
    try testing.expectEqualStrings("Changes the mixer.", (try sheet.rows(arena, "Sound", .{}))[0].note.?);
}

test "the sizes of the display are offered" {
    var memory: std.heap.ArenaAllocator = .init(testing.allocator);
    defer memory.deinit();
    const arena = memory.allocator();
    var document: Document = try .parse(arena, "");
    const rows = try sheetOf(&document).rows(arena, "Screen", .{ .sizes = &.{ .{ 2560, 1440 }, .{ 1920, 1080 } } });
    const options = rows[0].field.kind.choice.options;
    try testing.expectEqual(3, options.len);
    try testing.expectEqualStrings("100%", options[0].value);
    try testing.expectEqualStrings("1920x1080", options[2].value);
}

test "the keys that the launcher doesn't know can be changed as text" {
    var memory: std.heap.ArenaAllocator = .init(testing.allocator);
    defer memory.deinit();
    const arena = memory.allocator();
    var document: Document = try .parse(arena, "[Own]\nseen=1.0\nglow=1\noriginal=0\nFuture = \"a b\"\nfuture=2\n=3\nLater=4\n[Device]\nXres=640\n");
    const sheet = sheetOf(&document);
    const rows = (try sheet.rows(arena, "Sound", .{}))[3..];
    try testing.expectEqual(2, rows.len);
    try testing.expectEqualStrings("Future", rows[0].field.label);
    try testing.expectEqualStrings("a b", rows[0].value.text);
    try testing.expectEqualStrings("Later", rows[1].field.label);
    const changed = try sheet.apply(arena, rows[1].wish(.{ .text = "5" }));
    try testing.expectEqualStrings("[Own]\nseen=1.0\nglow=1\noriginal=0\nFuture = \"a b\"\nfuture=2\n=3\nLater=5\n[Device]\nXres=640\n", changed.text());
}
