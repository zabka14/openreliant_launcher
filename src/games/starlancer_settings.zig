//! StarLancer's settings, as OpenReliant 1.1.0-rc.9 keeps them in `starlancer.ini`: the game's own
//! and OpenReliant's. One line each, with what it takes, its default, what it is under the original
//! look, and the first version of OpenReliant that knows it. The list is to be read again at each
//! release of OpenReliant, against its `src/openreliant/settings.zig` and `options.zig`. A key that
//! is missing here is still shown as text, by `others`.

const std = @import("std");

const Version = @import("../core/engines.zig").Version;
const fields = @import("../core/field.zig");
const Field = fields.Field;
const Value = fields.Value;
const game_settings = @import("../core/game_settings.zig");
const Description = game_settings.Description;
const Setting = game_settings.Setting;

pub const described: Description = .{
    .file = "starlancer.ini",
    .settings = &settings,
    .looks = .{
        .section = section,
        .key = "Original",
        .custom = "Custom",
        .custom_original = "Custom, from Original",
        .field = .{
            .id = "Original",
            .group = "Look",
            .label = "Graphics",
            .explanation = "The game as it was in 2000, or with every improvement",
            .kind = .{ .choice = .{ .default = "modern", .options = &.{ .{ .value = "original", .label = "Original" }, .{ .value = "modern", .label = "Modern" } } } },
        },
    },
    .others = .{
        .section = section,
        .page = "Advanced",
        .group = "Other keys",
        .explanation = "In OpenReliant's section, and unknown to the launcher",
        // The newest release that the game's menu told of.
        .hidden = &.{"UpdateSeen"},
    },
};

/// OpenReliant's section of the file. The other two are the game's own.
const section = "OpenReliant";

