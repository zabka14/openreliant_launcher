//! The settings a game keeps in a file of its folder, which the launcher shows and changes there. The
//! file is the game's: the launcher changes only the keys the player changed, and the game may write
//! the file itself, so it is read again before each change.

const std = @import("std");
const Allocator = std.mem.Allocator;
const Io = std.Io;

const disk = @import("disk.zig");
const fields = @import("field.zig");
const Field = fields.Field;
const Value = fields.Value;
const profile = @import("profile.zig");
const Sheet = @import("sheet.zig").Sheet;
const Version = @import("engines.zig").Version;
const replaceFile = @import("settings.zig").replaceFile;

/// The most the engine reads of the file, so that the launcher refuses no file the game takes.
const max_size = 256 * 1024 * 1024;

/// A game's settings, as its description gives them.
pub const Description = struct {
    /// The file's name in the game's folder.
    file: []const u8,
    /// In the order the player reads them. Those of a page follow each other.
    settings: []const Setting,
    /// The looks the player can choose between, for a game that has them.
    looks: ?Looks = null,
    /// The section whose other keys the player can change too.
    others: ?Others = null,

    /// A choice that changes what many settings are without a line of their own, on the first page
    /// that has a setting it owns.
    pub const Looks = struct {
        section: []const u8,
        /// On for the original look. Without the key, the look is the modern one.
        key: []const u8,
        /// A choice between the names of `Look`.
        field: Field,
        /// Shown when the settings are neither look: over the modern one, and over the original.
        custom: []const u8,
        custom_original: []const u8,
    };

    pub const Others = struct {
        section: []const u8,
        page: []const u8,
        group: []const u8,
        explanation: []const u8,
        /// Keys the game writes for itself.
        hidden: []const []const u8 = &.{},
    };
};

pub const Look = enum { original, modern };

