//! A look: the pictures, the sounds, the places and the colours that a game's original installer had,
//! which the launcher can take in place of its neutral look. They come from the player's own disc,
//! and are kept in the launcher's cache for the next starts. Nothing of them comes with the launcher.
//!
//! What a disc holds isn't trusted, and neither is the cache: both go through `Look.make`. A part that
//! is missing or can't be read is left out, and the neutral look stands in for it.

const std = @import("std");
const Allocator = std.mem.Allocator;
const Io = std.Io;

const DataFolder = @import("data_folder.zig").DataFolder;
const disc_image = @import("disc_image.zig");
const disk = @import("disk.zig");
const hog = @import("hog.zig");
const jobs = @import("job.zig");
const Resources = @import("pe_resources.zig").Resources;
const png = @import("png.zig");
const replaceFile = @import("settings.zig").replaceFile;
const wave = @import("wave.zig");

/// The places of a screen, from its top to its bottom.
pub const Slot = enum {
    title,
    /// What the screen says.
    text,
    /// What the screen is for, when that isn't text: fields, a list.
    content,
    /// How far a long operation is.
    progress,
    buttons,
};

/// A rectangle, from the top left corner of a window or of a picture.
pub const Rect = struct {
    x: f32,
    y: f32,
    width: f32,
    height: f32,

    pub const none: Rect = .{ .x = 0, .y = 0, .width = 0, .height = 0 };
};

/// What a screen of the launcher is, for the look to have a background for it.
pub const Scene = enum {
    home,
    /// Before an install: what to install, and where.
    prepare,
    installing,
    installed,
    /// Every other screen.
    other,
};

/// Red, green and blue.
pub const Color = [3]u8;

/// Where the original installer had what a screen shows, in the pixels of its background. Null for
/// what it doesn't say.
pub const Placement = struct {
    slots: std.EnumArray(Slot, ?Rect) = .initFill(null),
    title: ?Color = null,
    text: ?Color = null,
};

pub const Placements = std.EnumArray(Scene, Placement);

/// Where a game's disc has the look.
pub const Description = struct {
    /// The medium that has it, by its place in the game's `media`.
    medium: usize,
    /// The library in the disc's own folder whose resources are the look.
    library: []const u8,
    /// The type of the resources that are pictures: PNG files.
    pictures: []const u8,
    backgrounds: std.EnumArray(Scene, []const u8),
    /// The picture of a button, in each of its states side by side, or one under the other.
    buttons: []const u8,
    /// The size of one state.
    button_size: [2]u32,
    /// The colour that stands for nothing in the picture of the buttons.
    clear: Color,
    /// The sounds of a click, and of an install that runs: WAVE files, of any type.
    click: []const u8,
    music: []const u8,
    /// The text that says where the installer has its controls.
    layout: struct { kind: []const u8, name: []const u8 },
    /// Reads that text. What it doesn't understand is null.
    place: *const fn (text: []const u8) Placements,
};

/// What is read of the library, which is a few megabytes, and of each part of it.
const most_library = 64 * 1024 * 1024;
const most_member = 16 * 1024 * 1024;
const most_layout = 1024 * 1024;
/// The pixels of a picture, at 4 bytes each: 2048 by 1024.
const most_pixels = 2048 * 1024 * 4;
/// What a system can draw as one picture.
const longest_side = 4096;
/// The most that the cache holds.
const most_cache = 2 * most_library;

pub const Look = struct {
    backgrounds: std.EnumArray(Scene, ?Background) = .initFill(null),
    /// A button as the player hasn't touched it. The other states are left out: the order they are in
    /// isn't known.
    button: ?png.Picture = null,
    click: ?wave.Sound = null,
    music: ?wave.Sound = null,

    pub const Background = struct {
        picture: png.Picture,
        placement: Placement = .{},
    };

    /// The look that `parts` give, in `arena`, or null when they have no picture to draw.
    fn make(arena: Allocator, description: *const Description, parts: []const Part) Allocator.Error!?Look {
        var look: Look = .{};
        const layout = find(parts, .layout);
        const placements: Placements = if (layout) |text| description.place(text[0..@min(text.len, most_layout)]) else .initFill(.{});
        var any = false;
        for (std.enums.values(Scene)) |scene| {
            const picture = try readPicture(arena, find(parts, .{ .background = scene }) orelse continue) orelse continue;
            look.backgrounds.set(scene, .{ .picture = picture, .placement = placements.get(scene) });
            any = true;
        }
        if (find(parts, .buttons)) |bytes| if (try readPicture(arena, bytes)) |sheet| {
            look.button = try firstState(arena, sheet, description);
            any = any or look.button != null;
        };
        if (!any) return null;
        inline for (.{ "click", "music" }) |name| {
            if (find(parts, @field(Part.What, name))) |bytes| @field(look, name) = wave.read(bytes) catch null;
        }
        return look;
    }
};

