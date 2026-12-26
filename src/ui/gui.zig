//! Small helpers over Dear ImGui's C API: the display's scale, and strings made for the frame.

const std = @import("std");
const c = @import("c");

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

/// `value` with a NUL after it, for ImGui, for this frame.
pub fn z(value: []const u8) [:0]const u8 {
    return frameArena().dupeSentinel(u8, value, 0) catch @panic("out of memory");
}

test z {
    defer newFrame();
    try std.testing.expectEqualStrings("Play", std.mem.span(z("Play").ptr));
}
