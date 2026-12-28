//! The shortcut on the desktop that the launcher offers once an install has succeeded. It starts the
//! launcher, which starts the game as soon as it is ready. The program makes the file; the core
//! decides when, and keeps which one it made so that it can take it away again.

const std = @import("std");
const Allocator = std.mem.Allocator;
const Io = std.Io;

pub const MakeError = Allocator.Error || error{
    /// The system gives no desktop folder.
    NoDesktop,
    /// Every name the shortcut could have is taken by something else.
    NameTaken,
    /// The file couldn't be written.
    Unwritable,
};

/// What makes and removes the shortcut. The program gives one where its system has a desktop.
pub const Maker = struct {
    context: ?*anyopaque = null,
    /// Makes a shortcut called `name`, or the first free name after it, and gives the full path of its
    /// file. Something there already is never replaced: a shortcut that is the same as the one it would
    /// make is taken as it is.
    makeFn: *const fn (context: ?*anyopaque, arena: Allocator, io: Io, name: []const u8) MakeError![]const u8,
    /// Takes away the shortcut at this path, which `makeFn` gave.
    removeFn: *const fn (context: ?*anyopaque, io: Io, path: []const u8) void,
};

pub const Problem = enum { no_desktop, name_taken, unwritable };

pub const Shortcut = struct {
    maker: ?Maker = null,
    /// The file the launcher made, while it is there.
    made: ?[]const u8 = null,
    /// What stopped the last try.
    problem: ?Problem = null,

    pub fn deinit(shortcut: *Shortcut, gpa: Allocator) void {
        if (shortcut.made) |path| gpa.free(path);
        shortcut.made = null;
    }

    /// Whether the launcher can make one at all.
    pub fn offered(shortcut: *const Shortcut) bool {
        return shortcut.maker != null;
    }

    /// Makes the shortcut, or takes away the one it made.
    pub fn set(shortcut: *Shortcut, gpa: Allocator, io: Io, name: []const u8, on: bool) Allocator.Error!void {
        const maker = shortcut.maker orelse return;
        shortcut.problem = null;
        if (!on) {
            const path = shortcut.made orelse return;
            maker.removeFn(maker.context, io, path);
            shortcut.deinit(gpa);
            return;
        }
        if (shortcut.made != null) return;
        var memory: std.heap.ArenaAllocator = .init(gpa);
        defer memory.deinit();
        const path = maker.makeFn(maker.context, memory.allocator(), io, name) catch |err| {
            shortcut.problem = switch (err) {
                error.OutOfMemory => return error.OutOfMemory,
                error.NoDesktop => .no_desktop,
                error.NameTaken => .name_taken,
                error.Unwritable => .unwritable,
            };
            return;
        };
        shortcut.made = try gpa.dupe(u8, path);
    }
};

const testing = std.testing;

/// Stands in for the program in tests: it keeps the names it was asked for.
pub const Desk = struct {
    files: std.ArrayList([]const u8) = .empty,
    fails: ?MakeError = null,

    fn make(context: ?*anyopaque, arena: Allocator, _: Io, name: []const u8) MakeError![]const u8 {
        const desk: *Desk = @ptrCast(@alignCast(context.?));
        if (desk.fails) |err| return err;
        const path = try std.fmt.allocPrint(arena, "desk/{s}", .{name});
        try desk.files.append(testing.allocator, try testing.allocator.dupe(u8, path));
        return path;
    }

    fn remove(context: ?*anyopaque, _: Io, path: []const u8) void {
        const desk: *Desk = @ptrCast(@alignCast(context.?));
        for (desk.files.items, 0..) |file, index| if (std.mem.eql(u8, file, path)) {
            testing.allocator.free(desk.files.orderedRemove(index));
            return;
        };
        unreachable;
    }

    pub fn deinit(desk: *Desk) void {
        for (desk.files.items) |file| testing.allocator.free(file);
        desk.files.deinit(testing.allocator);
    }

    pub fn maker(desk: *Desk) Maker {
        return .{ .context = desk, .makeFn = make, .removeFn = remove };
    }
};

test "the shortcut is made once, and only the one made is taken away" {
    var desk: Desk = .{};
    defer desk.deinit();
    var shortcut: Shortcut = .{};
    defer shortcut.deinit(testing.allocator);
    // Without a maker there is nothing to offer.
    try testing.expect(!shortcut.offered());
    try shortcut.set(testing.allocator, testing.io, "Game", true);
    try testing.expectEqual(null, shortcut.made);

    shortcut.maker = desk.maker();
    try testing.expect(shortcut.offered());
    try shortcut.set(testing.allocator, testing.io, "Game", true);
    try shortcut.set(testing.allocator, testing.io, "Game", true);
    try testing.expectEqual(1, desk.files.items.len);
    try testing.expectEqualStrings("desk/Game", shortcut.made.?);
    try shortcut.set(testing.allocator, testing.io, "Game", false);
    try testing.expectEqual(0, desk.files.items.len);
    try testing.expectEqual(null, shortcut.made);
    // Nothing made, nothing taken away.
    try shortcut.set(testing.allocator, testing.io, "Game", false);
}

test "what stops the shortcut is kept for the screen" {
    var desk: Desk = .{ .fails = error.NameTaken };
    defer desk.deinit();
    var shortcut: Shortcut = .{ .maker = desk.maker() };
    defer shortcut.deinit(testing.allocator);
    try shortcut.set(testing.allocator, testing.io, "Game", true);
    try testing.expectEqual(Problem.name_taken, shortcut.problem.?);
    try testing.expectEqual(null, shortcut.made);
    desk.fails = null;
    try shortcut.set(testing.allocator, testing.io, "Game", true);
    try testing.expectEqual(null, shortcut.problem);
}
