//! The mods in a game's folder: what is there, what each says of itself, and whether its archive is
//! whole. Which are on, and in what order they load, is in the game's settings (`mod_order.zig`).
//!
//! A mod is a folder of files, or an archive (`hog.zig`). It isn't trusted: all that is read of it
//! has a limit, and nothing of it is ever run.

const std = @import("std");
const Allocator = std.mem.Allocator;
const Io = std.Io;

const catalogue = @import("catalogue.zig");
const disk = @import("disk.zig");
const digestOf = @import("download.zig").digestOf;
const hog = @import("hog.zig");
const Job = @import("job.zig").Job;
const manifests = @import("mod_manifest.zig");
const Manifest = manifests.Manifest;
const png = @import("png.zig");
const refpack = @import("refpack.zig");
const spelled = @import("game_settings.zig").spelled;
const stand_in = @import("stand_in.zig");

/// How a game keeps its mods. All names match in any case.
pub const Description = struct {
    /// The folder of the mods, in the game's folder.
    folder: []const u8,
    /// What an archive's name ends with.
    archive_extension: []const u8,
    /// What the name of an archive's checksum file adds to the archive's.
    checksum_extension: []const u8,
    /// The files of a mod that describe it: its manifest, and its picture, a PNG.
    manifest: []const u8,
    manifest_layout: manifests.Layout,
    picture: []const u8,
    /// The other files of a mod that replace none of the game's: names, and what names end with.
    own_files: []const []const u8,
    own_extensions: []const []const u8,
    /// The section of the game's settings with a line for each mod, on or off, in the order they load.
    order_section: []const u8,
    /// The section with a line for each archive that was downloaded, which the game doesn't load
    /// without its checksum file.
    downloaded_section: []const u8,
    /// Where the game finds the mods it offers to download. Null when it offers none.
    repositories: ?catalogue.Description = null,
    /// How many mods the game's own screen lists.
    most_listed: usize,
    /// The folder of the game's where the mods save, each in a file named as the mod is in its folder,
    /// letter for letter, with this after it.
    saved_folder: []const u8,
    saved_extension: []const u8,

    /// The name mods need each other by: an archive's without its extension.
    pub fn plainName(description: *const Description, name: []const u8) []const u8 {
        return withoutEnd(name, description.archive_extension) orelse name;
    }

    /// Where the mod `name` saves, from the game's folder.
    pub fn savedFile(description: *const Description, arena: Allocator, name: []const u8) Allocator.Error![]const u8 {
        return std.mem.concat(arena, u8, &.{ description.saved_folder, std.fs.path.sep_str, name, description.saved_extension });
    }

    /// Whether `name` is that of a checksum file, which is never a mod's.
    pub fn isChecksumFile(description: *const Description, name: []const u8) bool {
        return withoutEnd(name, description.checksum_extension) != null;
    }

    /// Whether `name` is that of an archive, for a file.
    pub fn isArchive(description: *const Description, name: []const u8) bool {
        return withoutEnd(name, description.archive_extension) != null;
    }

    /// Whether the file `name` can replace one of the game's.
    pub fn replaces(description: *const Description, name: []const u8, manifest: *const Manifest) bool {
        for ([_][]const u8{ description.manifest, description.picture }) |own| if (std.ascii.eqlIgnoreCase(name, own)) return false;
        for ([_][]const []const u8{ description.own_files, manifest.files }) |list| {
            for (list) |own| if (std.ascii.eqlIgnoreCase(name, own)) return false;
        }
        const extension = std.fs.path.extension(name);
        for (description.own_extensions) |own| if (std.ascii.eqlIgnoreCase(extension, own)) return false;
        return true;
    }
};

fn withoutEnd(name: []const u8, end: []const u8) ?[]const u8 {
    if (name.len <= end.len or !std.ascii.endsWithIgnoreCase(name, end)) return null;
    return name[0 .. name.len - end.len];
}

