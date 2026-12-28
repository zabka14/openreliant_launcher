//! The controls the screens are made of. Each takes its words from the screen.

const std = @import("std");
const c = @import("c");

const fonts = @import("fonts.zig");
const gui = @import("gui.zig");
const predator = @import("predator.zig");
const shapes = @import("shapes.zig");
const theme = @import("theme.zig");

/// How a control the widgets draw themselves looks, from what ImGui says of the item drawn last.
const State = struct {
    look: enum { off, rest, hovered, held },
    /// Whether the keyboard's mark is on it.
    focused: bool,

    /// `enabled` is false for a control that the screen turned off. One in a part that is off counts
    /// as off too.
    fn ofItem(enabled: bool) State {
        if (!enabled or c.ImGui_GetItemFlags() & c.ImGuiItemFlags_Disabled != 0) return .{ .look = .off, .focused = false };
        const focused = c.ImGui_IsItemFocused() and c.ImGui_GetIO().*.NavVisible;
        if (c.ImGui_IsItemActive()) return .{ .look = .held, .focused = focused };
        if (c.ImGui_IsItemHovered(0)) return .{ .look = .hovered, .focused = focused };
        return .{ .look = .rest, .focused = focused };
    }
};

/// The screen's title, with OpenReliant's Predator at the right end of its slot when there is room.
pub fn title(words: []const u8) void {
    const start = c.ImGui_GetCursorScreenPos();
    const room = c.ImGui_GetContentRegionAvail();
    {
        fonts.push(.title, fonts.size.title);
        defer fonts.pop();
        label(theme.text_strong, gui.upper(words));
    }
    if (predator.fits(room.x, c.ImGui_GetItemRectSize().x)) predator.draw(c.ImGui_GetWindowDrawList(), start.x + room.x, start.y, room.y);
}

/// Text that wraps at the slot's width.
pub fn text(words: []const u8) void {
    c.ImGui_PushTextWrapPos(0);
    defer c.ImGui_PopTextWrapPos();
    label(theme.text_muted, words);
}

/// The name of a group of controls, or what the text under it is about.
pub fn heading(words: []const u8) void {
    fonts.push(.title, fonts.size.body);
    defer fonts.pop();
    c.ImGui_PushTextWrapPos(0);
    defer c.ImGui_PopTextWrapPos();
    label(theme.accent, gui.upper(words));
}

/// What went wrong, in a colour that stands out.
pub fn problem(words: []const u8) void {
    c.ImGui_PushTextWrapPos(0);
    defer c.ImGui_PopTextWrapPos();
    label(theme.problem, words);
}

/// A discreet line, such as a version.
pub fn note(words: []const u8) void {
    fonts.push(.regular, fonts.size.small);
    defer fonts.pop();
    label(theme.text_off, words);
}

/// A box the player ticks, with its label after it. Returns the new state once they change it.
pub fn checkbox(words: []const u8, on: bool) ?bool {
    var state = on;
    return if (c.ImGui_Checkbox(gui.z(words), &state)) state else null;
}

/// A discreet line with room for links after it, at the same height.
pub fn noteBeforeLinks(words: []const u8) void {
    c.ImGui_PushStyleVarImVec2(c.ImGuiStyleVar_FramePadding, .{ .x = 0, .y = gui.px(2) });
    defer c.ImGui_PopStyleVar();
    c.ImGui_AlignTextToFramePadding();
    note(words);
}

/// The same for something the player has to do something about, with the links.
pub fn remarkBeforeLinks(words: []const u8) void {
    c.ImGui_PushStyleVarImVec2(c.ImGuiStyleVar_FramePadding, .{ .x = 0, .y = gui.px(2) });
    defer c.ImGui_PopStyleVar();
    c.ImGui_AlignTextToFramePadding();
    remark(words, true);
}

/// A discreet line that wraps at the slot's width.
pub fn wrappedNote(words: []const u8) void {
    c.ImGui_PushTextWrapPos(0);
    defer c.ImGui_PopTextWrapPos();
    note(words);
}