const settings = blk: {
    // For the versions.
    @setEvalBranchQuota(100_000);
    break :blk [_]Setting{
        // As OpenReliant's guide has them: the display, then the graphics, which the looks set.
        alone("Display", "Screen", "Fullscreen", "Full screen", "Fills the display", off, "0.6.0", .{}),
        alone("Display", "Screen", "Size", "Resolution", "Size of the image, scaled to the window", choice("100%", &sizes), "0.6.0", .{ .takes = .{ .rule = &frameSize }, .display_sizes = true }),
        alone("Display", "Screen", "Vsync", "Vsync", "Waits for the display, against tearing", on, "0.6.0", .{}),
        alone("Display", "Screen", "FrameRate", "Frame rate limit", "Most images a second. Without vsync, the display's rate by default", choice("", &rates), "0.6.0", .{ .takes = .{ .rule = &frameRate }, .drops_line = true }),
        alone("Display", "View", "FieldOfView", "Field of view", "Up and down. A wide window shows more at the sides", range(34, 94, 64, "\u{b0}"), "0.8.0", .{ .takes = .number, .drops_line = true }),
        graphics("Display", "View", "UiScale", "Interface size", "Flight display and pause menu", range(50, 100, 80, "%"), null, "0.8.0", .{ .role = .kept }),
        games("Display", "View", "Device", "gamma", "Brightness", "Only where the display lets a game change it", range(50, 200, 100, "%"), .{}),

        games("Rendering", "Detail", "Device", "Tdetail", "Texture detail", "Size of the textures", choice("2", &details), .{ .role = .owned }),
        games("Rendering", "Detail", "Device", "Gdetail", "Graphic detail", "Amount of debris and effects", choice("2", &details), .{ .role = .owned, .takes = .{ .digits = .counts_as_the_end } }),
        games("Rendering", "Detail", "Device", "Lmaps", "Light maps", "Lights painted on hulls", on, .{ .role = .owned }),
        graphics("Rendering", "Lighting", "PixelLighting", "Per-pixel lighting", "Lights each pixel, not each corner of a shape", on, no, "0.6.0", .{}),
        graphics("Rendering", "Lighting", "LinearLight", "Linear light", "Adds and mixes light as it is in nature", on, no, "0.6.0", .{ .needs = &.{.{ .id = "SixteenBit", .not = yes, .words = "32-bit color" }} }),
        graphics("Rendering", "Lighting", "RealLights", "Real lights", "Lights of ships and stations shine on what is near", on, no, "0.6.0", .{}),
        graphics("Rendering", "Lighting", "ShotLights", "Every shot shines", "Off: the latest two of each side", on, no, "0.6.0", .{}),
        graphics("Rendering", "Shadows", "Shadows", "Shadows", "From the sun. Low is soft, and easier on an older computer", choice("high", &.{ .{ .value = "off", .label = "Off" }, .{ .value = "low", .label = "Low" }, .{ .value = "high", .label = "High" } }), .{ .choice = "off" }, "0.6.0", .{ .takes = .words, .needs = &.{pixel_lighting} }),
        graphics("Rendering", "Shadows", "CockpitShadows", "Cockpit shadows", "Inside your own ship", on, null, "0.6.0", .{ .needs = &.{ pixel_lighting, .{ .id = "Shadows", .not = .{ .choice = "off" }, .words = "shadows" } } }),
        graphics("Rendering", "Image", "Samples", "Anti-aliasing", "Smooth edges. The graphics card may offer less", choice("4", &.{ .{ .value = "1", .label = "Off" }, .{ .value = "2", .label = "2 samples" }, .{ .value = "4", .label = "4 samples" }, .{ .value = "8", .label = "8 samples" } }), .{ .choice = "1" }, "0.6.0", .{}),
        graphics("Rendering", "Image", "Filter", "Texture filter", "How textures look up close and at an angle", choice("crisp", &.{ .{ .value = "original", .label = "Original" }, .{ .value = "trilinear", .label = "Trilinear" }, .{ .value = "crisp", .label = "Crisp" } }), .{ .choice = "original" }, "0.6.0", .{ .takes = .words }),
        graphics("Rendering", "Image", "Bloom", "Bloom", "Glow around bright things", on, no, "0.6.0", .{}),
        graphics("Rendering", "Image", "VolumetricLight", "Volumetric light", "Rays and glare of the sun, and glowing dust", on, no, "1.1.0-rc.7", .{ .needs = &.{.{ .id = "Bloom", .not = no, .words = "bloom" }} }),
        graphics("Rendering", "Image", "Dither", "Dithering", "Hides the steps between close colors", on, no, "0.6.0", .{}),
        graphics("Rendering", "Image", "SixteenBit", "16-bit color", "Fewer colors, as in the original", off, yes, "0.6.0", .{}),
        graphics("Rendering", "HDR", "Hdr", "HDR", "Highlights brighter than white", on, no, "1.1.0-rc.7", .{ .needs_hdr = true, .needs = &.{.{ .id = "LinearLight", .not = no, .words = "linear light" }} }),
        graphics("Rendering", "HDR", "HdrWhite", "White in HDR", "Brightness of white", choice("system", &whites), null, "1.1.0-rc.8", .{ .role = .kept, .takes = .{ .rule = &whiteNits }, .needs_hdr = true, .needs = &.{hdr}, .not_on = .macos }),
        graphics("Rendering", "HDR", "HdrPeak", "Peak in HDR", "Brightness of the brightest highlights", choice("system", &peaks), null, "1.1.0-rc.8", .{ .role = .kept, .takes = .{ .rule = &peakNits }, .needs_hdr = true, .needs = &.{hdr}, .not_on = .macos }),
        graphics("Rendering", "Motion and text", "SmoothMotion", "Smooth motion", "Moves things at every image, not 100 times a second", on, no, "0.6.0", .{}),
        graphics("Rendering", "Motion and text", "OutlineFonts", "Sharp text", "Off: the original's letters, enlarged", on, no, "0.6.0", .{}),
        graphics("Rendering", "Mods", "Materials", "Materials", "Relief, reflections and glow of mods' textures", on, no, "0.6.0", .{ .needs = &.{pixel_lighting} }),
        graphics("Rendering", "Mods", "ModEffects", "Mod effects", "Draws the shaders of mods", on, null, "0.7.0", .{ .role = .kept }),
        alone("Rendering", "Mods", "TextureCompression", "Texture compression", "Off: four times the memory for mods' textures", on, "0.7.0", .{}),

        volume("Mastervolume", "Master volume", "Everything you hear", 127),
        volume("Musicvolume", "Music volume", "Menus and missions", 80),
        volume("Fxvolume", "Effects volume", "Weapons, engines and explosions", 80),
        volume("Speechvolume", "Speech volume", "Voices", 127),
        alone("Sound", "Mix", "Hrtf", "3D sound", "Automatic: for headphones when the system says there are some", choice("auto", &.{ .{ .value = "auto", .label = "Automatic" }, .{ .value = "on", .label = "Headphones" }, .{ .value = "off", .label = "Speakers" } }), "0.6.0", .{ .takes = .words, .role = .carried, .original = .{ .choice = "off" }, .original_until = &mixer, .original_note = mixer_note }),
        alone("Sound", "Mix", "Reverb", "Reverb", "Echo of the cockpit and the rooms", on, "0.6.0", .{ .role = .carried, .original = no, .original_until = &mixer, .original_note = mixer_note }),
        alone("Sound", "Mix", "Compressor", "Compressor", "Evens out loud and quiet", on, "0.6.0", .{ .role = .carried, .original = no }),

        games("Game", "Missions", "Device", "View", "Starting view", "At the start of a mission", choice("0", &.{ .{ .value = "0", .label = "Cockpit" }, .{ .value = "1", .label = "Chase" }, .{ .value = "2", .label = "No cockpit" } }), .{}),
        games("Game", "Menus", "Device", "Transitions", "Transitions", "Short movies between the screens", on, .{}),

        alone("Advanced", "OpenReliant", "UpdateCheck", "Update check", "The game looks for a newer OpenReliant and newer mods", on, "0.10.0", .{}),
        alone("Advanced", "OpenReliant", "DeveloperMode", "Developer mode", "Tools to write scripts for mods", off, "0.7.0", .{}),
        alone("Advanced", "OpenReliant", "DirectoryServers", "Server lists", "Where Internet games are found, with commas between. Empty: nowhere", .{ .text = "https://directory.openreliant.space" }, "1.1.0-rc.1", .{ .takes = .words }),
    };
};

