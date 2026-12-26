//! The question before the files of an installation are deleted. Every screen that offers it asks this.

const c = @import("c");

const Installation = @import("../core/library.zig").Installation;
const strings = @import("../core/strings.zig");
const gui = @import("../ui/gui.zig");
const widgets = @import("../ui/widgets.zig");

pub const Answer = enum { delete, cancel };

/// Draws the question, with the folder's full path, and its two buttons. Escape cancels. Null until
/// the player answers.
pub fn draw(installation: Installation) ?Answer {
    widgets.text(gui.fill(strings.library.confirm, .{ .folder = installation.folder }));
    widgets.problem(strings.library.confirm_what);
    const canceled = widgets.button(strings.common.cancel, .{});
    const confirmed = widgets.button(strings.library.delete, .{});
    if (canceled or c.ImGui_IsKeyPressed(c.ImGuiKey_Escape)) return .cancel;
    return if (confirmed) .delete else null;
}