/// A field, and where the file has it.
pub const Setting = struct {
    field: Field,
    section: []const u8,
    key: []const u8,
    /// The part of the settings screen it is on.
    page: []const u8,
    takes: Takes = .{ .digits = .stands },
    /// The first version of the engine that knows it. Null for one of the game's own.
    since: ?Version = null,
    /// What choosing a look does to it.
    role: Role = .apart,
    /// What it is under the original look without a line of its own, when that isn't its default.
    original: ?Value = null,
    /// Keys of its section, its own among them. A line of any of them that the game takes makes the
    /// setting its default again under the original look, in place of `original`.
    original_until: []const []const u8 = &.{},
    /// What the player must know of it under the original look.
    original_note: ?[]const u8 = null,
    /// Whether the line goes when the setting is what it would be without one.
    drops_line: bool = false,
    needs: []const Need = &.{},
    /// Whether it only does something on a display in HDR.
    needs_hdr: bool = false,
    /// A system where it does nothing.
    not_on: ?std.Target.Os.Tag = null,
    /// Whether the sizes of the player's display are among its options.
    display_sizes: bool = false,

    /// How the game reads the text of a value.
    pub const Takes = union(enum) {
        /// The digits it starts with, 0 when there are none.
        digits: Past,
        /// A whole number and nothing else.
        whole,
        /// A number, with decimals or not.
        number,
        /// One of the options, letter for letter.
        words,
        /// By a rule of its own, which gives the value as the game writes it, in `buffer` or not, or
        /// null for one it doesn't take. A value that isn't among the options is then shown as it is.
        rule: *const fn (buffer: *[32]u8, written: []const u8) ?[]const u8,

        /// What a number past the ends is for the game.
        pub const Past = enum { counts_as_the_end, stands };
    };

    pub const Role = enum {
        /// Nothing: a look leaves it alone.
        apart,
        /// The look sets it, and it is part of what makes the settings that look.
        owned,
        /// It goes with the look on the screen, but choosing one leaves it as it is.
        kept,
        /// The original look changes it when it has no line, so choosing that look writes what it is.
        carried,
    };

    /// Another setting that must not have a value for this one to do something.
    pub const Need = struct {
        id: []const u8,
        not: Value,
        /// What it is that is needed, as the player reads it.
        words: []const u8,
    };

    /// What a line says of a setting.
    pub const Said = union(enum) {
        taken: Value,
        /// The game goes on without the line.
        ignored,
        /// Past what the setting offers, and the game uses it all the same. Its nearest value.
        past: Value,
    };

    /// What `written`, the text after the key, is for the game. The result may point into it.
    pub fn understand(setting: *const Setting, written: []const u8) Said {
        switch (setting.field.kind) {
            .text => return .{ .taken = .{ .text = written } },
            .path => return .{ .taken = .{ .path = written } },
            .toggle => {
                const number = setting.numberIn(written) orelse return .ignored;
                return .{ .taken = .{ .toggle = number != 0 } };
            },
            .range => |range| {
                const number = setting.numberIn(written) orelse return .ignored;
                if (number >= @as(f64, @floatFromInt(range.min)) and number <= @as(f64, @floatFromInt(range.max))) {
                    return .{ .taken = .{ .range = @intFromFloat(@round(number)) } };
                }
                return setting.outside(.{ .range = if (number < @as(f64, @floatFromInt(range.min))) range.min else range.max });
            },
            .choice => |choice| {
                var buffer: [32]u8 = undefined;
                const value = switch (setting.takes) {
                    .words => written,
                    .rule => |rule| rule(&buffer, written) orelse return .ignored,
                    .digits, .whole, .number => std.fmt.bufPrint(&buffer, "{d}", .{setting.numberIn(written) orelse return .ignored}) catch return .ignored,
                };
                for (choice.options) |option| if (std.mem.eql(u8, option.value, value)) return .{ .taken = .{ .choice = option.value } };
                if (setting.takes == .rule) return .{ .taken = .{ .choice = written } };
                return setting.outside(.{ .choice = choice.options[choice.options.len - 1].value });
            },
        }
    }

    fn numberIn(setting: *const Setting, written: []const u8) ?f64 {
        return switch (setting.takes) {
            .digits => @floatFromInt(leadingNumber(written)),
            .whole => @floatFromInt(std.fmt.parseInt(i32, written, 10) catch return null),
            .number => std.fmt.parseFloat(f32, written) catch return null,
            .words, .rule => null,
        };
    }

    fn outside(setting: *const Setting, nearest: Value) Said {
        return switch (setting.takes) {
            .digits => |past| switch (past) {
                .counts_as_the_end => .{ .taken = nearest },
                .stands => .{ .past = nearest },
            },
            else => .ignored,
        };
    }

    /// `value` as the file has it, in `buffer` or its own words.
    pub fn write(buffer: *[32]u8, value: Value) []const u8 {
        return switch (value) {
            .toggle => |on| if (on) "1" else "0",
            .range => |number| std.fmt.bufPrint(buffer, "{d}", .{number}) catch unreachable,
            .choice, .text, .path => |words| words,
        };
    }

    /// Whether the description makes sense, for the tests of each game.
    pub fn isValid(setting: *const Setting) bool {
        if (!setting.field.isValid() or setting.page.len == 0) return false;
        if (setting.original) |value| if (std.meta.activeTag(value) != setting.field.kind) return false;
        return switch (setting.field.kind) {
            .toggle => setting.takes == .digits or setting.takes == .whole,
            .range => setting.takes != .words and setting.takes != .rule,
            .choice, .text, .path => true,
        };
    }
};

fn leadingNumber(text: []const u8) u32 {
    var number: u32 = 0;
    for (text) |character| {
        if (!std.ascii.isDigit(character)) break;
        // Past 32 bits it wraps, as the game's does.
        number = number *% 10 +% (character - '0');
    }
    return number;
}

/// A key to write, or to take out of the file when it has no value.
pub const Change = struct { section: []const u8, key: []const u8, value: ?[]const u8 };

