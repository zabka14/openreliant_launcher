//! A list of fields (`src/core/field.zig`), each with its name, what it does and the control its kind
//! asks for. The same form draws a game's settings and the options of an install or of a start.

const std = @import("std");
const c = @import("c");

const fields = @import("../core/field.zig");
const Field = fields.Field;
const Value = fields.Value;
const strings = @import("../core/strings.zig");
const fonts = @import("fonts.zig");
const gui = @import("gui.zig");
const theme = @import("theme.zig");
const widgets = @import("widgets.zig");

/// A field to draw, with what it is set to.
pub const Row = struct {
    field: *const Field,
    value: Value,
    enabled: bool = true,
};

/// What the player did, to the row at `row` of the list.
pub const Event = struct {
    row: usize,
    what: union(enum) {
        /// Set it to another value. Its words last until the next frame.
        changed: Value,
        /// Asked for the system's dialog to choose its path.
        pick: enum { file, folder },
    },
};

/// The longest text a field can change, in bytes. A longer one is shown and can't be changed.
const max_text = 1023;

const control_width = 340;
/// The room at the end of a slider for its number.
const number_width = 56;
/// Between a row and the next.
const row_gap = 14;

/// Keeps what the player is changing until they are done: a slider that is still dragged, or a text
/// that is still typed.
pub const Form = struct {
    editing: ?struct { field: *const Field, number: c_int = 0 } = null,
    text: [max_text:0]u8 = undefined,

    /// Draws `rows` one under the other, under the headings of their groups, and returns what the
    /// player did. A slider or a text comes as one change, once the player lets go of it.
    pub fn draw(form: *Form, rows: []const Row) ?Event {
        var event: ?Event = null;
        var group: []const u8 = "";
        for (rows, 0..) |row, index| {
            if (!std.mem.eql(u8, row.field.group, group)) {
                group = row.field.group;
                widgets.heading(group);
            }
            c.ImGui_PushID(gui.z(row.field.id));
            defer c.ImGui_PopID();
            if (row.field.kind == .path) {
                const path = row.field.kind.path;
                const words = strings.common;
                const chosen = row.value.path.len > 0;
                const pressed = widgets.choices(.{
                    .label = row.field.label,
                    .value = if (chosen) row.value.path else null,
                    .none = strings.common.none,
                    .detail = if (row.field.explanation.len > 0) row.field.explanation else null,
                    .button = if (path == .either) words.file else if (chosen) words.change else words.choose,
                    .more = if (path == .either) (if (chosen) &.{ words.folder, words.clear } else &.{words.folder}) else if (chosen) &.{words.clear} else &.{},
                    .enabled = row.enabled,
                });
                if (pressed) |button| event = .{ .row = index, .what = switch (path) {
                    .file => if (button == 0) .{ .pick = .file } else .{ .changed = .{ .path = "" } },
                    .folder => if (button == 0) .{ .pick = .folder } else .{ .changed = .{ .path = "" } },
                    .either => switch (button) {
                        0 => .{ .pick = .file },
                        1 => .{ .pick = .folder },
                        else => .{ .changed = .{ .path = "" } },
                    },
                } };
                endRow();
                continue;
            }
            const changed = form.drawRow(row) orelse continue;
            if (!changed.eql(row.value)) event = .{ .row = index, .what = .{ .changed = changed } };
        }
        return event;
    }

    fn drawRow(form: *Form, row: Row) ?Value {
        const start = c.ImGui_GetCursorPos();
        const width = c.ImGui_GetContentRegionAvail().x;
        // In a narrow window the control takes half of the row.
        const control = @min(gui.px(control_width), width / 2);
        const control_x = start.x + width - control;

        c.ImGui_BeginGroup();
        c.ImGui_PushTextWrapPos(control_x - gui.px(24));
        widgets.label(if (row.enabled) theme.text else theme.text_off, row.field.label);
        if (row.field.explanation.len > 0) widgets.note(row.field.explanation);
        c.ImGui_PopTextWrapPos();
        c.ImGui_EndGroup();
        const height = c.ImGui_GetItemRectSize().y;

        c.ImGui_SetCursorPos(.{ .x = control_x, .y = start.y });
        c.ImGui_SetNextItemWidth(control);
        c.ImGui_BeginDisabled(!row.enabled);
        c.ImGui_BeginGroup();
        const changed = form.drawControl(row);
        c.ImGui_EndGroup();
        c.ImGui_EndDisabled();
        const control_height = c.ImGui_GetItemRectSize().y;
        c.ImGui_SetCursorPos(.{ .x = start.x, .y = start.y + @max(height, control_height) + gui.px(row_gap) });
        endRow();
        return changed;
    }

    /// The room the cursor moved over counts for the slot's scrolling only once an item ends in it.
    fn endRow() void {
        c.ImGui_Dummy(.{ .x = 0, .y = 0 });
    }

    /// Draws the control of `row`, and returns what the player set it to, once they are done.
    fn drawControl(form: *Form, row: Row) ?Value {
        const editing = if (form.editing) |edit| edit.field == row.field else false;
        switch (row.field.kind) {
            .toggle => {
                var on = row.value.toggle;
                return if (c.ImGui_Checkbox("##value", &on)) .{ .toggle = on } else null;
            },
            .choice => |choice| {
                const current = row.value.choice;
                if (!c.ImGui_BeginCombo("##value", gui.z(choice.labelOf(current) orelse current), 0)) return null;
                defer c.ImGui_EndCombo();
                var chosen: ?Value = null;
                for (choice.options) |option| {
                    c.ImGui_PushID(gui.z(option.value));
                    defer c.ImGui_PopID();
                    const selected = std.mem.eql(u8, option.value, current);
                    if (c.ImGui_SelectableEx(gui.z(option.label), selected, 0, .{ .x = 0, .y = 0 })) chosen = .{ .choice = option.value };
                    if (selected) c.ImGui_SetItemDefaultFocus();
                }
                return chosen;
            },
            .range => |range| {
                var number: c_int = if (editing) form.editing.?.number else row.value.range;
                // The number stands beside the slider, where its grab doesn't cover it.
                c.ImGui_SetNextItemWidth(c.ImGui_CalcItemWidth() - gui.px(number_width));
                _ = c.ImGui_SliderIntEx("##value", &number, range.min, range.max, "", c.ImGuiSliderFlags_AlwaysClamp);
                const done = form.isDone(row.field, number);
                c.ImGui_SameLine();
                c.ImGui_AlignTextToFramePadding();
                widgets.label(if (row.enabled) theme.text else theme.text_off, gui.print("{d}", .{number}));
                return if (done) .{ .range = number } else null;
            },
            .text => {
                const given = row.value.text;
                if (given.len > max_text) {
                    widgets.text(given);
                    return null;
                }
                if (!editing) {
                    // The buffer may hold what another field is being changed to, so this one shows a copy.
                    var shown = gui.frameArena().allocSentinel(u8, max_text, 0) catch @panic("out of memory");
                    @memset(shown, 0);
                    @memcpy(shown[0..given.len], given);
                    _ = c.ImGui_InputText("##value", shown.ptr, max_text + 1, 0);
                    if (c.ImGui_IsItemActive()) @memcpy(&form.text, shown);
                    _ = form.isDone(row.field, 0);
                    return null;
                }
                _ = c.ImGui_InputText("##value", &form.text, max_text + 1, 0);
                return if (form.isDone(row.field, 0)) .{ .text = gui.print("{s}", .{std.mem.sliceTo(&form.text, 0)}) } else null;
            },
            // Drawn by `draw`, as a choice made elsewhere.
            .path => unreachable,
        }
    }

    /// Follows the control just drawn, which changes `field`: true once, when the player is done.
    fn isDone(form: *Form, field: *const Field, number: c_int) bool {
        if (c.ImGui_IsItemActive()) {
            form.editing = .{ .field = field, .number = number };
            return false;
        }
        if (form.editing) |edit| if (edit.field == field) {
            form.editing = null;
        };
        return c.ImGui_IsItemDeactivatedAfterEdit();
    }
};