// What is read of a mod at most.
const max_manifest = 256 * 1024;
pub const max_checksum_file = 64 * 1024;
/// The files of a folder.
const max_files = 65_536;
/// The names of the files of all the mods together, in bytes.
const max_names = 64 * 1024 * 1024;
/// What is in the folder of the mods.
const max_entries = 4096;
/// A picture, as a file and as pixels. The second is the game's limit.
const max_picture_file = 16 * 1024 * 1024;
const max_pixels = 16 * 1024 * 1024;
/// The longest name of a file that the game looks for.
const max_path = 260;

/// What an archive's checksum file says of it.
pub const Checksum = union(enum) {
    /// It has none, as a folder doesn't.
    none,
    /// The launcher hasn't compared the archive yet.
    unchecked,
    matches,
    differs,
    /// The file can't be read, isn't a checksum file, or isn't for this archive.
    unreadable: anyerror,
    malformed,
    for_another,
};

pub const Mod = struct {
    /// Its folder or its archive, as the disk spells it: what the game's settings call it.
    name: []const u8,
    kind: Kind,
    /// Whether that is a link to a folder or an archive elsewhere.
    linked: bool = false,
    /// Whether it saved something in the game's folder.
    saved: bool = false,
    /// Why the game can't open it. The rest is then empty.
    unreadable: ?anyerror = null,
    manifest: Manifest = .{},
    /// Why the manifest that is there couldn't be read. The game loads the mod without it.
    manifest_unread: ?anyerror = null,
    /// The files that can replace the game's, or another mod's, in small letters.
    files: []const []const u8 = &.{},
    checksum: Checksum = .none,
    /// The digest that the checksum file gives, and what tells whether the archive changed since it
    /// was compared.
    expected: ?Digest = null,
    size: u64 = 0,
    modified: i96 = 0,

    /// What the player knows it by.
    pub fn title(mod: *const Mod, description: *const Description) []const u8 {
        return mod.manifest.name orelse description.plainName(mod.name);
    }

    /// Takes what an earlier look at the same archive found.
    fn takeChecksum(mod: *Mod, known: []const Mod) void {
        if (mod.checksum != .unchecked) return;
        for (known) |earlier| {
            if (!std.mem.eql(u8, earlier.name, mod.name) or earlier.size != mod.size or earlier.modified != mod.modified) continue;
            if (earlier.expected == null or !std.mem.eql(u8, &earlier.expected.?, &mod.expected.?)) continue;
            switch (earlier.checksum) {
                .matches, .differs => mod.checksum = earlier.checksum,
                else => {},
            }
        }
    }
};

pub const Kind = enum { folder, archive };

pub const Digest = [std.crypto.hash.sha2.Sha256.digest_length]u8;

pub const Listing = struct {
    /// The full path of the folder of the mods. Null when the game's folder has none.
    folder: ?[]const u8 = null,
    /// In the folder's order.
    mods: []Mod = &.{},
};

/// The folder of the mods in the game's folder `game`, as the disk spells it, or null.
pub fn findFolder(arena: Allocator, io: Io, description: *const Description, game: []const u8) !?[]const u8 {
    var folder = try Io.Dir.cwd().openDir(io, game, .{ .iterate = true });
    defer folder.close(io);
    const name = try spelled(arena, io, folder, description.folder) orelse return null;
    return try std.fs.path.join(arena, &.{ game, name });
}