/// Bytes of the look as the disc has them.
const Part = struct {
    what: What,
    data: []const u8,

    const What = union(enum) { background: Scene, buttons, click, music, layout };

    /// What the cache calls it.
    fn name(what: What) []const u8 {
        return switch (what) {
            .background => |scene| @tagName(scene),
            else => @tagName(what),
        };
    }

    const all = all: {
        const scenes = std.enums.values(Scene);
        var list: [scenes.len + 4]What = undefined;
        for (scenes, 0..) |scene, index| list[index] = .{ .background = scene };
        list[scenes.len..].* = .{ .buttons, .click, .music, .layout };
        break :all list;
    };
};

fn find(parts: []const Part, what: Part.What) ?[]const u8 {
    for (parts) |part| if (std.meta.eql(part.what, what)) return part.data;
    return null;
}

/// Null for a picture that can't be read or drawn.
fn readPicture(arena: Allocator, bytes: []const u8) Allocator.Error!?png.Picture {
    const picture = png.read(arena, bytes, most_pixels) catch |err| return switch (err) {
        error.OutOfMemory => |e| e,
        else => null,
    };
    return if (picture.width > longest_side or picture.height > longest_side) null else picture;
}

/// The first state of the buttons in `sheet`, without the colour that stands for nothing. Null when
/// the sheet doesn't hold a whole one.
fn firstState(arena: Allocator, sheet: png.Picture, description: *const Description) Allocator.Error!?png.Picture {
    const width, const height = description.button_size;
    if (sheet.width < width or sheet.height < height) return null;
    const rgba = try arena.alloc(u8, @as(usize, width) * height * 4);
    for (0..height) |y| {
        const row = sheet.rgba[y * sheet.width * 4 ..][0 .. width * 4];
        const out = rgba[y * width * 4 ..][0 .. width * 4];
        for (0..width) |x| {
            const pixel: [4]u8 = row[x * 4 ..][0..4].*;
            out[x * 4 ..][0..4].* = if (std.mem.eql(u8, pixel[0..3], &description.clear)) @splat(0) else pixel;
        }
    }
    return .{ .width = width, .height = height, .rgba = rgba };
}

/// Reads the parts of the look on the disc at `path`, an image or a folder that holds its files.
/// None when the disc has none.
fn readDisc(arena: Allocator, io: Io, description: *const Description, path: []const u8) ![]const Part {
    const library = try readLibrary(arena, io, description, path) orelse return &.{};
    const resources = try Resources.open(library) orelse return &.{};
    var parts: std.ArrayList(Part) = .empty;
    for (Part.all) |what| {
        const kind: ?[]const u8, const name = switch (what) {
            .background => |scene| .{ description.pictures, description.backgrounds.get(scene) },
            .buttons => .{ description.pictures, description.buttons },
            .click => .{ null, description.click },
            .music => .{ null, description.music },
            .layout => .{ description.layout.kind, description.layout.name },
        };
        const data = resources.find(kind, name) orelse continue;
        if (data.len <= most_member) try parts.append(arena, .{ .what = what, .data = data });
    }
    return parts.items;
}

fn readLibrary(arena: Allocator, io: Io, description: *const Description, path: []const u8) !?[]const u8 {
    if (Io.Dir.cwd().openDir(io, path, .{ .iterate = true })) |opened| {
        var folder = opened;
        defer folder.close(io);
        var entries = folder.iterate();
        while (try entries.next(io)) |entry| {
            if (entry.kind != .directory and std.ascii.eqlIgnoreCase(entry.name, description.library)) {
                return try disk.readFile(io, folder, entry.name, arena, .limited(most_library));
            }
        }
        return null;
    } else |err| if (err != error.NotDir) return err;
    const file = try Io.Dir.cwd().openFile(io, path, .{});
    defer file.close(io);
    return disc_image.readFile(arena, .{ .file = .{ .io = io, .file = file } }, description.library, most_library);
}

