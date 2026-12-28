//! Small helpers over Dear ImGui's C API: the display's scale, and strings made for the frame.

const std = @import("std");
const c = @import("c");

const strings = @import("../core/strings.zig");

/// The display's scale, which turns the design's pixels into ImGui's. The program sets it.
pub var scale: f32 = 1;

/// Memory for what is made during a frame, freed as the next one starts.
var frame_memory: std.heap.ArenaAllocator = .init(std.heap.page_allocator);

pub fn frameArena() std.mem.Allocator {
    return frame_memory.allocator();
}

/// Frees what the last frame made.
pub fn newFrame() void {
    _ = frame_memory.reset(.retain_capacity);
}

/// `value` design pixels in ImGui's.
pub fn px(value: f32) f32 {
    return value * scale;
}

/// Text made for this frame, as `std.fmt` writes it.
pub fn print(comptime format: []const u8, args: anytype) []const u8 {
    return std.fmt.allocPrint(frameArena(), format, args) catch @panic("out of memory");
}

/// `words` in capitals, for this frame, without what ImGui doesn't show: what follows `##`. Only the
/// letters of ASCII change, since the screens' words are in English.
pub fn upper(words: []const u8) []const u8 {
    const shown = if (std.mem.indexOf(u8, words, "##")) |end| words[0..end] else words;
    const out = frameArena().alloc(u8, shown.len) catch @panic("out of memory");
    return std.ascii.upperString(out, shown);
}

/// `template` with its places filled, as `strings.fill` does, for this frame.
pub fn fill(template: []const u8, values: anytype) []const u8 {
    return strings.fill(frameArena(), template, values) catch @panic("out of memory");
}

/// How large `bytes` is, for the player, for this frame.
pub fn size(bytes: u64) []const u8 {
    return strings.size(frameArena(), bytes) catch @panic("out of memory");
}

/// As `size`, for what may be small.
pub fn smallSize(bytes: u64) []const u8 {
    return strings.smallSize(frameArena(), bytes) catch @panic("out of memory");
}

/// `value` with a NUL after it, for ImGui, for this frame.
pub fn z(value: []const u8) [:0]const u8 {
    return frameArena().dupeSentinel(u8, value, 0) catch @panic("out of memory");
}

/// Puts `text` on the system's clipboard.
pub fn copy(text: [:0]const u8) void {
    c.ImGui_SetClipboardText(text);
}

test z {
    defer newFrame();
    try std.testing.expectEqualStrings("Play", std.mem.span(z("Play").ptr));
}
