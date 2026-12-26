//! The settings a game keeps in a file of its folder, which the launcher shows and changes there. The
//! file is the game's: the launcher changes only the keys the player changed, and the game may write
//! the file itself, so it is read again before each change.

const std = @import("std");
const Allocator = std.mem.Allocator;
const Io = std.Io;

const fields = @import("field.zig");
const Field = fields.Field;
const Value = fields.Value;
const profile = @import("profile.zig");
const replaceFile = @import("settings.zig").replaceFile;

/// The most the engine reads of the file, so that the launcher refuses no file the game takes.
const max_size = 256 * 1024 * 1024;

/// A game's settings, as its description gives them.
pub const Description = struct {
    /// The file's name in the game's folder.
    file: []const u8,
    settings: []const Setting,
};

/// A field, and where the file has it.
pub const Setting = struct {
    field: Field,
    section: []const u8,
    key: []const u8,

    /// What `document` sets it to, read as the game reads a key of its own: a number is the digits
    /// the value starts with, 0 when there are none, and the default is for a missing key alone. A
    /// number past an end of its range is that end. Until the document's next change.
    pub fn read(setting: Setting, document: *const profile.Document) Value {
        const written = document.get(setting.section, setting.key) orelse return setting.field.default();
        return switch (setting.field.kind) {
            .toggle => .{ .toggle = leadingNumber(written) != 0 },
            .choice => |choice| if (choice.labelOf(written) != null) .{ .choice = written } else setting.field.default(),
            .range => |range| .{ .range = @intCast(std.math.clamp(@as(i64, leadingNumber(written)), range.min, range.max)) },
            .text => .{ .text = written },
            .path => .{ .path = written },
        };
    }

    /// `value` as the file has it, in `arena`.
    fn write(arena: Allocator, value: Value) Allocator.Error![]const u8 {
        return switch (value) {
            .toggle => |on| if (on) "1" else "0",
            .range => |number| std.fmt.allocPrint(arena, "{d}", .{number}),
            .choice, .text, .path => |words| arena.dupe(u8, words),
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
        const text = try folder.readFileAlloc(io, name, memory.allocator(), .limited(max_size));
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

    /// Sets `setting` to `value`. A setting that has it already keeps its line as it is written.
    pub fn set(file: *File, io: Io, setting: Setting, value: Value) !void {
        var memory: std.heap.ArenaAllocator = .init(file.gpa);
        defer memory.deinit();
        const written = try Setting.write(memory.allocator(), value);
        try file.refresh(io);
        if (file.unread == null and setting.read(&file.document).eql(value)) return;
        try file.change(io, &.{.{ .section = setting.section, .key = setting.key, .value = written }});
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
    .section = "Sound",
    .key = "Music",
    .field = .{ .id = "music", .group = "Sound", .label = "Music", .kind = .{ .range = .{ .min = 0, .max = 127, .default = 80 } } },
};

test "a setting is read as the game reads it" {
    const toggle: Field.Kind = .{ .toggle = true };
    const choice: Field.Kind = .{ .choice = .{ .default = "low", .options = &.{ .{ .value = "low", .label = "Low" }, .{ .value = "high", .label = "High" } } } };
    for ([_]struct { Field.Kind, ?[]const u8, Value }{
        .{ volume.field.kind, null, .{ .range = 80 } },
        .{ volume.field.kind, "64", .{ .range = 64 } },
        .{ volume.field.kind, "64 ; words", .{ .range = 64 } },
        .{ volume.field.kind, "200", .{ .range = 127 } },
        .{ volume.field.kind, "-1", .{ .range = 0 } },
        .{ volume.field.kind, "", .{ .range = 0 } },
        .{ volume.field.kind, "4294967297", .{ .range = 1 } },
        .{ toggle, null, .{ .toggle = true } },
        .{ toggle, "0", .{ .toggle = false } },
        .{ toggle, "2", .{ .toggle = true } },
        .{ choice, null, .{ .choice = "low" } },
        .{ choice, "high", .{ .choice = "high" } },
        .{ choice, "other", .{ .choice = "low" } },
        .{ .{ .text = "none" }, "a b", .{ .text = "a b" } },
        .{ .{ .path = .folder }, null, .{ .path = "" } },
    }) |case| {
        const kind, const written, const expected = case;
        var document: profile.Document = .init(testing.allocator);
        defer document.deinit();
        if (written) |text| try document.set("Sound", "Music", text);
        var setting = volume;
        setting.field.kind = kind;
        try testing.expectEqualDeep(expected, setting.read(&document));
    }
}

test "a change keeps everything else of the file" {
    const before = "[Sound]\r\nMaster=127\r\n Music = 80\r\n\r\n[Later]\r\nKey = \"kept\"\r\n; words\r\n";
    var fixture: Fixture = try .create("Game.INI", before);
    defer fixture.destroy();
    try fixture.file.set(testing.io, volume, .{ .range = 64 });
    try testing.expectEqual(64, volume.read(&fixture.file.document).range);
    // Under the name it has on the disk.
    try fixture.expect("Game.INI", "[Sound]\r\nMaster=127\r\nMusic=64\r\n\r\n[Later]\r\nKey = \"kept\"\r\n; words\r\n");
}

test "a file that isn't there is made at the first change" {
    var fixture: Fixture = try .create("game.ini", null);
    defer fixture.destroy();
    try testing.expectEqual(null, fixture.file.unread);
    // The default it has already needs no file.
    try fixture.file.set(testing.io, volume, .{ .range = 80 });
    try testing.expectError(error.FileNotFound, fixture.tmp.dir.access(testing.io, "game.ini", .{}));
    try fixture.file.set(testing.io, volume, .{ .range = 0 });
    try fixture.expect("game.ini", "[Sound]\r\nMusic=0\r\n");
}

test "a setting that has the value already keeps its line" {
    const before = "[Sound]\nMusic = 200 ; words\n";
    var fixture: Fixture = try .create("game.ini", before);
    defer fixture.destroy();
    try fixture.file.set(testing.io, volume, .{ .range = 127 });
    try fixture.expect("game.ini", before);
}

test "what the game wrote since the file was read stays" {
    var fixture: Fixture = try .create("game.ini", "[Sound]\nMusic=1\n");
    defer fixture.destroy();
    try fixture.write("[Sound]\nMusic=2\nMaster=3\n[Names]\nname00=Ann\n");
    try fixture.file.set(testing.io, volume, .{ .range = 4 });
    try fixture.expect("game.ini", "[Sound]\nMusic=4\nMaster=3\n[Names]\nname00=Ann\n");
    try fixture.write("[Sound]\nMusic=5\n");
    try fixture.file.refresh(testing.io);
    try testing.expectEqual(5, volume.read(&fixture.file.document).range);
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
    try testing.expectError(fixture.file.unread.?, fixture.file.set(testing.io, volume, .{ .range = 1 }));

    var gone: File = try .open(testing.allocator, testing.io, "no/such/folder", "game.ini");
    defer gone.deinit();
    try testing.expectEqual(error.FileNotFound, gone.unread.?);
}