/// Where the look of the game `id` is kept: one file, with its parts as the disc has them. It is made
/// from the game's files, so it never leaves the player's machine.
fn cachePath(arena: Allocator, data: DataFolder, id: []const u8) Allocator.Error![]const u8 {
    const name = try std.fmt.allocPrint(arena, "{s}-look", .{id});
    return std.fs.path.join(arena, &.{ try data.join(arena, .cache), name });
}

fn keep(arena: Allocator, io: Io, path: []const u8, parts: []const Part) !void {
    const members = try arena.alloc(hog.Member, parts.len);
    for (members, parts) |*member, part| member.* = .{ .name = Part.name(part.what), .data = part.data };
    try replaceFile(io, .cwd(), path, try hog.build(arena, members));
}

fn readCache(arena: Allocator, io: Io, path: []const u8) ![]const Part {
    var archive = try hog.Archive.open(arena, io, .cwd(), path);
    defer archive.close();
    var parts: std.ArrayList(Part) = .empty;
    var total: usize = 0;
    for (Part.all) |what| {
        const entry = archive.find(Part.name(what)) orelse continue;
        total += entry.size;
        if (total > most_cache) return error.TooLarge;
        try parts.append(arena, .{ .what = what, .data = try archive.read(arena, entry, most_member) });
    }
    return parts.items;
}

/// The look read, in the job's memory, or null when there is none.
const Reading = jobs.Job(?Look, void);

/// The disc's look when `disc` isn't null, which then goes in the cache, and the cache's otherwise.
fn read(job: *Reading, description: *const Description, cache: ?[]const u8, disc: ?[]const u8) Io.Cancelable!void {
    const look = readLook(job.arena(), job.io, description, cache, disc) catch |err| switch (err) {
        error.Canceled => |canceled| return canceled,
        // The neutral look needs no reason. This is for whoever wants to know why it stays.
        else => none: {
            std.log.scoped(.look).info("no look is read: {t}", .{@as(anyerror, err)});
            break :none null;
        },
    };
    try job.send(look);
}

fn readLook(arena: Allocator, io: Io, description: *const Description, cache: ?[]const u8, disc: ?[]const u8) !?Look {
    const path = disc orelse {
        const parts = readCache(arena, io, cache orelse return null) catch |err| return if (err == error.FileNotFound) null else err;
        return Look.make(arena, description, parts);
    };
    const parts = try readDisc(arena, io, description, path);
    const look = try Look.make(arena, description, parts) orelse return null;
    if (cache) |place| keep(arena, io, place, parts) catch |err| switch (err) {
        error.Canceled => |canceled| return canceled,
        // It holds until the launcher closes.
        else => std.log.scoped(.look).info("the look can't be kept: {t}", .{@as(anyerror, err)}),
    };
    return look;
}

