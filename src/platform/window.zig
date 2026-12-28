//! The launcher's window: SDL3 for the window, its events and the drawing, and Dear ImGui's own
//! backends to feed ImGui the events and draw what it makes.

const std = @import("std");
const builtin = @import("builtin");
const c = @import("c");

pub const Error = error{Sdl};

/// SDL's last error, logged under the call `what` that failed, as an error.
fn fail(what: []const u8) Error {
    logError(what);
    return error.Sdl;
}

fn logError(what: []const u8) void {
    std.log.scoped(.sdl).err("{s}: {s}", .{ what, c.SDL_GetError() });
}

/// How long the window waits for an event before it draws again when nothing happens, which keeps
/// a text cursor blinking.
const idle_wait_ms = 250;

/// How many frames the window draws after the last event, which ImGui needs to settle what an event
/// changed.
const settle_frames = 3;

/// The smallest window, in the design's pixels.
const min_width = 640;
const min_height = 480;

pub const Options = struct {
    title: [:0]const u8,
    /// In the design's pixels, before the scale.
    width: f32,
    height: f32,
    /// A scale to use in place of the display's.
    scale: ?f32 = null,
    /// A window that never shows, and only draws into pictures (`save`).
    hidden: bool = false,
    /// Shows nothing at all, for the tests: they run where there is no screen.
    screenless: bool = false,
};

