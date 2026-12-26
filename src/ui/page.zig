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
const Slot = layout.Slot;
const Slots = layout.Slots;

/// What the page that `Page.begin` starts is, as an ImGui name. Each has a window of its own, so that the
/// keyboard starts at the top of a page that was just opened, or on its main button, and so that each keeps
/// its place when it scrolls.
pub var shown: [:0]const u8 = "##page";

pub const Page = struct {
    layout: layout.Layout,

    /// Starts a page that fills the window, with the slots in `used`.
    pub fn begin(used: Slots) Page {
        const viewport = c.ImGui_GetMainViewport();
        const size = viewport.*.Size;
        c.ImGui_SetNextWindowPos(viewport.*.Pos, 0);
        c.ImGui_SetNextWindowSize(size, 0);
        _ = c.ImGui_Begin(shown.ptr, null, c.ImGuiWindowFlags_NoDecoration | c.ImGuiWindowFlags_NoMove | c.ImGuiWindowFlags_NoSavedSettings | c.ImGuiWindowFlags_NoBringToFrontOnFocus);
        return .{ .layout = layout.neutral(size.x / gui.scale, size.y / gui.scale, used) };
    }

    pub fn end(_: Page) void {
        c.ImGui_End();
    }

    /// Puts the controls that follow in `slot`, until `close`. One too full for its slot scrolls.
    pub fn open(page: Page, slot: Slot) void {
        const rect = page.layout.get(slot);
        const window = c.ImGui_GetWindowPos();
        c.ImGui_SetCursorScreenPos(.{ .x = window.x + @round(gui.px(rect.x)), .y = window.y + @round(gui.px(rect.y)) });
        // ImGui takes a size of 0 as all the room left, so an empty slot gets a pixel.
        const size: c.ImVec2 = .{ .x = @max(1, @round(gui.px(rect.width))), .y = @max(1, @round(gui.px(rect.height))) };
        c.ImGui_PushIDInt(@backingInt(slot));
        _ = c.ImGui_BeginChild("##slot", size, c.ImGuiChildFlags_NavFlattened, 0);
    }

    pub fn close(_: Page) void {
        c.ImGui_EndChild();
        c.ImGui_PopID();
    }
};
