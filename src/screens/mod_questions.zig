//! The questions about one mod: whether a new one replaces the one that is there, over any screen, and
//! whether one is removed, which names all that goes.

const std = @import("std");
const c = @import("c");

const ModList = @import("../core/mod_list.zig").ModList;
const strings = @import("../core/strings.zig");
const words = strings.mod_questions;
const gui = @import("../ui/gui.zig");
const modal = @import("../ui/modal.zig");
const widgets = @import("../ui/widgets.zig");
const Answer = @import("confirm.zig").Answer;
const View = @import("view.zig").View;

/// Asks whether the mod that is there is replaced, when the launcher waits for that.
pub fn drawReplace(view: *View) void {
    const launcher = view.launcher;
    const asking = if (launcher.changing_mods) |changing| if (changing.job.isCanceled()) null else changing.asking else null;
    if (!modal.begin("##replace", asking != null)) return;
    defer modal.end();
    const name = asking.?;
    widgets.heading(gui.fill(words.replace_title, .{ .name = name }));
    widgets.text(gui.fill(words.replace_about, .{ .name = name }));
    modal.gap();
    // The safe answer comes first, and is the one of Escape.
    if (widgets.button(words.keep, .{ .kind = .main }) or modal.escaped()) view.mods = .{ .answer = false };
    if (widgets.button(words.replace, .{})) view.mods = .{ .answer = true };
}

/// Asks whether the mod `name` of `list` is removed. `saved` is the player's choice for what the mod
/// saved. Null until they answer. Without a name there is no question.
pub fn removal(view: *const View, list: *const ModList, name: ?[]const u8, saved: *bool) ?Answer {
    const asked = if (name) |given| for (list.items, 0..) |item, at| {
        if (item.mod != null and std.mem.eql(u8, item.name, given)) break at;
    } else null else null;
    if (!modal.begin("##remove", asked != null)) return if (name != null and asked == null) .cancel else null;
    defer modal.end();
    const at = asked.?;
    const mod = list.modOf(list.items[at]);
    const description = list.description;
    widgets.heading(gui.fill(words.remove_title, .{ .name = mod.title(description) }));
    widgets.text(words.remove_about);
    const path = gui.print("{s}{c}{s}", .{ description.folder, std.fs.path.sep, mod.name });
    widgets.problem(gui.fill(if (mod.linked) words.link else switch (mod.kind) {
        .folder => words.folder,
        .archive => words.archive,
    }, .{ .path = path }));
    if (mod.checksum != .none) widgets.problem(words.checksum);
    if (view.launcher.game_settings) |file| if (list.items[at].listed or list.items[at].downloaded) widgets.problem(gui.fill(words.lines, .{ .file = file.name }));
    if (mod.saved) {
        const file = description.savedFile(gui.frameArena(), mod.name) catch @panic("out of memory");
        _ = c.ImGui_Checkbox(gui.z(gui.fill(words.saved, .{ .path = file })), saved);
    }
    if (list.twin(at)) |twin| widgets.text(gui.fill(words.twin_stays, .{ .name = twin.name }));
    const can = view.launcher.canChangeMods();
    if (!can) widgets.problem(words.cannot);
    modal.gap();
    const canceled = widgets.button(strings.common.cancel, .{ .kind = .main });
    const confirmed = widgets.button(words.remove, .{ .enabled = can });
    if (canceled or modal.escaped()) return .cancel;
    return if (confirmed) .confirm else null;
}
