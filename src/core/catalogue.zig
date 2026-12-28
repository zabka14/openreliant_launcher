//! The mods that repositories offer on the web: which repositories a game's settings name, what the
//! list of one says of each mod, and what the player can do with it. The rules are the game's own, so
//! that its screen and the launcher's offer the same.
//!
//! Nothing a repository says is trusted. A mod's id becomes the name of a file, so one that isn't a
//! plain name is left out. Its words are cut short and lose what isn't text, and its addresses go where
//! `Entry.reach` lets them.

const std = @import("std");
const Allocator = std.mem.Allocator;
const Io = std.Io;
const Uri = std.Uri;

const archives = @import("archive.zig");
const cut = manifests.cut;
const disk = @import("disk.zig");
const fetch = @import("fetch.zig");
const Job = @import("job.zig").Job;
const manifests = @import("mod_manifest.zig");
const mods = @import("mods.zig");
const Mod = mods.Mod;
const parseVersion = manifests.parseVersion;
const png = @import("png.zig");
const profile = @import("profile.zig");
const replaceFile = @import("settings.zig").replaceFile;
const stand_in = @import("stand_in.zig");
const StandInNetwork = @import("stand_in_network.zig").Network;
const Version = @import("engines.zig").Version;

pub const Repository = struct {
    /// What the player calls it, and what a mod that comes from it is recorded with.
    name: []const u8,
    /// The address of its list.
    url: []const u8,

    /// Where its addresses, and those in its list, may go.
    fn reach(repository: Repository) fetch.Reach {
        const uri = Uri.parse(repository.url) catch return .stranger;
        return if (fetch.isOwnComputer(uri)) .own_computer else .stranger;
    }
};

/// Where a game keeps the list of its repositories.
pub const Description = struct {
    /// The section of the game's settings with a line for each, in the order they count.
    section: []const u8,
    /// The only one while the settings don't have the section.
    default: Repository,
};

/// The repositories that `document`, the game's settings, names, in `arena`. None when its section
/// is there and empty: the game then has no catalogue.
pub fn repositories(arena: Allocator, description: Description, document: *const profile.Document) Allocator.Error![]const Repository {
    var found: std.ArrayList(Repository) = .empty;
    var named: std.ArrayList([]const u8) = .empty;
    var lines = document.entries(description.section);
    while (lines.next()) |line| {
        // The first line of a name counts, even when it gives no address.
        const again = for (named.items) |name| {
            if (std.ascii.eqlIgnoreCase(name, line.key)) break true;
        } else false;
        if (again) continue;
        try named.append(arena, line.key);
        if (line.value.len == 0) continue;
        try found.append(arena, .{ .name = try arena.dupe(u8, line.key), .url = try arena.dupe(u8, line.value) });
    }
    if (lines.section_end == null) try found.append(arena, description.default);
    return found.items;
}

// What is taken of a repository at most.
const max_list = 4 * 1024 * 1024;
/// The mods of all the repositories together.
const max_entries = 4096;
const max_words = 200;
const max_description = 8192;
const max_address = 8192;
/// An archive can't be larger, since the places in it have 32 bits.
const max_archive = std.math.maxInt(u32);

/// The form of the lists that the launcher reads.
const format = 1;

/// A mod that can be installed.
pub const Entry = struct {
    /// The name of its archive, without the ending.
    id: []const u8,
    /// Null where the repository says nothing. The words are ready to show.
    name: ?[]const u8 = null,
    version: ?[]const u8 = null,
    author: ?[]const u8 = null,
    description: ?[]const u8 = null,
    /// Folders, such as `ships/fighters`.
    category: ?[]const u8 = null,
    /// `version`, when it is one.
    number: ?Version = null,
    /// The oldest version of the engine that the mod runs on.
    engine: ?Version = null,
    /// The archive: its address, its size in bytes and its digest.
    archive: []const u8,
    size: u64,
    digest: mods.Digest,
    /// The address of its picture, a PNG.
    thumbnail: ?[]const u8 = null,
    /// Its web page, which can be opened as it is.
    page: ?[]const u8 = null,
    /// The name of the repository that has it.
    repository: []const u8,
    /// Where its addresses may go.
    reach: fetch.Reach,

    pub fn title(entry: *const Entry) []const u8 {
        return entry.name orelse entry.id;
    }

    /// The first folder of its category, which the mods are grouped by.
    pub fn group(entry: *const Entry) ?[]const u8 {
        const category = entry.category orelse return null;
        return category[0 .. std.mem.findScalar(u8, category, '/') orelse category.len];
    }

    /// The version of the engine it needs, when that is later than `running`. Nothing is known of an
    /// engine without a version.
    pub fn needs(entry: *const Entry, running: ?Version) ?Version {
        const needed = entry.engine orelse return null;
        return if (needed.order(running orelse return null) == .gt) needed else null;
    }

    fn before(_: void, a: Entry, b: Entry) bool {
        if ((a.category == null) != (b.category == null)) return b.category == null;
        const by_group = std.ascii.orderIgnoreCase(a.group() orelse "", b.group() orelse "");
        if (by_group != .eq) return by_group == .lt;
        const by_category = std.ascii.orderIgnoreCase(a.category orelse "", b.category orelse "");
        if (by_category != .eq) return by_category == .lt;
        return std.ascii.lessThanIgnoreCase(a.title(), b.title());
    }
};