/// Reads the mods of the game in `game`. `known` is what was read before, whose archives needn't be
/// compared again where they are the same. What is returned is in `arena`, and what is needed
/// meanwhile in `gpa`.
pub fn read(gpa: Allocator, arena: Allocator, io: Io, description: *const Description, game: []const u8, known: []const Mod) !Listing {
    const path = try findFolder(arena, io, description, game) orelse return .{};
    var folder = try Io.Dir.cwd().openDir(io, path, .{ .iterate = true });
    defer folder.close(io);

    var mods: std.ArrayList(Mod) = .empty;
    var checksum_files: std.ArrayList([]const u8) = .empty;
    var entries = folder.iterate();
    var seen: usize = 0;
    while (try entries.next(io)) |entry| {
        seen += 1;
        if (seen > max_entries) return error.TooManyFiles;
        if (std.mem.startsWith(u8, entry.name, ".")) continue;
        if (withoutEnd(entry.name, description.checksum_extension) != null) {
            try checksum_files.append(arena, try arena.dupe(u8, entry.name));
            continue;
        }
        const kind = kindOf(io, folder, entry) catch |err| switch (err) {
            error.Canceled => |canceled| return canceled,
            else => continue,
        };
        const is_archive = withoutEnd(entry.name, description.archive_extension) != null;
        if (kind != .directory and !(kind == .file and is_archive)) continue;
        try mods.append(arena, .{
            .name = try arena.dupe(u8, entry.name),
            .kind = if (kind == .directory) .folder else .archive,
            .linked = entry.kind == .sym_link,
        });
    }
    if (Io.Dir.cwd().openDir(io, game, .{})) |own| {
        defer own.close(io);
        for (mods.items) |*mod| {
            own.access(io, try description.savedFile(arena, mod.name), .{}) catch |err| switch (err) {
                error.Canceled => |canceled| return canceled,
                else => continue,
            };
            mod.saved = true;
        }
    } else |err| if (err == error.Canceled) return error.Canceled;

    var reader: Reader = .{ .arena = arena, .io = io, .description = description, .folder = folder, .scratch = .init(gpa) };
    defer reader.scratch.deinit();
    for (mods.items) |*mod| {
        _ = reader.scratch.reset(.{ .retain_with_limit = max_manifest });
        reader.readMod(mod, checksum_files.items) catch |err| switch (err) {
            error.Canceled, error.OutOfMemory => |other| return other,
            else => mod.* = .{ .name = mod.name, .kind = mod.kind, .linked = mod.linked, .saved = mod.saved, .unreadable = err },
        };
        mod.takeChecksum(known);
    }
    return .{ .folder = path, .mods = mods.items };
}

const Reader = struct {
    arena: Allocator,
    io: Io,
    description: *const Description,
    folder: Io.Dir,
    /// For what is read of one mod and not kept.
    scratch: std.heap.ArenaAllocator,
    names_left: usize = max_names,

    fn readMod(reader: *Reader, mod: *Mod, checksum_files: []const []const u8) !void {
        const scratch = reader.scratch.allocator();
        const description = reader.description;
        var content: Content = try .open(scratch, reader.io, reader.folder, mod);
        defer content.close();
        if (content.read(scratch, description.manifest, max_manifest)) |text| {
            if (text) |given| mod.manifest = try .read(scratch, reader.arena, description.manifest_layout, given);
        } else |err| switch (err) {
            error.Canceled, error.OutOfMemory => |other| return other,
            else => mod.manifest_unread = err,
        }
        var files: std.ArrayList([]const u8) = .empty;
        for (0..content.count()) |at| {
            const name = content.name(at);
            if (name.len > max_path or !description.replaces(name, &mod.manifest)) continue;
            if (name.len + @sizeOf([]const u8) > reader.names_left) return error.TooManyFiles;
            reader.names_left -= name.len + @sizeOf([]const u8);
            try files.append(scratch, try std.ascii.allocLowerString(reader.arena, name));
        }
        mod.files = try reader.arena.dupe([]const u8, files.items);
        if (mod.kind == .archive) try reader.readChecksum(mod, checksum_files);
    }

    /// Reads the checksum file of the archive `mod` among `files`. Comparing the archive comes later,
    /// since it takes as long as reading the archive.
    fn readChecksum(reader: *Reader, mod: *Mod, files: []const []const u8) !void {
        const stat = try reader.folder.statFile(reader.io, mod.name, .{});
        mod.size = stat.size;
        mod.modified = stat.mtime.nanoseconds;
        const own = for (files) |file| {
            const of = withoutEnd(file, reader.description.checksum_extension).?;
            if (std.ascii.eqlIgnoreCase(of, mod.name)) break file;
        } else return;
        const text = disk.readFile(reader.io, reader.folder, own, reader.scratch.allocator(), .limited(max_checksum_file)) catch |err| switch (err) {
            error.Canceled, error.OutOfMemory => |other| return other,
            else => {
                mod.checksum = .{ .unreadable = err };
                return;
            },
        };
        mod.expected = digestIn(text, mod.name) catch {
            mod.checksum = .malformed;
            return;
        };
        mod.checksum = if (mod.expected == null) .for_another else .unchecked;
    }
};