const on: Field.Kind = .{ .toggle = true };
const off: Field.Kind = .{ .toggle = false };
const yes: Value = .{ .toggle = true };
const no: Value = .{ .toggle = false };

const pixel_lighting: Setting.Need = .{ .id = "PixelLighting", .not = no, .words = "per-pixel lighting" };
const hdr: Setting.Need = .{ .id = "Hdr", .not = no, .words = "HDR" };

/// A line of either has OpenReliant play the sound itself under the original look, in place of the
/// original's mixer, which has neither.
const mixer = [_][]const u8{ "Hrtf", "Reverb" };
const mixer_note = "The original's mixer has no 3D sound and no reverb. Changing either one replaces it, and a reset brings it back.";

const sizes = [_]Field.Option{
    .{ .value = "100%", .label = "Same as the window" },
    .{ .value = "75%", .label = "75% of the window" },
    .{ .value = "50%", .label = "50% of the window" },
    .{ .value = "25%", .label = "25% of the window" },
};
const rates = [_]Field.Option{
    // Not a value the file can have.
    .{ .value = "", .label = "Automatic" },
    .{ .value = "30", .label = "30" },
    .{ .value = "60", .label = "60" },
    .{ .value = "120", .label = "120" },
    .{ .value = "144", .label = "144" },
    .{ .value = "240", .label = "240" },
    .{ .value = "0", .label = "No limit" },
};
const details = [_]Field.Option{ .{ .value = "0", .label = "Low" }, .{ .value = "1", .label = "Medium" }, .{ .value = "2", .label = "High" } };
const whites = nits(&.{ 80, 100, 120, 160, 203, 250, 300 });
const peaks = nits(&.{ 400, 600, 800, 1000, 1500, 2000 });

/// The system's brightness, then `steps`.
fn nits(comptime steps: []const u16) [steps.len + 1]Field.Option {
    var options: [steps.len + 1]Field.Option = undefined;
    options[0] = .{ .value = "system", .label = "The system's" };
    for (options[1..], steps) |*option, step| {
        const digits = std.fmt.comptimePrint("{d}", .{step});
        option.* = .{ .value = digits, .label = digits ++ " nits" };
    }
    return options;
}