/// What the player can do with a mod of the catalogue.
pub const Action = union(enum) {
    install,
    /// It is there, and nothing tells which of the two is newer.
    install_again,
    update,
    /// It is there, as recent.
    none,
    /// It is there as this folder, which the player put there: it is left alone.
    by_hand: []const u8,
    /// It is there, and this repository, which it came from, can't be read: another one's isn't offered in
    /// its place.
    repository_unread: []const u8,
    /// It needs this version of the engine.
    engine_too_old: Version,
};

/// What can be done with `entry`, in a game that has the mods `there`, played by the engine `running`.
/// `unread` is the repository that the mod came from, when it is another than that of `entry` and isn't
/// read.
pub fn actionOf(description: *const mods.Description, entry: *const Entry, there: []const Mod, running: ?Version, unread: ?[]const u8) Action {
    var archive: ?*const Mod = null;
    for (there) |*mod| if (std.ascii.eqlIgnoreCase(description.plainName(mod.name), entry.id)) switch (mod.kind) {
        .folder => return .{ .by_hand = mod.name },
        .archive => archive = archive orelse mod,
    };
    const action: Action = if (archive) |mod| action: {
        const own = parseVersion(mod.manifest.version orelse break :action .install_again) orelse break :action .install_again;
        const offered = entry.number orelse break :action .install_again;
        break :action if (offered.order(own) == .gt) .update else .none;
    } else .install;
    if (action == .update or action == .install_again) if (unread) |repository| return .{ .repository_unread = repository };
    if (action != .none) if (entry.needs(running)) |version| return .{ .engine_too_old = version };
    return action;
}

pub const ListError = Allocator.Error || error{
    /// It isn't a list of mods.
    NotCatalogue,
    /// It is in a later form than the one this launcher reads.
    NewerCatalogue,
};

/// A mod as a list has it. Each key is optional, so that one that lacks one is left out alone.
const Listed = struct {
    id: ?[]const u8 = null,
    name: ?[]const u8 = null,
    category: ?[]const u8 = null,
    version: ?[]const u8 = null,
    author: ?[]const u8 = null,
    description: ?[]const u8 = null,
    openreliant: ?[]const u8 = null,
    updated: ?[]const u8 = null,
    size: ?u64 = null,
    archive: ?[]const u8 = null,
    sha256: ?[]const u8 = null,
    thumbnail: ?[]const u8 = null,
    url: ?[]const u8 = null,
};

/// Adds the mods in `text`, the list of `repository`, to `entries`. One that lacks what it needs, or
/// whose id is there already, is left out. What is kept is in `arena`.
fn addList(gpa: Allocator, arena: Allocator, description: *const mods.Description, repository: Repository, text: []const u8, entries: *std.ArrayList(Entry)) ListError!void {
    var memory: std.heap.ArenaAllocator = .init(gpa);
    defer memory.deinit();
    // A later form may have another shape.
    const head = try parse(struct { format: u32 = format }, memory.allocator(), text);
    if (head.format > format) return error.NewerCatalogue;
    if (head.format < format) return error.NotCatalogue;
    const list = try parse(struct { mods: []const Listed, generated: ?[]const u8 = null }, memory.allocator(), text);
    const reach = repository.reach();
    // The ids that are taken, in small letters.
    var taken: std.StringHashMapUnmanaged(void) = .empty;
    for (entries.items) |entry| try taken.put(memory.allocator(), try std.ascii.allocLowerString(memory.allocator(), entry.id), {});
    for (list.mods) |listed| {
        if (entries.items.len == max_entries) return;
        const entry = try read(arena, description, listed, repository.name, reach) orelse continue;
        if ((try taken.getOrPut(memory.allocator(), try std.ascii.allocLowerString(memory.allocator(), entry.id))).found_existing) continue;
        try entries.append(arena, entry);
    }
}

fn parse(comptime Shape: type, arena: Allocator, text: []const u8) ListError!Shape {
    return std.json.parseFromSliceLeaky(Shape, arena, text, .{ .ignore_unknown_fields = true }) catch |err| switch (err) {
        error.OutOfMemory => |other| other,
        else => error.NotCatalogue,
    };
}

/// The entry of `listed`, or null when it can't be installed.
fn read(arena: Allocator, description: *const mods.Description, listed: Listed, repository: []const u8, reach: fetch.Reach) Allocator.Error!?Entry {
    const id = listed.id orelse return null;
    if (!try isId(arena, description, id)) return null;
    const archive = listed.archive orelse return null;
    if (archive.len > max_address) return null;
    const digest = readDigest(listed.sha256 orelse return null) orelse return null;
    const size = listed.size orelse return null;
    if (size > max_archive) return null;
    return .{
        .id = try arena.dupe(u8, id),
        .name = try plain(arena, listed.name, max_words, .line),
        .version = try plain(arena, listed.version, max_words, .line),
        .author = try plain(arena, listed.author, max_words, .line),
        .description = try plain(arena, listed.description, max_description, .lines),
        .category = try plain(arena, listed.category, max_words, .line),
        .number = try manifests.keep(arena, parseVersion(listed.version orelse "")),
        .engine = try manifests.keep(arena, parseVersion(listed.openreliant orelse "")),
        .archive = try arena.dupe(u8, archive),
        .size = size,
        .digest = digest,
        .thumbnail = if (listed.thumbnail) |url| if (url.len <= max_address) try arena.dupe(u8, url) else null else null,
        .page = if (listed.url) |url| if (isPage(url)) try arena.dupe(u8, url) else null else null,
        .repository = repository,
        .reach = reach,
    };
}

