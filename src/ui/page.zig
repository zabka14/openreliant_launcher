//! A screen's page: the whole window, with the slots the screen uses laid out in it.
//!
//! ```zig
//! const page: Page = .begin(.initMany(&.{ .title, .buttons }));
//! defer page.end();
//! {
//!     page.open(.title);
//!     defer page.close();
//!     widgets.title(...);
//! }
//! ```

const c = @import("c");

const gui = @import("gui.zig");
const layout = @import("layout.zig");
const shapes = @import("shapes.zig");
const widgets = @import("widgets.zig");
const Slot = layout.Slot;
const Slots = layout.Slots;

/// What the page that `Page.begin` starts is, as an ImGui name. Each has a window of its own, so that the
/// keyboard starts at the top of a page that was just opened, or on its main button, and so that each keeps
/// its place when it scrolls.
pub var shown: [:0]const u8 = "##page";

/// The slot that `Page.open` opened last.
var opened: Slot = .title;

/// Where the page keeps how many lines its buttons took when they were last drawn.
const lines_kept = "##lines";

pub const Page = struct {
    layout: layout.Layout,

    /// Starts a page that fills the window, with the slots in `used`.
    pub fn begin(used: Slots) Page {
        const viewport = c.ImGui_GetMainViewport();
        const size = viewport.*.Size;
        c.ImGui_SetNextWindowPos(viewport.*.Pos, 0);
        c.ImGui_SetNextWindowSize(size, 0);
        _ = c.ImGui_Begin(shown.ptr, null, c.ImGuiWindowFlags_NoDecoration | c.ImGuiWindowFlags_NoMove | c.ImGuiWindowFlags_NoSavedSettings | c.ImGuiWindowFlags_NoBringToFrontOnFocus);
        shapes.ground(c.ImGui_GetWindowDrawList(), viewport.*.Pos, .{ .x = viewport.*.Pos.x + size.x, .y = viewport.*.Pos.y + size.y });
        // Buttons that don't fit on a line go on under it.
        const lines = if (used.contains(.buttons)) c.ImGuiStorage_GetInt(c.ImGui_GetStateStorage(), c.ImGui_GetID(lines_kept), 1) else 1;
        const extra = @as(f32, @floatFromInt(lines - 1)) * widgets.button_line;
        var slots = layout.neutral(size.x / gui.scale, size.y / gui.scale, used);
        layout.raiseButtons(&slots, extra);
        return .{ .layout = slots };
    }

    pub fn end(_: Page) void {
        c.ImGui_End();
    }

    /// Puts the controls that follow in `slot`, until `close`. One too full for its slot scrolls.
    pub fn open(page: Page, slot: Slot) void {
        opened = slot;
        const rect = page.layout.get(slot);
        const window = c.ImGui_GetWindowPos();
        c.ImGui_SetCursorScreenPos(.{ .x = window.x + @round(gui.px(rect.x)), .y = window.y + @round(gui.px(rect.y)) });
        // ImGui takes a size of 0 as all the room left, so an empty slot gets a pixel.
        const size: c.ImVec2 = .{ .x = @max(1, @round(gui.px(rect.width))), .y = @max(1, @round(gui.px(rect.height))) };
        c.ImGui_PushIDInt(@backingInt(slot));
        _ = c.ImGui_BeginChild("##slot", size, c.ImGuiChildFlags_NavFlattened, 0);
    }

    pub fn close(_: Page) void {
        // The cursor is still on the last line of the buttons.
        const down = c.ImGui_GetCursorPosY() - c.ImGui_GetCursorStartPos().y;
        c.ImGui_EndChild();
        c.ImGui_PopID();
        if (opened != .buttons) return;
        const lines = 1 + @round(down / gui.px(widgets.button_line));
        c.ImGuiStorage_SetInt(c.ImGui_GetStateStorage(), c.ImGui_GetID(lines_kept), @trunc(lines));
    }
};

const std = @import("std");
const testing = std.testing;
const Bench = @import("form.zig").Bench;

test "in the smallest window, every button of a row is in the window, whatever their number" {
    var bench: Bench = .begin();
    defer bench.end();
    c.ImGui_GetIO().*.DisplaySize = .{ .x = 640, .y = 480 };
    const all = [_][]const u8{ "Resume install", "Install 1.1.0-rc.10", "Choose OpenReliant", "Remove from list", "Delete files", "Follow updates", "Back" };
    for (1..all.len + 1) |count| {
        var rects: [all.len]layout.Rect = undefined;
        var content_end: f32 = 0;
        // The page knows how many lines the buttons take once they were drawn.
        for (0..3) |_| {
            gui.newFrame();
            c.ImGui_NewFrame();
            defer c.ImGui_EndFrame();
            const page: Page = .begin(.full);
            defer page.end();
            {
                page.open(.progress);
                defer page.close();
                content_end = c.ImGui_GetWindowPos().y;
            }
            page.open(.buttons);
            defer page.close();
            for (all[0..count], rects[0..count], 0..) |words, *rect, index| {
                _ = widgets.button(words, .{ .kind = if (index == 0) .main else .other });
                const min = c.ImGui_GetItemRectMin();
                const max = c.ImGui_GetItemRectMax();
                rect.* = .{ .x = min.x, .y = min.y, .width = max.x - min.x, .height = max.y - min.y };
            }
        }
        for (rects[0..count], 0..) |rect, index| {
            try testing.expect(rect.x >= 0 and rect.x + rect.width <= 640);
            try testing.expect(rect.y >= content_end and rect.y + rect.height <= 480);
            for (rects[0..index]) |other| try testing.expect(other.x + other.width <= rect.x or other.y + other.height <= rect.y);
        }
    }
}