pub const Window = struct {
    handle: *c.SDL_Window,
    renderer: *c.SDL_Renderer,
    /// How many of ImGui's pixels a design pixel takes, such as 1.5 on a display at 150%.
    scale: f32,
    fixed_scale: bool,
    /// Whether the system asked the window to close.
    close_asked: bool = false,
    /// Whether the player came back to the window since `takeReturn`.
    returned: bool = false,
    /// Whether it was minimised by `stepAside`.
    aside: bool = false,
    /// Whether it was taken away by `goAway`.
    away: bool = false,
    /// Frames left to draw before the window waits for the next event.
    busy_frames: u8 = settle_frames,
    dropping: Dropping = .{},
    /// What `display` found, until something changes.
    shown_on: ?Display = null,
    display_sizes: [max_sizes][2]u32 = undefined,

    /// What the display the window is on can do.
    pub const Display = struct {
        /// The sizes it offers in pixels, the largest first, without repeats.
        sizes: []const [2]u32,
        /// Whether it is in HDR.
        hdr: bool,

        /// Reads them, in `sizes`.
        fn read(handle: *c.SDL_Window, sizes: *[max_sizes][2]u32) Display {
            const id = c.SDL_GetDisplayForWindow(handle);
            const hdr = c.SDL_GetBooleanProperty(c.SDL_GetDisplayProperties(id), c.SDL_PROP_DISPLAY_HDR_ENABLED_BOOLEAN, false);
            var count: c_int = 0;
            const modes = c.SDL_GetFullscreenDisplayModes(id, &count) orelse return .{ .sizes = &.{}, .hdr = hdr };
            defer c.SDL_free(@ptrCast(modes));
            var kept: usize = 0;
            for (modes[0..@intCast(count)]) |mode| kept = keepSize(sizes, kept, mode.*);
            return .{ .sizes = sizes[0..kept], .hdr = hdr };
        }

        /// Adds the size of `mode` to the first `count` of `sizes`, which are the larger ones, and
        /// returns how many there are then. SDL gives a size once for each of its rates.
        fn keepSize(sizes: *[max_sizes][2]u32, count: usize, mode: c.SDL_DisplayMode) usize {
            const density = if (mode.pixel_density > 0) mode.pixel_density else 1;
            const size: [2]u32 = .{
                @intFromFloat(@round(@as(f32, @floatFromInt(@max(0, mode.w))) * density)),
                @intFromFloat(@round(@as(f32, @floatFromInt(@max(0, mode.h))) * density)),
            };
            if (size[1] < min_height or count == max_sizes) return count;
            for (sizes[0..count]) |before| if (std.mem.eql(u32, &before, &size)) return count;
            sizes[count] = size;
            return count + 1;
        }
    };

    const max_sizes = 64;

    /// What the display can do now. Its sizes live until the display changes.
    pub fn display(window: *Window) Display {
        if (window.shown_on) |known| return known;
        const found: Display = .read(window.handle, &window.display_sizes);
        window.shown_on = found;
        return found;
    }

    /// What the player dropped on the window.
    pub const Drop = struct {
        /// Full paths of files and folders, at least one.
        paths: []const []const u8,
        /// Where, in ImGui's pixels.
        x: f32,
        y: f32,
    };

    /// A drop while the system tells of it, one file at a time.
    const Dropping = struct {
        memory: std.heap.ArenaAllocator = .init(std.heap.page_allocator),
        paths: std.ArrayList([]const u8) = .empty,
        x: f32 = 0,
        y: f32 = 0,
        whole: bool = false,

        fn add(dropping: *Dropping, event: *const c.SDL_DropEvent) void {
            switch (event.type) {
                c.SDL_EVENT_DROP_BEGIN => {
                    _ = dropping.memory.reset(.retain_capacity);
                    dropping.paths = .empty;
                    dropping.whole = false;
                },
                c.SDL_EVENT_DROP_FILE => {
                    const arena = dropping.memory.allocator();
                    const path = arena.dupe(u8, std.mem.span(event.data)) catch return;
                    dropping.paths.append(arena, path) catch return;
                    dropping.x = event.x;
                    dropping.y = event.y;
                },
                c.SDL_EVENT_DROP_COMPLETE => dropping.whole = true,
                else => {},
            }
        }

        fn take(dropping: *Dropping) ?Drop {
            if (!dropping.whole) return null;
            dropping.whole = false;
            if (dropping.paths.items.len == 0) return null;
            return .{ .paths = dropping.paths.items, .x = dropping.x, .y = dropping.y };
        }
    };

    pub fn open(options: Options) Error!Window {
        if (options.screenless) _ = c.SDL_SetHint(c.SDL_HINT_VIDEO_DRIVER, "dummy");
        if (!c.SDL_Init(c.SDL_INIT_VIDEO)) return fail("SDL_Init");
        errdefer c.SDL_Quit();
        const flags = c.SDL_WINDOW_RESIZABLE | c.SDL_WINDOW_HIDDEN | c.SDL_WINDOW_HIGH_PIXEL_DENSITY;
        const handle = c.SDL_CreateWindow(options.title, @intFromFloat(options.width), @intFromFloat(options.height), flags) orelse return fail("SDL_CreateWindow");
        errdefer c.SDL_DestroyWindow(handle);
        const scale = options.scale orelse displayScale(handle);
        if (!c.SDL_SetWindowSize(handle, @intFromFloat(@round(options.width * scale)), @intFromFloat(@round(options.height * scale)))) logError("SDL_SetWindowSize");
        setMinimumSize(handle, scale);
        _ = c.SDL_SetWindowPosition(handle, c.SDL_WINDOWPOS_CENTERED, c.SDL_WINDOWPOS_CENTERED);

        const renderer = c.SDL_CreateRenderer(handle, null) orelse return fail("SDL_CreateRenderer");
        errdefer c.SDL_DestroyRenderer(renderer);
        if (!options.hidden and !c.SDL_SetRenderVSync(renderer, 1)) logError("SDL_SetRenderVSync");

        _ = c.ImGui_CreateContext(null);
        errdefer c.ImGui_DestroyContext(null);
        const io = c.ImGui_GetIO();
        io.*.ConfigFlags |= c.ImGuiConfigFlags_NavEnableKeyboard;
        // ImGui would write a file of its own beside the program.
        io.*.IniFilename = null;
        io.*.LogFilename = null;
        if (!c.cImGui_ImplSDL3_InitForSDLRenderer(handle, renderer)) return fail("ImGui_ImplSDL3_InitForSDLRenderer");
        errdefer c.cImGui_ImplSDL3_Shutdown();
        if (!c.cImGui_ImplSDLRenderer3_Init(renderer)) return fail("ImGui_ImplSDLRenderer3_Init");
        if (!options.hidden and !c.SDL_ShowWindow(handle)) logError("SDL_ShowWindow");
        return .{ .handle = handle, .renderer = renderer, .scale = scale, .fixed_scale = options.scale != null };
    }

    /// A picture of the icon: red, green, blue and alpha for each pixel, row by row from the top.
    pub const Icon = struct { width: u32, height: u32, rgba: []const u8 };

    /// Gives the window its icon, at its sizes from the smallest: the system takes the one that fits
    /// the display. Where the system takes the icon from the program, as Windows does, it changes
    /// nothing. A failure leaves the system's own icon.
    pub fn setIcon(window: *Window, sizes: []const Icon) void {
        if (sizes.len == 0) return;
        var surfaces: [4]?*c.SDL_Surface = @splat(null);
        defer for (surfaces) |surface| if (surface) |made| c.SDL_DestroySurface(made);
        for (sizes[0..@min(sizes.len, surfaces.len)], &surfaces) |icon, *surface| {
            surface.* = c.SDL_CreateSurfaceFrom(@intCast(icon.width), @intCast(icon.height), c.SDL_PIXELFORMAT_RGBA32, @constCast(icon.rgba.ptr), @intCast(icon.width * 4));
        }
        const first = surfaces[0] orelse return logError("SDL_CreateSurfaceFrom");
        for (surfaces[1..]) |other| if (other) |larger| {
            if (!c.SDL_AddSurfaceAlternateImage(first, larger)) logError("SDL_AddSurfaceAlternateImage");
        };
        if (!c.SDL_SetWindowIcon(window.handle, first)) logError("SDL_SetWindowIcon");
    }

    pub fn close(window: *Window) void {
        window.dropping.memory.deinit();
        c.cImGui_ImplSDLRenderer3_Shutdown();
        c.cImGui_ImplSDL3_Shutdown();
        c.ImGui_DestroyContext(null);
        c.SDL_DestroyRenderer(window.renderer);
        c.SDL_DestroyWindow(window.handle);
        c.SDL_Quit();
        window.* = undefined;
    }

    /// Reads the system's events, waiting for one when nothing has happened for a few frames. False
    /// while the window is minimised or away, when there is nothing to draw.
    pub fn readEvents(window: *Window) bool {
        var event: c.SDL_Event = undefined;
        if (window.busy_frames == 0 or window.isMinimized() or window.away) {
            if (c.SDL_WaitEventTimeout(&event, idle_wait_ms)) window.handleEvent(&event);
        }
        while (c.SDL_PollEvent(&event)) window.handleEvent(&event);
        window.busy_frames -|= 1;
        return !window.isMinimized() and !window.away;
    }

    fn handleEvent(window: *Window, event: *const c.SDL_Event) void {
        _ = c.cImGui_ImplSDL3_ProcessEvent(event);
        window.busy_frames = settle_frames;
        switch (event.type) {
            c.SDL_EVENT_QUIT, c.SDL_EVENT_WINDOW_CLOSE_REQUESTED => window.close_asked = true,
            // A window can come back from the taskbar without the system saying it lost the keyboard.
            c.SDL_EVENT_WINDOW_RESTORED => window.returned = true,
            c.SDL_EVENT_WINDOW_FOCUS_GAINED => {
                window.returned = true;
                window.shown_on = null;
            },
            c.SDL_EVENT_WINDOW_DISPLAY_SCALE_CHANGED => if (!window.fixed_scale) {
                window.scale = displayScale(window.handle);
                setMinimumSize(window.handle, window.scale);
            },
            c.SDL_EVENT_WINDOW_DISPLAY_CHANGED,
            c.SDL_EVENT_WINDOW_HDR_STATE_CHANGED,
            c.SDL_EVENT_DISPLAY_ADDED,
            c.SDL_EVENT_DISPLAY_REMOVED,
            c.SDL_EVENT_DISPLAY_CURRENT_MODE_CHANGED,
            => window.shown_on = null,
            c.SDL_EVENT_DROP_BEGIN, c.SDL_EVENT_DROP_FILE, c.SDL_EVENT_DROP_COMPLETE => window.dropping.add(&event.drop),
            else => {},
        }
    }

    /// Whether the player came back to the window since the last call, from another program or the
    /// taskbar.
    pub fn takeReturn(window: *Window) bool {
        defer window.returned = false;
        return window.returned;
    }

    /// Takes the window away for good, while the program ends what it was doing.
    pub fn hide(window: *Window) void {
        if (!c.SDL_HideWindow(window.handle)) logError("SDL_HideWindow");
    }

    /// What was dropped since the last call. It lives until the window reads its events again.
    pub fn takeDrop(window: *Window) ?Drop {
        return window.dropping.take();
    }

    /// Minimises the window, until `comeBack`.
    pub fn stepAside(window: *Window) void {
        window.aside = c.SDL_MinimizeWindow(window.handle);
        if (!window.aside) logError("SDL_MinimizeWindow");
    }

    /// Takes the window away, also from the system's list of windows, until `comeBack`. It stays when
    /// the system can't, so that the player isn't left without it.
    pub fn goAway(window: *Window) void {
        window.away = c.SDL_HideWindow(window.handle);
        if (!window.away) logError("SDL_HideWindow");
    }

    /// Shows the window again after `stepAside` or `goAway`. Otherwise it stays as the player left it.
    pub fn comeBack(window: *Window) void {
        if (window.aside or window.away or window.isMinimized()) window.show();
    }

    /// Brings the window to the front, minimised, away or not. Some systems only make it ask for attention.
    pub fn show(window: *Window) void {
        window.aside = false;
        if (window.away and !c.SDL_ShowWindow(window.handle)) logError("SDL_ShowWindow");
        window.away = false;
        if (window.isMinimized() and !c.SDL_RestoreWindow(window.handle)) logError("SDL_RestoreWindow");
        if (!c.SDL_RaiseWindow(window.handle)) logError("SDL_RaiseWindow");
        window.busy_frames = settle_frames;
    }

    /// Makes the window ask for attention, without taking the front, until the player looks at it.
    pub fn callAttention(window: *Window) void {
        window.busy_frames = settle_frames;
        // Not every system can.
        if (!c.SDL_FlashWindow(window.handle, c.SDL_FLASH_UNTIL_FOCUSED)) logError("SDL_FlashWindow");
    }

    fn isMinimized(window: *const Window) bool {
        return c.SDL_GetWindowFlags(window.handle) & c.SDL_WINDOW_MINIMIZED != 0;
    }

    /// A picture of `width` by `height` for ImGui to draw, from its pixels: red, green, blue and alpha.
    /// Null when the system can't, which is logged.
    pub fn makeTexture(window: *Window, width: u32, height: u32, rgba: []const u8) ?*c.SDL_Texture {
        std.debug.assert(rgba.len == @as(usize, width) * height * 4);
        const texture = c.SDL_CreateTexture(window.renderer, c.SDL_PIXELFORMAT_RGBA32, c.SDL_TEXTUREACCESS_STATIC, @intCast(width), @intCast(height)) orelse {
            logError("SDL_CreateTexture");
            return null;
        };
        if (!c.SDL_UpdateTexture(texture, null, rgba.ptr, @intCast(width * 4))) logError("SDL_UpdateTexture");
        _ = c.SDL_SetTextureBlendMode(texture, c.SDL_BLENDMODE_BLEND);
        return texture;
    }

    pub fn dropTexture(_: *Window, texture: *c.SDL_Texture) void {
        c.SDL_DestroyTexture(texture);
    }

    pub fn beginFrame(_: *Window) void {
        c.cImGui_ImplSDLRenderer3_NewFrame();
        c.cImGui_ImplSDL3_NewFrame();
        c.ImGui_NewFrame();
    }

    /// Draws ImGui's frame on `background` and shows it.
    pub fn endFrame(window: *Window, background: c.ImVec4) void {
        window.draw(background);
        if (!c.SDL_RenderPresent(window.renderer)) logError("SDL_RenderPresent");
    }

    /// Draws ImGui's frame and saves it at `path`, as a BMP file when its name ends in `.bmp`, and as
    /// a PNG file otherwise.
    pub fn save(window: *Window, background: c.ImVec4, path: [:0]const u8) Error!void {
        window.draw(background);
        const picture = c.SDL_RenderReadPixels(window.renderer, null) orelse return fail("SDL_RenderReadPixels");
        defer c.SDL_DestroySurface(picture);
        if (std.ascii.endsWithIgnoreCase(path, ".bmp")) {
            if (!c.SDL_SaveBMP(picture, path)) return fail("SDL_SaveBMP");
        } else if (!c.SDL_SavePNG(picture, path)) return fail("SDL_SavePNG");
    }

    fn draw(window: *Window, background: c.ImVec4) void {
        c.ImGui_Render();
        const data = c.ImGui_GetDrawData();
        _ = c.SDL_SetRenderScale(window.renderer, data.*.FramebufferScale.x, data.*.FramebufferScale.y);
        _ = c.SDL_SetRenderDrawColorFloat(window.renderer, background.x, background.y, background.z, background.w);
        _ = c.SDL_RenderClear(window.renderer);
        c.cImGui_ImplSDLRenderer3_RenderDrawData(data, window.renderer);
    }
};

