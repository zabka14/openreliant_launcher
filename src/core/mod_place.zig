//! Putting a mod in a game's folder of mods, and taking one out: the one place that does either,
//! wherever the mod comes from.
//!
//! A mod is made in a corner of that folder, under a name that the game leaves out, and is moved to its
//! own name in one step once it is whole. What it replaces waits in the corner meanwhile, and comes
//! back if something goes wrong. A mod that is taken out goes to the corner in one step too, so that
//! the game never finds a part of one. A launcher that was stopped leaves the corner: the next start
//! puts things right, or the next change when the first can't.

const std = @import("std");
const builtin = @import("builtin");
const Allocator = std.mem.Allocator;
const Io = std.Io;

const deleteOwn = @import("delete.zig").deleteOwn;
const disk = @import("disk.zig");
const mods = @import("mods.zig");
const paths = @import("paths.zig");
const Description = mods.Description;
const Digest = mods.Digest;
const profile = @import("profile.zig");
const stand_in = @import("stand_in.zig");

/// The corner, in the folder of the mods. The game leaves out names that start with a dot, and a copy of
/// the game leaves out this one.
pub const corner_name = ".launcher";

/// The folders in the corner.
const Shelf = enum {
    /// Where a mod is made.
    new,
    /// What a new mod replaces.
    old,
    /// What the player removed.
    gone,
};

/// The file in the corner that says which mod is being put in place from a repository, and which one: a
/// launcher that is stopped before the game's settings say so has them say it at the next start.
const origin_name = "origin.txt";
/// More than two names take.
const max_origin = 64 * 1024;

/// Where a mod comes from, which the game's settings have to say.
pub const Origin = struct {
    /// As the folder has it.
    name: []const u8,
    repository: []const u8,
};

/// Has the game's settings say where a mod that is in place comes from.
pub const Recorder = struct {
    context: *anyopaque,
    record: *const fn (context: *anyopaque, origin: Origin) anyerror!void,
};

/// Puts right what a launcher that was stopped left in the folder of the mods, without a change of the
/// mods. Returns whether there was anything. Nothing else may use the corner meanwhile.
pub fn mend(arena: Allocator, io: Io, description: *const Description, game: []const u8, recorder: Recorder) !bool {
    const folder = try mods.findFolder(arena, io, description, game) orelse return false;
    const place: Place = try .init(arena, io, description, game, folder);
    return place.putRight(recorder);
}

/// A mod that is whole, to put in place.
pub const Made = struct {
    /// Its folder or its archive: a full path in `Place.making`.
    path: []const u8,
    name: []const u8,
    /// For an archive, the digest to write a checksum file from. Without one it gets no such file.
    digest: ?Digest = null,
    /// For one that was downloaded, the repository it comes from.
    repository: ?[]const u8 = null,
};

pub const Error = error{
    /// Something that isn't the launcher's has the corner's name.
    NotOurs,
    /// A mod of this name is there, and the player didn't say to replace it.
    PathAlreadyExists,
};

