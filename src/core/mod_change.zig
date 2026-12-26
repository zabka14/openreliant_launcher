//! Adding a mod to a game, from a file or a folder of the player's or from a repository, and removing
//! one, in a job. What comes from the player is looked at before it is copied, and what is downloaded
//! is compared with what its repository says of it. `mod_place.zig` puts it in place.
//!
//! The player can give a mod as:
//!
//! - an archive of the game's format;
//! - a folder that is a mod, or that holds one;
//! - a `.zip` that holds either. When the mod's files are at its top, the mod is named after it.
//!
//! One that holds several mods is refused with their names, and so is one that holds none.

const std = @import("std");
const builtin = @import("builtin");
const Allocator = std.mem.Allocator;
const Io = std.Io;

const archives = @import("archive.zig");
const copy = @import("copy.zig");
const digestOf = @import("download.zig").digestOf;
const disk = @import("disk.zig");
const fetch = @import("fetch.zig");
const hog = @import("hog.zig");
const Job = @import("job.zig").Job;
const mods = @import("mods.zig");
const Description = mods.Description;
const mod_source = @import("mod_source.zig");
const paths = @import("paths.zig");
const Made = @import("mod_place.zig").Made;
const Origin = @import("mod_place.zig").Origin;
const Place = @import("mod_place.zig").Place;
const profile = @import("profile.zig");
const spelled = @import("game_settings.zig").spelled;
const stand_in = @import("stand_in.zig");
const stand_in_archive = @import("stand_in_archive.zig");
const StandInNetwork = @import("stand_in_network.zig").Network;

pub const Event = union(enum) {
    progress: Progress,
    /// A question: this mod is already there. It is replaced when the answer is true, and nothing is
    /// done otherwise.
    taken: []const u8,
    /// A question, before the mod gets this name: what the game's settings say of a mod that was
    /// downloaded under it must go, or the game doesn't load the new one. Nothing is done when the
    /// answer is false.
    ready: []const u8,
    /// A question that is no question: this mod is in place, and the game's settings have to say where it
    /// comes from. The work goes on once they do, whatever the answer. Even one that was cancelled too late
    /// sends it.
    origin: Origin,
    /// Even one that was cancelled too late sends it.
    added: struct { name: []const u8, has_folders: bool },
    removed: []const u8,
    /// It couldn't be downloaded, and nothing was changed.
    not_fetched: anyerror,
    /// Nothing was changed.
    refused: Refusal,
    /// Nothing was changed, because of this file or folder.
    failed: struct { path: []const u8, err: anyerror },
    /// What the launcher put here couldn't be deleted. The next change does it.
    left: []const u8,
};

/// In bytes.
pub const Progress = struct { done: u64, total: u64 };

/// Why what the player gave, or what was downloaded, isn't added.
pub const Refusal = union(enum) {
    /// It is no mod, and holds none.
    no_mod,
    /// It holds these, as the player reads them.
    several: []const u8,
    /// It holds the folder of the mods.
    holds_mods,
    /// The archive isn't one that the game opens.
    unreadable: anyerror,
    /// It isn't the archive that the checksum file beside it is for.
    checksum_differs,
    /// The `.zip` is damaged, or has files that would land elsewhere.
    zip_damaged,
    zip_unsafe,
    /// It holds more than the disk has room for, or than any mod does.
    zip_too_large,
    /// The game or the system can't have a mod of this name.
    bad_name: []const u8,
    /// This one has the same name, as an archive where the new one is a folder, or the other way round:
    /// the game would load both.
    twin: []const u8,
    /// The player put a mod of this name there as a folder, which is left alone.
    by_hand: []const u8,
    /// What was downloaded isn't what its repository says.
    digest_differs,
    /// In bytes.
    no_room: struct { needed: u64, free: u64 },
};

pub const Change = Job(Event, bool);

/// The extension of the other archives it takes, as the system's dialogs take it.
pub const zip_pattern = "zip";

/// What a `.zip` may hold: an archive of the game's can't be larger.
const max_unpacked = 4 * 1024 * 1024 * 1024;
/// The room to leave on the disk.
const margin = 100_000_000;

pub const Order = struct {
    description: *const Description,
    /// The game's folder: a full path.
    game: []const u8,
};

/// Adds the mod at `path`, a full path. What the arguments point at must live as long as the job.
pub fn add(job: *Change, order: Order, path: []const u8) Io.Cancelable!void {
    var work: Work = .{ .job = job, .arena = job.arena(), .io = job.io, .order = order, .at = path };
    try work.finish(work.addMod(path));
}

/// A mod of a repository, as `catalogue.Entry` has it.
pub const Wanted = struct {
    /// The name of its archive, without the ending: a plain name.
    id: []const u8,
    url: []const u8,
    reach: fetch.Reach,
    size: u64,
    digest: mods.Digest,
    repository: []const u8,
    /// Whether the player is asked before an archive of its name is replaced: nothing says that one was
    /// downloaded, so it may be their own.
    asks: bool,
};

/// Downloads the mod `wanted`, in the place of the archive of it that is there. A folder of its name is
/// left alone. What the arguments point at must live as long as the job.
pub fn get(job: *Change, order: Order, network: fetch.Network, wanted: Wanted) Io.Cancelable!void {
    var work: Work = .{ .job = job, .arena = job.arena(), .io = job.io, .order = order, .at = wanted.id };
    try work.finish(work.getMod(network, wanted));
}

/// Removes the mod called `name`, exactly as the folder has it, and with `saved` what it saved.
pub fn remove(job: *Change, order: Order, name: []const u8, saved: bool) Io.Cancelable!void {
    var work: Work = .{ .job = job, .arena = job.arena(), .io = job.io, .order = order, .at = name };
    try work.finish(work.removeMod(name, saved));
}