const testing = std.testing;

/// ImGui without a window: it is given the mouse and the keys, and its drawing goes nowhere.
const Bench = struct {
    form: Form = .{},
    event: ?Event = null,

    const width = 800;

    fn begin() Bench {
        _ = c.ImGui_CreateContext(null);
        const io = c.ImGui_GetIO();
        io.*.ConfigFlags |= c.ImGuiConfigFlags_NavEnableKeyboard;
        io.*.IniFilename = null;
        io.*.LogFilename = null;
        io.*.BackendFlags |= c.ImGuiBackendFlags_RendererHasTextures;
        io.*.DisplaySize = .{ .x = width, .y = 600 };
        fonts.load();
        theme.apply(1);
        gui.scale = 1;
        return .{};
    }

    fn end(_: *Bench) void {
        c.ImGui_DestroyContext(null);
        gui.newFrame();
    }

    /// Draws a frame, and says whether the mouse is over a control.
    fn frame(bench: *Bench, rows: []const Row) bool {
        gui.newFrame();
        c.ImGui_NewFrame();
        c.ImGui_SetNextWindowPos(.{ .x = 0, .y = 0 }, 0);
        c.ImGui_SetNextWindowSize(.{ .x = width, .y = 600 }, 0);
        _ = c.ImGui_Begin("##bench", null, c.ImGuiWindowFlags_NoDecoration);
        bench.event = bench.form.draw(rows);
        const over = c.ImGui_IsAnyItemHovered();
        c.ImGui_End();
        c.ImGui_EndFrame();
        return over;
    }

    fn move(_: *Bench, x: f32, y: f32) void {
        c.ImGuiIO_AddMousePosEvent(c.ImGui_GetIO(), x, y);
    }

    fn press(_: *Bench, down: bool) void {
        c.ImGuiIO_AddMouseButtonEvent(c.ImGui_GetIO(), 0, down);
    }

    /// Moves the mouse down at `x` until it is over a control, and returns where.
    fn seek(bench: *Bench, rows: []const Row, x: f32) !f32 {
        var y: f32 = 0;
        while (y < 600) : (y += 8) {
            bench.move(x, y);
            _ = bench.frame(rows);
            if (bench.frame(rows)) return y + 4;
        }
        return error.TestNoControl;
    }

    /// Presses a key that changes nothing by itself.
    fn tap(bench: *Bench, rows: []const Row, key: c.ImGuiKey) !void {
        for ([_]bool{ true, false }) |down| {
            c.ImGuiIO_AddKeyEvent(c.ImGui_GetIO(), key, down);
            for (0..2) |_| {
                _ = bench.frame(rows);
                try testing.expectEqual(null, bench.event);
            }
        }
    }

    fn click(bench: *Bench, rows: []const Row) void {
        for ([_]bool{ true, false }) |down| {
            bench.press(down);
            _ = bench.frame(rows);
            if (bench.event != null) return;
        }
        _ = bench.frame(rows);
    }
};