pub const Place = struct {
    /// What it allocates is all in here.
    arena: Allocator,
    io: Io,
    description: *const Description,
    /// Full paths: the game's folder, the folder of the mods, and the folder to make a mod in.
    game: []const u8,
    folder: []const u8,
    making: []const u8,
    /// Whether the folder of the mods wasn't there.
    made_folder: bool = false,

    fn init(arena: Allocator, io: Io, description: *const Description, game: []const u8, folder: []const u8) Allocator.Error!Place {
        return .{
            .arena = arena,
            .io = io,
            .description = description,
            .game = game,
            .folder = folder,
            .making = try std.fs.path.join(arena, &.{ folder, corner_name, @tagName(Shelf.new) }),
        };
    }

    /// Gets the corner ready in the folder of the mods, which is made if the game has none. `close` must
    /// follow. One change at a time uses the corner.
    pub fn open(arena: Allocator, io: Io, description: *const Description, game: []const u8, recorder: Recorder) !Place {
        const found = try mods.findFolder(arena, io, description, game);
        const folder = found orelse try std.fs.path.join(arena, &.{ game, description.folder });
        if (found == null) try Io.Dir.cwd().createDir(io, folder, .default_dir);
        var place: Place = try .init(arena, io, description, game, folder);
        place.made_folder = found == null;
        errdefer place.dropFolder();
        _ = try place.putRight(recorder);
        try Io.Dir.cwd().createDirPath(io, place.making);
        return place;
    }

    /// Deletes the corner, even in a job that was cancelled. When it can't, the result is its path: the
    /// game leaves it out, and the next change deletes it.
    pub fn close(place: *Place) ?[]const u8 {
        const protection = place.io.swapCancelProtection(.blocked);
        defer _ = place.io.swapCancelProtection(protection);
        place.empty() catch return place.cornerPath() catch corner_name;
        place.dropFolder();
        return null;
    }

    /// The mod that has the name `name`, in any case, as the disk spells it. The game's settings and
    /// some disks don't tell the cases apart.
    pub fn find(place: *const Place, name: []const u8) !?[]const u8 {
        var other: ?[]const u8 = null;
        for (try place.names()) |known| {
            if (std.mem.eql(u8, known, name)) return known;
            if (std.ascii.eqlIgnoreCase(known, name)) other = other orelse known;
        }
        return other;
    }

    /// The mod that has the same name as `name` but for the ending of an archive: the game would load
    /// both.
    pub fn findTwin(place: *const Place, name: []const u8) !?[]const u8 {
        const plain = place.description.plainName(name);
        for (try place.names()) |known| {
            if (!std.ascii.eqlIgnoreCase(known, name) and std.ascii.eqlIgnoreCase(place.description.plainName(known), plain)) return known;
        }
        return null;
    }

    /// Moves `made` to its name, with its checksum file, and returns that name as the disk has it. It
    /// takes the place of the mod `over`, as `find` gave it, which the player said to replace, and of
    /// nothing else. When it fails or is cancelled, everything is as it was.
    pub fn put(place: *Place, made: Made, over: ?[]const u8) ![]const u8 {
        const there = try place.find(made.name);
        if (there) |taken| if (over == null or !std.mem.eql(u8, over.?, taken)) return error.PathAlreadyExists;
        // It keeps the spelling, which the game's settings and what the mod saved go by.
        const name = there orelse made.name;
        const checksum_name = try std.mem.concat(place.arena, u8, &.{ name, place.description.checksum_extension });

        try place.makeShelf(.old);
        errdefer {
            const protection = place.io.swapCancelProtection(.blocked);
            defer _ = place.io.swapCancelProtection(protection);
            // What stays in the corner comes back at the next change.
            place.restore() catch {};
        }
        // One without its archive stays from a mod that was deleted by hand.
        if (try place.checksumOf(name)) |old| try place.shelve(old, .old);
        if (there != null) try place.shelve(name, .old);
        if (made.digest) |digest| {
            const written = try std.fs.path.join(place.arena, &.{ place.folder, corner_name, checksum_name });
            const line = try std.fmt.allocPrint(place.arena, "{x}  {s}\n", .{ &digest, name });
            try Io.Dir.cwd().writeFile(place.io, .{ .sub_path = written, .data = line, .flags = .{ .exclusive = true } });
            try disk.moveNew(place.io, written, try place.pathOf(checksum_name));
        }
        errdefer if (made.digest != null) {
            const protection = place.io.swapCancelProtection(.blocked);
            defer _ = place.io.swapCancelProtection(protection);
            if (place.pathOf(checksum_name)) |path| Io.Dir.cwd().deleteFile(place.io, path) catch {} else |_| {}
        };
        if (made.repository) |repository| try place.writeOrigin(.{ .name = name, .repository = repository }, made);
        try disk.moveNew(place.io, made.path, try place.pathOf(name));
        place.made_folder = false;
        return name;
    }

    /// Takes the mod `name`, exactly as the folder has it, out of the folder, with its checksum file:
    /// `close` then deletes them. A link goes, and what it leads to stays. With `saved`, what the mod
    /// saved is deleted too. When the mod can't be taken out, everything stays.
    pub fn take(place: *Place, name: []const u8, saved: bool) !void {
        for (try place.names()) |known| {
            if (std.mem.eql(u8, known, name)) break;
        } else return error.FileNotFound;
        try place.makeShelf(.gone);
        const checksum = try place.checksumOf(name);
        if (checksum) |file| try place.shelve(file, .gone);
        place.shelve(name, .gone) catch |err| {
            if (checksum) |file| {
                const protection = place.io.swapCancelProtection(.blocked);
                defer _ = place.io.swapCancelProtection(protection);
                disk.moveNew(place.io, try place.shelfPath(.gone, file), try place.pathOf(file)) catch {};
            }
            return err;
        };
        if (saved) try place.deleteSaved(name);
    }

    fn deleteSaved(place: *const Place, name: []const u8) !void {
        const protection = place.io.swapCancelProtection(.blocked);
        defer _ = place.io.swapCancelProtection(protection);
        const path = try std.fs.path.join(place.arena, &.{ place.game, try place.description.savedFile(place.arena, name) });
        Io.Dir.cwd().deleteFile(place.io, path) catch |err| switch (err) {
            error.FileNotFound => {},
            else => return error.SavedLeft,
        };
    }

    /// The names of the mods in the folder.
    fn names(place: *const Place) ![]const []const u8 {
        var folder = try Io.Dir.cwd().openDir(place.io, place.folder, .{ .iterate = true });
        defer folder.close(place.io);
        var found: std.ArrayList([]const u8) = .empty;
        var entries = folder.iterate();
        while (try entries.next(place.io)) |entry| {
            if (std.mem.startsWith(u8, entry.name, ".") or place.description.isChecksumFile(entry.name)) continue;
            // A folder, or a link that leads nowhere, has the name all the same.
            const kind = mods.kindOf(place.io, folder, entry) catch |err| switch (err) {
                error.Canceled => |canceled| return canceled,
                else => .unknown,
            };
            if (kind == .file and !place.description.isArchive(entry.name)) continue;
            try found.append(place.arena, try place.arena.dupe(u8, entry.name));
        }
        return found.items;
    }

    /// The checksum file of the archive `name`, as the disk spells it. Null for one that is another
    /// archive's, on a disk that has both.
    fn checksumOf(place: *const Place, name: []const u8) !?[]const u8 {
        var folder = try Io.Dir.cwd().openDir(place.io, place.folder, .{ .iterate = true });
        defer folder.close(place.io);
        var found: ?[]const u8 = null;
        var shared = false;
        var entries = folder.iterate();
        while (try entries.next(place.io)) |entry| {
            if (std.mem.eql(u8, entry.name, name)) continue;
            if (std.ascii.eqlIgnoreCase(entry.name, name)) shared = true;
            const end = place.description.checksum_extension;
            if (!place.description.isChecksumFile(entry.name) or !std.ascii.eqlIgnoreCase(entry.name[0 .. entry.name.len - end.len], name)) continue;
            const own = std.mem.startsWith(u8, entry.name, name);
            if (own or found == null) found = try place.arena.dupe(u8, entry.name);
        }
        const file = found orelse return null;
        return if (shared and !std.mem.startsWith(u8, file, name)) null else file;
    }

    fn cornerPath(place: *const Place) Allocator.Error![]const u8 {
        return place.pathOf(corner_name);
    }

    fn pathOf(place: *const Place, name: []const u8) Allocator.Error![]const u8 {
        return std.fs.path.join(place.arena, &.{ place.folder, name });
    }

    fn shelfPath(place: *const Place, shelf: Shelf, name: []const u8) Allocator.Error![]const u8 {
        return std.fs.path.join(place.arena, &.{ place.folder, corner_name, @tagName(shelf), name });
    }

    fn makeShelf(place: *const Place, shelf: Shelf) !void {
        try Io.Dir.cwd().createDirPath(place.io, try place.shelfPath(shelf, ""));
    }

    fn shelve(place: *const Place, name: []const u8, shelf: Shelf) !void {
        try disk.moveNew(place.io, try place.pathOf(name), try place.shelfPath(shelf, name));
    }

    fn originPath(place: *const Place) Allocator.Error![]const u8 {
        return std.fs.path.join(place.arena, &.{ place.folder, corner_name, origin_name });
    }

    /// Notes where `made` comes from before it gets its name. No name in the game's settings has
    /// the end of a line.
    fn writeOrigin(place: *const Place, origin: Origin, made: Made) !void {
        const text = try std.fmt.allocPrint(place.arena, "{s}\n{s}\n{s}\n", .{ origin.name, origin.repository, std.fs.path.basename(made.path) });
        try Io.Dir.cwd().writeFile(place.io, .{ .sub_path = try place.originPath(), .data = text });
    }

    /// The mod that got its name, when the launcher was stopped after that and before the game's settings
    /// said where it comes from. Null for a note that is damaged, or whose mod never got there.
    fn readOrigin(place: *const Place) !?Origin {
        const text = disk.readFile(place.io, Io.Dir.cwd(), try place.originPath(), place.arena, .limited(max_origin)) catch |err| return switch (err) {
            error.FileNotFound, error.StreamTooLong => null,
            else => err,
        };
        if (!std.mem.endsWith(u8, text, "\n")) return null;
        var parts = std.mem.splitScalar(u8, text[0 .. text.len - 1], '\n');
        const origin: Origin = .{ .name = parts.next().?, .repository = parts.next() orelse return null };
        const made = parts.next() orelse return null;
        // The settings are only written with what a list may hold.
        if (!profile.isKey(origin.name) or !profile.isKey(origin.repository) or !std.mem.eql(u8, std.fs.path.basename(made), made)) return null;
        // One that is still where it was made never got its name.
        if (Io.Dir.cwd().access(place.io, try place.shelfPath(.new, made), .{})) |_| return null else |err| if (err != error.FileNotFound) return err;
        const there = try place.find(origin.name) orelse return null;
        return .{ .name = there, .repository = origin.repository };
    }

    /// Puts what a launcher that was stopped left right again: the mod that was being replaced comes
    /// back, and the rest is deleted. Returns whether there was anything.
    fn putRight(place: *const Place, recorder: Recorder) !bool {
        const cwd = Io.Dir.cwd();
        const path = try place.cornerPath();
        const stat = cwd.statFile(place.io, path, .{ .follow_symlinks = false }) catch |err| return switch (err) {
            error.FileNotFound => false,
            else => err,
        };
        if (stat.kind != .directory) return error.NotOurs;
        {
            var corner = try cwd.openDir(place.io, path, .{ .iterate = true, .follow_symlinks = false });
            defer corner.close(place.io);
            var entries = corner.iterate();
            while (try entries.next(place.io)) |entry| {
                const known = std.meta.stringToEnum(Shelf, entry.name) != null and entry.kind == .directory;
                const own_file = std.mem.eql(u8, entry.name, origin_name) and entry.kind == .file;
                if (!known and !own_file and !place.description.isChecksumFile(entry.name)) return error.NotOurs;
            }
        }
        try place.restore();
        if (try place.readOrigin()) |origin| try recorder.record(recorder.context, origin);
        try place.empty();
        return true;
    }

    /// Moves what was replaced back to its place, unless the new mod is there.
    fn restore(place: *const Place) !void {
        const io = place.io;
        var shelf = Io.Dir.cwd().openDir(io, try place.shelfPath(.old, ""), .{ .iterate = true, .follow_symlinks = false }) catch |err| return switch (err) {
            error.FileNotFound => {},
            else => err,
        };
        var kept: std.ArrayList([]const u8) = .empty;
        var mod: ?[]const u8 = null;
        {
            defer shelf.close(io);
            var entries = shelf.iterate();
            while (try entries.next(io)) |entry| {
                const name = try place.arena.dupe(u8, entry.name);
                try kept.append(place.arena, name);
                if (!place.description.isChecksumFile(name)) mod = name;
            }
        }
        if (mod) |name| {
            if (try place.find(name) != null) return;
            // The new one's, whose archive never came.
            if (try place.checksumOf(name)) |file| try Io.Dir.cwd().deleteFile(io, try place.pathOf(file));
        }
        for (kept.items) |name| disk.moveNew(io, try place.shelfPath(.old, name), try place.pathOf(name)) catch |err| switch (err) {
            // A checksum file alone, where the new one took its place.
            error.PathAlreadyExists => {},
            else => return err,
        };
    }

    fn empty(place: *const Place) !void {
        const parent = try Io.Dir.cwd().openDir(place.io, place.folder, .{});
        defer parent.close(place.io);
        deleteOwn(place.arena, place.io, parent, corner_name, try place.cornerPath()) catch |err| if (err != error.FileNotFound) return err;
    }

    /// Takes away the folder of the mods that was made for nothing.
    fn dropFolder(place: *const Place) void {
        if (place.made_folder) Io.Dir.cwd().deleteDir(place.io, place.folder) catch {};
    }
};