/// The settings file of one installation.
pub const File = struct {
    gpa: Allocator,
    folder: []const u8,
    name: []const u8,
    /// What the file held when it was last read. Empty when there is none, which gives every setting
    /// its default.
    document: profile.Document,
    /// Why the file couldn't be read. It is then never written.
    unread: ?anyerror = null,

    /// Reads the file `name` in the game's folder `folder`. `name` must outlive the result.
    pub fn open(gpa: Allocator, io: Io, folder: []const u8, name: []const u8) Allocator.Error!File {
        var file: File = .{ .gpa = gpa, .folder = try gpa.dupe(u8, folder), .name = name, .document = .init(gpa) };
        errdefer file.deinit();
        try file.refresh(io);
        return file;
    }

    pub fn deinit(file: *File) void {
        file.document.deinit();
        file.gpa.free(file.folder);
        file.* = undefined;
    }

    /// Reads the file again. One that can't be read any more leaves the settings as they were.
    pub fn refresh(file: *File, io: Io) Allocator.Error!void {
        const document = file.read(io) catch |err| {
            if (err == error.OutOfMemory) return error.OutOfMemory;
            file.unread = err;
            return;
        };
        file.document.deinit();
        file.document = document;
        file.unread = null;
    }

    fn read(file: *const File, io: Io) !profile.Document {
        var folder = try Io.Dir.cwd().openDir(io, file.folder, .{ .iterate = true });
        defer folder.close(io);
        var memory: std.heap.ArenaAllocator = .init(file.gpa);
        defer memory.deinit();
        const name = try spelled(memory.allocator(), io, folder, file.name) orelse return .init(file.gpa);
        const text = try disk.readFile(io, folder, name, memory.allocator(), .limited(max_size));
        return .parse(file.gpa, text);
    }

    /// Makes `changes` in their order, in the file as it is on the disk now, and writes it in one go:
    /// what anything else changed there since it was last read stays. Writes nothing when that
    /// leaves the file as it is. The words of `changes` must not be the document's own, which is read
    /// again. Never call it while the game runs, since the game writes the whole file as it ends.
    pub fn change(file: *File, io: Io, changes: []const Change) !void {
        try file.refresh(io);
        if (file.unread) |err| return err;
        var changed: profile.Document = try .parse(file.gpa, file.document.text());
        errdefer changed.deinit();
        for (changes) |one| {
            if (one.value) |value| try changed.set(one.section, one.key, value) else try changed.remove(one.section, one.key);
        }
        try file.put(io, changed);
    }

    /// Does what the player asked of the settings that `description` gives, by the rules of
    /// `Sheet.apply`, in the file as it is on the disk now. `version` is the engine's, null when it
    /// isn't known. As `change`, it writes nothing that leaves the file as it is, and must wait for
    /// the game to end.
    pub fn apply(file: *File, io: Io, description: *const Description, version: ?Version, wish: Sheet.Wish) !void {
        try file.refresh(io);
        if (file.unread) |err| return err;
        const sheet: Sheet = .{ .description = description, .document = &file.document, .version = version };
        var changed = try sheet.apply(file.gpa, wish);
        errdefer changed.deinit();
        try file.put(io, changed);
    }

    /// Writes `changed` in the place of the file, which was just read, and keeps it.
    fn put(file: *File, io: Io, changed: profile.Document) !void {
        if (!std.mem.eql(u8, changed.text(), file.document.text())) {
            var folder = try Io.Dir.cwd().openDir(io, file.folder, .{ .iterate = true });
            defer folder.close(io);
            var memory: std.heap.ArenaAllocator = .init(file.gpa);
            defer memory.deinit();
            const name = try spelled(memory.allocator(), io, folder, file.name) orelse file.name;
            try replaceFile(io, folder, name, changed.text());
        }
        file.document.deinit();
        file.document = changed;
    }
};

/// The name of the file called `name` in `folder` as the disk spells it, which the game finds in any
/// case. Null when there is none.
pub fn spelled(arena: Allocator, io: Io, folder: Io.Dir, name: []const u8) !?[]const u8 {
    var entries = folder.iterate();
    while (try entries.next(io)) |entry| {
        if (std.ascii.eqlIgnoreCase(entry.name, name)) return try arena.dupe(u8, entry.name);
    }
    return null;
}

const testing = std.testing;

