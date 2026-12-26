//! A row of the list of the mods: a check box, the mod's name over a discreet line, and two arrows.
//! The row can be dragged onto another one.

const std = @import("std");
const c = @import("c");

const fonts = @import("fonts.zig");
const gui = @import("gui.zig");
const theme = @import("theme.zig");
const widgets = @import("widgets.zig");

pub const Row = struct {
    /// What the row is known by, and given to `Event.drop`.
    id: []const u8,
    name: []const u8,
    detail: []const u8,
    /// Whether the detail is something the player should do something about.
    alert: bool = false,
    on: bool,
    selected: bool,
    /// Whether the mod can be turned on and off, and moved.
    can_change: bool = true,
    can_rise: bool = false,
    can_sink: bool = false,
};

/// What the player did with the row.
pub const Event = union(enum) {
    pick,
    toggle,
    rise,
    sink,
    /// The row of this id was dropped on it.
    drop: []const u8,
};

const pad = 10;
const box = 24;
const arrow_gap = 4;
/// Beside the words: from the box, and to the arrows.
const text_gap = 12;
const end_gap = 8;
const mark_width = 3;
const dragged = "##mod";
/// How near an end of the list a dragged row makes it scroll, and by how much each frame.
const edge = 28;
const scroll_step = 6;

pub fn draw(row: Row) ?Event {
    var event: ?Event = null;
    c.ImGui_PushID(gui.z(row.id));
    defer c.ImGui_PopID();
    const line = c.ImGui_GetTextLineHeight();
    fonts.push(.regular, fonts.size.small);
    const small_line = c.ImGui_GetTextLineHeight();
    fonts.pop();
    const start = c.ImGui_GetCursorPos();
    const width = c.ImGui_GetContentRegionAvail().x;
    const height = line + small_line + 2 * gui.px(pad);

    c.ImGui_PushStyleVarImVec2(c.ImGuiStyleVar_ItemSpacing, .{ .x = gui.px(arrow_gap), .y = 0 });
    defer c.ImGui_PopStyleVar();
    // The controls come first, so that they take the mouse before the row that is under them.
    const drawing = c.ImGui_GetWindowDrawList();
    c.ImDrawList_ChannelsSplit(drawing, 2);
    c.ImDrawList_ChannelsSetCurrent(drawing, 1);
    const box_size = gui.px(box);
    const box_y = start.y + (height - box_size) / 2;
    c.ImGui_SetCursorPos(.{ .x = start.x + gui.px(pad), .y = box_y });
    c.ImGui_PushStyleVarImVec2(c.ImGuiStyleVar_FramePadding, .{ .x = 0, .y = (box_size - c.ImGui_GetFontSize()) / 2 });
    var on = row.on;
    c.ImGui_BeginDisabled(!row.can_change);
    if (c.ImGui_Checkbox("##on", &on)) event = .toggle;
    c.ImGui_EndDisabled();
    c.ImGui_PopStyleVar();

    const arrows_x = start.x + width - gui.px(pad) - 2 * box_size - gui.px(arrow_gap);
    if (row.can_change) {
        c.ImGui_PushStyleVarImVec2(c.ImGuiStyleVar_FramePadding, .{ .x = (box_size - c.ImGui_GetFontSize()) / 2, .y = (box_size - c.ImGui_GetFontSize()) / 2 });
        defer c.ImGui_PopStyleVar();
        for ([_]struct { [:0]const u8, c.ImGuiDir, bool, Event }{
            .{ "##rise", c.ImGuiDir_Up, row.can_rise, .rise },
            .{ "##sink", c.ImGuiDir_Down, row.can_sink, .sink },
        }, 0..) |arrow, index| {
            const at: f32 = @floatFromInt(index);
            c.ImGui_SetCursorPos(.{ .x = arrows_x + at * (box_size + gui.px(arrow_gap)), .y = box_y });
            c.ImGui_BeginDisabled(!arrow[2]);
            if (c.ImGui_ArrowButton(arrow[0], arrow[1])) event = arrow[3];
            c.ImGui_EndDisabled();
        }
    }

    c.ImDrawList_ChannelsSetCurrent(drawing, 0);
    c.ImGui_SetCursorPos(start);
    if (c.ImGui_SelectableEx("##row", row.selected, 0, .{ .x = 0, .y = height })) event = .pick;
    const end = c.ImGui_GetCursorPos();
    const from = c.ImGui_GetItemRectMin();
    const to = c.ImGui_GetItemRectMax();
    if (row.selected) c.ImDrawList_AddRectFilled(drawing, from, .{ .x = from.x + gui.px(mark_width), .y = to.y }, theme.accent);
    if (row.can_change) {
        if (c.ImGui_BeginDragDropSource(0)) {
            _ = c.ImGui_SetDragDropPayload(dragged, row.id.ptr, row.id.len, 0);
            widgets.label(theme.text, row.name);
            c.ImGui_EndDragDropSource();
        }
        if (c.ImGui_BeginDragDropTarget()) {
            const payload = c.ImGui_AcceptDragDropPayload(dragged, 0);
            if (payload != null) event = .{ .drop = droppedId(payload) };
            c.ImGui_EndDragDropTarget();
        }
    }

    c.ImDrawList_ChannelsMerge(drawing);

    const text_x = gui.px(pad) + box_size + gui.px(text_gap);
    c.ImGui_PushClipRect(.{ .x = from.x + text_x, .y = from.y }, .{ .x = from.x + arrows_x - start.x - gui.px(end_gap), .y = to.y }, true);
    c.ImGui_SetCursorPos(.{ .x = start.x + text_x, .y = start.y + gui.px(pad) });
    widgets.label(if (row.on) (if (row.selected) theme.text_strong else theme.text) else theme.text_muted, row.name);
    c.ImGui_SetCursorPos(.{ .x = start.x + text_x, .y = start.y + gui.px(pad) + line });
    fonts.push(.regular, fonts.size.small);
    widgets.label(if (row.alert) theme.problem else theme.text_off, row.detail);
    fonts.pop();
    c.ImGui_PopClipRect();

    c.ImGui_SetCursorPos(end);
    // ImGui wants an item where the cursor was put.
    c.ImGui_Dummy(.{ .x = 0, .y = 0 });
    return event;
}

