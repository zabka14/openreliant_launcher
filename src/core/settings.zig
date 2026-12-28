//! The launcher's settings file, `launcher.ini` in its data folder. Each part of the launcher reads
//! and writes the sections that are its own, and what this version doesn't know stays in the file.

const std = @import("std");
const Allocator = std.mem.Allocator;
const Io = std.Io;

const disk = @import("disk.zig");
const DataFolder = @import("data_folder.zig").DataFolder;
const ini = @import("ini.zig");

/// More than any settings file holds, so that a file that isn't one doesn't fill the memory.
const max_size = 4 * 1024 * 1024;

/// The section of the launcher's own settings.
pub const own_section = "Launcher";

pub const Settings = struct {
    /// The file's contents. Change them here, then `save`.
    file: ini.Document,
    /// Null when the launcher keeps nothing: the system gives no folder, or a picture is taken.
    folder: ?DataFolder,
    /// Why the file that is there couldn't be read. The launcher then starts with no settings, and
    /// leaves the file alone.
    unread: ?anyerror = null,

    /// Reads the settings in `folder`, whose path must outlive them. No file means no settings yet.
    pub fn load(gpa: Allocator, io: Io, folder: ?DataFolder) Allocator.Error!Settings {
        var settings: Settings = .{ .file = .init(gpa), .folder = folder };
        const place = folder orelse return settings;
        const path = try place.join(gpa, .settings);
        defer gpa.free(path);
        const text = disk.readFile(io, Io.Dir.cwd(), path, gpa, .limited(max_size)) catch |err| switch (err) {
            error.OutOfMemory => |e| return e,
            error.FileNotFound => return settings,
            else => {
                settings.unread = err;
                return settings;
            },
        };
        defer gpa.free(text);
        settings.file = try .parse(gpa, text);
        return settings;
    }

    pub fn deinit(settings: *Settings) void {
        settings.file.deinit();
        settings.* = undefined;
    }

    /// The ids of the things of `kind` that the file lists, each in a section named after its kind
    /// and its id, such as `[Engine first-1]`. Until the next change.
    pub fn list(settings: *const Settings, kind: []const u8) List {
        return .{ .kind = kind, .sections = settings.file.sections() };
    }

    pub const List = struct {
        kind: []const u8,
        sections: ini.Document.Sections,

        pub fn next(entries: *List) ?[]const u8 {
            while (entries.sections.next()) |section| {
                const kind, const id = std.mem.cutScalar(u8, section, ' ') orelse continue;
                if (id.len > 0 and std.ascii.eqlIgnoreCase(kind, entries.kind)) return id;
            }
            return null;
        }
    };

    /// The section of the thing of `kind` called `id`.
    pub fn sectionOf(arena: Allocator, kind: []const u8, id: []const u8) Allocator.Error![]const u8 {
        return std.mem.concat(arena, u8, &.{ kind, " ", id });
    }

    /// An id that no thing of `kind` has, not even one this version doesn't know: `base`, a hyphen
    /// and a number.
    pub fn newId(settings: *const Settings, arena: Allocator, kind: []const u8, base: []const u8) Allocator.Error![]const u8 {
        var number: usize = 1;
        search: while (true) : (number += 1) {
            const id = try std.fmt.allocPrint(arena, "{s}-{d}", .{ base, number });
            var ids = settings.list(kind);
            while (ids.next()) |used| if (std.ascii.eqlIgnoreCase(used, id)) continue :search;
            return id;
        }
    }

    /// Writes the file whole to a temporary one, then puts that in its place. `error.NotKept` when
    /// there is no folder, or when the file that is there couldn't be read.
    pub fn save(settings: *const Settings, io: Io) !void {
        const place = settings.folder orelse return error.NotKept;
        if (settings.unread != null) return error.NotKept;
        const gpa = settings.file.gpa;
        const path = try place.join(gpa, .settings);
        defer gpa.free(path);
        try replaceFile(io, .cwd(), path, settings.file.text());
    }
};

/// Writes `text` to a temporary file beside `path`, then puts that in its place in one step: a write
/// that is cut short leaves the file that was there.
pub fn replaceFile(io: Io, folder: Io.Dir, path: []const u8, text: []const u8) !void {
    var atomic = try folder.createFileAtomic(io, path, .{ .make_path = true, .replace = true });
    defer atomic.deinit(io);
    try atomic.file.writeStreamingAll(io, text);
    try atomic.file.sync(io);
    try atomic.replace(io);
}