fn choice(default: []const u8, options: []const Field.Option) Field.Kind {
    return .{ .choice = .{ .default = default, .options = options } };
}

fn range(min: i32, max: i32, default: i32, unit: []const u8) Field.Kind {
    return .{ .range = .{ .min = min, .max = max, .default = default, .unit = unit } };
}

/// What few settings have.
const More = struct {
    takes: ?Setting.Takes = null,
    role: ?Setting.Role = null,
    original: ?Value = null,
    original_until: []const []const u8 = &.{},
    original_note: ?[]const u8 = null,
    drops_line: bool = false,
    needs: []const Setting.Need = &.{},
    needs_hdr: bool = false,
    not_on: ?std.Target.Os.Tag = null,
    display_sizes: bool = false,
};

fn make(page: []const u8, group: []const u8, in: []const u8, key: []const u8, label: []const u8, explanation: []const u8, kind: Field.Kind, more: More) Setting {
    var setting: Setting = .{ .page = page, .section = in, .key = key, .field = .{ .id = key, .group = group, .label = label, .explanation = explanation, .kind = kind } };
    if (more.takes) |takes| setting.takes = takes;
    if (more.role) |role| setting.role = role;
    setting.original = more.original;
    setting.original_until = more.original_until;
    setting.original_note = more.original_note;
    setting.drops_line = more.drops_line;
    setting.needs = more.needs;
    setting.needs_hdr = more.needs_hdr;
    setting.not_on = more.not_on;
    setting.display_sizes = more.display_sizes;
    return setting;
}

/// A setting of the game's own.
fn games(page: []const u8, group: []const u8, in: []const u8, key: []const u8, label: []const u8, explanation: []const u8, kind: Field.Kind, more: More) Setting {
    return make(page, group, in, key, label, explanation, kind, more);
}

/// One of the volumes. A number past the end is the end for the game.
fn volume(key: []const u8, label: []const u8, explanation: []const u8, default: i32) Setting {
    return games("Sound", "Volume", "Sound", key, label, explanation, range(0, 127, default, ""), .{ .takes = .{ .digits = .counts_as_the_end } });
}

/// A setting of OpenReliant's that no look sets.
fn alone(page: []const u8, group: []const u8, key: []const u8, label: []const u8, explanation: []const u8, kind: Field.Kind, comptime since: []const u8, more: More) Setting {
    var given = more;
    if (given.takes == null) given.takes = .whole;
    var setting = make(page, group, section, key, label, explanation, kind, given);
    setting.since = comptime Version.parse(since) catch unreachable;
    return setting;
}

/// A setting of OpenReliant's that a look sets, `original` under the original one: null for its default.
fn graphics(page: []const u8, group: []const u8, key: []const u8, label: []const u8, explanation: []const u8, kind: Field.Kind, original: ?Value, comptime since: []const u8, more: More) Setting {
    var given = more;
    if (given.role == null) given.role = .owned;
    given.original = original;
    given.drops_line = true;
    return alone(page, group, key, label, explanation, kind, since, given);
}

/// `<width>x<height>` or `<percent>%`.
fn frameSize(buffer: *[32]u8, written: []const u8) ?[]const u8 {
    if (std.mem.endsWith(u8, written, "%")) {
        const share = std.fmt.parseInt(u8, written[0 .. written.len - 1], 10) catch return null;
        return if (share >= 1 and share <= 100) std.fmt.bufPrint(buffer, "{d}%", .{share}) catch unreachable else null;
    }
    const width, const height = std.mem.cutScalar(u8, written, 'x') orelse return null;
    var size: [2]u32 = undefined;
    for (&size, [_][]const u8{ width, height }) |*side, digits| {
        side.* = std.fmt.parseInt(u32, digits, 10) catch return null;
        if (side.* < 1 or side.* > 16384) return null;
    }
    return std.fmt.bufPrint(buffer, "{d}x{d}", .{ size[0], size[1] }) catch unreachable;
}