/// What a program wrote, over the rest of the slot: it scrolls, and the player can select in it and
/// copy, but not change it.
pub fn output(words: [:0]const u8) void {
    fonts.push(.fixed, fonts.size.small);
    defer fonts.pop();
    const fill = -std.math.floatMin(f32);
    // ImGui writes nothing in the text of a field that is read only.
    _ = c.ImGui_InputTextMultilineEx("##output", @constCast(words.ptr), words.len + 1, .{ .x = fill, .y = fill }, c.ImGuiInputTextFlags_ReadOnly | c.ImGuiInputTextFlags_WordWrap, null, null);
}

/// A small line that tells the player something about a control, `wrong` or not.
pub fn remark(words: []const u8, wrong: bool) void {
    fonts.push(.regular, fonts.size.small);
    defer fonts.pop();
    label(if (wrong) theme.problem else theme.text_muted, words);
}

/// Marks what starts at `start`, `height` tall, as different from what it would be by itself.
pub fn mark(start: c.ImVec2, height: f32) void {
    const window = c.ImGui_GetWindowPos();
    const from: c.ImVec2 = .{ .x = window.x + start.x - c.ImGui_GetScrollX(), .y = window.y + start.y - c.ImGui_GetScrollY() };
    c.ImDrawList_AddRectFilled(c.ImGui_GetWindowDrawList(), from, .{ .x = from.x + gui.px(3), .y = from.y + height }, theme.accent);
}

/// Text in a colour of its own.
pub fn label(color: theme.Color, words: []const u8) void {
    c.ImGui_PushStyleColor(c.ImGuiCol_Text, color);
    defer c.ImGui_PopStyleColor();
    c.ImGui_TextUnformattedEx(words.ptr, words.ptr + words.len);
}

/// How far a long operation is: a bar across the slot, filled to `fraction` (from 0 to 1), over a
/// discreet line.
pub fn progress(fraction: f32, words: []const u8) void {
    c.ImGui_ProgressBar(fraction, .{ .x = -std.math.floatMin(f32), .y = gui.px(8) }, "");
    noteBeforeLinks(words);
}

/// A step of a long operation: what it does, and a word on where it is, in `color`.
pub fn step(words: []const u8, state: []const u8, color: theme.Color) void {
    label(color, words);
    c.ImGui_SameLineEx(gui.px(320), 0);
    label(color, state);
}

/// Lines of a log, which stays at its end for as long as the player doesn't scroll back.
pub fn lines(all: []const []const u8) void {
    const at_end = c.ImGui_GetScrollY() >= c.ImGui_GetScrollMaxY();
    c.ImGui_PushStyleVarImVec2(c.ImGuiStyleVar_ItemSpacing, .{ .x = 0, .y = gui.px(2) });
    defer c.ImGui_PopStyleVar();
    c.ImGui_PushTextWrapPos(0);
    defer c.ImGui_PopTextWrapPos();
    fonts.push(.regular, fonts.size.small);
    defer fonts.pop();
    for (all) |line| label(theme.text_muted, line);
    if (at_end) c.ImGui_SetScrollHereY(1);
}

pub const Choice = struct {
    label: []const u8,
    /// What is chosen, or null.
    value: ?[]const u8,
    /// Shown while nothing is chosen.
    none: []const u8,
    /// A discreet line under the value.
    detail: ?[]const u8 = null,
    /// Whether the value is something wrong, to tell in the colour of problems.
    wrong: bool = false,
    /// The button's words.
    button: []const u8,
    /// The words of the buttons after it, for `choices`.
    more: []const []const u8 = &.{},
    enabled: bool = true,
};

/// Something the player chooses elsewhere, such as in a dialog: its name, what is chosen, and at the
/// end of the line a button to choose. Returns whether the player pressed the button.
pub fn choice(options: Choice) bool {
    return choices(options) != null;
}