const Work = struct {
    job: *Change,
    arena: Allocator,
    io: Io,
    order: Order,
    /// What it is working on, for `Event.failed`.
    at: []const u8,
    place: ?Place = null,
    progress: Progress = .{ .done = 0, .total = 0 },
    /// The bytes copied when the last event was sent.
    told: u64 = 0,
    /// Why the disk didn't take what was downloaded, after `error.NotWritten`.
    unwritten: anyerror = error.WriteFailed,

    /// What it found to add, before it is copied.
    const Source = struct {
        path: []const u8,
        name: []const u8,
        kind: mods.Kind,
        has_folders: bool,
        /// Whether it is in the place already, and can be moved.
        ours: bool,
    };

    /// Cleans up, then says how it ended.
    fn finish(work: *Work, result: anyerror!Event) Io.Cancelable!void {
        const left = if (work.place) |*place| place.close() else null;
        const last: ?Event = result catch |err| switch (err) {
            error.Canceled => null,
            // The player's answer.
            error.Declined => null,
            error.NotWritten => .{ .failed = .{ .path = work.at, .err = work.unwritten } },
            else => .{ .failed = .{ .path = work.at, .err = err } },
        };
        if (last) |event| work.job.sendLast(event);
        if (left) |path| work.job.sendLast(.{ .left = path });
    }

    fn removeMod(work: *Work, name: []const u8, saved: bool) !Event {
        _ = try work.openPlace();
        work.at = try std.fs.path.join(work.arena, &.{ work.place.?.folder, name });
        work.place.?.take(name, saved) catch |err| switch (err) {
            // The mod went.
            error.SavedLeft => work.job.sendLast(.{ .left = try std.fs.path.join(work.arena, &.{ work.order.game, try work.order.description.savedFile(work.arena, name) }) }),
            else => return err,
        };
        return .{ .removed = name };
    }

    fn getMod(work: *Work, network: fetch.Network, wanted: Wanted) !Event {
        const name = try std.mem.concat(work.arena, u8, &.{ wanted.id, work.order.description.archive_extension });
        const place = try work.openPlace();
        work.at = try std.fs.path.join(work.arena, &.{ place.folder, name });
        if (try work.folderOf(name)) |folder| return .{ .refused = .{ .by_hand = folder } };
        const over = try place.find(name);
        if (over) |there| if (wanted.asks and !try work.job.ask(.{ .taken = there })) return error.Declined;
        if (try work.lacksRoom(wanted.size)) |why| return .{ .refused = why };

        work.progress.total = wanted.size;
        try work.job.send(.{ .progress = work.progress });
        const made = try work.copied();
        const digest = work.fetchTo(network, wanted, made) catch |err| switch (err) {
            error.Canceled, error.NotWritten => |other| return other,
            else => return .{ .not_fetched = err },
        };
        if (!std.mem.eql(u8, &digest, &wanted.digest)) return .{ .refused = .digest_differs };
        if (try work.lookAt(made)) |why| return .{ .refused = why };
        // The player may have put one there meanwhile.
        if (try work.folderOf(name)) |folder| return .{ .refused = .{ .by_hand = folder } };
        // The settings name a mod that was downloaded only once it is there with its checksum file: the
        // game refuses one without.
        const own = try place.put(.{ .path = made, .name = name, .digest = digest, .repository = wanted.repository }, over);
        // A cancel is too late: the mod is there.
        record(work, .{ .name = own, .repository = wanted.repository }) catch {};
        return .{ .added = .{ .name = own, .has_folders = false } };
    }

    /// The mod that the player put there as a folder, or under another ending, where the archive `name`
    /// would go. Null when there is none.
    fn folderOf(work: *Work, name: []const u8) !?[]const u8 {
        const place = &work.place.?;
        if (try place.findTwin(name)) |folder| return folder;
        const there = try place.find(name) orelse return null;
        const stat = try Io.Dir.cwd().statFile(work.io, try std.fs.path.join(work.arena, &.{ place.folder, there }), .{});
        return if (stat.kind == .directory) there else null;
    }

    /// Fetches the archive of `wanted` to `path`, and returns the digest of what came.
    fn fetchTo(work: *Work, network: fetch.Network, wanted: Wanted, path: []const u8) !mods.Digest {
        const Sha256 = std.crypto.hash.sha2.Sha256;
        const file = Io.Dir.cwd().createFile(work.io, path, .{ .exclusive = true }) catch |err| return work.notWritten(err);
        defer file.close(work.io);
        var buffers: [2][64 * 1024]u8 = undefined;
        var out = file.writer(work.io, &buffers[0]);
        var hashed: Io.Writer.Hashed(Sha256) = .initHasher(&out.interface, .init(.{}), &buffers[1]);
        network.get(.{
            .url = wanted.url,
            .limit = wanted.size,
            .exact = true,
            .reach = wanted.reach,
            .progress = .{ .context = work, .report = fetched },
        }, &hashed.writer) catch |err| return switch (err) {
            error.WriteFailed => work.notWritten(out.err orelse err),
            else => |other| other,
        };
        hashed.writer.flush() catch return work.notWritten(out.err orelse error.WriteFailed);
        out.interface.flush() catch return work.notWritten(out.err orelse error.WriteFailed);
        return hashed.hasher.finalResult();
    }

    /// Tells what went wrong with the disk from what did with the network.
    fn notWritten(work: *Work, err: anyerror) error{ Canceled, NotWritten } {
        if (err == error.Canceled) return error.Canceled;
        work.unwritten = err;
        return error.NotWritten;
    }

    fn fetched(context: *anyopaque, received: u64, _: ?u64) Io.Cancelable!void {
        const work: *Work = @ptrCast(@alignCast(context));
        work.progress.done = received;
        try work.job.send(.{ .progress = work.progress });
    }

    /// Why the disk can't take `size` more bytes, or null.
    fn lacksRoom(work: *Work, size: u64) !?Refusal {
        const free = try disk.free(work.job.gpa, work.place.?.making) orelse return null;
        const needed = size +| margin;
        return if (free < needed) .{ .no_room = .{ .needed = needed, .free = free } } else null;
    }

    fn addMod(work: *Work, given: []const u8) !Event {
        const arena = work.arena;
        const io = work.io;
        const description = work.order.description;
        const path = try std.fs.path.resolve(arena, &.{given});
        const base = std.fs.path.basename(path);
        const stat = try Io.Dir.cwd().statFile(io, path, .{});
        var source: Source = switch (stat.kind) {
            .directory => folder: {
                // The game's folder, or one above it.
                if (try mods.findFolder(arena, io, description, work.order.game)) |own| {
                    if (try work.holds(path, own)) return .{ .refused = .holds_mods };
                }
                if (try work.holds(path, work.order.game)) return .{ .refused = .holds_mods };
                break :folder switch (try work.findIn(path, base)) {
                    .source => |source| source,
                    .refused => |why| return .{ .refused = why },
                };
            },
            .file => if (description.isArchive(base))
                .{ .path = path, .name = base, .kind = .archive, .has_folders = false, .ours = false }
            else switch (try work.unpack(path)) {
                .source => |source| source,
                .refused => |why| return .{ .refused = why },
            },
            else => return .{ .refused = .no_mod },
        };

        // The answers come before a long copy.
        if (!profile.isKey(source.name) or !archives.isSafeName(source.name) or source.name[0] == '.' or description.isChecksumFile(source.name)) {
            return .{ .refused = .{ .bad_name = source.name } };
        }
        if (source.kind == .archive) if (try work.lookAt(source.path)) |why| return .{ .refused = why };
        const place = try work.openPlace();
        const over = try place.find(source.name);
        if (over) |there| {
            if (!try work.job.ask(.{ .taken = there })) return error.Declined;
        } else if (try place.findTwin(source.name)) |twin| return .{ .refused = .{ .twin = twin } };

        var made: Made = .{ .path = source.path, .name = source.name };
        if (!source.ours) {
            if (try work.copyIn(source)) |why| return .{ .refused = why };
            made.path = try work.copied();
        }
        if (source.kind == .archive) {
            // It may have changed while it was copied.
            if (try work.lookAt(made.path)) |why| return .{ .refused = why };
            switch (try work.compare(source.path, made.path)) {
                .none => {},
                .matches => |digest| made.digest = digest,
                .differs => return .{ .refused = .checksum_differs },
            }
        }
        work.at = try std.fs.path.join(arena, &.{ place.folder, source.name });
        // The player may have put one there meanwhile.
        if (over == null) if (try place.findTwin(source.name)) |twin| return .{ .refused = .{ .twin = twin } };
        if (!try work.job.ask(.{ .ready = over orelse source.name })) return error.Declined;
        source.name = try place.put(made, over);
        return .{ .added = .{ .name = source.name, .has_folders = source.has_folders } };
    }

    /// Has the game's settings say where a mod that is in place comes from, and waits until they do: the
    /// corner that remembers it goes after.
    fn record(context: *anyopaque, origin: Origin) anyerror!void {
        const work: *Work = @ptrCast(@alignCast(context));
        _ = work.job.ask(.{ .origin = origin }) catch |err| {
            work.job.sendLast(.{ .origin = origin });
            return err;
        };
    }

    fn openPlace(work: *Work) !*Place {
        if (work.place == null) work.place = try .open(work.arena, work.io, work.order.description, work.order.game, .{ .context = work, .record = record });
        return &work.place.?;
    }

    /// Whether the folder `path` is or holds `place`, once their links are followed.
    fn holds(work: *Work, path: []const u8, place: []const u8) !bool {
        const cwd = Io.Dir.cwd();
        return paths.isIn(work.arena, try cwd.realPathFileAlloc(work.io, place, work.arena), try cwd.realPathFileAlloc(work.io, path, work.arena));
    }

    const Looked = union(enum) { source: Source, refused: Refusal };

    /// The mod in the folder `path`. `name` is for the folder itself.
    fn findIn(work: *Work, path: []const u8, name: []const u8) !Looked {
        var folder = try Io.Dir.cwd().openDir(work.io, path, .{ .iterate = true });
        defer folder.close(work.io);
        switch (try mod_source.find(work.arena, work.io, work.order.description, folder)) {
            .none => return .{ .refused = .no_mod },
            .several => |list| {
                const names = try work.arena.alloc([]const u8, @min(list.len, 5));
                for (names, list[0..names.len]) |*one, mod| one.* = if (mod.path.len == 0) name else std.fs.path.basename(mod.path);
                const more = if (names.len < list.len) ", ..." else "";
                return .{ .refused = .{ .several = try std.mem.concat(work.arena, u8, &.{ try std.mem.join(work.arena, ", ", names), more }) } };
            },
            .one => |mod| return .{ .source = .{
                .path = if (mod.path.len == 0) path else try std.fs.path.join(work.arena, &.{ path, mod.path }),
                .name = if (mod.path.len == 0) name else std.fs.path.basename(mod.path),
                .kind = mod.kind,
                .has_folders = mod.has_folders,
                .ours = false,
            } },
        }
    }

    /// Unpacks the `.zip` at `path` where mods are made, and finds the mod in it.
    fn unpack(work: *Work, path: []const u8) !Looked {
        const io = work.io;
        const base = std.fs.path.basename(path);
        const extension = "." ++ zip_pattern;
        const file = try Io.Dir.cwd().openFile(io, path, .{});
        defer file.close(io);
        const named = std.ascii.endsWithIgnoreCase(base, extension);
        // The other kind it unpacks isn't what mods come in.
        if (try archives.Kind.of(io, file) != .zip) return .{ .refused = if (named) .zip_damaged else .no_mod };
        const place = try work.openPlace();
        const to = try std.fs.path.join(work.arena, &.{ place.making, "unpacked" });
        const free = try disk.free(work.job.gpa, place.making) orelse std.math.maxInt(u64);
        {
            const folder = try Io.Dir.cwd().createDirPathOpen(io, to, .{});
            defer folder.close(io);
            archives.unpack(io, file, folder, .{ .bytes = @min(max_unpacked, free -| margin) }) catch |err| return switch (err) {
                error.DamagedArchive, error.NotAnArchive => .{ .refused = .zip_damaged },
                error.UnsafeArchive => .{ .refused = .zip_unsafe },
                error.ArchiveTooLarge => .{ .refused = .zip_too_large },
                else => |other| other,
            };
        }
        var looked = try work.findIn(to, if (named) base[0 .. base.len - extension.len] else base);
        if (looked == .source) looked.source.ours = true;
        return looked;
    }

    /// Why the game wouldn't open the archive at `path`, or null.
    fn lookAt(work: *Work, path: []const u8) !?Refusal {
        // Its list can be long.
        var memory: std.heap.ArenaAllocator = .init(work.job.gpa);
        defer memory.deinit();
        var archive = hog.Archive.open(memory.allocator(), work.io, Io.Dir.cwd(), path) catch |err| return switch (err) {
            error.NotAnArchive, error.WrongSize, error.BadList, error.BadName, error.ListTooLong => .{ .unreadable = err },
            else => |other| other,
        };
        archive.close();
        return null;
    }

    const Compared = union(enum) { none, matches: mods.Digest, differs };

    /// Compares the archive at `path` with the checksum file beside the one at `original`, which it is
    /// a copy of. One that can't be used counts as none.
    fn compare(work: *Work, original: []const u8, path: []const u8) !Compared {
        const io = work.io;
        const name = std.fs.path.basename(original);
        var folder = try Io.Dir.cwd().openDir(io, std.fs.path.dirname(original).?, .{ .iterate = true });
        defer folder.close(io);
        const wanted = try std.mem.concat(work.arena, u8, &.{ name, work.order.description.checksum_extension });
        const beside = try spelled(work.arena, io, folder, wanted) orelse return .none;
        const text = disk.readFile(io, folder, beside, work.arena, .limited(mods.max_checksum_file)) catch |err| return switch (err) {
            error.Canceled, error.OutOfMemory => err,
            else => .none,
        };
        const expected = (mods.digestIn(text, name) catch null) orelse return .none;
        const file = try Io.Dir.cwd().openFile(io, path, .{});
        defer file.close(io);
        return if (std.mem.eql(u8, &try digestOf(io, file), &expected)) .{ .matches = expected } else .differs;
    }

    fn copied(work: *Work) Allocator.Error![]const u8 {
        return std.fs.path.join(work.arena, &.{ work.place.?.making, "mod" });
    }

    /// Copies the mod where mods are made. A folder is copied with all it holds.
    fn copyIn(work: *Work, source: Source) !?Refusal {
        const arena = work.arena;
        const io = work.io;
        const cwd = Io.Dir.cwd();
        const to = try work.copied();
        var folders: std.ArrayList([]const u8) = .empty;
        var files: std.ArrayList([]const u8) = .empty;
        switch (source.kind) {
            .archive => {
                work.progress.total = (try cwd.statFile(io, source.path, .{})).size;
                try files.append(arena, "");
            },
            .folder => {
                try folders.append(arena, "");
                var folder = try cwd.openDir(io, source.path, .{ .iterate = true });
                defer folder.close(io);
                var walker = try folder.walk(work.job.gpa);
                defer walker.deinit();
                while (try walker.next(io)) |entry| {
                    try work.job.check();
                    const inside = try arena.dupe(u8, entry.path);
                    if (entry.kind == .directory) {
                        try folders.append(arena, inside);
                        continue;
                    }
                    work.at = try std.fs.path.join(arena, &.{ source.path, inside });
                    // The file a link points at is copied in the link's place.
                    const stat = try folder.statFile(io, inside, .{});
                    if (stat.kind == .directory) return error.LinkToFolder;
                    if (stat.kind != .file) return error.NotAFile;
                    work.progress.total += stat.size;
                    try files.append(arena, inside);
                }
            },
        }
        if (try work.lacksRoom(work.progress.total)) |why| return why;
        for (folders.items) |inside| try cwd.createDirPath(io, try std.fs.path.join(arena, &.{ to, inside }));
        try work.job.send(.{ .progress = work.progress });
        const buffer = try work.job.gpa.alloc(u8, copy.buffer_size);
        defer work.job.gpa.free(buffer);
        for (files.items) |inside| {
            work.at = if (inside.len == 0) source.path else try std.fs.path.join(arena, &.{ source.path, inside });
            const from = try cwd.openFile(io, work.at, .{});
            defer from.close(io);
            const into = try cwd.createFile(io, if (inside.len == 0) to else try std.fs.path.join(arena, &.{ to, inside }), .{ .exclusive = true });
            defer into.close(io);
            try copy.pour(io, from, into, buffer, work);
        }
        return null;
    }

    /// Called by `copy.pour`.
    pub fn poured(work: *Work, count: usize) !void {
        try work.job.check();
        work.progress.done += count;
        if (work.progress.done - work.told < copy.step) return;
        work.told = work.progress.done;
        try work.job.send(.{ .progress = work.progress });
    }
};