/// The longest id, which leaves room for the endings of its files.
const max_id = 200;

/// Whether `id` can name a mod's archive on every system, and in the game's settings.
fn isId(arena: Allocator, description: *const mods.Description, id: []const u8) Allocator.Error!bool {
    if (id.len == 0 or id.len > max_id or id[0] == '.') return false;
    if (std.mem.findScalar(u8, id, '/') != null or !archives.isSafeName(id)) return false;
    return profile.isKey(try std.mem.concat(arena, u8, &.{ id, description.archive_extension }));
}

/// The digest in `text`: its digits, after `sha256:` or not.
fn readDigest(text: []const u8) ?mods.Digest {
    const prefix = "sha256:";
    const digits = if (std.ascii.startsWithIgnoreCase(text, prefix)) text[prefix.len..] else text;
    var digest: mods.Digest = undefined;
    if (digits.len != 2 * digest.len) return null;
    _ = std.fmt.hexToBytes(&digest, digits) catch return null;
    return digest;
}

/// `text` as it can be shown, in at most `most` bytes: without the characters that aren't text, or
/// that turn the text around them. Null when nothing is left.
fn plain(arena: Allocator, text: ?[]const u8, most: usize, kind: enum { line, lines }) Allocator.Error!?[]const u8 {
    const given = cut(text orelse return null, most);
    var kept: std.ArrayList(u8) = try .initCapacity(arena, given.len);
    var characters = (std.unicode.Utf8View.init(given) catch return null).iterator();
    while (characters.nextCodepointSlice()) |character| switch (std.unicode.utf8Decode(character) catch unreachable) {
        '\n' => kept.appendAssumeCapacity(if (kind == .lines) '\n' else ' '),
        '\t' => kept.appendAssumeCapacity(' '),
        // The controls of ASCII, then those of Latin-1.
        0...'\t' - 1, '\n' + 1...0x1f, 0x7f...0x9f => {},
        // The marks that turn the text around them, and the ends of lines and of paragraphs.
        0x200e...0x200f, 0x2028...0x202e, 0x2066...0x2069 => {},
        else => kept.appendSliceAssumeCapacity(character),
    };
    const words = std.mem.trim(u8, kept.items, " \n");
    return if (words.len > 0) words else null;
}

/// Whether `url`, which a mod or a repository gives, is a web page that the browser can be sent to: any
/// other address could start another program.
pub fn isPage(url: []const u8) bool {
    if (url.len > max_address) return false;
    for (url) |byte| if (byte <= ' ' or byte >= 0x7f or byte == '"' or byte == '\\') return false;
    const uri = Uri.parse(url) catch return false;
    if (!std.ascii.eqlIgnoreCase(uri.scheme, "https") and !std.ascii.eqlIgnoreCase(uri.scheme, "http")) return false;
    const host = uri.host orelse return false;
    return !host.isEmpty();
}

/// What the repositories offer together.
pub const Catalogue = struct {
    /// By category, then by name. Those without a category are last.
    entries: []const Entry = &.{},
    /// The repositories that couldn't be read, in their order.
    failed: []const Failure = &.{},

    /// Those that didn't answer yet, in the order of the list.
    pending: []const Repository = &.{},

    pub const Failure = struct { repository: Repository, err: anyerror };

    /// The place of the mod `id`, in any case.
    pub fn find(catalogue: *const Catalogue, id: []const u8) ?usize {
        for (catalogue.entries, 0..) |entry, at| if (std.ascii.eqlIgnoreCase(entry.id, id)) return at;
        return null;
    }
};

/// Reads the lists of the repositories, all at once. It sends an event as each answers, and is done with
/// them when none is pending.
pub const Reading = Job(union(enum) {
    /// What was read so far, in the job's memory.
    read: Catalogue,
    failed: Allocator.Error,
}, void);

/// The work of a `Reading`. What the arguments point at must live as long as the job. `kept` is the
/// folder of the pictures that were kept: those of no mod in the catalogue are deleted.
pub fn run(job: *Reading, network: fetch.Network, description: *const mods.Description, from: []const Repository, kept: ?[]const u8) Io.Cancelable!void {
    const catalogue = gather(job, network, description, from) catch |err| switch (err) {
        error.Canceled => |canceled| return canceled,
        error.OutOfMemory => |other| return job.send(.{ .failed = other }),
    };
    if (kept) |folder| if (catalogue.failed.len == 0) thumbnails.tidy(job.gpa, job.io, folder, catalogue.entries) catch |err| switch (err) {
        error.Canceled => |canceled| return canceled,
        // They only take room.
        else => {},
    };
}

/// What came of asking one repository.
const Answered = union(enum) {
    pending,
    /// The mods of its list alone.
    read: []const Entry,
    failed: anyerror,
};

const Arrival = struct {
    /// The place of the repository in the list.
    at: usize,
    text: fetch.Error![]const u8,
};