/// The same with several buttons. Returns which one the player pressed: 0 is the first.
pub fn choices(options: Choice) ?usize {
    c.ImGui_PushID(gui.z(options.label));
    defer c.ImGui_PopID();
    const start = c.ImGui_GetCursorPos();
    const button_width: f32 = if (options.more.len == 0) 112 else 88;
    const count: f32 = @floatFromInt(options.more.len);
    const buttons_width = (count + 1) * gui.px(button_width) + count * c.ImGui_GetStyle().*.ItemSpacing.x;
    const button_x = start.x + c.ImGui_GetContentRegionAvail().x - buttons_width;

    c.ImGui_BeginGroup();
    c.ImGui_PushTextWrapPos(button_x - gui.px(24));
    note(options.label);
    label(if (options.value == null) theme.text_off else if (options.wrong) theme.problem else theme.text, options.value orelse options.none);
    if (options.detail) |detail| note(detail);
    c.ImGui_PopTextWrapPos();
    c.ImGui_EndGroup();
    const height = c.ImGui_GetItemRectSize().y;

    c.ImGui_SetCursorPos(.{ .x = button_x, .y = start.y });
    // The words change once something is chosen, and the keyboard stays on the button.
    var pressed: ?usize = if (button(gui.print("{s}###0", .{options.button}), .{ .enabled = options.enabled, .width = button_width })) 0 else null;
    for (options.more, 1..) |words, index| {
        if (button(words, .{ .enabled = options.enabled, .width = button_width })) pressed = index;
    }
    // Ends the button's line, whose height would move the text that comes next.
    c.ImGui_NewLine();
    c.ImGui_SetCursorPos(.{ .x = start.x, .y = start.y + @max(height, gui.px(button_height)) });
    // The gap is an item, since ImGui wants one where the slot ends.
    c.ImGui_Dummy(.{ .x = 0, .y = @max(0, gui.px(20) - c.ImGui_GetStyle().*.ItemSpacing.y) });
    return pressed;
}

pub const Row = struct {
    /// What tells the row from the others.
    id: []const u8,
    label: []const u8,
    /// A word that stands out after the label, such as what makes the row special.
    mark: ?[]const u8 = null,
    /// A discreet line under the label.
    detail: ?[]const u8 = null,
    /// What is wrong with it, under the rest.
    problem: ?[]const u8 = null,
    buttons: []const Button,

    pub const Button = struct { words: []const u8, enabled: bool = true };
};

/// A line of a list, with its buttons at the end. Returns which one the player pressed.
pub fn row(options: Row) ?usize {
    c.ImGui_PushID(gui.z(options.id));
    defer c.ImGui_PopID();
    const style = c.ImGui_GetStyle();
    var width: f32 = 0;
    for (options.buttons, 0..) |given, index| {
        if (index > 0) width += style.*.ItemSpacing.x;
        width += buttonWidth(given.words);
    }
    const start = c.ImGui_GetCursorPos();
    const buttons_x = start.x + c.ImGui_GetContentRegionAvail().x - width;

    c.ImGui_BeginGroup();
    c.ImGui_PushTextWrapPos(buttons_x - gui.px(24));
    label(theme.text, options.label);
    if (options.mark) |words| {
        c.ImGui_SameLine();
        label(theme.accent, words);
    }
    if (options.detail) |detail| note(detail);
    if (options.problem) |words| remark(words, true);
    c.ImGui_PopTextWrapPos();
    c.ImGui_EndGroup();
    const height = c.ImGui_GetItemRectSize().y;

    c.ImGui_SetCursorPos(.{ .x = buttons_x, .y = start.y });
    var pressed: ?usize = null;
    for (options.buttons, 0..) |given, index| {
        if (button(given.words, .{ .enabled = given.enabled })) pressed = index;
    }
    // Ends the buttons' line, whose height would move the text that comes next.
    c.ImGui_NewLine();
    c.ImGui_SetCursorPos(.{ .x = start.x, .y = start.y + @max(height, gui.px(button_height)) + gui.px(12) });
    // ImGui takes a place moved to as part of the list only once there is something in it.
    c.ImGui_Dummy(.{ .x = 0, .y = 0 });
    return pressed;
}