test "a slider changes its field once, when the player lets go" {
    var bench: Bench = .begin();
    defer bench.end();
    const field: Field = .{ .id = "loud", .group = "Sound", .label = "Loudness", .kind = .{ .range = .{ .min = 0, .max = 127, .default = 80 } } };
    const rows: []const Row = &.{.{ .field = &field, .value = .{ .range = 80 } }};
    const y = try bench.seek(rows, Bench.width - 100);
    bench.press(true);
    for ([_]f32{ 600, 500, Bench.width - 2 }) |x| {
        _ = bench.frame(rows);
        try testing.expectEqual(null, bench.event);
        bench.move(x, y);
    }
    _ = bench.frame(rows);
    try testing.expectEqual(null, bench.event);
    bench.press(false);
    _ = bench.frame(rows);
    try testing.expectEqualDeep(Event{ .row = 0, .what = .{ .changed = .{ .range = 127 } } }, bench.event.?);
    _ = bench.frame(rows);
    try testing.expectEqual(null, bench.event);
}

test "a number typed in a slider changes its field, within its range" {
    var bench: Bench = .begin();
    defer bench.end();
    const field: Field = .{ .id = "loud", .group = "Sound", .label = "Loudness", .kind = .{ .range = .{ .min = 0, .max = 127, .default = 80 } } };
    const rows: []const Row = &.{.{ .field = &field, .value = .{ .range = 80 } }};
    for ([_]struct { []const u8, i32 }{ .{ "40", 40 }, .{ "999", 127 } }) |case| {
        const typed, const expected = case;
        // The window takes the focus once it was drawn.
        for (0..2) |_| _ = bench.frame(rows);
        try bench.tap(rows, c.ImGuiKey_Tab);
        for (typed) |digit| c.ImGuiIO_AddInputCharacter(c.ImGui_GetIO(), digit);
        for (0..3) |_| {
            _ = bench.frame(rows);
            try testing.expectEqual(null, bench.event);
        }
        c.ImGuiIO_AddKeyEvent(c.ImGui_GetIO(), c.ImGuiKey_Enter, true);
        for (0..4) |_| {
            _ = bench.frame(rows);
            if (bench.event != null) break;
        }
        try testing.expectEqual(expected, (bench.event orelse return error.TestExpectedEvent).what.changed.range);
        c.ImGuiIO_AddKeyEvent(c.ImGui_GetIO(), c.ImGuiKey_Enter, false);
        for (0..3) |_| {
            _ = bench.frame(rows);
            try testing.expectEqual(null, bench.event);
        }
    }
}

