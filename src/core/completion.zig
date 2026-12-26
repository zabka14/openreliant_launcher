//! What the player gives to add to an installed game: its discs, a translation, or its own text again.
//! `request` is what `Completion.run` of the game's description takes from here.

const std = @import("std");
const Allocator = std.mem.Allocator;
const Io = std.Io;
const testing = std.testing;

const contract = @import("game.zig");
const Discs = @import("discs.zig").Discs;
const field = @import("field.zig");
const jobs = @import("job.zig");
const Option = @import("options.zig").Option;
const stand_in = @import("stand_in.zig");
const strings = @import("strings.zig");

pub const Completion = struct {
    /// Its options hold the translation.
    discs: Discs,
    text: Text = .keep,

    /// What becomes of the game's text.
    pub const Text = enum { keep, translation, original };

    pub fn init(gpa: Allocator, io: Io, wake: ?jobs.Wake, game: *const contract.Game) Allocator.Error!Completion {
        var completion: Completion = .{ .discs = try .init(gpa, io, wake, game) };
        errdefer completion.deinit();
        try completion.allowAll();
        return completion;
    }

    pub fn deinit(completion: *Completion) void {
        completion.discs.deinit();
    }

    /// Forgets all that was given.
    pub fn reset(completion: *Completion) Allocator.Error!void {
        completion.discs.reset();
        completion.text = .keep;
        try completion.allowAll();
    }

    /// The options of an install that only guard it have nothing to guard here: the game is installed
    /// already, from the same release, and a disc's files may well be in a folder.
    fn allowAll(completion: *Completion) Allocator.Error!void {
        for ([_]Option.What{ .unknown_release, .folders }) |what| try completion.set(what, .{ .toggle = true });
    }

    fn set(completion: *Completion, what: Option.What, value: field.Value) Allocator.Error!void {
        for (completion.discs.options.list, 0..) |option, index| {
            if (std.meta.eql(option.what, what)) return completion.discs.setOption(index, value);
        }
    }

    /// The option of the game for a translation, for the words that go with it. Null when it has none.
    pub fn translationOption(completion: *const Completion) ?*const Option {
        for (completion.discs.options.list) |*option| if (option.what == .translation) return option;
        return null;
    }

    /// Gives the file or folder of a translation. An empty path takes it back.
    pub fn giveTranslation(completion: *Completion, path: []const u8) Allocator.Error!void {
        try completion.set(.translation, .{ .path = path });
    }

    /// What to add, made in `arena`. Null while there is nothing, while a disc is read or is the wrong
    /// one, and while what the text asks for isn't there.
    pub fn request(completion: *const Completion, arena: Allocator) Allocator.Error!?contract.Request {
        const discs = &completion.discs;
        var sources: std.ArrayList(contract.Request.Source) = .empty;
        var release: ?*const contract.Release = null;
        var has_text = false;
        for (0..discs.fields.len) |index| {
            const path = discs.pathOf(index) orelse continue;
            // One disc may hold it all.
            if (!discs.needs(index)) continue;
            const found = switch (discs.status(index)) {
                .found => |found| found,
                else => return null,
            };
            if (found != .medium) return null;
            if (found.medium.edition == .known) release = found.medium.edition.known;
            if (index == discs.game.completion.?.text_medium) has_text = true;
            try sources.append(arena, .{ .medium = index, .path = try arena.dupe(u8, path) });
        }
        const translation: ?[]const u8 = switch (completion.text) {
            .keep => null,
            .translation => try arena.dupe(u8, discs.options.translation() orelse return null),
            .original => if (has_text) null else return null,
        };
        if (sources.items.len == 0 and translation == null) return null;
        return .{ .sources = sources.items, .release = release, .translation = translation, .original_text = completion.text == .original };
    }
};

/// The choice of the text on the screen. Its values are the names in `Completion.Text`.
pub const text_field: field.Field = .{
    .id = "text",
    .group = strings.complete.text,
    .label = strings.complete.language,
    .kind = .{ .choice = .{ .default = @tagName(Completion.Text.keep), .options = &.{
        .{ .value = @tagName(Completion.Text.keep), .label = strings.complete.keep },
        .{ .value = @tagName(Completion.Text.translation), .label = strings.complete.translation },
        .{ .value = @tagName(Completion.Text.original), .label = strings.complete.original },
    } } },
};

test Completion {
    var memory: std.heap.ArenaAllocator = .init(testing.allocator);
    defer memory.deinit();
    const arena = memory.allocator();
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    var completion: Completion = try .init(testing.allocator, testing.io, null, &stand_in.game);
    defer completion.deinit();
    const give = struct {
        fn give(to: *Completion, folder: *testing.TmpDir, paths: Allocator, index: usize, text: []const u8) !void {
            try folder.dir.writeFile(testing.io, .{ .sub_path = "disc", .data = text });
            try to.discs.pick(index, try folder.dir.realPathFileAlloc(testing.io, "disc", paths), "engine");
            for (0..2000) |_| {
                try to.discs.update("engine");
                if (!to.discs.isLooking()) return;
                try testing.io.sleep(.fromMilliseconds(5), .awake);
            }
            return error.TestTimedOut;
        }
    }.give;
    try testing.expectEqual(null, try completion.request(arena));

    // Disc 2 is enough, and finds its field.
    try give(&completion, &tmp, arena, 0, "disc 2");
    const second = (try completion.request(arena)).?;
    try testing.expectEqual(1, second.sources.len);
    try testing.expectEqual(1, second.sources[0].medium);
    try testing.expect(second.release == null and second.translation == null and !second.original_text);

    // The original text needs disc 1, of any release.
    completion.text = .original;
    try testing.expectEqual(null, try completion.request(arena));
    try give(&completion, &tmp, arena, 0, "unknown");
    const original = (try completion.request(arena)).?;
    try testing.expect(original.original_text and original.release == null);
    try testing.expectEqual(2, original.sources.len);
    // What isn't a disc stops it all.
    try give(&completion, &tmp, arena, 0, "a holiday");
    completion.text = .keep;
    try testing.expectEqual(null, try completion.request(arena));

    try completion.reset();
    completion.text = .translation;
    try testing.expectEqual(null, try completion.request(arena));
    try completion.giveTranslation("/texts/es");
    const translated = (try completion.request(arena)).?;
    try testing.expectEqualStrings("/texts/es", translated.translation.?);
    try testing.expectEqual(0, translated.sources.len);
}