const testing = std.testing;

/// A game, and beside it what the player gives.
const Fixture = struct {
    memory: std.heap.ArenaAllocator,
    tmp: testing.TmpDir,
    root: []const u8,
    /// What the questions said, and what they are answered.
    asked: ?[]const u8 = null,
    readied: ?[]const u8 = null,
    replace: bool = true,
    allow: bool = true,
    left: usize = 0,
    origin: ?Origin = null,
    /// Made when the first progress comes, as the player would while a mod is on its way. Then `made` is
    /// set.
    meanwhile: ?[]const u8 = null,
    made: Io.Event = .unset,

    fn create() !Fixture {
        var memory: std.heap.ArenaAllocator = .init(testing.allocator);
        errdefer memory.deinit();
        var tmp = testing.tmpDir(.{ .iterate = true });
        errdefer tmp.cleanup();
        const root = try tmp.dir.realPathFileAlloc(testing.io, ".", memory.allocator());
        try tmp.dir.createDirPath(testing.io, "game");
        try tmp.dir.createDirPath(testing.io, "given");
        return .{ .memory = memory, .tmp = tmp, .root = root };
    }

    fn destroy(fixture: *Fixture) void {
        fixture.tmp.cleanup();
        fixture.memory.deinit();
    }

    fn path(fixture: *Fixture, name: []const u8) ![]const u8 {
        return std.fs.path.join(fixture.memory.allocator(), &.{ fixture.root, name });
    }

    fn write(fixture: *Fixture, name: []const u8, data: []const u8) !void {
        if (std.fs.path.dirnamePosix(name)) |folder| try fixture.tmp.dir.createDirPath(testing.io, folder);
        try fixture.tmp.dir.writeFile(testing.io, .{ .sub_path = name, .data = data });
    }

    fn archive(fixture: *Fixture, text: []const u8) ![]const u8 {
        return hog.build(fixture.memory.allocator(), &.{.{ .name = "a.shp", .data = text }});
    }

    fn zip(fixture: *Fixture, name: []const u8, entries: []const stand_in_archive.Entry) !void {
        try fixture.write(name, try stand_in_archive.make(fixture.memory.allocator(), .zip, entries));
    }

    const What = union(enum) {
        add: []const u8,
        remove: struct { name: []const u8, saved: bool },
        get: struct { network: *StandInNetwork, wanted: Wanted },
    };

    fn start(fixture: *Fixture, what: What) !*Change {
        const job: *Change = try .create(testing.allocator, testing.io, null);
        errdefer job.destroy();
        const order: Order = .{ .description = &stand_in.mods, .game = try fixture.path("game") };
        switch (what) {
            .add => |name| try job.start(module.add, .{ order, try fixture.path(name) }),
            .remove => |mod| try job.start(module.remove, .{ order, mod.name, mod.saved }),
            .get => |given| try job.start(module.get, .{ order, given.network.network(), given.wanted }),
        }
        return job;
    }

    /// Runs the job and answers its questions. Gives how it ended, in the fixture's memory.
    fn run(fixture: *Fixture, what: What) !?Event {
        const job = try fixture.start(what);
        defer job.destroy();
        return fixture.wait(job);
    }

    fn wait(fixture: *Fixture, job: *Change) !?Event {
        const arena = fixture.memory.allocator();
        fixture.asked = null;
        fixture.readied = null;
        var last: ?Event = null;
        for (0..4000) |_| {
            while (job.next()) |event| switch (event) {
                .progress => |progress| {
                    try testing.expect(progress.done <= progress.total);
                    if (fixture.meanwhile) |name| try fixture.tmp.dir.createDirPath(testing.io, name);
                    fixture.meanwhile = null;
                    fixture.made.set(testing.io);
                },
                .taken => |name| {
                    fixture.asked = try arena.dupe(u8, name);
                    job.answer(fixture.replace);
                },
                .ready => |name| {
                    fixture.readied = try arena.dupe(u8, name);
                    job.answer(fixture.allow);
                },
                .left => fixture.left += 1,
                .added => |mod| last = .{ .added = .{ .name = try arena.dupe(u8, mod.name), .has_folders = mod.has_folders } },
                .removed => |name| last = .{ .removed = try arena.dupe(u8, name) },
                .refused => |why| last = .{ .refused = switch (why) {
                    inline .several, .bad_name, .twin, .by_hand => |words, tag| @unionInit(Refusal, @tagName(tag), try arena.dupe(u8, words)),
                    else => why,
                } },
                .origin => |origin| {
                    fixture.origin = .{ .name = try arena.dupe(u8, origin.name), .repository = try arena.dupe(u8, origin.repository) };
                    job.answer(true);
                },
                .not_fetched => last = event,
                .failed => |failed| last = .{ .failed = .{ .path = try arena.dupe(u8, failed.path), .err = failed.err } },
            };
            if (job.isOver()) return last;
            try testing.io.sleep(.fromMilliseconds(2), .awake);
        }
        return error.TestTimedOut;
    }

    fn expectAdded(fixture: *Fixture, given: []const u8, name: []const u8) !void {
        const event = try fixture.run(.{ .add = given }) orelse return error.TestExpectedEvent;
        try testing.expect(event == .added);
        try testing.expectEqualStrings(name, event.added.name);
    }

    fn expectRefused(fixture: *Fixture, given: []const u8, why: std.meta.Tag(Refusal)) !Refusal {
        const event = try fixture.run(.{ .add = given }) orelse return error.TestExpectedEvent;
        try testing.expect(event == .refused);
        try testing.expectEqual(why, std.meta.activeTag(event.refused));
        return event.refused;
    }

    fn expectText(fixture: *Fixture, name: []const u8, text: []const u8) !void {
        try testing.expectEqualStrings(text, try fixture.tmp.dir.readFileAlloc(testing.io, name, fixture.memory.allocator(), .unlimited));
    }

    /// What is in the folder of the mods, in the order of the names. Null when there is no folder.
    fn expectMods(fixture: *Fixture, expected: ?[]const []const u8) !void {
        const arena = fixture.memory.allocator();
        var folder = fixture.tmp.dir.openDir(testing.io, "game/mods", .{ .iterate = true }) catch |err| {
            try testing.expectEqual(error.FileNotFound, err);
            return testing.expectEqual(null, expected);
        };
        defer folder.close(testing.io);
        var found: std.ArrayList([]const u8) = .empty;
        var entries = folder.iterate();
        while (try entries.next(testing.io)) |entry| try found.append(arena, try arena.dupe(u8, entry.name));
        std.mem.sort([]const u8, found.items, {}, paths.isBefore);
        try testing.expectEqualStrings(try std.mem.join(arena, " ", expected orelse return error.TestExpectedNoFolder), try std.mem.join(arena, " ", found.items));
    }
};
const module = @This();