const testing = std.testing;

const Fixture = struct {
    memory: std.heap.ArenaAllocator,
    tmp: testing.TmpDir,
    game: []const u8,
    /// What was recorded last, and whether it can't be.
    origin: ?Origin = null,
    refuses: bool = false,

    fn create() !Fixture {
        var memory: std.heap.ArenaAllocator = .init(testing.allocator);
        errdefer memory.deinit();
        var tmp = testing.tmpDir(.{ .iterate = true });
        errdefer tmp.cleanup();
        const game = try tmp.dir.realPathFileAlloc(testing.io, ".", memory.allocator());
        return .{ .memory = memory, .tmp = tmp, .game = game };
    }

    fn destroy(fixture: *Fixture) void {
        fixture.tmp.cleanup();
        fixture.memory.deinit();
    }

    /// Writes files, each with its path as its text.
    fn write(fixture: *Fixture, files: []const []const u8) !void {
        for (files) |path| {
            if (std.fs.path.dirnamePosix(path)) |folder| try fixture.tmp.dir.createDirPath(testing.io, folder);
            try fixture.tmp.dir.writeFile(testing.io, .{ .sub_path = path, .data = path });
        }
    }

    fn recorder(fixture: *Fixture) Recorder {
        return .{ .context = fixture, .record = record };
    }

    fn record(context: *anyopaque, origin: Origin) anyerror!void {
        const fixture: *Fixture = @ptrCast(@alignCast(context));
        if (fixture.refuses) return error.Canceled;
        fixture.origin = origin;
    }

    fn open(fixture: *Fixture) !Place {
        return .open(fixture.memory.allocator(), testing.io, &stand_in.mods, fixture.game, fixture.recorder());
    }

    /// Makes an archive or a folder with one file where mods are made.
    fn make(fixture: *Fixture, place: *const Place, name: []const u8) ![]const u8 {
        const path = try std.fs.path.join(fixture.memory.allocator(), &.{ place.making, name });
        const cwd = Io.Dir.cwd();
        if (stand_in.mods.isArchive(name)) {
            try cwd.writeFile(testing.io, .{ .sub_path = path, .data = "new" });
        } else {
            try cwd.createDir(testing.io, path, .default_dir);
            try cwd.writeFile(testing.io, .{ .sub_path = try std.fs.path.join(fixture.memory.allocator(), &.{ path, "a.shp" }), .data = "new" });
        }
        return path;
    }

    /// Everything in the game's folder but folders that hold something, each with its text where that
    /// isn't its path.
    fn expectFiles(fixture: *Fixture, expected: []const []const u8) !void {
        const arena = fixture.memory.allocator();
        var found: std.ArrayList([]const u8) = .empty;
        var walker = try fixture.tmp.dir.walk(testing.allocator);
        defer walker.deinit();
        while (try walker.next(testing.io)) |entry| {
            const path = try arena.dupe(u8, entry.path);
            std.mem.replaceScalar(u8, path, '\\', '/');
            if (entry.kind == .directory) {
                var folder = try fixture.tmp.dir.openDir(testing.io, path, .{ .iterate = true });
                defer folder.close(testing.io);
                var entries = folder.iterate();
                if (try entries.next(testing.io) == null) try found.append(arena, try std.mem.concat(arena, u8, &.{ path, "/" }));
                continue;
            }
            if (entry.kind != .file) {
                try found.append(arena, path);
                continue;
            }
            const text = try fixture.tmp.dir.readFileAlloc(testing.io, path, arena, .unlimited);
            try found.append(arena, if (std.mem.eql(u8, text, path)) path else try std.mem.concat(arena, u8, &.{ path, "=", std.mem.trimEnd(u8, text, "\n") }));
        }
        const wanted = try arena.dupe([]const u8, expected);
        for ([_][][]const u8{ wanted, found.items }) |list| std.mem.sort([]const u8, list, {}, paths.isBefore);
        try testing.expectEqualStrings(try std.mem.join(arena, "\n", wanted), try std.mem.join(arena, "\n", found.items));
    }
};