fn frameRate(buffer: *[32]u8, written: []const u8) ?[]const u8 {
    const rate = std.fmt.parseFloat(f32, written) catch return null;
    if (!(rate >= 0 and rate <= 10_000)) return null;
    // Of a number too small to write here, only that it isn't among the options matters.
    return std.fmt.bufPrint(buffer, "{d}", .{rate}) catch written;
}

fn whiteNits(buffer: *[32]u8, written: []const u8) ?[]const u8 {
    return nitsWithin(buffer, written, 40, 1000);
}

fn peakNits(buffer: *[32]u8, written: []const u8) ?[]const u8 {
    return nitsWithin(buffer, written, 100, 10_000);
}

fn nitsWithin(buffer: *[32]u8, written: []const u8, least: u16, most: u16) ?[]const u8 {
    if (std.ascii.eqlIgnoreCase(written, "system")) return "system";
    const level = std.fmt.parseInt(u16, written, 10) catch return null;
    return if (level >= least and level <= most) std.fmt.bufPrint(buffer, "{d}", .{level}) catch unreachable else null;
}

const testing = std.testing;
const Document = @import("../core/profile.zig").Document;
const SettingsFile = game_settings.File;
const Sheet = @import("../core/sheet.zig").Sheet;

fn find(key: []const u8) *const Setting {
    for (&settings) |*setting| if (std.mem.eql(u8, setting.key, key)) return setting;
    unreachable;
}

/// What the file `text` makes of `key`.
fn readIn(text: []const u8, key: []const u8) !Sheet.Reading {
    var memory: std.heap.ArenaAllocator = .init(testing.allocator);
    defer memory.deinit();
    const document: Document = try .parse(memory.allocator(), text);
    // A value among the options outlives the file, and the tests give no other.
    return (Sheet{ .description = &described, .document = &document, .version = null }).read(find(key));
}

test "the four volumes are read from the game's file, and nothing else of it changes" {
    var memory: std.heap.ArenaAllocator = .init(testing.allocator);
    defer memory.deinit();
    const arena = memory.allocator();
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    // Shaped like the file OpenReliant leaves.
    const start = "[Sound]\r\nMastervolume=100\r\nFxvolume=20\r\n";
    const end = "Speechvolume=126\r\n[Device]\r\nView=1\r\ngamma=110\r\nXres=640\r\n\r\n[KeyConfig]\r\nJoystickInvert=1\r\n\r\n" ++
        "[OpenReliant]\r\nOriginal=1\r\nSomeFutureKey = \"kept as it is\"\r\n\r\n[OpenReliantMods]\r\nb.hog=1\r\na=0\r\n\r\n[CallsignList]\r\nname00=SAMPLE\r\n";
    try tmp.dir.writeFile(testing.io, .{ .sub_path = "StarLancer.ini", .data = start ++ "Musicvolume=30\r\n" ++ end });
    const folder = try tmp.dir.realPathFileAlloc(testing.io, ".", arena);
    var file: SettingsFile = try .open(testing.allocator, testing.io, folder, described.file);
    defer file.deinit();
    const sheet: Sheet = .{ .description = &described, .document = &file.document, .version = null };
    const keys = [_][]const u8{ "Mastervolume", "Musicvolume", "Fxvolume", "Speechvolume" };
    for (keys, [_]i32{ 100, 30, 20, 126 }) |key, expected| try testing.expectEqual(expected, sheet.read(find(key)).value.range);
    try file.apply(testing.io, &described, null, .{ .set = .{ .setting = find("Musicvolume"), .value = .{ .range = 31 } } });
    const written = try tmp.dir.readFileAlloc(testing.io, "StarLancer.ini", arena, .unlimited);
    try testing.expectEqualStrings(start ++ "Musicvolume=31\r\n" ++ end, written);
}