/// The look of the game that the launcher shows: what the cache has at first, then that of a disc the
/// player gives. A disc without one changes nothing.
pub const Wardrobe = struct {
    gpa: Allocator,
    io: Io,
    wake: ?jobs.Wake,
    /// Null for a game that has no look.
    description: ?*const Description,
    /// The file of the cache. Null without a data folder.
    cache: ?[]const u8,
    /// Whether the cache was asked.
    asked: bool = false,
    /// The disc read last, with a look or not.
    disc: ?[]const u8 = null,
    reading: ?*Reading = null,
    /// Its memory holds `look`.
    worn: ?*Reading = null,
    look: ?Look = null,
    /// Another number each time `look` is another one.
    number: u32 = 0,

    pub fn init(gpa: Allocator, io: Io, wake: ?jobs.Wake, id: []const u8, description: ?*const Description, data: ?DataFolder) Allocator.Error!Wardrobe {
        var memory: std.heap.ArenaAllocator = .init(gpa);
        defer memory.deinit();
        const cache = if (data) |folder| try gpa.dupe(u8, try cachePath(memory.allocator(), folder, id)) else null;
        return .{ .gpa = gpa, .io = io, .wake = wake, .description = description, .cache = cache };
    }

    pub fn deinit(wardrobe: *Wardrobe) void {
        if (wardrobe.reading) |job| job.destroy();
        if (wardrobe.worn) |job| job.destroy();
        if (wardrobe.disc) |path| wardrobe.gpa.free(path);
        if (wardrobe.cache) |path| wardrobe.gpa.free(path);
        wardrobe.* = undefined;
    }

    /// Reads what there is to read, and takes in what was read. `disc` is the medium that has the look,
    /// once the player gave it. It is only read while it is `free`: a drive reads one thing at a time, and
    /// doesn't let go of a disc that has a file open. Called at each frame, while the player wants a look.
    pub fn update(wardrobe: *Wardrobe, disc: ?[]const u8, free: bool) Allocator.Error!void {
        const description = wardrobe.description orelse return;
        if (wardrobe.reading) |job| {
            if (wardrobe.disc) |last| if (!free or disc == null or !std.mem.eql(u8, last, disc.?)) job.cancel();
            while (job.next()) |found| if (found) |look| {
                if (wardrobe.worn) |old| old.destroy();
                wardrobe.worn = job;
                wardrobe.look = look;
                wardrobe.number += 1;
            };
            if (!job.isOver()) return;
            if (wardrobe.worn != job) {
                // It is read again once it can be.
                if (job.isCanceled()) wardrobe.forgetDisc();
                job.destroy();
            }
            wardrobe.reading = null;
        }
        if (!wardrobe.asked) {
            wardrobe.asked = true;
            if (wardrobe.cache != null) return wardrobe.start(description, null);
        }
        if (wardrobe.disc) |last| {
            if (disc) |path| if (std.mem.eql(u8, last, path)) return;
            // Another disc may come in the same drive.
            wardrobe.forgetDisc();
        }
        const path = disc orelse return;
        if (!free) return;
        wardrobe.disc = try wardrobe.gpa.dupe(u8, path);
        try wardrobe.start(description, path);
    }

    fn forgetDisc(wardrobe: *Wardrobe) void {
        if (wardrobe.disc) |path| wardrobe.gpa.free(path);
        wardrobe.disc = null;
    }

    fn start(wardrobe: *Wardrobe, description: *const Description, disc: ?[]const u8) Allocator.Error!void {
        const job: *Reading = try .create(wardrobe.gpa, wardrobe.io, wardrobe.wake);
        errdefer job.destroy();
        const cache = if (wardrobe.cache) |path| try job.arena().dupe(u8, path) else null;
        const path = if (disc) |given| try job.arena().dupe(u8, given) else null;
        // Without a thread to read it from, the look stays as it is.
        job.start(read, .{ description, cache, path }) catch return job.destroy();
        wardrobe.reading = job;
    }

    /// Whether the cache or a disc is being read, or will be at the next `update`.
    pub fn isReading(wardrobe: *const Wardrobe) bool {
        if (wardrobe.description == null) return false;
        return wardrobe.reading != null or (!wardrobe.asked and wardrobe.cache != null);
    }
};

const testing = std.testing;

/// A look for the tests, with its parts made by hand.
pub const stand_in = struct {
    pub const description: Description = .{
        .medium = 0,
        .library = "DRESS.DLL",
        .pictures = "PNG",
        .backgrounds = .init(.{ .home = "SKY", .prepare = "SEA", .installing = "ROAD", .installed = "FIELD", .other = "WALL" }),
        .buttons = "BUTTONS",
        .button_size = .{ 4, 2 },
        .clear = .{ 255, 0, 255 },
        .click = "CLICK.WAV",
        .music = "TUNE.WAV",
        .layout = .{ .kind = "TEXT", .name = "PLACES" },
        .place = place,
    };

    const title: Rect = .{ .x = 1, .y = 2, .width = 3, .height = 4 };

    fn place(text: []const u8) Placements {
        var placements: Placements = .initFill(.{});
        if (std.mem.eql(u8, text, "home title")) placements.getPtr(.home).slots.set(.title, title);
        return placements;
    }

    /// A picture `width` by `height` of one colour.
    pub fn picture(arena: Allocator, width: u32, height: u32, color: Color) Allocator.Error![]u8 {
        const rgba = try arena.alloc(u8, @as(usize, width) * height * 4);
        for (0..width * height) |at| rgba[at * 4 ..][0..4].* = color ++ .{255};
        return png.build(arena, width, height, rgba);
    }

    /// An image of a disc whose library holds `members`.
    pub fn disc(arena: Allocator, form: disc_image.Form, members: []const resources_file.Member) Allocator.Error![]u8 {
        return disc_image.build(arena, form, &.{
            .{ .name = "README.TXT", .data = "made up" },
            .{ .name = description.library, .data = try resources_file.build(arena, members) },
        });
    }
};