/// The files of a mod while it is open.
const Content = union(enum) {
    folder: struct { io: Io, dir: Io.Dir, names: []const []const u8 },
    archive: hog.Archive,

    fn open(arena: Allocator, io: Io, parent: Io.Dir, mod: *const Mod) !Content {
        if (mod.kind == .archive) return .{ .archive = try .open(arena, io, parent, mod.name) };
        var dir = try parent.openDir(io, mod.name, .{ .iterate = true });
        errdefer dir.close(io);
        var names: std.ArrayList([]const u8) = .empty;
        var entries = dir.iterate();
        while (try entries.next(io)) |entry| {
            // The game takes the files directly in the folder, under the names an archive can have.
            if (std.mem.startsWith(u8, entry.name, ".") or !hog.isFileName(entry.name)) continue;
            const kind = kindOf(io, dir, entry) catch |err| switch (err) {
                error.Canceled => |canceled| return canceled,
                else => continue,
            };
            if (kind != .file) continue;
            if (names.items.len == max_files) return error.TooManyFiles;
            try names.append(arena, try arena.dupe(u8, entry.name));
        }
        return .{ .folder = .{ .io = io, .dir = dir, .names = names.items } };
    }

    fn close(content: *Content) void {
        switch (content.*) {
            .folder => |*folder| folder.dir.close(folder.io),
            .archive => |*archive| archive.close(),
        }
    }

    fn count(content: *const Content) usize {
        return switch (content.*) {
            .folder => |folder| folder.names.len,
            .archive => |archive| archive.entries.len,
        };
    }

    fn name(content: *const Content, at: usize) []const u8 {
        return switch (content.*) {
            .folder => |folder| folder.names[at],
            .archive => |archive| archive.entries[at].name,
        };
    }

    /// The file called `wanted`, expanded, when it takes at most `most` bytes. Null when there is none.
    fn read(content: *const Content, arena: Allocator, wanted: []const u8, most: usize) !?[]const u8 {
        switch (content.*) {
            .archive => |*archive| return try archive.read(arena, archive.find(wanted) orelse return null, most),
            .folder => |folder| {
                const spelling = for (folder.names) |own| {
                    if (std.ascii.eqlIgnoreCase(own, wanted)) break own;
                } else return null;
                const stored = disk.readFile(folder.io, folder.dir, spelling, arena, .limited(most + 1)) catch |err| return switch (err) {
                    error.StreamTooLong => error.TooLarge,
                    else => |other| other,
                };
                if (!refpack.isCompressed(stored)) return stored;
                return refpack.expand(arena, stored, most) catch |err| switch (err) {
                    // The game then takes the file as it is.
                    error.Damaged => stored,
                    else => |other| other,
                };
            },
        }
    }
};

/// The kind of `entry`, or of what it links to.
pub fn kindOf(io: Io, folder: Io.Dir, entry: Io.Dir.Entry) !Io.File.Kind {
    return switch (entry.kind) {
        .sym_link, .unknown => (try folder.statFile(io, entry.name, .{})).kind,
        else => entry.kind,
    };
}

/// The digest that the checksum file `text` gives for the archive `name`: on the line that names it,
/// or on the only line, whatever that names. Null when it has lines for others alone.
pub fn digestIn(text: []const u8, name: []const u8) error{Malformed}!?Digest {
    const digits = 2 * @sizeOf(Digest);
    var last: ?Digest = null;
    var count: usize = 0;
    var lines = std.mem.tokenizeAny(u8, text, "\r\n");
    while (lines.next()) |line| {
        if (line.len < digits + 3 or line[digits] != ' ' or (line[digits + 1] != ' ' and line[digits + 1] != '*')) return error.Malformed;
        var digest: Digest = undefined;
        _ = std.fmt.hexToBytes(&digest, line[0..digits]) catch return error.Malformed;
        if (std.ascii.eqlIgnoreCase(std.fs.path.basenameWindows(line[digits + 2 ..]), name)) return digest;
        last = digest;
        count += 1;
    }
    return if (count == 1) last else null;
}