const zeros: Digest = @splat(0);
const zeros_text = @as([64]u8, @splat('0'));

test "a mod is put in place whole, and the corner goes" {
    var fixture: Fixture = try .create();
    defer fixture.destroy();
    // The game had no folder for mods.
    var place = try fixture.open();
    const archive = try fixture.make(&place, "one.pak");
    const folder = try fixture.make(&place, "mod");
    try testing.expectEqualStrings("one.pak", try place.put(.{ .path = archive, .name = "one.pak", .digest = zeros }, null));
    try testing.expectEqualStrings("Two", try place.put(.{ .path = folder, .name = "Two" }, null));
    try testing.expectEqual(null, place.close());
    try fixture.expectFiles(&.{ "mods/Two/a.shp=new", "mods/one.pak=new", "mods/one.pak.sum=" ++ zeros_text ++ "  one.pak" });
}

test "what isn't put in place leaves nothing, not even the folder of the mods" {
    var fixture: Fixture = try .create();
    defer fixture.destroy();
    var place = try fixture.open();
    _ = try fixture.make(&place, "one.pak");
    try testing.expectEqual(null, place.close());
    try fixture.expectFiles(&.{});
}

test "a mod that is there is replaced only when the player said so" {
    var fixture: Fixture = try .create();
    defer fixture.destroy();
    const before = [_][]const u8{ "MODS/One.pak", "MODS/One.pak.SUM", "MODS/one/b.shp", "MODS/two/b.shp" };
    try fixture.write(&before);
    {
        var place = try fixture.open();
        for ([_]?[]const u8{ null, "one", "two" }) |over| {
            try testing.expectError(error.PathAlreadyExists, place.put(.{ .path = try fixture.make(&place, if (over) |name| name else "mod"), .name = "one.pak" }, over));
        }
        try testing.expectEqual(null, place.close());
        try fixture.expectFiles(&before);
    }
    var place = try fixture.open();
    try testing.expectEqualStrings("One.pak", (try place.find("ONE.pak")).?);
    try testing.expectEqualStrings("one", (try place.findTwin("ONE.pak")).?);
    try testing.expectEqual(null, try place.findTwin("two"));
    // It keeps its spelling, and the checksum file that was for the old one goes.
    try testing.expectEqualStrings("One.pak", try place.put(.{ .path = try fixture.make(&place, "a.pak"), .name = "one.pak" }, "One.pak"));
    try testing.expectEqualStrings("two", try place.put(.{ .path = try fixture.make(&place, "b"), .name = "two" }, "two"));
    try testing.expectEqual(null, place.close());
    try fixture.expectFiles(&.{ "MODS/One.pak=new", "MODS/one/b.shp", "MODS/two/a.shp=new" });
}