const resources_file = @import("pe_resources.zig");

const Fixture = struct {
    memory: std.heap.ArenaAllocator,
    tmp: testing.TmpDir,
    root: []const u8,
    wardrobe: Wardrobe,

    fn create() !*Fixture {
        const fixture = try testing.allocator.create(Fixture);
        fixture.memory = .init(testing.allocator);
        fixture.tmp = testing.tmpDir(.{});
        fixture.root = try fixture.tmp.dir.realPathFileAlloc(testing.io, ".", fixture.memory.allocator());
        fixture.wardrobe = try fixture.open();
        return fixture;
    }

    fn open(fixture: *Fixture) !Wardrobe {
        return .init(testing.allocator, testing.io, null, "test-game", &stand_in.description, .{ .path = fixture.root });
    }

    fn restart(fixture: *Fixture) !void {
        fixture.wardrobe.deinit();
        fixture.wardrobe = try fixture.open();
    }

    fn destroy(fixture: *Fixture) void {
        fixture.wardrobe.deinit();
        fixture.tmp.cleanup();
        fixture.memory.deinit();
        testing.allocator.destroy(fixture);
    }

    fn write(fixture: *Fixture, name: []const u8, data: []const u8) ![]const u8 {
        try fixture.tmp.dir.writeFile(testing.io, .{ .sub_path = name, .data = data });
        return std.fs.path.join(fixture.memory.allocator(), &.{ fixture.root, name });
    }

    /// The look there is once all is read.
    fn settle(fixture: *Fixture, disc: ?[]const u8) !?Look {
        for (0..2_000) |_| {
            try fixture.wardrobe.update(disc, true);
            if (!fixture.wardrobe.isReading()) return fixture.wardrobe.look;
            try testing.io.sleep(.fromMilliseconds(5), .awake);
        }
        return error.TestTooLong;
    }
};

test "a disc's look is read from its image or its folder, and found again at the next start" {
    const fixture = try Fixture.create();
    defer fixture.destroy();
    const arena = fixture.memory.allocator();
    // A button in two states: a clear corner, then something else.
    var sheet: [8 * 2 * 4]u8 = @splat(9);
    sheet[0..4].* = .{ 255, 0, 255, 255 };
    const members = [_]resources_file.Member{
        .{ .kind = "PNG", .name = "SKY", .data = try stand_in.picture(arena, 6, 5, .{ 10, 20, 30 }) },
        .{ .kind = "PNG", .name = "ROAD", .data = try stand_in.picture(arena, 6, 5, .{ 40, 50, 60 }) },
        .{ .kind = "PNG", .name = "BUTTONS", .data = try png.build(arena, 8, 2, &sheet) },
        .{ .kind = "WAVE", .name = "CLICK.WAV", .data = wave.sample },
        .{ .kind = "TEXT", .name = "PLACES", .data = "home title" },
    };
    try testing.expectEqual(null, try fixture.settle(null));
    try fixture.tmp.dir.createDirPath(testing.io, "folder");
    _ = try fixture.write("folder/dress.dll", try resources_file.build(arena, &members));
    const paths = [_][]const u8{
        try fixture.write("disc.img", try stand_in.disc(arena, .raw, &members)),
        try fixture.write("disc.iso", try stand_in.disc(arena, .data, &members)),
        try std.fs.path.join(arena, &.{ fixture.root, "folder" }),
    };
    for (paths, 1..) |path, number| {
        for (0..2) |start| {
            const look = (try fixture.settle(if (start == 0) path else null)).?;
            if (start == 0) try testing.expectEqual(@as(u32, if (number == 1) 1 else 2), fixture.wardrobe.number);
            const home = look.backgrounds.get(.home).?;
            try testing.expectEqual(6, home.picture.width);
            try testing.expectEqualSlices(u8, &.{ 10, 20, 30, 255 }, home.picture.rgba[0..4]);
            try testing.expectEqual(stand_in.title, home.placement.slots.get(.title).?);
            try testing.expectEqual(null, home.placement.slots.get(.buttons));
            try testing.expectEqual(null, look.backgrounds.get(.installing).?.placement.slots.get(.title));
            // What the disc lacks is left to the neutral look.
            try testing.expectEqual(null, look.backgrounds.get(.installed));
            try testing.expectEqual(null, look.music);
            try testing.expectEqual(8000, look.click.?.rate);
            try testing.expectEqual(4, look.button.?.width);
            try testing.expectEqualSlices(u8, &.{ 0, 0, 0, 0, 9, 9, 9, 9 }, look.button.?.rgba[0..8]);
            try fixture.restart();
        }
    }
}