/// Compares the archive `mod`, whose checksum isn't known yet, with its checksum file's digest.
fn compare(io: Io, folder: Io.Dir, mod: *const Mod) Io.Cancelable!Checksum {
    return if (sameDigest(io, folder, mod)) |same| if (same) .matches else .differs else |err| switch (err) {
        error.Canceled => |canceled| canceled,
        else => .{ .unreadable = err },
    };
}

fn sameDigest(io: Io, folder: Io.Dir, mod: *const Mod) !bool {
    const file = try folder.openFile(io, mod.name, .{});
    defer file.close(io);
    return std.mem.eql(u8, &try digestOf(io, file), &mod.expected.?);
}

/// Reads the mods, then compares the archives with their checksum files, which can be long.
pub const Reading = Job(union(enum) {
    /// In the job's memory.
    read: Listing,
    /// What comparing the mod at `mod` of the listing found.
    checked: struct { mod: usize, checksum: Checksum },
    failed: anyerror,
}, void);

/// The work of a `Reading`. `game` must live as long as the job, and `known` until it has read the
/// mods.
pub fn run(job: *Reading, description: *const Description, game: []const u8, known: []const Mod) Io.Cancelable!void {
    const listing = read(job.gpa, job.arena(), job.io, description, game, known) catch |err| switch (err) {
        error.Canceled => |canceled| return canceled,
        else => return job.send(.{ .failed = err }),
    };
    // The interface changes its own copy as the checksums come.
    const mods = job.gpa.dupe(Mod, listing.mods) catch |err| return job.send(.{ .failed = err });
    defer job.gpa.free(mods);
    try job.send(.{ .read = listing });
    if (listing.folder == null) return;
    var folder = Io.Dir.cwd().openDir(job.io, listing.folder.?, .{}) catch |err| switch (err) {
        error.Canceled => |canceled| return canceled,
        else => return job.send(.{ .failed = err }),
    };
    defer folder.close(job.io);
    for (mods, 0..) |*mod, at| {
        if (mod.checksum != .unchecked) continue;
        try job.send(.{ .checked = .{ .mod = at, .checksum = try compare(job.io, folder, mod) } });
    }
}

/// Reads the picture of one mod.
pub const Picturing = Job(union(enum) {
    /// In the job's memory. Null when the mod has none, or one that can't be shown.
    read: ?png.Picture,
}, void);

/// The work of a `Picturing`, for `mod`, in `folder`. What they point at must live as long as the job.
pub fn runPicture(job: *Picturing, description: *const Description, folder: []const u8, mod: Mod) Io.Cancelable!void {
    const picture = readPicture(job.arena(), job.io, description, folder, &mod) catch |err| switch (err) {
        error.Canceled => |canceled| return canceled,
        else => null,
    };
    try job.send(.{ .read = picture });
}

fn readPicture(arena: Allocator, io: Io, description: *const Description, folder: []const u8, mod: *const Mod) !?png.Picture {
    if (mod.unreadable != null) return null;
    var parent = try Io.Dir.cwd().openDir(io, folder, .{});
    defer parent.close(io);
    var content: Content = try .open(arena, io, parent, mod);
    defer content.close();
    const bytes = try content.read(arena, description.picture, max_picture_file) orelse return null;
    return try png.read(arena, bytes, max_pixels);
}

const testing = std.testing;

const Fixture = struct {
    memory: std.heap.ArenaAllocator,
    tmp: testing.TmpDir,
    game: []const u8,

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

    fn write(fixture: *Fixture, path: []const u8, data: []const u8) !void {
        if (std.fs.path.dirname(path)) |folder| try fixture.tmp.dir.createDirPath(testing.io, folder);
        try fixture.tmp.dir.writeFile(testing.io, .{ .sub_path = path, .data = data });
    }

    fn writeArchive(fixture: *Fixture, path: []const u8, members: []const hog.Member) !void {
        try fixture.write(path, try hog.build(fixture.memory.allocator(), members));
    }

    fn list(fixture: *Fixture, known: []const Mod) ![]Mod {
        return (try read(testing.allocator, fixture.memory.allocator(), testing.io, &stand_in.mods, fixture.game, known)).mods;
    }

    fn find(mods: []Mod, name: []const u8) ?*Mod {
        for (mods) |*mod| if (std.mem.eql(u8, mod.name, name)) return mod;
        return null;
    }
};