/// The id that was dropped, for this frame.
fn droppedId(payload: *const c.ImGuiPayload) []const u8 {
    const bytes: [*]const u8 = @ptrCast(payload.Data.?);
    return gui.frameArena().dupe(u8, bytes[0..@intCast(payload.DataSize)]) catch @panic("out of memory");
}

/// Scrolls the list while a row is held near its top or its bottom. Called inside the list, after its
/// rows.
pub fn scrollToDragged() void {
    if (c.ImGui_GetDragDropPayload() == null) return;
    const top = c.ImGui_GetWindowPos().y;
    const mouse = c.ImGui_GetMousePos().y;
    const move: f32 = if (mouse < top + gui.px(edge)) -scroll_step else if (mouse > top + c.ImGui_GetWindowHeight() - gui.px(edge)) scroll_step else return;
    c.ImGui_SetScrollY(c.ImGui_GetScrollY() + gui.px(move));
}

const testing = std.testing;

/// Two rows without a window.
const Bench = struct {
    event: ?Event = null,
    /// Of the row that gave the event.
    row: usize = 0,

    const width = 500;

    fn begin() Bench {
        _ = c.ImGui_CreateContext(null);
        const io = c.ImGui_GetIO();
        io.*.IniFilename = null;
        io.*.LogFilename = null;
        io.*.BackendFlags |= c.ImGuiBackendFlags_RendererHasTextures;
        io.*.DisplaySize = .{ .x = width, .y = 400 };
        fonts.load();
        theme.apply(1);
        gui.scale = 1;
        return .{};
    }

    fn end(_: *Bench) void {
        c.ImGui_DestroyContext(null);
        gui.newFrame();
    }

    fn frame(bench: *Bench, rows: []const Row) f32 {
        gui.newFrame();
        c.ImGui_NewFrame();
        c.ImGui_SetNextWindowPos(.{ .x = 0, .y = 0 }, 0);
        c.ImGui_SetNextWindowSize(.{ .x = width, .y = 400 }, 0);
        _ = c.ImGui_Begin("##bench", null, c.ImGuiWindowFlags_NoDecoration);
        bench.event = null;
        for (rows, 0..) |row, index| if (draw(row)) |event| {
            bench.event = event;
            bench.row = index;
        };
        const height = c.ImGui_GetCursorPosY() / @as(f32, @floatFromInt(rows.len));
        c.ImGui_End();
        c.ImGui_EndFrame();
        return height;
    }

    fn mouse(bench: *Bench, rows: []const Row, x: f32, y: f32, down: bool) void {
        c.ImGuiIO_AddMousePosEvent(c.ImGui_GetIO(), x, y);
        for (0..2) |_| _ = bench.frame(rows);
        c.ImGuiIO_AddMouseButtonEvent(c.ImGui_GetIO(), 0, down);
        _ = bench.frame(rows);
    }

    fn click(bench: *Bench, rows: []const Row, x: f32, y: f32) ?Event {
        bench.mouse(rows, x, y, true);
        if (bench.event) |event| return event;
        bench.mouse(rows, x, y, false);
        return bench.event;
    }
};

test draw {
    var bench: Bench = .begin();
    defer bench.end();
    const rows: []const Row = &.{
        .{ .id = "one.pak", .name = "One", .detail = "Version 1.0", .on = true, .selected = true, .can_sink = true },
        .{ .id = "two", .name = "Two", .detail = "Needs One, which is off", .alert = true, .on = false, .selected = false, .can_rise = true },
        .{ .id = "odd=", .name = "Odd", .detail = "", .on = true, .selected = false, .can_change = false },
    };
    const height = bench.frame(rows);
    const first = height / 2;
    const arrow = Bench.width - pad - box / 2;
    // The box, the name, then the arrows, each over the row.
    try testing.expectEqual(Event.toggle, bench.click(rows, pad + box / 2, first).?);
    try testing.expectEqual(Event.pick, bench.click(rows, 200, first + height).?);
    try testing.expectEqual(1, bench.row);
    try testing.expectEqual(Event.sink, bench.click(rows, arrow, first).?);
    try testing.expectEqual(Event.rise, bench.click(rows, arrow - box - 4, first + height).?);
    // One that has nowhere to go, and one that can't change.
    try testing.expectEqual(null, bench.click(rows, arrow - box - 4, first));
    try testing.expectEqual(null, bench.click(rows, pad + box / 2, first + 2 * height));

    // The first row, held and let go over the second.
    bench.mouse(rows, 200, first, true);
    bench.mouse(rows, 220, first + height, true);
    bench.mouse(rows, 220, first + height, false);
    try testing.expectEqualStrings("one.pak", bench.event.?.drop);
    try testing.expectEqual(1, bench.row);
}