/// The part of the slot that the controls drawn since `begin` take, over its whole width.
pub const Area = struct {
    start: c.ImVec2,
    width: f32,

    pub fn begin() Area {
        return .{ .start = c.ImGui_GetCursorScreenPos(), .width = c.ImGui_GetContentRegionAvail().x };
    }

    /// Whether the point is in it. A part scrolled out of the slot doesn't count.
    pub fn holds(area: Area, x: f32, y: f32) bool {
        const end: c.ImVec2 = .{ .x = area.start.x + area.width, .y = c.ImGui_GetCursorScreenPos().y };
        if (!c.ImGui_IsRectVisible(area.start, end)) return false;
        const slot = c.ImGui_GetWindowPos();
        const slot_height = c.ImGui_GetWindowSize().y;
        return x >= area.start.x and x < end.x and y >= @max(area.start.y, slot.y) and y < @min(end.y, slot.y + slot_height);
    }
};

/// Puts the next control on the line of the last one.
pub fn beside() void {
    c.ImGui_SameLine();
}

/// Ends a line of buttons in the middle of a slot, for what comes under it.
pub fn endLine() void {
    c.ImGui_NewLine();
    c.ImGui_Dummy(.{ .x = 0, .y = gui.px(12) });
}

/// Room between two groups of controls or texts.
pub fn gap() void {
    c.ImGui_Dummy(.{ .x = 0, .y = gui.px(12) });
}

pub const LinkOptions = struct {
    enabled: bool = true,
    /// The widest it can be, in ImGui's pixels.
    width: f32,
};

/// A small button without a frame, for what goes with a control. Whether the player pressed it.
pub fn link(words: []const u8, options: LinkOptions) bool {
    fonts.push(.regular, fonts.size.small);
    defer fonts.pop();
    c.ImGui_BeginDisabled(!options.enabled);
    defer c.ImGui_EndDisabled();
    c.ImGui_PushStyleVarImVec2(c.ImGuiStyleVar_FramePadding, .{ .x = gui.px(4), .y = gui.px(2) });
    c.ImGui_PushStyleVar(c.ImGuiStyleVar_FrameBorderSize, 0);
    defer c.ImGui_PopStyleVarEx(2);
    c.ImGui_PushStyleColor(c.ImGuiCol_Button, theme.fade(theme.ground, 0));
    c.ImGui_PushStyleColor(c.ImGuiCol_Text, if (options.enabled) theme.accent_hover else theme.text_off);
    defer c.ImGui_PopStyleColorEx(2);
    const shown = gui.z(words);
    const width = c.ImGui_CalcTextSize(shown).x + 2 * gui.px(4);
    return c.ImGui_ButtonEx(shown, .{ .x = @min(width, options.width), .y = 0 });
}

/// A link on the line of what was drawn before it.
pub fn linkAfter(words: []const u8, enabled: bool) bool {
    c.ImGui_SameLine();
    return link(words, .{ .enabled = enabled, .width = c.ImGui_GetContentRegionAvail().x });
}