test "an archive of the game's is added as it is" {
    var fixture: Fixture = try .create();
    defer fixture.destroy();
    const bytes = try fixture.archive("ship");
    try fixture.write("given/Viper.PAK", bytes);
    try fixture.expectAdded("given/Viper.PAK", "Viper.PAK");
    try testing.expectEqual(null, fixture.asked);
    try testing.expectEqualStrings("Viper.PAK", fixture.readied.?);
    try fixture.expectMods(&.{"Viper.PAK"});
    try fixture.expectText("game/mods/Viper.PAK", bytes);
    try fixture.expectText("given/Viper.PAK", bytes);
    try testing.expectEqual(0, fixture.left);
}

test "an archive is compared with the checksum file beside it, which comes along" {
    var fixture: Fixture = try .create();
    defer fixture.destroy();
    const arena = fixture.memory.allocator();
    const bytes = try fixture.archive("ship");
    var digest: mods.Digest = undefined;
    std.crypto.hash.sha2.Sha256.hash(bytes, &digest, .{});
    try fixture.write("given/one.pak", bytes);
    try fixture.write("given/one.pak.SUM", try std.fmt.allocPrint(arena, "{X} *one.pak\r\n", .{&digest}));
    try fixture.expectAdded("given/one.pak", "one.pak");
    try fixture.expectMods(&.{ "one.pak", "one.pak.sum" });
    try fixture.expectText("game/mods/one.pak.sum", try std.fmt.allocPrint(arena, "{x}  one.pak\n", .{&digest}));

    try fixture.write("given/two.pak", bytes);
    try fixture.write("given/two.pak.sum", @as([64]u8, @splat('0')) ++ "  two.pak\n");
    _ = try fixture.expectRefused("given/two.pak", .checksum_differs);
    // One that isn't a checksum file says nothing.
    try fixture.write("given/two.pak.sum", "words");
    try fixture.expectAdded("given/two.pak", "two.pak");
    try fixture.expectMods(&.{ "one.pak", "one.pak.sum", "two.pak" });
}