test "a disc that something else needs isn't read, and is once it is free" {
    const fixture = try Fixture.create();
    defer fixture.destroy();
    const arena = fixture.memory.allocator();
    const disc = try fixture.write("disc.iso", try stand_in.disc(arena, .data, &.{
        .{ .kind = "PNG", .name = "SKY", .data = try stand_in.picture(arena, 6, 5, .{ 10, 20, 30 }) },
    }));
    // The cache is read all the same.
    for (0..2_000) |_| {
        try fixture.wardrobe.update(disc, false);
        if (!fixture.wardrobe.isReading()) break;
        try testing.io.sleep(.fromMilliseconds(5), .awake);
    } else return error.TestTooLong;
    try fixture.wardrobe.update(disc, false);
    try testing.expect(fixture.wardrobe.reading == null and fixture.wardrobe.disc == null);

    // It is needed, or leaves its drive, while it is read.
    for ([_]?[]const u8{ disc, null }) |left| {
        try fixture.wardrobe.update(disc, true);
        try testing.expect(fixture.wardrobe.reading != null);
        for (0..2_000) |_| {
            try fixture.wardrobe.update(left, false);
            if (!fixture.wardrobe.isReading()) break;
            try testing.io.sleep(.fromMilliseconds(5), .awake);
        } else return error.TestTooLong;
        // It may have been read to its end before.
        if (fixture.wardrobe.look == null) try testing.expectEqual(null, fixture.wardrobe.disc);
        try testing.expect(try fixture.settle(disc) != null);
        try fixture.restart();
        try fixture.tmp.dir.deleteTree(testing.io, "cache");
        _ = try fixture.settle(null);
    }
}

test "a disc without a look changes nothing" {
    const fixture = try Fixture.create();
    defer fixture.destroy();
    const arena = fixture.memory.allocator();
    const none = [_][]const u8{
        try fixture.write("words.iso", "made up"),
        try fixture.write("other.iso", try disc_image.build(arena, .data, &.{.{ .name = "A.TXT", .data = "made up" }})),
        try fixture.write("broken.iso", try disc_image.build(arena, .data, &.{.{ .name = "DRESS.DLL", .data = "made up" }})),
        // Sounds and places alone are no look, and neither is a picture that can't be read.
        try fixture.write("sounds.iso", try stand_in.disc(arena, .data, &.{
            .{ .kind = "WAVE", .name = "CLICK.WAV", .data = wave.sample },
            .{ .kind = "PNG", .name = "SKY", .data = "made up" },
        })),
        try std.fs.path.join(arena, &.{ fixture.root, "nowhere.iso" }),
    };
    for (none) |path| try testing.expectEqual(null, try fixture.settle(path));
    const whole = try fixture.write("whole.iso", try stand_in.disc(arena, .data, &.{
        .{ .kind = "PNG", .name = "SKY", .data = try stand_in.picture(arena, 6, 5, .{ 10, 20, 30 }) },
    }));
    try testing.expect(try fixture.settle(whole) != null);
    for (none) |path| try testing.expect(try fixture.settle(path) != null);
    try testing.expectEqual(1, fixture.wardrobe.number);
    try fixture.restart();
    try testing.expect(try fixture.settle(null) != null);
}

test "a cache that is damaged is no look" {
    const fixture = try Fixture.create();
    defer fixture.destroy();
    try fixture.tmp.dir.createDirPath(testing.io, "cache");
    _ = try fixture.write("cache/test-game-look", "BIGF, and then nothing that makes sense");
    try testing.expectEqual(null, try fixture.settle(null));
}