/// An answer to a question, as a button across the slot, with a discreet line on what it is. Whether the
/// player pressed it.
pub fn answer(words: []const u8, what: []const u8, enabled: bool) bool {
    c.ImGui_PushID(gui.z(words));
    defer c.ImGui_PopID();
    c.ImGui_BeginDisabled(!enabled);
    defer c.ImGui_EndDisabled();
    const pad: c.ImVec2 = .{ .x = gui.px(16), .y = gui.px(9) };
    const start = c.ImGui_GetCursorScreenPos();
    const body = gui.px(fonts.size.body);
    const small = gui.px(fonts.size.small);
    const line = 1.3;
    const pressed = c.ImGui_InvisibleButton("##answer", .{ .x = c.ImGui_GetContentRegionAvail().x, .y = @round((body + small) * line + 2 * pad.y) }, c.ImGuiButtonFlags_EnableNav);
    const state: State = .ofItem(enabled);
    const min = c.ImGui_GetItemRectMin();
    const max = c.ImGui_GetItemRectMax();
    // A panel of the website, whose brackets light up under the pointer and the keyboard.
    const list = c.ImGui_GetWindowDrawList();
    shapes.cut(list, min, max, switch (state.look) {
        .off => theme.button_off,
        .rest => theme.panel,
        .hovered => theme.button,
        .held => theme.button_hover,
    }, theme.border);
    if (state.look == .hovered or state.look == .held or state.focused) shapes.brackets(list, min, max, theme.accent);
    for ([_]struct { []const u8, fonts.Weight, f32, f32, theme.Color }{
        .{ gui.upper(words), .title, fonts.size.body, 0, if (enabled) theme.text_strong else theme.text_off },
        .{ what, .regular, fonts.size.small, body * line, if (enabled) theme.text_muted else theme.text_off },
    }) |part| {
        const said, const weight, const size, const down, const color = part;
        fonts.push(weight, size);
        defer fonts.pop();
        c.ImDrawList_AddTextEx(list, .{ .x = start.x + pad.x, .y = @round(start.y + pad.y + down) }, color, said.ptr, said.ptr + said.len);
    }
    return pressed;
}

/// The least width of a field that takes what is left of its line.
pub const least_field = 80;

const tab_height = 36;

/// The names of the parts of a screen, side by side, with `current` marked. The one the player
/// pressed, or null.
pub fn tabs(names: []const []const u8, current: usize) ?usize {
    var pressed: ?usize = null;
    c.ImGui_PushStyleVar(c.ImGuiStyleVar_FrameBorderSize, 0);
    c.ImGui_PushStyleVarImVec2(c.ImGuiStyleVar_ItemSpacing, .{ .x = 0, .y = 0 });
    c.ImGui_PushStyleColor(c.ImGuiCol_Button, theme.fade(theme.ground, 0));
    fonts.push(.display, button_text);
    defer fonts.pop();
    for (names, 0..) |name, index| {
        if (index > 0) c.ImGui_SameLine();
        c.ImGui_PushIDInt(@intCast(index));
        defer c.ImGui_PopID();
        c.ImGui_PushStyleColor(c.ImGuiCol_Text, if (index == current) theme.accent else theme.text_muted);
        if (c.ImGui_ButtonEx(gui.z(gui.print("{s}###", .{gui.upper(name)})), .{ .x = 0, .y = gui.px(tab_height) })) pressed = index;
        c.ImGui_PopStyleColor();
        const from = c.ImGui_GetItemRectMin();
        const to = c.ImGui_GetItemRectMax();
        if (index == current) c.ImDrawList_AddRectFilled(c.ImGui_GetWindowDrawList(), .{ .x = from.x, .y = to.y - gui.px(2) }, to, theme.accent);
    }
    c.ImGui_PopStyleColor();
    c.ImGui_PopStyleVarEx(2);
    return pressed;
}

pub const button_height = 44;
/// From a line of buttons to the one under it.
pub const button_line = button_height + 8;

pub const ButtonKind = enum {
    /// The one action the screen is for.
    main,
    other,
};

pub const ButtonOptions = struct {
    kind: ButtonKind = .other,
    enabled: bool = true,
    /// In the design's pixels. By default a button fits its words, and the main one is never small.
    width: ?f32 = null,
    /// Whether Enter presses it as soon as the screen is there, before the player goes from control to
    /// control. For what is safe to do by accident.
    enter: bool = false,
    /// Tells apart the buttons of a slot that have the same words.
    id: usize = 0,
};