test "a mod's folder is added with all it holds, and so is one in the folder given" {
    var fixture: Fixture = try .create();
    defer fixture.destroy();
    try fixture.write("given/viper/mod.ini", "[Mod]");
    try fixture.write("given/viper/docs/more.txt", "more");
    try fixture.write("given/outer/readme.txt", "read");
    try fixture.write("given/outer/coyote/a.shp", "ship");
    const event = (try fixture.run(.{ .add = "given/viper" })).?;
    try testing.expectEqualStrings("viper", event.added.name);
    try testing.expect(event.added.has_folders);
    try fixture.expectAdded("given/outer", "coyote");
    try fixture.expectMods(&.{ "coyote", "viper" });
    try fixture.expectText("game/mods/viper/docs/more.txt", "more");
    try fixture.expectText("given/viper/mod.ini", "[Mod]");
}

test "a zip can hold a mod's folder, its files at the top, or an archive of the game's" {
    var fixture: Fixture = try .create();
    defer fixture.destroy();
    try fixture.zip("given/download.zip", &.{ .{ .name = "readme.txt", .data = "read" }, .{ .name = "viper/" }, .{ .name = "viper/mod.ini", .data = "[Mod]" }, .{ .name = "viper/a.shp", .data = "ship" } });
    try fixture.expectAdded("given/download.zip", "viper");
    try fixture.expectText("game/mods/viper/a.shp", "ship");
    try fixture.zip("given/coyote.ZIP", &.{ .{ .name = "mod.ini", .data = "[Mod]" }, .{ .name = "b.shp", .data = "ship" } });
    try fixture.expectAdded("given/coyote.ZIP", "coyote");
    try fixture.expectText("game/mods/coyote/b.shp", "ship");
    const bytes = try fixture.archive("ship");
    try fixture.zip("given/more.zip", &.{ .{ .name = "in/hound.pak", .data = bytes }, .{ .name = "in/readme.txt" } });
    try fixture.expectAdded("given/more.zip", "hound.pak");
    try fixture.expectText("game/mods/hound.pak", bytes);
    try fixture.expectMods(&.{ "coyote", "hound.pak", "viper" });
}