test "a checksum file that a mod left doesn't stop the next one of its name from loading" {
    var fixture: Fixture = try .create();
    defer fixture.destroy();
    try fixture.write(&.{"mods/one.pak.sum"});
    var place = try fixture.open();
    _ = try place.put(.{ .path = try fixture.make(&place, "one.pak"), .name = "one.pak" }, null);
    try testing.expectEqual(null, place.close());
    try fixture.expectFiles(&.{"mods/one.pak=new"});
}

test "a mod that can't be put in place leaves the one it replaces" {
    var fixture: Fixture = try .create();
    defer fixture.destroy();
    const before = [_][]const u8{ "mods/one.pak", "mods/one.pak.sum" };
    try fixture.write(&before);
    var place = try fixture.open();
    const nowhere = try std.fs.path.join(fixture.memory.allocator(), &.{ place.making, "nothing" });
    try testing.expectError(error.FileNotFound, place.put(.{ .path = nowhere, .name = "one.pak", .digest = zeros }, "one.pak"));
    try testing.expectError(error.FileNotFound, place.put(.{ .path = nowhere, .name = "new.pak", .digest = zeros }, null));
    try testing.expectEqual(null, place.close());
    try fixture.expectFiles(&before);
}

test "what a launcher that was stopped left is put right" {
    var fixture: Fixture = try .create();
    defer fixture.destroy();
    // Stopped before the new archive was in place: the old one comes back.
    try fixture.write(&.{ "mods/.launcher/new/half.pak", "mods/.launcher/old/One.pak", "mods/.launcher/old/One.pak.sum", "mods/.launcher/gone/two/a.shp", "mods/one.pak.sum" });
    var place = try fixture.open();
    try testing.expectEqual(null, place.close());
    try fixture.expectFiles(&.{ "mods/One.pak=mods/.launcher/old/One.pak", "mods/One.pak.sum=mods/.launcher/old/One.pak.sum" });
    // Stopped after: the new one stays.
    try fixture.write(&.{ "mods/.launcher/old/One.pak", "mods/One.pak" });
    place = try fixture.open();
    try testing.expectEqual(null, place.close());
    try fixture.expectFiles(&.{ "mods/One.pak", "mods/One.pak.sum=mods/.launcher/old/One.pak.sum" });
}