fn gather(job: *Reading, network: fetch.Network, description: *const mods.Description, from: []const Repository) (Allocator.Error || Io.Cancelable)!Catalogue {
    // Each has its own, since they are asked at the same time.
    const memories = try job.gpa.alloc(std.heap.ArenaAllocator, from.len);
    defer job.gpa.free(memories);
    for (memories) |*memory| memory.* = .init(job.gpa);
    defer for (memories) |memory| memory.deinit();
    const answers = try job.gpa.alloc(Answered, from.len);
    defer job.gpa.free(answers);
    @memset(answers, .pending);

    const Asking = Io.Select(union(enum) { arrived: Arrival });
    const room = try job.gpa.alloc(Asking.Union, from.len);
    defer job.gpa.free(room);
    var asking: Asking = .init(job.io, room);
    defer asking.cancelDiscard();
    for (from, memories, 0..) |repository, *memory, at| {
        const args = .{ network, memory.allocator(), repository, at };
        // Without another thread they are asked one after the other.
        asking.concurrent(.arrived, ask, args) catch asking.async(.arrived, ask, args);
    }

    var catalogue: Catalogue = .{};
    if (from.len == 0) try job.send(.{ .read = catalogue });
    for (from) |_| {
        const arrival = (try asking.await()).arrived;
        answers[arrival.at] = if (arrival.text) |text| read: {
            var entries: std.ArrayList(Entry) = .empty;
            break :read if (addList(job.gpa, job.arena(), description, from[arrival.at], text, &entries)) |_| .{ .read = entries.items } else |err| switch (err) {
                error.OutOfMemory => |other| return other,
                else => .{ .failed = err },
            };
        } else |err| switch (err) {
            error.Canceled, error.OutOfMemory => |other| return other,
            else => .{ .failed = err },
        };
        _ = memories[arrival.at].reset(.free_all);
        catalogue = try merge(job.gpa, job.arena(), from, answers);
        try job.send(.{ .read = catalogue });
    }
    return catalogue;
}

fn ask(network: fetch.Network, arena: Allocator, repository: Repository, at: usize) Arrival {
    return .{ .at = at, .text = network.read(arena, .{
        .url = repository.url,
        .limit = max_list,
        .reach = repository.reach(),
        .patience = small_patience,
        .within = small_time,
    }) };
}

/// The catalogue that the repositories `from` make, whichever answered first: the first in the list that
/// has a mod wins.
fn merge(gpa: Allocator, arena: Allocator, from: []const Repository, answers: []const Answered) Allocator.Error!Catalogue {
    var memory: std.heap.ArenaAllocator = .init(gpa);
    defer memory.deinit();
    // In small letters.
    var taken: std.StringHashMapUnmanaged(void) = .empty;
    var entries: std.ArrayList(Entry) = .empty;
    var failed: std.ArrayList(Catalogue.Failure) = .empty;
    var pending: std.ArrayList(Repository) = .empty;
    for (from, answers) |repository, answer| switch (answer) {
        .pending => try pending.append(arena, repository),
        .failed => |err| try failed.append(arena, .{ .repository = repository, .err = err }),
        .read => |listed| for (listed) |entry| {
            if (entries.items.len == max_entries) break;
            const id = try std.ascii.allocLowerString(memory.allocator(), entry.id);
            if (!(try taken.getOrPut(memory.allocator(), id)).found_existing) try entries.append(arena, entry);
        },
    };
    std.mem.sort(Entry, entries.items, {}, Entry.before);
    return .{ .entries = entries.items, .failed = failed.items, .pending = pending.items };
}

/// How long a server may send nothing of a list or a picture, and how long one may take in all.
const small_patience: Io.Duration = .fromSeconds(15);
const small_time: Io.Duration = .fromSeconds(60);

/// The pictures of the mods, kept in a folder of the launcher's so that each is fetched once.
pub const thumbnails = struct {
    const Sha256 = std.crypto.hash.sha2.Sha256;

    const max_file = 2 * 1024 * 1024;
    const max_pixels = 1024 * 1024;
    const max_picture = 4 * max_pixels;
    const extension = ".png";
    const name_length = 2 * Sha256.digest_length + extension.len;

    /// Fetches one picture.
    pub const Fetching = Job(union(enum) {
        /// In the job's memory. Null when there is none that can be shown.
        read: ?png.Picture,
    }, void);

    /// The work of a `Fetching`. What the arguments point at must live as long as the job.
    pub fn run(job: *Fetching, network: fetch.Network, entry: Entry, kept: ?[]const u8) Io.Cancelable!void {
        const picture = get(job, network, &entry, kept) catch |err| switch (err) {
            error.Canceled => |canceled| return canceled,
            else => null,
        };
        try job.send(.{ .read = picture });
    }

    fn get(job: *Fetching, network: fetch.Network, entry: *const Entry, kept: ?[]const u8) !?png.Picture {
        const url = entry.thumbnail orelse return null;
        var memory: std.heap.ArenaAllocator = .init(job.gpa);
        defer memory.deinit();
        const scratch = memory.allocator();
        const file = if (kept) |folder| try std.fs.path.join(scratch, &.{ folder, &nameOf(entry) }) else null;
        if (file) |path| {
            if (disk.readFile(job.io, Io.Dir.cwd(), path, scratch, .limited(max_file))) |bytes| {
                if (png.read(job.arena(), bytes, max_picture)) |picture| return picture else |_| {}
            } else |err| if (err == error.Canceled) return error.Canceled;
        }
        const bytes = try network.read(scratch, .{
            .url = url,
            .limit = max_file,
            .reach = entry.reach,
            .patience = small_patience,
            .within = small_time,
        });
        const picture = try png.read(job.arena(), bytes, max_picture);
        if (file) |path| replaceFile(job.io, .cwd(), path, bytes) catch |err| switch (err) {
            error.Canceled => |canceled| return canceled,
            // It is fetched again the next time.
            else => std.log.warn("can't keep the picture of a mod: {t}", .{err}),
        };
        return picture;
    }

    /// The name that the picture of `entry` is kept under. Another version of the mod can have another
    /// picture at the same address. Nothing of what the repository says is in it as it is.
    fn nameOf(entry: *const Entry) [name_length]u8 {
        var hash: Sha256 = .init(.{});
        hash.update(&entry.digest);
        hash.update(entry.thumbnail orelse "");
        var name: [name_length]u8 = undefined;
        _ = std.fmt.bufPrint(&name, "{x}" ++ extension, .{&hash.finalResult()}) catch unreachable;
        return name;
    }

    /// Deletes the pictures in `folder` that are of none of `entries`, and leaves any other file.
    fn tidy(gpa: Allocator, io: Io, path: []const u8, entries: []const Entry) !void {
        var folder = Io.Dir.cwd().openDir(io, path, .{ .iterate = true }) catch |err| return switch (err) {
            error.FileNotFound => {},
            else => err,
        };
        defer folder.close(io);
        var used: std.AutoHashMapUnmanaged([name_length]u8, void) = .empty;
        defer used.deinit(gpa);
        for (entries) |*entry| try used.put(gpa, nameOf(entry), {});
        var files = folder.iterate();
        while (try files.next(io)) |file| {
            if (file.kind != .file or file.name.len != name_length or !std.mem.endsWith(u8, file.name, extension)) continue;
            for (file.name[0 .. name_length - extension.len]) |digit| {
                if (!std.ascii.isHex(digit)) break;
            } else if (!used.contains(file.name[0..name_length].*)) try folder.deleteFile(io, file.name);
        }
    }
};