test "what is no mod, or several, is refused, and nothing is left" {
    var fixture: Fixture = try .create();
    defer fixture.destroy();
    try fixture.zip("given/two.zip", &.{ .{ .name = "one/mod.ini" }, .{ .name = "two/mod.ini" } });
    try testing.expectEqualStrings("one, two", (try fixture.expectRefused("given/two.zip", .several)).several);
    try fixture.zip("given/none.zip", &.{.{ .name = "readme.txt", .data = "read" }});
    _ = try fixture.expectRefused("given/none.zip", .no_mod);
    _ = try fixture.expectRefused("given/none.zip", .no_mod);
    try fixture.write("given/notes.txt", "words");
    _ = try fixture.expectRefused("given/notes.txt", .no_mod);
    try fixture.write("given/empty/readme.txt", "words");
    _ = try fixture.expectRefused("given/empty", .no_mod);
    try fixture.write("given/words.pak", "not an archive");
    try testing.expectEqual(error.NotAnArchive, (try fixture.expectRefused("given/words.pak", .unreadable)).unreadable);
    try fixture.zip("given/inner.zip", &.{.{ .name = "words.pak", .data = "not an archive" }});
    _ = try fixture.expectRefused("given/inner.zip", .unreadable);
    try fixture.write("given/broken.zip", "PK\x03\x04 and no more");
    _ = try fixture.expectRefused("given/broken.zip", .zip_damaged);
    try fixture.write("given/words.zip", "words");
    _ = try fixture.expectRefused("given/words.zip", .zip_damaged);
    try fixture.zip("given/out.zip", &.{ .{ .name = "one/mod.ini" }, .{ .name = "../../../../out.txt" } });
    _ = try fixture.expectRefused("given/out.zip", .zip_unsafe);
    // A mod's files in what only another program opens.
    try fixture.write("given/tarred.tar.gz", try stand_in_archive.make(fixture.memory.allocator(), .tar_gz, &.{.{ .name = "one/mod.ini" }}));
    _ = try fixture.expectRefused("given/tarred.tar.gz", .no_mod);
    // Names the game's settings can't hold, or that the game leaves out.
    for ([_][]const u8{ "a=b", ".one", "[one]", "one.sum" }) |name| {
        try fixture.write(try std.fmt.allocPrint(fixture.memory.allocator(), "given/{s}/mod.ini", .{name}), "");
        const path = try std.mem.concat(fixture.memory.allocator(), u8, &.{ "given/", name });
        try testing.expectEqualStrings(name, (try fixture.expectRefused(path, .bad_name)).bad_name);
    }
    const gone = (try fixture.run(.{ .add = "given/nothing" })).?;
    try testing.expectEqual(error.FileNotFound, gone.failed.err);
    try fixture.expectMods(null);
    try testing.expectError(error.FileNotFound, fixture.tmp.dir.access(testing.io, "out.txt", .{}));
}

test "the folder of the mods and those above it aren't a mod" {
    var fixture: Fixture = try .create();
    defer fixture.destroy();
    try fixture.write("game/game.dat", "");
    _ = try fixture.expectRefused("game", .holds_mods);
    try fixture.write("game/mods/one/mod.ini", "");
    for ([_][]const u8{ "game", "game/mods", "." }) |path| _ = try fixture.expectRefused(path, .holds_mods);
    try fixture.expectMods(&.{"one"});
}

