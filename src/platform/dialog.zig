//! The system's dialogs for choosing a folder or a file. One is open at a time, and the window goes
//! on drawing while it is.

const std = @import("std");
const c = @import("c");

const window = @import("window.zig");

/// A line of the dialog's list of file types.
pub const Filter = struct {
    name: []const u8,
    /// Extensions without their dots, split by semicolons, such as `iso;bin`, or `*` for every file.
    pattern: []const u8,
};

pub const Options = struct {
    kind: enum { folder, file },
    /// For a file. None shows every file.
    filters: []const Filter = &.{},
    /// The folder it opens on.
    start: ?[]const u8 = null,
};

pub const Result = union(enum) {
    chosen: []const u8,
    canceled,
    /// Why the dialog didn't open, in the system's words.
    failed: []const u8,
};

pub const Dialog = struct {
    /// Where the dialog is. SDL may answer from a thread of its own, which only goes from `open` to
    /// `answered`, once it has written `result`.
    state: std.atomic.Value(State) = .init(.closed),
    /// What the dialog in progress uses, and its result.
    memory: std.heap.ArenaAllocator,
    result: Result = .canceled,

    const State = enum(u8) { closed, open, answered };

    pub fn init(gpa: std.mem.Allocator) Dialog {
        return .{ .memory = .init(gpa) };
    }

    pub fn deinit(dialog: *Dialog) void {
        // The launcher closes, and the system may still answer.
        if (dialog.state.load(.acquire) == .open) return;
        dialog.memory.deinit();
        dialog.* = undefined;
    }

    /// Opens a dialog over `parent`, which stays where it is in memory until the dialog is closed.
    /// Does nothing while one is open.
    pub fn show(dialog: *Dialog, parent: *c.SDL_Window, options: Options) std.mem.Allocator.Error!void {
        if (dialog.isOpen()) return;
        _ = dialog.memory.reset(.retain_capacity);
        const arena = dialog.memory.allocator();
        const start: ?[*:0]const u8 = if (options.start) |path| (try arena.dupeSentinel(u8, path, 0)).ptr else null;
        // SDL reads the filters until it answers.
        const filters = try arena.alloc(c.SDL_DialogFileFilter, options.filters.len);
        for (filters, options.filters) |*filter, given| filter.* = .{
            .name = (try arena.dupeSentinel(u8, given.name, 0)).ptr,
            .pattern = (try arena.dupeSentinel(u8, given.pattern, 0)).ptr,
        };
        dialog.state.store(.open, .release);
        switch (options.kind) {
            .folder => c.SDL_ShowOpenFolderDialog(answered, dialog, parent, start, false),
            .file => c.SDL_ShowOpenFileDialog(answered, dialog, parent, filters.ptr, @intCast(filters.len), start, false),
        }
    }

    /// Whether a dialog is open, or its result waits for `take`.
    pub fn isOpen(dialog: *const Dialog) bool {
        return dialog.state.load(.acquire) != .closed;
    }

    /// The dialog's result, once: null while it is open, and when there is none. It lives until the
    /// next `show`.
    pub fn take(dialog: *Dialog) ?Result {
        if (dialog.state.load(.acquire) != .answered) return null;
        defer dialog.state.store(.closed, .release);
        return dialog.result;
    }

    fn answered(data: ?*anyopaque, files: [*c]const [*c]const u8, _: c_int) callconv(.c) void {
        const dialog: *Dialog = @ptrCast(@alignCast(data.?));
        const arena = dialog.memory.allocator();
        dialog.result = if (files == null)
            .{ .failed = arena.dupe(u8, std.mem.span(c.SDL_GetError())) catch "" }
        else if (files[0] == null)
            .canceled
        else if (arena.dupe(u8, std.mem.span(files[0]))) |path| .{ .chosen = path } else |_| .{ .failed = "" };
        dialog.state.store(.answered, .release);
        window.wake();
    }
};

test "a dialog's answer is taken once" {
    var dialog: Dialog = .init(std.testing.allocator);
    defer dialog.deinit();
    try std.testing.expectEqual(null, dialog.take());
    dialog.state.store(.open, .release);
    try std.testing.expectEqual(null, dialog.take());
    dialog.result = .{ .chosen = "/games" };
    dialog.state.store(.answered, .release);
    try std.testing.expectEqualStrings("/games", dialog.take().?.chosen);
    try std.testing.expectEqual(null, dialog.take());
}