const testing = std.testing;

const zeros: [64]u8 = @splat('0');

fn testRepositories(arena: Allocator, text: []const u8) ![]const u8 {
    var document: profile.Document = try .parse(arena, text);
    var out: std.ArrayList(u8) = .empty;
    for (try repositories(arena, stand_in.mods.repositories.?, &document)) |one| try out.print(arena, "{s}={s} ", .{ one.name, one.url });
    return std.mem.trim(u8, out.items, " ");
}

test repositories {
    var memory: std.heap.ArenaAllocator = .init(testing.allocator);
    defer memory.deinit();
    const arena = memory.allocator();
    const official = "official=https://mods.example.test/mods.json";
    for ([_][2][]const u8{
        .{ "", official },
        .{ "[Mods]\r\na=1\r\n", official },
        .{ "[Repositories]\r\n", "" },
        .{ "[Repositories]\r\none=\r\nONE=https://a.test/\r\n", "" },
        .{ "[Repositories]\r\nblank=\r\n[Mods]\r\na=1\r\n", "" },
        // The official one is read only when it is listed.
        .{ "[repositories]\r\nb=https://b.test/\r\na=https://a.test/\r\n", "b=https://b.test/ a=https://a.test/" },
        .{ "[Repositories]\r\nb=https://b.test/\r\nB=https://other.test/\r\n[Repositories]\r\nc=https://c.test/\r\n", "b=https://b.test/" },
    }) |case| try testing.expectEqualStrings(case[1], try testRepositories(arena, case[0]));
}

/// The ids and titles of the lists in `texts`, each a repository's, in the order they are kept.
fn testList(arena: Allocator, texts: []const []const u8) !std.ArrayList(Entry) {
    var entries: std.ArrayList(Entry) = .empty;
    for (texts, 0..) |text, index| try addList(testing.allocator, arena, &stand_in.mods, .{
        .name = if (index == 0) "first" else "second",
        .url = if (index == 0) "https://first.test/" else "http://127.0.0.1:8000/mods.json",
    }, text, &entries);
    return entries;
}