test "a mod that is there is replaced only when the player says so" {
    var fixture: Fixture = try .create();
    defer fixture.destroy();
    try fixture.write("game/mods/Viper.pak", "old");
    try fixture.write("game/mods/Viper.pak.sum", "old");
    try fixture.write("game/mods/coyote/old.shp", "old");
    const bytes = try fixture.archive("new");
    try fixture.write("given/viper.pak", bytes);
    try fixture.write("given/coyote/new.shp", "new");
    fixture.replace = false;
    for ([_][2][]const u8{ .{ "given/viper.pak", "Viper.pak" }, .{ "given/coyote", "coyote" } }) |case| {
        try testing.expectEqual(null, try fixture.run(.{ .add = case[0] }));
        try testing.expectEqualStrings(case[1], fixture.asked.?);
        try testing.expectEqual(null, fixture.readied);
    }
    // Nor when the game's settings can't follow.
    fixture.replace = true;
    fixture.allow = false;
    try testing.expectEqual(null, try fixture.run(.{ .add = "given/viper.pak" }));
    try fixture.expectText("game/mods/Viper.pak", "old");
    try fixture.expectText("game/mods/coyote/old.shp", "old");
    try fixture.expectMods(&.{ "Viper.pak", "Viper.pak.sum", "coyote" });

    fixture.allow = true;
    try fixture.expectAdded("given/viper.pak", "Viper.pak");
    try fixture.expectText("game/mods/Viper.pak", bytes);
    try fixture.expectAdded("given/coyote", "coyote");
    try testing.expectError(error.FileNotFound, fixture.tmp.dir.access(testing.io, "game/mods/coyote/old.shp", .{}));
    try fixture.expectMods(&.{ "Viper.pak", "coyote" });
    // One that is given from its own place stays.
    try fixture.expectAdded("game/mods/coyote", "coyote");
    try fixture.expectText("game/mods/coyote/new.shp", "new");
    // The other kind isn't replaced: it is another mod.
    try fixture.write("given/COYOTE.pak", bytes);
    try testing.expectEqualStrings("coyote", (try fixture.expectRefused("given/COYOTE.pak", .twin)).twin);
    try fixture.expectMods(&.{ "Viper.pak", "coyote" });
}

test "adding a mod that is cancelled leaves nothing" {
    var fixture: Fixture = try .create();
    defer fixture.destroy();
    try fixture.write("given/large/mod.ini", "");
    {
        const large = try fixture.tmp.dir.createFile(testing.io, "given/large/large.dat", .{});
        defer large.close(testing.io);
        try large.setLength(testing.io, 1 << 30);
    }
    const job = try fixture.start(.{ .add = "given/large" });
    defer job.destroy();
    while (true) {
        if (job.next()) |event| switch (event) {
            .progress => |progress| if (progress.done > 0) break,
            else => return error.TestUnexpectedResult,
        };
        try testing.io.sleep(.fromMilliseconds(1), .awake);
    }
    // The game finds nothing of it meanwhile.
    const seen = try mods.read(testing.allocator, fixture.memory.allocator(), testing.io, &stand_in.mods, try fixture.path("game"), &.{});
    try testing.expectEqual(0, seen.mods.len);
    job.cancel();
    try testing.expectEqual(null, try fixture.wait(job));
    try fixture.expectMods(null);

    // And while it asks.
    try fixture.write("game/mods/one.pak", "old");
    try fixture.write("given/one.pak", try fixture.archive("new"));
    const asking = try fixture.start(.{ .add = "given/one.pak" });
    while (asking.next() == null) try testing.io.sleep(.fromMilliseconds(1), .awake);
    asking.destroy();
    try fixture.expectMods(&.{"one.pak"});
    try fixture.expectText("game/mods/one.pak", "old");
}

test "a link to a folder in a mod stops the copy, and is named" {
    var fixture: Fixture = try .create();
    defer fixture.destroy();
    try fixture.write("given/one/mod.ini", "");
    try stand_in.linkFolder(testing.io, try fixture.path("given"), try fixture.path("given/one/link"));
    const failed = (try fixture.run(.{ .add = "given/one" })).?.failed;
    try testing.expectEqual(error.LinkToFolder, failed.err);
    try testing.expect(std.mem.endsWith(u8, failed.path, "link"));
    try fixture.expectMods(null);
}

test "a mod is removed with what it saved only when the player says so" {
    var fixture: Fixture = try .create();
    defer fixture.destroy();
    for ([_][]const u8{ "game/mods/one.pak", "game/mods/one/a.shp", "game/mods/two/a.shp", "game/kept/one.pak.dat", "game/kept/one.dat" }) |file| try fixture.write(file, "x");
    try testing.expectEqualStrings("one.pak", (try fixture.run(.{ .remove = .{ .name = "one.pak", .saved = false } })).?.removed);
    try fixture.expectMods(&.{ "one", "two" });
    try fixture.expectText("game/kept/one.pak.dat", "x");
    const found = try mods.read(testing.allocator, fixture.memory.allocator(), testing.io, &stand_in.mods, try fixture.path("game"), &.{});
    for (found.mods) |mod| try testing.expectEqual(std.mem.eql(u8, mod.name, "one"), mod.saved);
    try testing.expectEqualStrings("one", (try fixture.run(.{ .remove = .{ .name = "one", .saved = true } })).?.removed);
    try fixture.expectMods(&.{"two"});
    try testing.expectError(error.FileNotFound, fixture.tmp.dir.access(testing.io, "game/kept/one.dat", .{}));
    try fixture.expectText("game/kept/one.pak.dat", "x");
    try testing.expectEqual(error.FileNotFound, (try fixture.run(.{ .remove = .{ .name = "one", .saved = true } })).?.failed.err);
}

/// The mod `viper` of a repository, whose archive is `bytes`.
fn testWanted(network: *StandInNetwork, bytes: []const u8) !Wanted {
    const url = "https://mods.example.test/viper.pak";
    try network.put(url, .{ .bytes = bytes });
    var digest: mods.Digest = undefined;
    std.crypto.hash.sha2.Sha256.hash(bytes, &digest, .{});
    return .{ .id = "viper", .url = url, .reach = .stranger, .size = bytes.len, .digest = digest, .repository = "official", .asks = false };
}