test "a start puts right what a launcher that was stopped left, and says where the new mod comes from" {
    var fixture: Fixture = try .create();
    defer fixture.destroy();
    const arena = fixture.memory.allocator();
    const note = "mods/.launcher/origin.txt";
    const mendIt = struct {
        fn mendIt(given: *Fixture) !bool {
            return mend(given.memory.allocator(), testing.io, &stand_in.mods, given.game, given.recorder());
        }
    }.mendIt;
    try testing.expect(!try mendIt(&fixture));
    try fixture.write(&.{"mods/one/a.shp"});
    try testing.expect(!try mendIt(&fixture));

    // Stopped before the new archive got its name.
    try fixture.write(&.{ "mods/.launcher/new/two.pak", "mods/.launcher/old/two.pak" });
    try fixture.tmp.dir.writeFile(testing.io, .{ .sub_path = note, .data = "two.pak\nofficial\ntwo.pak\n" });
    try testing.expect(try mendIt(&fixture));
    try testing.expectEqual(null, fixture.origin);
    try fixture.expectFiles(&.{ "mods/one/a.shp", "mods/two.pak=mods/.launcher/old/two.pak" });

    // Stopped after, and what can't be recorded is recorded the next time.
    try fixture.write(&.{"mods/.launcher/old/two.pak"});
    try fixture.tmp.dir.writeFile(testing.io, .{ .sub_path = note, .data = "TWO.pak\nofficial\ntwo.pak\n" });
    fixture.refuses = true;
    try testing.expectError(error.Canceled, mendIt(&fixture));
    fixture.refuses = false;
    try testing.expect(try mendIt(&fixture));
    try testing.expectEqualStrings("two.pak", fixture.origin.?.name);
    try testing.expectEqualStrings("official", fixture.origin.?.repository);
    try testing.expect(!try mendIt(&fixture));

    // A note that isn't whole says nothing.
    fixture.origin = null;
    for ([_][]const u8{ "", "two.pak", "two.pak\nofficial\n", "two.pak\nofficial\ntwo", "../two.pak\nofficial\ntwo.pak\n", "two.pak\nofficial\n../two.pak\n", "gone.pak\nofficial\ngone.pak\n" }) |text| {
        try fixture.tmp.dir.createDirPath(testing.io, "mods/.launcher");
        try fixture.tmp.dir.writeFile(testing.io, .{ .sub_path = note, .data = text });
        try testing.expect(try mendIt(&fixture));
        try testing.expectEqual(null, fixture.origin);
    }

    // The note is there before the mod has its name.
    var place = try fixture.open();
    const made = try std.fs.path.join(arena, &.{ place.making, "three.pak" });
    try Io.Dir.cwd().writeFile(testing.io, .{ .sub_path = made, .data = "three" });
    _ = try place.put(.{ .path = made, .name = "three.pak", .repository = "official" }, null);
    try testing.expectEqualStrings("three.pak\nofficial\nthree.pak\n", try fixture.tmp.dir.readFileAlloc(testing.io, note, arena, .unlimited));
    try testing.expectEqual(null, place.close());
}