const manifest_text = "[Mod]\nName=Alpha\nVersion=1.2\nAuthor=Someone\n[Text]\nStrings=words.txt\n";

test "folders and archives are listed alike, with what they say of themselves" {
    var fixture: Fixture = try .create();
    defer fixture.destroy();
    // A game without mods has no folder for them.
    try testing.expectEqual(0, (try fixture.list(&.{})).len);

    try fixture.write("Mods/alpha/MOD.INI", manifest_text);
    for ([_][]const u8{ "Ship.SHP", "words.txt", "mod.png", "readme.MD", "script.luau", ".hidden", "inner/deep.shp" }) |file| {
        try fixture.write(try std.fmt.allocPrint(fixture.memory.allocator(), "Mods/alpha/{s}", .{file}), "x");
    }
    try fixture.writeArchive("Mods/Beta.PAK", &.{
        .{ .name = "mod.ini", .data = refpack.sample },
        .{ .name = "SHIP.shp", .data = "x" },
    });
    // None of these is a mod.
    for ([_][]const u8{ "Mods/notes.txt", "Mods/late.zip", "Mods/.part", "Mods/Beta.PAK.sum.part" }) |file| try fixture.write(file, "x");

    const mods = try fixture.list(&.{});
    try testing.expectEqual(2, mods.len);
    const alpha = Fixture.find(mods, "alpha").?;
    try testing.expectEqual(.folder, alpha.kind);
    try testing.expectEqualStrings("Alpha", alpha.title(&stand_in.mods));
    try testing.expectEqualStrings("1.2", alpha.manifest.version.?);
    try testing.expectEqualDeep(@as([]const []const u8, &.{"ship.shp"}), alpha.files);
    const beta = Fixture.find(mods, "Beta.PAK").?;
    try testing.expectEqual(.archive, beta.kind);
    try testing.expectEqual(null, beta.manifest_unread);
    // Its manifest was expanded, and gives no name.
    try testing.expectEqualStrings("Beta", beta.title(&stand_in.mods));
    try testing.expectEqualDeep(@as([]const []const u8, &.{"ship.shp"}), beta.files);
    try testing.expectEqual(Checksum.none, beta.checksum);
}

test "a mod that can't be opened is listed with the reason" {
    var fixture: Fixture = try .create();
    defer fixture.destroy();
    try fixture.write("mods/words.pak", "not an archive at all");
    try fixture.writeArchive("mods/leaving.pak", &.{.{ .name = "../out", .data = "" }});
    try fixture.writeArchive("mods/odd.pak", &.{ .{ .name = "mod.ini", .data = refpack.sample[0..9] }, .{ .name = "a", .data = "" } });
    const large = try fixture.memory.allocator().alloc(u8, max_manifest + 1);
    @memset(large, ' ');
    try fixture.write("mods/long/mod.ini", large);
    const mods = try fixture.list(&.{});
    try testing.expectEqual(error.NotAnArchive, Fixture.find(mods, "words.pak").?.unreadable.?);
    try testing.expectEqual(error.BadName, Fixture.find(mods, "leaving.pak").?.unreadable.?);
    // The game loads these without their manifest.
    const odd = Fixture.find(mods, "odd.pak").?;
    try testing.expectEqual(null, odd.unreadable);
    try testing.expectEqual(error.Damaged, odd.manifest_unread.?);
    try testing.expectEqual(error.TooLarge, Fixture.find(mods, "long").?.manifest_unread.?);
}