/// A button for a line of its own in a list or beside one: small, and placed by the caller.
pub fn smallButton(words: []const u8) bool {
    const size: c.ImVec2 = .{ .x = buttonWidth(words), .y = c.ImGui_GetFrameHeight() };
    return framed(words, size, false, true);
}

/// The words of buttons: in capitals, in the website's face for them.
const button_text = fonts.size.body;

/// How wide a button is that fits `words`, in ImGui's pixels.
pub fn buttonWidth(words: []const u8) f32 {
    fonts.push(.display, button_text);
    defer fonts.pop();
    const shown = gui.upper(words);
    return c.ImGui_CalcTextSizeEx(gui.z(shown), null, false, -1).x + 2 * c.ImGui_GetStyle().*.FramePadding.x;
}

/// A button of the website, `size` large: orange when it is the `main` one, dark with an edge
/// otherwise, with its corners cut and its words in capitals. Whether the player pressed it.
fn framed(words: []const u8, size: c.ImVec2, main: bool, enabled: bool) bool {
    const pressed = c.ImGui_InvisibleButton(gui.z(words), size, c.ImGuiButtonFlags_EnableNav);
    const state: State = .ofItem(enabled);
    const min = c.ImGui_GetItemRectMin();
    const max = c.ImGui_GetItemRectMax();
    const list = c.ImGui_GetWindowDrawList();
    const on = state.look != .off;
    const fill = switch (state.look) {
        .off => theme.button_off,
        .rest => if (main) theme.accent else theme.button,
        .hovered => if (main) theme.accent_hover else theme.button_hover,
        .held => if (main) theme.accent_pressed else theme.button_pressed,
    };
    shapes.cut(list, min, max, fill, if (main and on) null else theme.border);
    if (state.focused) shapes.brackets(list, .{ .x = min.x - gui.px(3), .y = min.y - gui.px(3) }, .{ .x = max.x + gui.px(3), .y = max.y + gui.px(3) }, if (main) theme.text_strong else theme.accent);
    fonts.push(.display, button_text);
    defer fonts.pop();
    const shown = gui.upper(words);
    const text_size = c.ImGui_CalcTextSizeEx(gui.z(shown), null, false, -1);
    const at: c.ImVec2 = .{ .x = @round(min.x + (size.x - text_size.x) / 2), .y = @round(min.y + (size.y - text_size.y) / 2) };
    const color = if (!on) theme.text_off else if (main) theme.on_accent else theme.text;
    c.ImDrawList_AddTextEx(list, at, color, shown.ptr, shown.ptr + shown.len);
    return pressed;
}

/// A button, and whether the player pressed it. Buttons drawn one after the other stand side by
/// side in the slot, and go on under the line when it is full.
pub fn button(words: []const u8, options: ButtonOptions) bool {
    c.ImGui_PushIDInt(@intCast(options.id));
    defer c.ImGui_PopID();
    c.ImGui_BeginDisabled(!options.enabled);
    defer c.ImGui_EndDisabled();
    const fitted = buttonWidth(words);
    const width = if (options.width) |given| gui.px(given) else switch (options.kind) {
        .main => @max(gui.px(160), fitted),
        .other => fitted,
    };
    // A pixel more is what rounding makes of a button placed at the end of its line.
    const is_first = c.ImGui_GetCursorPosX() <= c.ImGui_GetCursorStartPos().x;
    if (!is_first and width > c.ImGui_GetContentRegionAvail().x + 1) c.ImGui_NewLine();
    const main = options.kind == .main and options.enabled;
    const pressed = framed(words, .{ .x = width, .y = gui.px(button_height) }, main, options.enabled);
    if (main) c.ImGui_SetItemDefaultFocus();
    c.ImGui_SameLine();
    if (pressed or !options.enter or !options.enabled) return pressed;
    // Once the keyboard's mark is shown, ImGui presses the control that has it.
    return !c.ImGui_GetIO().*.NavVisible and c.ImGui_IsKeyPressedEx(c.ImGuiKey_Enter, false);
}