/// Makes a window that waits for events draw a frame: from any thread, such as a job's that has
/// something to show.
pub fn wake() void {
    var event: c.SDL_Event = .{ .type = c.SDL_EVENT_USER };
    if (!c.SDL_PushEvent(&event)) logError("SDL_PushEvent");
}

/// Shows `text` in a box of the system's, with no window of the launcher's, and returns once the
/// player closes it.
pub fn warn(title: [:0]const u8, text: [:0]const u8) void {
    if (!c.SDL_ShowSimpleMessageBox(c.SDL_MESSAGEBOX_WARNING, title, text, null)) logError("SDL_ShowSimpleMessageBox");
}

/// Lets another program bring its window to the front, such as the launcher that already runs.
/// Windows allows that only to the program the player just used, which can pass it on.
pub fn letOthersInFront() void {
    if (builtin.os.tag != .windows) return;
    const user32 = struct {
        const any_process: u32 = std.math.maxInt(u32);
        extern "user32" fn AllowSetForegroundWindow(process: u32) callconv(.winapi) c_int;
    };
    // The window still shows without it, behind the others.
    _ = user32.AllowSetForegroundWindow(user32.any_process);
}

/// How many of the window's units a design pixel takes. SDL's display scale counts the display's
/// pixels, and on macOS a unit already holds several.
fn displayScale(handle: *c.SDL_Window) f32 {
    const scale = c.SDL_GetWindowDisplayScale(handle);
    const density = c.SDL_GetWindowPixelDensity(handle);
    return if (scale > 0 and density > 0) scale / density else 1;
}