const testing = std.testing;

/// A data folder for a test, inside the test's temporary folder.
fn testFolder(arena: Allocator, tmp: *const testing.TmpDir) !DataFolder {
    return .{ .path = try std.fs.path.join(arena, &.{ ".zig-cache", "tmp", &tmp.sub_path, "data" }) };
}

test "settings are found again at the next start, with what this version doesn't know" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    const folder = try testFolder(arena.allocator(), &tmp);
    try tmp.dir.createDir(testing.io, "data", .default_dir);
    try tmp.dir.writeFile(testing.io, .{ .sub_path = "data/launcher.ini", .data = "; mine\n[Later]\nKey=kept\n" });

    {
        var settings: Settings = try .load(testing.allocator, testing.io, folder);
        defer settings.deinit();
        try settings.file.set("Launcher", "Color", "teal");
        try settings.save(testing.io);
    }
    var settings: Settings = try .load(testing.allocator, testing.io, folder);
    defer settings.deinit();
    try testing.expectEqualStrings("teal", settings.file.get("Launcher", "Color").?);
    try testing.expectEqualStrings("; mine\n[Later]\nKey=kept\n\n[Launcher]\nColor=teal\n", settings.file.text());
}

test "the file lists things of a kind, and gives new ones an id of their own" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    var settings: Settings = try .load(testing.allocator, testing.io, null);
    defer settings.deinit();
    settings.file.deinit();
    settings.file = try .parse(testing.allocator, "[Launcher]\n[Engine a-1]\n[Installation a-2]\n[engine A-2]\n[Engine ]\n");
    var ids = settings.list("Engine");
    try testing.expectEqualStrings("a-1", ids.next().?);
    try testing.expectEqualStrings("A-2", ids.next().?);
    try testing.expectEqual(null, ids.next());
    try testing.expectEqualStrings("a-3", try settings.newId(arena.allocator(), "Engine", "a"));
    try testing.expectEqualStrings("a-1", try settings.newId(arena.allocator(), "Installation", "a"));
    try testing.expectEqualStrings("Engine a-3", try Settings.sectionOf(arena.allocator(), "Engine", "a-3"));
}

test "the first save makes the folder and the file" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    var tmp = testing.tmpDir(.{ .iterate = true });
    defer tmp.cleanup();
    var settings: Settings = try .load(testing.allocator, testing.io, try testFolder(arena.allocator(), &tmp));
    defer settings.deinit();
    try testing.expectEqualStrings("", settings.file.text());
    try testing.expectError(error.FileNotFound, tmp.dir.access(testing.io, "data", .{}));
    try settings.file.set("Launcher", "Color", "teal");
    try settings.save(testing.io);
    const written = try tmp.dir.readFileAlloc(testing.io, "data/launcher.ini", arena.allocator(), .unlimited);
    try testing.expectEqualStrings("[Launcher]\nColor=teal\n", written);

    // The temporary file it went through is gone.
    var data = try tmp.dir.openDir(testing.io, "data", .{ .iterate = true });
    defer data.close(testing.io);
    var entries = data.iterate();
    try testing.expectEqualStrings("launcher.ini", (try entries.next(testing.io)).?.name);
    try testing.expectEqual(null, try entries.next(testing.io));
}

test "a file that can't be read is never written over" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    // A folder stands where the file goes.
    try tmp.dir.createDirPath(testing.io, "data/launcher.ini");
    var settings: Settings = try .load(testing.allocator, testing.io, try testFolder(arena.allocator(), &tmp));
    defer settings.deinit();
    try testing.expect(settings.unread != null);
    try testing.expectError(error.NotKept, settings.save(testing.io));
}

test "without a folder nothing is kept" {
    var settings: Settings = try .load(testing.allocator, testing.io, null);
    defer settings.deinit();
    try settings.file.set("Launcher", "Color", "teal");
    try testing.expectEqualStrings("teal", settings.file.get("Launcher", "Color").?);
    try testing.expectError(error.NotKept, settings.save(testing.io));
}