test "a mod is downloaded with its checksum file, and takes the place of its older archive" {
    var fixture: Fixture = try .create();
    defer fixture.destroy();
    var network: StandInNetwork = .init();
    defer network.deinit();
    const wanted = try testWanted(&network, try fixture.archive("ship"));
    const what: Fixture.What = .{ .get = .{ .network = &network, .wanted = wanted } };
    try testing.expectEqualStrings("viper.pak", (try fixture.run(what)).?.added.name);
    try testing.expectEqualStrings("viper.pak", fixture.origin.?.name);
    try testing.expectEqualStrings("official", fixture.origin.?.repository);
    try fixture.expectMods(&.{ "viper.pak", "viper.pak.sum" });
    try fixture.expectText("game/mods/viper.pak", try fixture.archive("ship"));
    try fixture.expectText("game/mods/viper.pak.sum", try std.fmt.allocPrint(fixture.memory.allocator(), "{x}  viper.pak\n", .{&wanted.digest}));

    // It keeps the name that the disk has, which the game's settings go by.
    try fixture.tmp.dir.deleteTree(testing.io, "game/mods");
    try fixture.write("game/mods/VIPER.pak", "old");
    try testing.expectEqualStrings("VIPER.pak", (try fixture.run(what)).?.added.name);
    try fixture.expectMods(&.{ "VIPER.pak", "VIPER.pak.sum" });
    try testing.expectEqual(0, fixture.left);
}

test "a folder that the player put there is left alone, and nothing is downloaded" {
    var fixture: Fixture = try .create();
    defer fixture.destroy();
    var network: StandInNetwork = .init();
    defer network.deinit();
    const wanted = try testWanted(&network, try fixture.archive("ship"));
    for ([_][]const u8{ "Viper", "viper.pak" }) |name| {
        try fixture.write(try std.fmt.allocPrint(fixture.memory.allocator(), "game/mods/{s}/a.shp", .{name}), "mine");
        try testing.expectEqualStrings(name, (try fixture.run(.{ .get = .{ .network = &network, .wanted = wanted } })).?.refused.by_hand);
        try fixture.expectMods(&.{name});
        try fixture.tmp.dir.deleteTree(testing.io, "game/mods");
    }
    try testing.expectEqual(0, network.asked.items.len);
}

test "what isn't what the repository says is refused, and the archive that was there stays" {
    var fixture: Fixture = try .create();
    defer fixture.destroy();
    var network: StandInNetwork = .init();
    defer network.deinit();
    const good = try testWanted(&network, try fixture.archive("ship"));
    try fixture.write("game/mods/viper.pak", "old");
    try fixture.write("game/mods/viper.pak.sum", "sum");
    var wrong = good;
    wrong.digest[31] ^= 1;
    try testing.expectEqual(.digest_differs, std.meta.activeTag((try fixture.run(.{ .get = .{ .network = &network, .wanted = wrong } })).?.refused));
    for ([_]u64{ good.size - 1, good.size + 1 }) |size| {
        wrong = good;
        wrong.size = size;
        try testing.expectEqual(error.WrongLength, (try fixture.run(.{ .get = .{ .network = &network, .wanted = wrong } })).?.not_fetched);
    }
    wrong = good;
    wrong.url = "https://mods.example.test/gone.pak";
    try testing.expectEqual(error.NotFound, (try fixture.run(.{ .get = .{ .network = &network, .wanted = wrong } })).?.not_fetched);
    const words = try testWanted(&network, "words");
    try testing.expectEqual(.unreadable, std.meta.activeTag((try fixture.run(.{ .get = .{ .network = &network, .wanted = words } })).?.refused));
    try fixture.expectMods(&.{ "viper.pak", "viper.pak.sum" });
    try fixture.expectText("game/mods/viper.pak", "old");
    try fixture.expectText("game/mods/viper.pak.sum", "sum");
}

test "a download that is cancelled leaves nothing" {
    var fixture: Fixture = try .create();
    defer fixture.destroy();
    for ([_]bool{ false, true }) |there| {
        var network: StandInNetwork = .init();
        defer network.deinit();
        var wanted = try testWanted(&network, try fixture.archive("ship"));
        try network.put(wanted.url, .{ .stays = "sh" });
        wanted.size = 1000;
        if (there) try fixture.write("game/mods/viper.pak", "old");
        const job = try fixture.start(.{ .get = .{ .network = &network, .wanted = wanted } });
        defer job.destroy();
        try network.waiting.wait(testing.io);
        job.cancel();
        try testing.expectEqual(null, try fixture.wait(job));
        try fixture.expectMods(if (there) &.{"viper.pak"} else null);
    }
    try fixture.expectText("game/mods/viper.pak", "old");
}

test "a folder that the player adds while the mod is on its way is left alone" {
    for ([_][]const u8{ "game/mods/viper", "game/mods/VIPER.pak" }) |folder| {
        var fixture: Fixture = try .create();
        defer fixture.destroy();
        var network: StandInNetwork = .init();
        defer network.deinit();
        const wanted = try testWanted(&network, try fixture.archive("ship"));
        try network.put(wanted.url, .{ .late = .{ .end = &fixture.made, .bytes = network.answers.get(wanted.url).?.bytes } });
        fixture.meanwhile = folder;
        const event = (try fixture.run(.{ .get = .{ .network = &network, .wanted = wanted } })).?;
        try testing.expectEqualStrings(std.fs.path.basenamePosix(folder), event.refused.by_hand);
        try testing.expectEqual(null, fixture.origin);
        try fixture.expectMods(&.{std.fs.path.basenamePosix(folder)});
    }
}

test "the player is asked before a download replaces an archive of their own" {
    var fixture: Fixture = try .create();
    defer fixture.destroy();
    var network: StandInNetwork = .init();
    defer network.deinit();
    var wanted = try testWanted(&network, try fixture.archive("ship"));
    wanted.asks = true;
    try fixture.write("game/mods/viper.pak", "mine");
    fixture.replace = false;
    try testing.expectEqual(null, try fixture.run(.{ .get = .{ .network = &network, .wanted = wanted } }));
    try testing.expectEqualStrings("viper.pak", fixture.asked.?);
    try fixture.expectText("game/mods/viper.pak", "mine");
    try testing.expectEqual(0, network.asked.items.len);
    fixture.replace = true;
    try testing.expect((try fixture.run(.{ .get = .{ .network = &network, .wanted = wanted } })).? == .added);
    try fixture.expectText("game/mods/viper.pak", try fixture.archive("ship"));
}