/// Runs a whole reading, and gives the mods with their checksums, in the fixture's memory.
fn finish(fixture: *Fixture, known: []const Mod) !struct { mods: []Mod, checked: usize } {
    const job: *Reading = try .create(testing.allocator, testing.io, null);
    defer job.destroy();
    try job.start(run, .{ &stand_in.mods, fixture.game, known });
    var mods: []Mod = &.{};
    var checked: usize = 0;
    while (!job.isOver()) {
        while (job.next()) |event| switch (event) {
            .read => |listing| {
                mods = try fixture.memory.allocator().dupe(Mod, listing.mods);
                for (mods) |*mod| mod.* = .{
                    .name = try fixture.memory.allocator().dupe(u8, mod.name),
                    .kind = mod.kind,
                    .checksum = mod.checksum,
                    .expected = mod.expected,
                    .size = mod.size,
                    .modified = mod.modified,
                };
            },
            .checked => |found| {
                mods[found.mod].checksum = found.checksum;
                checked += 1;
            },
            .failed => |err| return err,
        };
        try testing.io.sleep(.fromMilliseconds(1), .awake);
    }
    return .{ .mods = mods, .checked = checked };
}

test "an archive is compared with its checksum file, once" {
    var fixture: Fixture = try .create();
    defer fixture.destroy();
    const arena = fixture.memory.allocator();
    const bytes = try hog.build(arena, &.{.{ .name = "a.shp", .data = "a" }});
    var digest: Digest = undefined;
    std.crypto.hash.sha2.Sha256.hash(bytes, &digest, .{});
    const line = try std.fmt.allocPrint(arena, "{X}  elsewhere/Good.pak\n", .{&digest});
    const other = @as([64]u8, @splat('0')) ++ " *other.pak\r\n";
    for ([_]struct { []const u8, ?[]const u8 }{
        .{ "good", line },
        // One line counts whatever it names, and several only by the name.
        .{ "renamed", line },
        .{ "changed", other },
        .{ "listed", try std.mem.concat(arena, u8, &.{ other, line }) },
        .{ "words", "what is this\n" },
        .{ "bare", null },
    }) |case| {
        const name, const sums = case;
        try fixture.write(try std.fmt.allocPrint(arena, "mods/{s}.pak", .{name}), bytes);
        if (sums) |text| try fixture.write(try std.fmt.allocPrint(arena, "mods/{s}.pak.SUM", .{name}), text);
    }
    const first = try finish(&fixture, &.{});
    try testing.expectEqual(3, first.checked);
    try testing.expectEqual(6, first.mods.len);
    for ([_]struct { []const u8, Checksum }{
        .{ "good.pak", .matches },
        .{ "renamed.pak", .matches },
        .{ "changed.pak", .differs },
        .{ "listed.pak", .for_another },
        .{ "words.pak", .malformed },
        .{ "bare.pak", .none },
    }) |case| try testing.expectEqual(case[1], Fixture.find(first.mods, case[0]).?.checksum);

    // Read again, only the archive that changed is compared again.
    try fixture.writeArchive("mods/good.pak", &.{.{ .name = "a.shp", .data = "longer" }});
    const second = try finish(&fixture, first.mods);
    try testing.expectEqual(1, second.checked);
    try testing.expectEqual(Checksum.differs, Fixture.find(second.mods, "good.pak").?.checksum);
    try testing.expectEqual(Checksum.matches, Fixture.find(second.mods, "renamed.pak").?.checksum);
}

test "a mod's picture is read, and one that can't be is left out" {
    var fixture: Fixture = try .create();
    defer fixture.destroy();
    try fixture.write("mods/folder/MOD.png", png.sample);
    try fixture.writeArchive("mods/packed.pak", &.{.{ .name = "mod.png", .data = png.sample }});
    try fixture.write("mods/odd/mod.png", "not a picture");
    try fixture.write("mods/none/a.shp", "x");
    const folder = (try findFolder(fixture.memory.allocator(), testing.io, &stand_in.mods, fixture.game)).?;
    for (try fixture.list(&.{})) |mod| {
        const job: *Picturing = try .create(testing.allocator, testing.io, null);
        defer job.destroy();
        try job.start(runPicture, .{ &stand_in.mods, folder, mod });
        const picture = while (true) {
            if (job.next()) |event| break event.read;
            try testing.io.sleep(.fromMilliseconds(1), .awake);
        };
        const shown = std.mem.eql(u8, mod.name, "folder") or std.mem.eql(u8, mod.name, "packed.pak");
        try testing.expectEqual(shown, picture != null);
        if (picture) |given| try testing.expectEqual(2, given.width);
    }
}