test "a field that is off can't be changed" {
    var bench: Bench = .begin();
    defer bench.end();
    const field: Field = .{ .id = "fast", .group = "Game", .label = "Fast", .kind = .{ .toggle = false } };
    var rows = [_]Row{.{ .field = &field, .value = .{ .toggle = false } }};
    _ = try bench.seek(&rows, Bench.width - 330);
    rows[0].enabled = false;
    bench.click(&rows);
    try testing.expectEqual(null, bench.event);
    rows[0].enabled = true;
    bench.click(&rows);
    try testing.expectEqualDeep(Event{ .row = 0, .what = .{ .changed = .{ .toggle = true } } }, bench.event.?);
}

test "a choice gives the option the player picked" {
    var bench: Bench = .begin();
    defer bench.end();
    const choice: Field = .{ .id = "detail", .group = "Display", .label = "Detail", .kind = .{ .choice = .{
        .options = &.{ .{ .value = "low", .label = "Low" }, .{ .value = "high", .label = "High" } },
        .default = "low",
    } } };
    const rows: []const Row = &.{.{ .field = &choice, .value = .{ .choice = "low" } }};
    const y = try bench.seek(rows, Bench.width - 100);
    bench.click(rows);
    try testing.expectEqual(null, bench.event);
    // The list opens under the control, with an option on each line.
    bench.move(Bench.width - 100, y + 72);
    for (0..2) |_| _ = bench.frame(rows);
    bench.click(rows);
    try testing.expectEqualStrings("high", bench.event.?.what.changed.choice);
}

test "a text changes its field once, when the player is done typing" {
    var bench: Bench = .begin();
    defer bench.end();
    const text: Field = .{ .id = "more", .group = "Other", .label = "More", .kind = .{ .text = "" } };
    const rows: []const Row = &.{.{ .field = &text, .value = .{ .text = "a" } }};
    _ = try bench.seek(rows, Bench.width - 100);
    bench.click(rows);
    c.ImGuiIO_AddInputCharacter(c.ImGui_GetIO(), 'b');
    for (0..2) |_| {
        _ = bench.frame(rows);
        try testing.expectEqual(null, bench.event);
    }
    c.ImGuiIO_AddKeyEvent(c.ImGui_GetIO(), c.ImGuiKey_Enter, true);
    for (0..3) |_| {
        _ = bench.frame(rows);
        if (bench.event != null) break;
    }
    try testing.expectEqualStrings("ab", bench.event.?.what.changed.text);
}

test "a path can be a file or a folder, and be cleared" {
    var bench: Bench = .begin();
    defer bench.end();
    const path: Field = .{ .id = "from", .group = "Other", .label = "From", .kind = .{ .path = .either } };
    var rows = [_]Row{.{ .field = &path, .value = .{ .path = "" } }};
    for ([_]f32{ 140, 50 }, [_]Event{ .{ .row = 0, .what = .{ .pick = .file } }, .{ .row = 0, .what = .{ .pick = .folder } } }) |right, expected| {
        _ = try bench.seek(&rows, Bench.width - right);
        bench.click(&rows);
        try testing.expectEqualDeep(expected, bench.event.?);
    }
    rows[0].value = .{ .path = "/texts/es" };
    _ = try bench.seek(&rows, Bench.width - 50);
    bench.click(&rows);
    try testing.expectEqualDeep(Event{ .row = 0, .what = .{ .changed = .{ .path = "" } } }, bench.event.?);
}

test "a path asks for the system's dialog" {
    var bench: Bench = .begin();
    defer bench.end();
    const path: Field = .{ .id = "from", .group = "Other", .label = "From", .kind = .{ .path = .folder } };
    const rows: []const Row = &.{.{ .field = &path, .value = .{ .path = "" } }};
    _ = try bench.seek(rows, Bench.width - 50);
    bench.click(rows);
    try testing.expectEqualDeep(Event{ .row = 0, .what = .{ .pick = .folder } }, bench.event.?);
}