test "the original look is OpenReliant's own" {
    // As its `--original` sets them (`src/openreliant/options.zig`). The rest is as without it.
    const changed = .{
        .{ "PixelLighting", no },               .{ "LinearLight", no },                       .{ "RealLights", no },
        .{ "ShotLights", no },                  .{ "Bloom", no },                             .{ "VolumetricLight", no },
        .{ "Dither", no },                      .{ "SixteenBit", yes },                       .{ "Hdr", no },
        .{ "SmoothMotion", no },                .{ "OutlineFonts", no },                      .{ "Materials", no },
        .{ "Reverb", no },                      .{ "Compressor", no },                        .{ "Shadows", Value{ .choice = "off" } },
        .{ "Samples", Value{ .choice = "1" } }, .{ "Filter", Value{ .choice = "original" } }, .{ "Hrtf", Value{ .choice = "off" } },
    };
    for (&settings) |*setting| {
        const expected: Value = inline for (changed) |one| {
            if (std.mem.eql(u8, one[0], setting.key)) break one[1];
        } else setting.field.default();
        try testing.expect((try readIn("[OpenReliant]\nOriginal=1\n", setting.key)).value.eql(expected));
    }
}

test "a value is taken as OpenReliant takes it" {
    for ([_]struct { []const u8, []const u8, ?[]const u8 }{
        .{ "Size", "050%", "50%" },
        .{ "Size", "0%", null },
        .{ "Size", "101%", null },
        .{ "Size", "1920x1080", "1920x1080" },
        .{ "Size", "1920X1080", null },
        .{ "Size", "1920x1080x2", null },
        .{ "Size", "16385x1", null },
        .{ "FrameRate", "60.0", "60" },
        .{ "FrameRate", "59.94", "59.94" },
        .{ "FrameRate", "-1", null },
        .{ "FrameRate", "", null },
        .{ "HdrWhite", "System", "system" },
        .{ "HdrWhite", "203", "203" },
        .{ "HdrWhite", "1001", null },
        .{ "HdrPeak", "99", null },
        .{ "HdrPeak", "10000", "10000" },
        .{ "Shadows", "High", null },
        .{ "Samples", "3", null },
    }) |case| {
        const key, const written, const expected = case;
        const said = find(key).understand(written);
        if (expected) |value| try testing.expectEqualStrings(value, said.taken.choice) else try testing.expect(said == .ignored);
    }
    try testing.expectEqual(80, find("FieldOfView").understand("80.4").taken.range);
    try testing.expect(find("FieldOfView").understand("33.9") == .ignored);
    // The game reads its own keys less strictly.
    try testing.expectEqualStrings("2", find("Gdetail").understand("9").taken.choice);
    try testing.expectEqualStrings("2", find("View").understand("9").past.choice);
    try testing.expectEqual(200, find("gamma").understand("300").past.range);
}

test "the newest settings aren't offered to the oldest engine" {
    var document: Document = .init(testing.allocator);
    defer document.deinit();
    var memory: std.heap.ArenaAllocator = .init(testing.allocator);
    defer memory.deinit();
    for ([_]struct { []const u8, usize }{ .{ "1.1.0-rc.3", 4 }, .{ "1.1.0-rc.7", 2 }, .{ "1.1.0-rc.10", 0 }, .{ "1.1.0", 0 } }) |case| {
        const sheet: Sheet = .{ .description = &described, .document = &document, .version = try .parse(case[0]) };
        try testing.expectEqual(case[1], (try sheet.unknownToEngine(memory.allocator())).len);
    }
}

test "what the game writes for itself has no row, and what the launcher doesn't know has one" {
    var memory: std.heap.ArenaAllocator = .init(testing.allocator);
    defer memory.deinit();
    const document: Document = try .parse(memory.allocator(), "[OpenReliant]\nUpdateSeen=1.1.0\nOriginal=1\nBloom=1\nSomeFutureKey=1\n");
    const sheet: Sheet = .{ .description = &described, .document = &document, .version = null };
    const rows = try sheet.rows(memory.allocator(), "Advanced", .{});
    try testing.expectEqual(4, rows.len);
    try testing.expectEqualStrings("SomeFutureKey", rows[3].what.other);
}

test "without a file, the volumes are the game's own" {
    const keys = [_][]const u8{ "Mastervolume", "Musicvolume", "Fxvolume", "Speechvolume" };
    for (keys, [_]i32{ 127, 80, 80, 127 }) |key, expected| try testing.expectEqual(expected, (try readIn("", key)).value.range);
}