test "a list is read, and what can't be installed is left out alone" {
    var memory: std.heap.ArenaAllocator = .init(testing.allocator);
    defer memory.deinit();
    const arena = memory.allocator();
    const entries = (try testList(arena, &.{
        \\{"generated":"now","later":[{}],"mods":[
        \\{"id":"whole","name":"Whole","category":"ships/fighters","version":"1.2","author":"Someone","description":"One\ntwo",
        \\ "openreliant":"1.1.0-rc.4","updated":"2026","size":12,"archive":"https://a.test/whole.pak","sha256":"SHA256:
        ++ "A" ++ zeros[1..] ++
            \\","thumbnail":"https://a.test/t.png","url":"https://a.test/whole/","new":1},
            \\{"id":"least","name":null,"size":0,"archive":"x","sha256":"
        ++ zeros ++
            \\"},
            \\{"name":"no id","size":1,"archive":"x","sha256":"
        ++ zeros ++
            \\"},
            \\{"id":"no-archive","size":1,"sha256":"
        ++ zeros ++
            \\"},
            \\{"id":"no-size","archive":"x","sha256":"
        ++ zeros ++
            \\"},
            \\{"id":"too-large","size":4294967296,"archive":"x","sha256":"
        ++ zeros ++
            \\"},
            \\{"id":"no-digest","size":1,"archive":"x"},
            \\{"id":"short-digest","size":1,"archive":"x","sha256":"00"},
            \\{"id":"LEAST","size":1,"archive":"x","sha256":"
        ++ zeros ++
            \\"}]}
        ,
        \\{"format":1,"mods":[
        \\{"id":"Whole","name":"Other","size":1,"archive":"x","sha256":"
        ++ zeros ++
            \\"},
            \\{"id":"more","size":1,"archive":"x","sha256":"
        ++ zeros ++
            \\"}]}
    })).items;
    try testing.expectEqual(3, entries.len);
    const whole = entries[0];
    try testing.expectEqualStrings("Whole", whole.title());
    try testing.expectEqualStrings("ships", whole.group().?);
    try testing.expectEqualStrings("1.2", whole.version.?);
    try testing.expectFmt("1.2.0", "{f}", .{whole.number.?});
    try testing.expectFmt("1.1.0-rc.4", "{f}", .{whole.engine.?});
    try testing.expectEqualStrings("One\ntwo", whole.description.?);
    try testing.expectEqual(0xa0, whole.digest[0]);
    try testing.expectEqualStrings("https://a.test/whole/", whole.page.?);
    try testing.expectEqualStrings("first", whole.repository);
    try testing.expectEqual(fetch.Reach.stranger, whole.reach);
    try testing.expectEqualStrings("least", entries[1].title());
    try testing.expectEqual(null, entries[1].category);
    try testing.expectEqual(0, entries[1].size);
    // The first repository that has a mod wins, and one on this computer can lead to it.
    try testing.expectEqualStrings("more", entries[2].id);
    try testing.expectEqualStrings("second", entries[2].repository);
    try testing.expectEqual(fetch.Reach.own_computer, entries[2].reach);
}

test "a list in a later form is told apart from one that is wrong" {
    var memory: std.heap.ArenaAllocator = .init(testing.allocator);
    defer memory.deinit();
    for ([_]struct { []const u8, ListError }{
        .{ "{\"format\":2,\"mods\":[]}", error.NewerCatalogue },
        // Its shape isn't the one of today.
        .{ "{\"mods\":{\"viper\":[]},\"format\":2}", error.NewerCatalogue },
        .{ "{\"format\":2,\"packs\":7}", error.NewerCatalogue },
        .{ "{\"format\":0,\"mods\":[]}", error.NotCatalogue },
        .{ "{\"format\":1}", error.NotCatalogue },
        .{ "{\"format\":\"new\",\"mods\":[]}", error.NotCatalogue },
        .{ "{\"mods\":[{\"id\":7}]}", error.NotCatalogue },
        .{ "{\"mods\":[{\"id\":\"a\",\"id\":\"b\"}]}", error.NotCatalogue },
        .{ "{\"mods\":[", error.NotCatalogue },
        .{ "[]", error.NotCatalogue },
        .{ "<html></html>", error.NotCatalogue },
        .{ "", error.NotCatalogue },
    }) |case| try testing.expectError(case[1], testList(memory.allocator(), &.{case[0]}));
}

test "an id that isn't a plain name is refused" {
    var memory: std.heap.ArenaAllocator = .init(testing.allocator);
    defer memory.deinit();
    const arena = memory.allocator();
    const longest: [max_id + 1]u8 = @splat('a');
    for ([_][]const u8{ "viper", "Viper 2.0", "a.b", "\u{e9}t\u{e9}", longest[1..], "console" }) |id| try testing.expect(try isId(arena, &stand_in.mods, id));
    for ([_][]const u8{
        "",     ".",      "..",     ".hidden", "../viper", "..\\viper", "a/b",    "C:viper", "a\x00b", "a\nb", "viper.", "viper ", "con", "CON.v2",
        "lpt1", "nul .a", &longest, "a=b",     "[a",       " a",        "a\x7fb", "a?",      "a*",     "a|b",  "a\"b",   "<a>",
    }) |id| try testing.expect(!try isId(arena, &stand_in.mods, id));
}

test "words are cut short and lose what isn't text" {
    var memory: std.heap.ArenaAllocator = .init(testing.allocator);
    defer memory.deinit();
    const arena = memory.allocator();
    try testing.expectEqualStrings("ab c \u{e9}", (try plain(arena, " a\x00b\nc\t\u{202e}\u{e9}\x1b ", 100, .line)).?);
    try testing.expectEqualStrings("a\nb", (try plain(arena, "a\r\nb\n", 100, .lines)).?);
    try testing.expectEqualStrings("a", (try plain(arena, "a\u{e9}", 2, .line)).?);
    try testing.expectEqual(null, try plain(arena, " \x07", 100, .line));
    try testing.expectEqual(null, try plain(arena, null, 100, .line));
}

test isPage {
    for ([_][]const u8{ "https://a.test/b?c=d#e", "http://a.test", "HTTPS://a.test/" }) |url| try testing.expect(isPage(url));
    for ([_][]const u8{ "", "a.test", "file:///c:/windows/a.exe", "javascript:alert(1)", "ms-settings:", "https:", "https:///a", "https://a.test/\"x", "https://a.test/a b", "https://a.test/\n", "C:\\a.exe", "\\\\a\\b" }) |url| try testing.expect(!isPage(url));
}

/// A mod in the game's folder.
fn testMod(name: []const u8, version: ?[]const u8) Mod {
    return .{ .name = name, .kind = if (stand_in.mods.isArchive(name)) .archive else .folder, .manifest = .{ .version = version } };
}

test actionOf {
    const Tag = std.meta.Tag(Action);
    for ([_]struct { offered: ?[]const u8, needs: ?[]const u8 = null, there: []const Mod, expected: Tag }{
        .{ .offered = "1.0", .there = &.{}, .expected = .install },
        .{ .offered = null, .there = &.{testMod("other.pak", "1.0")}, .expected = .install },
        .{ .offered = "1.1", .there = &.{testMod("VIPER.pak", "1.0")}, .expected = .update },
        .{ .offered = "1.1.0", .there = &.{testMod("viper.pak", "1.1")}, .expected = .none },
        .{ .offered = "1.0", .there = &.{testMod("viper.pak", "1.1")}, .expected = .none },
        .{ .offered = "1.1", .there = &.{testMod("viper.pak", null)}, .expected = .install_again },
        .{ .offered = "new", .there = &.{testMod("viper.pak", "1.0")}, .expected = .install_again },
        // A folder is the player's own, even beside an archive.
        .{ .offered = "1.1", .there = &.{testMod("viper", "1.0")}, .expected = .by_hand },
        .{ .offered = "1.1", .there = &.{ testMod("viper.pak", "1.0"), testMod("Viper", null) }, .expected = .by_hand },
        .{ .offered = "1.0", .needs = "1.2", .there = &.{}, .expected = .engine_too_old },
        .{ .offered = "1.1", .needs = "1.2", .there = &.{testMod("viper.pak", "1.0")}, .expected = .engine_too_old },
        .{ .offered = "1.1", .needs = "1.2", .there = &.{testMod("viper.pak", "1.1")}, .expected = .none },
        .{ .offered = "1.0", .needs = "1.1", .there = &.{}, .expected = .install },
    }) |case| {
        const entry: Entry = .{
            .id = "viper",
            .number = parseVersion(case.offered orelse ""),
            .engine = parseVersion(case.needs orelse ""),
            .archive = "",
            .size = 0,
            .digest = undefined,
            .repository = "",
            .reach = .stranger,
        };
        try testing.expectEqual(case.expected, std.meta.activeTag(actionOf(&stand_in.mods, &entry, case.there, try .parse("1.1.0"), null)));
        // Another repository's doesn't take the place of one whose own isn't read.
        const held_back = actionOf(&stand_in.mods, &entry, case.there, null, "official");
        const has_archive = case.there.len == 1 and case.there[0].kind == .archive and case.expected != .install and case.expected != .none;
        try testing.expectEqual(has_archive, held_back == .repository_unread);
        // Nothing is known of what an engine without a version can't do.
        if (case.expected == .engine_too_old) try testing.expect(actionOf(&stand_in.mods, &entry, case.there, null, null) != .engine_too_old);
    }
}

/// A folder and a network, and what reading the repositories on it gives.
const Fixture = struct {
    tmp: testing.TmpDir,
    network: StandInNetwork,

    fn create() Fixture {
        return .{ .tmp = testing.tmpDir(.{ .iterate = true }), .network = .init() };
    }

    fn destroy(fixture: *Fixture) void {
        fixture.network.deinit();
        fixture.tmp.cleanup();
    }

    fn folder(fixture: *Fixture) ![]const u8 {
        return std.fs.path.join(fixture.network.arena(), &.{ ".zig-cache", "tmp", &fixture.tmp.sub_path, "pictures" });
    }

    fn list(fixture: *Fixture, ids: []const []const u8) ![]const u8 {
        var out: std.ArrayList(u8) = .empty;
        const arena = fixture.network.arena();
        for (ids) |id| {
            try out.print(arena, "{s}{{\"id\":\"{s}\",\"size\":1,\"archive\":\"https://a.test/{s}\",\"sha256\":\"{s}\",\"category\":\"{s}\"}}", .{ if (out.items.len > 0) "," else "", id, id, &zeros, std.mem.trimEnd(u8, id, "0123456789") });
        }
        return std.fmt.allocPrint(arena, "{{\"mods\":[{s}]}}", .{out.items});
    }

    fn read(fixture: *Fixture, from: []const Repository) !*Reading {
        const job: *Reading = try .create(testing.allocator, testing.io, null);
        errdefer job.destroy();
        try job.start(run, .{ fixture.network.network(), &stand_in.mods, from, @as(?[]const u8, try fixture.folder()) });
        return job;
    }

    /// The width of the picture of `entry`, or null.
    fn picture(fixture: *Fixture, entry: Entry) !?u32 {
        const job: *thumbnails.Fetching = try .create(testing.allocator, testing.io, null);
        defer job.destroy();
        try job.start(thumbnails.run, .{ fixture.network.network(), entry, @as(?[]const u8, try fixture.folder()) });
        const found = (try waitFor(job)).read orelse return null;
        return found.width;
    }
};

fn waitFor(job: anytype) !@typeInfo(@TypeOf(job.next())).optional.child {
    for (0..2000) |_| {
        if (job.next()) |event| return event;
        try testing.io.sleep(.fromMilliseconds(5), .awake);
    }
    return error.TestTimedOut;
}

/// What the repositories offer, once all have answered.
fn waitForWhole(job: *Reading) !Catalogue {
    while (true) {
        const found = (try waitFor(job)).read;
        if (found.pending.len == 0) return found;
    }
}

test "a slow repository holds back only its own mods, and still comes first" {
    var fixture: Fixture = .create();
    defer fixture.destroy();
    var end: Io.Event = .unset;
    const others = try fixture.list(&.{ "ships1", "ships2" });
    try fixture.network.put("https://slow.test/", .{ .late = .{ .end = &end, .bytes = try fixture.list(&.{ "SHIPS1", "sound1" }) } });
    try fixture.network.put("https://b.test/", .{ .bytes = others });
    const job = try fixture.read(&.{ .{ .name = "slow", .url = "https://slow.test/" }, .{ .name = "b", .url = "https://b.test/" } });
    defer job.destroy();
    const first = (try waitFor(job)).read;
    try testing.expectEqualStrings("slow", first.pending[0].name);
    try testing.expectEqual(2, first.entries.len);
    try testing.expectEqualStrings("b", first.entries[first.find("ships1").?].repository);
    end.set(testing.io);
    const whole = try waitForWhole(job);
    try testing.expectEqual(3, whole.entries.len);
    try testing.expectEqualStrings("slow", whole.entries[whole.find("ships1").?].repository);
    try testing.expectEqualStrings("b", whole.entries[whole.find("ships2").?].repository);
}

test "a picture of 640 by 480 is shown" {
    var fixture: Fixture = .create();
    defer fixture.destroy();
    const arena = fixture.network.arena();
    const pixels = try arena.alloc(u8, 4 * 640 * 480);
    @memset(pixels, 0);
    const url = "https://a.test/large.png";
    try fixture.network.put(url, .{ .bytes = try png.build(arena, 640, 480, pixels) });
    try testing.expectEqual(640, try fixture.picture(.{ .id = "viper", .archive = "", .size = 0, .digest = @splat(0), .thumbnail = url, .repository = "", .reach = .stranger }));
}

test "a repository that can't be read is named with the reason, and the others still count" {
    var fixture: Fixture = .create();
    defer fixture.destroy();
    try fixture.network.put("https://b.test/", .{ .bytes = try fixture.list(&.{ "ships2", "sound1", "ships1" }) });
    try fixture.network.put("https://new.test/", .{ .bytes = "{\"format\":2}" });
    try fixture.network.put("https://off.test/", .{ .fails = error.NoNetwork });
    const job = try fixture.read(&.{
        .{ .name = "gone", .url = "https://gone.test/" },
        .{ .name = "new", .url = "https://new.test/" },
        .{ .name = "b", .url = "https://b.test/" },
        .{ .name = "off", .url = "https://off.test/" },
    });
    defer job.destroy();
    const found = try waitForWhole(job);
    try testing.expectEqual(3, found.entries.len);
    for ([_][]const u8{ "ships1", "ships2", "sound1" }, found.entries) |id, entry| try testing.expectEqualStrings(id, entry.id);
    try testing.expectEqual(1, found.find("SHIPS2").?);
    try testing.expectEqual(3, found.failed.len);
    for ([_][]const u8{ "gone", "new", "off" }, [_]anyerror{ error.NotFound, error.NewerCatalogue, error.NoNetwork }, found.failed) |name, err, failure| {
        try testing.expectEqualStrings(name, failure.repository.name);
        try testing.expectEqual(err, failure.err);
    }
}

test "a picture is fetched once, and goes with its mod" {
    var fixture: Fixture = .create();
    defer fixture.destroy();
    const sample = @import("png.zig").sample;
    try fixture.network.put("https://a.test/t.png", .{ .bytes = sample });
    try fixture.network.put("https://a.test/words", .{ .bytes = "words" });
    var entry: Entry = .{ .id = "a", .archive = "", .size = 0, .digest = @splat(1), .thumbnail = "https://a.test/t.png", .repository = "", .reach = .stranger };
    try testing.expectEqual(2, (try fixture.picture(entry)).?);
    try testing.expectEqual(2, (try fixture.picture(entry)).?);
    try testing.expectEqual(1, fixture.network.asked.items.len);
    // One that was damaged on the disk is fetched again.
    const file = &thumbnails.nameOf(&entry);
    const path = try std.fs.path.join(fixture.network.arena(), &.{ "pictures", file });
    try fixture.tmp.dir.writeFile(testing.io, .{ .sub_path = path, .data = "words" });
    try testing.expectEqual(2, (try fixture.picture(entry)).?);
    try testing.expectEqual(2, fixture.network.asked.items.len);
    // What isn't a picture is neither shown nor kept.
    entry.thumbnail = "https://a.test/words";
    try testing.expectEqual(null, try fixture.picture(entry));
    entry.thumbnail = null;
    try testing.expectEqual(null, try fixture.picture(entry));
    try testing.expectEqual(3, fixture.network.asked.items.len);

    // The mod is in no list any more. The other files stay.
    try fixture.tmp.dir.writeFile(testing.io, .{ .sub_path = "pictures/mine.png", .data = "" });
    try fixture.network.put("https://b.test/", .{ .bytes = try fixture.list(&.{"ships1"}) });
    const failing = try fixture.read(&.{ .{ .name = "b", .url = "https://b.test/" }, .{ .name = "gone", .url = "https://gone.test/" } });
    _ = try waitForWhole(failing);
    while (!failing.isOver()) try testing.io.sleep(.fromMilliseconds(1), .awake);
    failing.destroy();
    try fixture.tmp.dir.access(testing.io, path, .{});
    const job = try fixture.read(&.{.{ .name = "b", .url = "https://b.test/" }});
    defer job.destroy();
    _ = try waitForWhole(job);
    while (!job.isOver()) try testing.io.sleep(.fromMilliseconds(1), .awake);
    try testing.expectError(error.FileNotFound, fixture.tmp.dir.access(testing.io, path, .{}));
    try fixture.tmp.dir.access(testing.io, "pictures/mine.png", .{});
}