test "a corner that holds something else is left alone" {
    for ([_][]const u8{ "mods/.launcher/mine", "mods/.launcher", "mods/.launcher/new" }) |path| {
        var fixture: Fixture = try .create();
        defer fixture.destroy();
        try fixture.write(&.{path});
        try testing.expectError(error.NotOurs, fixture.open());
        try fixture.expectFiles(&.{path});
    }
    var fixture: Fixture = try .create();
    defer fixture.destroy();
    try fixture.write(&.{ "mods/one/a.shp", "mine/new/kept" });
    try stand_in.linkFolder(testing.io, try std.fs.path.join(fixture.memory.allocator(), &.{ fixture.game, "mine" }), try std.fs.path.join(fixture.memory.allocator(), &.{ fixture.game, "mods", ".launcher" }));
    try testing.expectError(error.NotOurs, fixture.open());
    try fixture.tmp.dir.access(testing.io, "mine/new/kept", .{});
}

test "only the mod that was chosen goes, with its checksum file" {
    var fixture: Fixture = try .create();
    defer fixture.destroy();
    const beside = [_][]const u8{ "game.dat", "kept/one.dat", "kept/one.pak.dat", "mods/notes.txt", "mods/one.pak.more", "mods/one/a.shp", "mods/one/deep/b.shp" };
    try fixture.write(&beside);
    try fixture.write(&.{ "mods/one.pak", "mods/one.PAK.Sum", "one.pak" });
    var place = try fixture.open();
    // Not a mod, not exactly its name, or not in the folder.
    const odd = [_][]const u8{ "notes.txt", "one.PAK.Sum", "ONE.pak", "", ".", "..", ".launcher", "../one.pak", "one/a.shp", "one/", "two" };
    for (odd) |name| try testing.expectError(error.FileNotFound, place.take(name, true));
    try place.take("one.pak", false);
    try testing.expectEqual(null, place.close());
    try fixture.expectFiles(&(beside ++ [_][]const u8{"one.pak"}));

    // Now the folder, with what it saved.
    place = try fixture.open();
    try place.take("one", true);
    try testing.expectEqual(null, place.close());
    try fixture.expectFiles(&.{ "game.dat", "kept/one.pak.dat", "mods/notes.txt", "mods/one.pak.more", "one.pak" });
}