/// The settings file of a game in a temporary folder.
const Fixture = struct {
    memory: std.heap.ArenaAllocator,
    tmp: testing.TmpDir,
    file: File,

    /// `text` is what the file holds, null for no file.
    fn create(name: []const u8, text: ?[]const u8) !Fixture {
        var memory: std.heap.ArenaAllocator = .init(testing.allocator);
        errdefer memory.deinit();
        var tmp = testing.tmpDir(.{ .iterate = true });
        errdefer tmp.cleanup();
        if (text) |given| try tmp.dir.writeFile(testing.io, .{ .sub_path = name, .data = given });
        const folder = try tmp.dir.realPathFileAlloc(testing.io, ".", memory.allocator());
        return .{ .memory = memory, .tmp = tmp, .file = try .open(testing.allocator, testing.io, folder, "game.ini") };
    }

    fn destroy(fixture: *Fixture) void {
        fixture.file.deinit();
        fixture.tmp.cleanup();
        fixture.memory.deinit();
    }

    fn write(fixture: *Fixture, text: []const u8) !void {
        try fixture.tmp.dir.writeFile(testing.io, .{ .sub_path = "game.ini", .data = text });
    }

    /// Checks that the folder holds `name` alone, with `text` in it.
    fn expect(fixture: *Fixture, name: []const u8, text: []const u8) !void {
        const held = try fixture.tmp.dir.readFileAlloc(testing.io, name, fixture.memory.allocator(), .unlimited);
        try testing.expectEqualStrings(text, held);
        var entries = fixture.tmp.dir.iterate();
        try testing.expectEqualStrings(name, (try entries.next(testing.io)).?.name);
        try testing.expectEqual(null, try entries.next(testing.io));
    }
};

const volume: Setting = .{
    .page = "Sound",
    .takes = .{ .digits = .counts_as_the_end },
    .section = "Sound",
    .key = "Music",
    .field = .{ .id = "music", .group = "Sound", .label = "Music", .kind = .{ .range = .{ .min = 0, .max = 127, .default = 80 } } },
};

const described: Description = .{ .file = "game.ini", .settings = &.{volume} };

fn setVolume(file: *File, number: i32) !void {
    try file.apply(testing.io, &described, null, .{ .set = .{ .setting = &described.settings[0], .value = .{ .range = number } } });
}

fn volumeIn(file: *const File) i32 {
    const sheet: Sheet = .{ .description = &described, .document = &file.document, .version = null };
    return sheet.read(&described.settings[0]).value.range;
}

test "a setting is read as the game reads it" {
    const toggle: Field.Kind = .{ .toggle = true };
    const choice: Field.Kind = .{ .choice = .{ .default = "0", .options = &.{ .{ .value = "0", .label = "Low" }, .{ .value = "4", .label = "High" } } } };
    const taken = struct {
        fn taken(value: Value) Setting.Said {
            return .{ .taken = value };
        }
    }.taken;
    const ends: Setting.Takes = .{ .digits = .counts_as_the_end };
    const stands: Setting.Takes = .{ .digits = .stands };
    for ([_]struct { Field.Kind, Setting.Takes, []const u8, Setting.Said }{
        .{ volume.field.kind, ends, "64", taken(.{ .range = 64 }) },
        .{ volume.field.kind, ends, "64 ; words", taken(.{ .range = 64 }) },
        .{ volume.field.kind, ends, "200", taken(.{ .range = 127 }) },
        .{ volume.field.kind, stands, "200", .{ .past = .{ .range = 127 } } },
        .{ volume.field.kind, ends, "-1", taken(.{ .range = 0 }) },
        .{ volume.field.kind, ends, "", taken(.{ .range = 0 }) },
        .{ volume.field.kind, ends, "4294967297", taken(.{ .range = 1 }) },
        .{ volume.field.kind, .whole, "+64", taken(.{ .range = 64 }) },
        .{ volume.field.kind, .whole, "64 ; words", .ignored },
        .{ volume.field.kind, .whole, "128", .ignored },
        .{ volume.field.kind, .whole, "", .ignored },
        .{ volume.field.kind, .number, "63.6", taken(.{ .range = 64 }) },
        .{ volume.field.kind, .number, "127.2", .ignored },
        .{ volume.field.kind, .number, "nan", .ignored },
        .{ toggle, stands, "0", taken(.{ .toggle = false }) },
        .{ toggle, stands, "2", taken(.{ .toggle = true }) },
        .{ toggle, stands, "on", taken(.{ .toggle = false }) },
        .{ toggle, .whole, "-2", taken(.{ .toggle = true }) },
        .{ toggle, .whole, "on", .ignored },
        .{ choice, stands, "4 ; words", taken(.{ .choice = "4" }) },
        .{ choice, stands, "3", .{ .past = .{ .choice = "4" } } },
        .{ choice, .whole, "04", taken(.{ .choice = "4" }) },
        .{ choice, .whole, "3", .ignored },
        .{ choice, .words, "4", taken(.{ .choice = "4" }) },
        .{ choice, .words, "04", .ignored },
        .{ .{ .text = "none" }, .words, "a b", taken(.{ .text = "a b" }) },
        .{ .{ .path = .folder }, .words, "", taken(.{ .path = "" }) },
    }) |case| {
        const kind, const takes, const written, const expected = case;
        var setting = volume;
        setting.field.kind = kind;
        setting.takes = takes;
        try testing.expectEqualDeep(expected, setting.understand(written));
    }
}