fn setMinimumSize(handle: *c.SDL_Window, scale: f32) void {
    if (!c.SDL_SetWindowMinimumSize(handle, @intFromFloat(min_width * scale), @intFromFloat(min_height * scale))) logError("SDL_SetWindowMinimumSize");
}

test "the files of a drop are taken together, once" {
    var dropping: Window.Dropping = .{};
    defer dropping.memory.deinit();
    for ([_][2][:0]const u8{ .{ "/discs/one", "/discs/two" }, .{ "/discs/three", "/discs/four" } }) |files| {
        dropping.add(&.{ .type = c.SDL_EVENT_DROP_BEGIN });
        for (files) |file| {
            dropping.add(&.{ .type = c.SDL_EVENT_DROP_FILE, .x = 20, .y = 30, .data = file });
            try std.testing.expectEqual(null, dropping.take());
        }
        dropping.add(&.{ .type = c.SDL_EVENT_DROP_COMPLETE });
        const drop = dropping.take().?;
        try std.testing.expectEqual(files.len, drop.paths.len);
        for (files, drop.paths) |file, path| try std.testing.expectEqualStrings(file, path);
        try std.testing.expectEqual(30, drop.y);
        try std.testing.expectEqual(null, dropping.take());
    }
}

test "a display's sizes are kept once each, in pixels, without the smallest" {
    var sizes: [Window.max_sizes][2]u32 = undefined;
    var count: usize = 0;
    for ([_]c.SDL_DisplayMode{
        .{ .w = 1920, .h = 1080, .pixel_density = 2, .refresh_rate = 60 },
        .{ .w = 1920, .h = 1080, .pixel_density = 1, .refresh_rate = 120 },
        .{ .w = 1920, .h = 1080, .refresh_rate = 60 },
        .{ .w = 640, .h = 480, .pixel_density = 1 },
        .{ .w = 640, .h = 400, .pixel_density = 1 },
    }) |mode| count = Window.Display.keepSize(&sizes, count, mode);
    try std.testing.expectEqualDeep(@as([]const [2]u32, &.{ .{ 3840, 2160 }, .{ 1920, 1080 }, .{ 640, 480 } }), sizes[0..count]);
}