test "a mod that is a link goes, and what it leads to stays" {
    var fixture: Fixture = try .create();
    defer fixture.destroy();
    const arena = fixture.memory.allocator();
    try fixture.write(&.{ "mine/a.shp", "mine/deep/b.shp", "mods/one/a.shp" });
    const mine = try std.fs.path.join(arena, &.{ fixture.game, "mine" });
    try stand_in.linkFolder(testing.io, mine, try std.fs.path.join(arena, &.{ fixture.game, "mods", "link" }));
    try stand_in.linkFolder(testing.io, mine, try std.fs.path.join(arena, &.{ fixture.game, "mods", "one", "inside" }));
    const listed = (try mods.read(testing.allocator, arena, testing.io, &stand_in.mods, fixture.game, &.{})).mods;
    for (listed) |mod| try testing.expectEqual(std.mem.eql(u8, mod.name, "link"), mod.linked);
    // Replaced, it is a link that goes too.
    var place = try fixture.open();
    _ = try place.put(.{ .path = try fixture.make(&place, "new"), .name = "link" }, "link");
    try place.take("one", false);
    try testing.expectEqual(null, place.close());
    try fixture.expectFiles(&.{ "mine/a.shp", "mine/deep/b.shp", "mods/link/a.shp=new" });
    try fixture.tmp.dir.deleteTree(testing.io, "mods/link");
    try stand_in.linkFolder(testing.io, mine, try std.fs.path.join(arena, &.{ fixture.game, "mods", "link" }));
    place = try fixture.open();
    try place.take("link", false);
    try testing.expectEqual(null, place.close());
    try fixture.expectFiles(&.{ "mine/a.shp", "mine/deep/b.shp", "mods/" });
}

test "a mod that another program holds stays whole" {
    if (builtin.os.tag != .windows) return error.SkipZigTest;
    var fixture: Fixture = try .create();
    defer fixture.destroy();
    const before = [_][]const u8{ "kept/one.pak.dat", "mods/one.pak", "mods/one.pak.sum" };
    try fixture.write(&before);
    const held = try stand_in.holdFile(try std.fs.path.join(fixture.memory.allocator(), &.{ fixture.game, "mods", "one.pak" }));
    var place = try fixture.open();
    const result = place.take("one.pak", true);
    held.close(testing.io);
    try testing.expect(result == error.FileBusy or result == error.AccessDenied);
    try testing.expectEqual(null, place.close());
    try fixture.expectFiles(&before);
}

test "on a disk that tells the cases apart, each mod has its own files" {
    if (builtin.os.tag != .linux) return error.SkipZigTest;
    var fixture: Fixture = try .create();
    defer fixture.destroy();
    try fixture.write(&.{ "mods/One.pak", "mods/One.pak.sum", "mods/one.pak" });
    var place = try fixture.open();
    try place.take("one.pak", false);
    try testing.expectEqual(null, place.close());
    try fixture.expectFiles(&.{ "mods/One.pak", "mods/One.pak.sum" });
}