test "a change keeps everything else of the file" {
    const before = "[Sound]\r\nMaster=127\r\n Music = 80\r\n\r\n[Later]\r\nKey = \"kept\"\r\n; words\r\n";
    var fixture: Fixture = try .create("Game.INI", before);
    defer fixture.destroy();
    try setVolume(&fixture.file, 64);
    try testing.expectEqual(64, volumeIn(&fixture.file));
    // Under the name it has on the disk.
    try fixture.expect("Game.INI", "[Sound]\r\nMaster=127\r\nMusic=64\r\n\r\n[Later]\r\nKey = \"kept\"\r\n; words\r\n");
}

test "a file that isn't there is made at the first change" {
    var fixture: Fixture = try .create("game.ini", null);
    defer fixture.destroy();
    try testing.expectEqual(null, fixture.file.unread);
    // The default it has already needs no file.
    try setVolume(&fixture.file, 80);
    try testing.expectError(error.FileNotFound, fixture.tmp.dir.access(testing.io, "game.ini", .{}));
    try setVolume(&fixture.file, 0);
    try fixture.expect("game.ini", "[Sound]\r\nMusic=0\r\n");
}

test "a setting that has the value already keeps its line" {
    const before = "[Sound]\nMusic = 200 ; words\n";
    var fixture: Fixture = try .create("game.ini", before);
    defer fixture.destroy();
    try setVolume(&fixture.file, 127);
    try fixture.expect("game.ini", before);
}

test "what the game wrote since the file was read stays" {
    var fixture: Fixture = try .create("game.ini", "[Sound]\nMusic=1\n");
    defer fixture.destroy();
    try fixture.write("[Sound]\nMusic=2\nMaster=3\n[Names]\nname00=Ann\n");
    try setVolume(&fixture.file, 4);
    try fixture.expect("game.ini", "[Sound]\nMusic=4\nMaster=3\n[Names]\nname00=Ann\n");
    try fixture.write("[Sound]\nMusic=5\n");
    try fixture.file.refresh(testing.io);
    try testing.expectEqual(5, volumeIn(&fixture.file));
}

test "several changes are made in one go, or none is" {
    var fixture: Fixture = try .create("game.ini", "[Mods]\na=1\nb=1\n");
    defer fixture.destroy();
    try testing.expectError(error.Unwritable, fixture.file.change(testing.io, &.{
        .{ .section = "Mods", .key = "a", .value = null },
        .{ .section = "Mods", .key = "b=", .value = "0" },
    }));
    try fixture.expect("game.ini", "[Mods]\na=1\nb=1\n");
    try testing.expectEqualStrings("1", fixture.file.document.get("Mods", "a").?);
    try fixture.file.change(testing.io, &.{
        .{ .section = "Mods", .key = "a", .value = null },
        .{ .section = "Mods", .key = "a", .value = "0" },
    });
    try fixture.expect("game.ini", "[Mods]\nb=1\na=0\n");
}

test "a file that can't be read is never written" {
    var fixture: Fixture = try .create("unused", null);
    defer fixture.destroy();
    // A folder stands where the file goes.
    try fixture.tmp.dir.createDir(testing.io, "game.ini", .default_dir);
    try fixture.file.refresh(testing.io);
    try testing.expect(fixture.file.unread != null);
    try testing.expectError(fixture.file.unread.?, setVolume(&fixture.file, 1));

    var gone: File = try .open(testing.allocator, testing.io, "no/such/folder", "game.ini");
    defer gone.deinit();
    try testing.expectEqual(error.FileNotFound, gone.unread.?);
}
