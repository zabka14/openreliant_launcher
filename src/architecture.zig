//! The rules on what the launcher's parts may know, checked on its sources by the tests
//! (`docs/architecture.md`):
//!
//! - an import goes only from a part to the ones it depends on;
//! - a game's words, its name and its files' names, appear only in the games part;
//! - the interface holds no words of its own: they are in `src/core/strings.zig`;
//! - `src/tests.zig` names every file, so that `zig build test` runs every test.

const std = @import("std");
const Allocator = std.mem.Allocator;

const Source = struct {
    /// From `src`, with forward slashes.
    path: []const u8,
    text: [:0]const u8,
};

const Problem = struct {
    path: []const u8,
    line: usize,
    kind: Kind,
    what: []const u8,

    const Kind = enum {
        import,
        game_word,
        words,
        untested,

        fn explain(kind: Kind) []const u8 {
            return switch (kind) {
                .import => "this part may not import",
                .game_word => "a game's word outside src/games",
                .words => "words that belong in src/core/strings.zig",
                .untested => "src/tests.zig doesn't name this file",
            };
        }
    };
};

const Part = enum {
    core,
    games,
    /// `ui/` and `screens/`.
    interface,
    platform,
    /// What puts the parts together: the files beside the parts' folders.
    program,

    fn of(path: []const u8) Part {
        const slash = std.mem.findScalar(u8, path, '/') orelse return .program;
        const folders = std.StaticStringMap(Part).initComptime(.{
            .{ "core", .core },
            .{ "games", .games },
            .{ "ui", .interface },
            .{ "screens", .interface },
            .{ "platform", .platform },
        });
        return folders.get(path[0..slash]) orelse .program;
    }

    fn mayImport(part: Part, other: Part) bool {
        return switch (part) {
            .core => other == .core,
            .games => other == .games or other == .core,
            .interface => other == .interface or other == .core,
            .platform => other == .platform,
            .program => true,
        };
    }

    /// Whether the part may import the module `name`, which isn't one of the launcher's files.
    fn mayUse(part: Part, name: []const u8) bool {
        if (std.mem.eql(u8, name, "std") or std.mem.eql(u8, name, "builtin")) return true;
        if (std.mem.eql(u8, name, "c")) return part == .interface or part == .platform;
        // The licences that the build puts together.
        if (std.mem.eql(u8, name, "notices")) return part == .interface;
        // Where the build puts the program the tests run in place of an engine.
        if (std.mem.eql(u8, name, "stand_in_program")) return part == .core;
        return part == .program;
    }
};

/// The file a path given to `@import` in `from` names, from `src`.
fn resolve(arena: Allocator, from: []const u8, import: []const u8) Allocator.Error![]const u8 {
    return std.fs.path.resolvePosix(arena, &.{ std.fs.path.dirnamePosix(from) orelse "", import });
}

fn check(arena: Allocator, sources: []const Source, game_words: []const []const u8) Allocator.Error![]const Problem {
    var problems: std.ArrayList(Problem) = .empty;
    var tested: std.StringHashMapUnmanaged(void) = .empty;
    var has_tests = false;
    for (sources) |source| {
        const part: Part = .of(source.path);
        const lists_tests = std.mem.eql(u8, source.path, "tests.zig");
        if (lists_tests) has_tests = true;

        // The list of tests names each game's file.
        if (part != .games and !lists_tests) for (game_words) |word| {
            const at = std.ascii.findIgnoreCase(source.text, word) orelse continue;
            try problems.append(arena, .{ .path = source.path, .line = lineOf(source.text, at), .kind = .game_word, .what = word });
        };

        const shows_words = part == .interface or std.mem.eql(u8, source.path, "app.zig");
        var tokens: std.zig.Tokenizer = .init(source.text);
        // The two tokens before the current one, which tell what a string is for.
        var before: [2]std.zig.Token = undefined;
        before = @splat(.{ .tag = .eof, .loc = .{ .start = 0, .end = 0 } });
        var depth: usize = 0;
        var in_test = false;
        while (true) {
            const token = tokens.next();
            defer before = .{ before[1], token };
            switch (token.tag) {
                .eof => break,
                .l_brace => depth += 1,
                .r_brace => {
                    depth -|= 1;
                    if (depth == 0) in_test = false;
                },
                .keyword_test => if (depth == 0) {
                    in_test = true;
                },
                .string_literal, .multiline_string_literal_line => {
                    const builtin = if (before[1].tag == .l_paren and before[0].tag == .builtin) source.text[before[0].loc.start..before[0].loc.end] else "";
                    const written = source.text[token.loc.start..token.loc.end];
                    if (std.mem.eql(u8, builtin, "@import")) {
                        const name = std.mem.trim(u8, written, "\"");
                        const allowed = if (std.mem.endsWith(u8, name, ".zig")) allowed: {
                            const path = try resolve(arena, source.path, name);
                            if (lists_tests) try tested.put(arena, path, {});
                            break :allowed part.mayImport(.of(path));
                        } else part.mayUse(name);
                        if (!allowed) try problems.append(arena, .{ .path = source.path, .line = lineOf(source.text, token.loc.start), .kind = .import, .what = name });
                    } else if (shows_words and !in_test and builtin.len == 0 and holdsWords(written)) {
                        try problems.append(arena, .{ .path = source.path, .line = lineOf(source.text, token.loc.start), .kind = .words, .what = written });
                    }
                },
                else => {},
            }
        }
    }
    if (has_tests) for (sources) |source| {
        if (std.mem.eql(u8, source.path, "tests.zig") or tested.contains(source.path)) continue;
        try problems.append(arena, .{ .path = source.path, .line = 1, .kind = .untested, .what = source.path });
    };
    return problems.items;
}

/// Whether a string as the source writes it has words for the player: letters outside the places of
/// a format, in one that isn't a Dear ImGui name, which starts with `##`.
fn holdsWords(written: []const u8) bool {
    if (std.mem.startsWith(u8, written, "\"##")) return false;
    var in_place = false;
    var escaped = false;
    for (written) |character| {
        if (escaped) {
            escaped = false;
            continue;
        }
        switch (character) {
            '{' => in_place = true,
            '}' => in_place = false,
            '\\' => escaped = written[0] == '"',
            else => if (!in_place and std.ascii.isAlphabetic(character)) return true,
        }
    }
    return false;
}

fn lineOf(text: []const u8, at: usize) usize {
    return std.mem.countScalar(u8, text[0..at], '\n') + 1;
}

const testing = std.testing;

fn expectProblems(expected: []const Problem.Kind, sources: []const Source) !void {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const problems = try check(arena.allocator(), sources, &.{ "asteroids", "rocks.dat" });
    const kinds = try arena.allocator().alloc(Problem.Kind, problems.len);
    for (kinds, problems) |*kind, problem| kind.* = problem.kind;
    try testing.expectEqualSlices(Problem.Kind, expected, kinds);
}

test "imports go only to the parts a part depends on" {
    try expectProblems(&.{}, &.{
        .{ .path = "core/a.zig", .text = "const std = @import(\"std\"); const b = @import(\"b.zig\");" },
        .{ .path = "games/a.zig", .text = "const g = @import(\"../core/game.zig\");" },
        .{ .path = "ui/a.zig", .text = "const c = @import(\"c\"); const s = @import(\"../core/strings.zig\");" },
        .{ .path = "screens/a.zig", .text = "const w = @import(\"../ui/widgets.zig\");" },
        .{ .path = "platform/a.zig", .text = "const c = @import(\"c\");" },
        .{ .path = "app.zig", .text = "const r = @import(\"games/registry.zig\"); const w = @import(\"platform/window.zig\");" },
    });
    for ([_]Source{
        .{ .path = "core/a.zig", .text = "const g = @import(\"../games/registry.zig\");" },
        .{ .path = "core/a.zig", .text = "const t = @import(\"../ui/theme.zig\");" },
        .{ .path = "core/a.zig", .text = "const c = @import(\"c\");" },
        .{ .path = "core/a.zig", .text = "const a = @import(\"../app.zig\");" },
        .{ .path = "core/deep/a.zig", .text = "const p = @import(\"../../platform/window.zig\");" },
        .{ .path = "ui/a.zig", .text = "const g = @import(\"../games/registry.zig\");" },
        .{ .path = "screens/a.zig", .text = "const g = @import(\"../core/../games/one.zig\");" },
        .{ .path = "screens/a.zig", .text = "const p = @import(\"../platform/window.zig\");" },
        .{ .path = "games/a.zig", .text = "const s = @import(\"../screens/home.zig\");" },
        .{ .path = "platform/a.zig", .text = "const g = @import(\"../games/registry.zig\");" },
    }) |source| try expectProblems(&.{.import}, &.{source});
}

test "a game's words stay in the games part" {
    try expectProblems(&.{}, &.{.{ .path = "games/asteroids.zig", .text = "// Asteroids\nconst f = \"rocks.dat\";" }});
    try expectProblems(&.{ .game_word, .game_word }, &.{
        .{ .path = "core/a.zig", .text = "const f = \"ROCKS.DAT\";" },
        .{ .path = "main.zig", .text = "// As in Asteroids." },
    });
}

test "the interface's words come from the table of strings" {
    try expectProblems(&.{}, &.{
        .{ .path = "ui/a.zig", .text = "const f = @embedFile(\"font.ttf\"); const id = \"##list\"; const p = \"{s} / {d}\";" },
        .{ .path = "screens/a.zig", .text = "test \"a name\" { const x = if (true) { \"words\" } else {}; }" },
        .{ .path = "core/a.zig", .text = "const x = \"words\";" },
    });
    try expectProblems(&.{ .words, .words, .words }, &.{
        .{ .path = "screens/a.zig", .text = "const x = \"Play\";" },
        .{ .path = "screens/b.zig", .text = "test { } const x = \"Play\";" },
        .{ .path = "app.zig", .text = "const x =\n    \\\\Play\n;" },
    });
}

test "tests.zig names every file" {
    try expectProblems(&.{}, &.{
        .{ .path = "core/a.zig", .text = "" },
        .{ .path = "tests.zig", .text = "test { _ = @import(\"core/a.zig\"); }" },
    });
    try expectProblems(&.{}, &.{
        .{ .path = "games/asteroids.zig", .text = "" },
        .{ .path = "tests.zig", .text = "test { _ = @import(\"games/asteroids.zig\"); }" },
    });
    try expectProblems(&.{.untested}, &.{
        .{ .path = "core/b.zig", .text = "" },
        .{ .path = "tests.zig", .text = "test {}" },
    });
}

test "the launcher's own sources follow the rules" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var folder = try std.Io.Dir.cwd().openDir(testing.io, "src", .{ .iterate = true });
    defer folder.close(testing.io);
    var walker = try folder.walk(arena);
    var sources: std.ArrayList(Source) = .empty;
    while (try walker.next(testing.io)) |entry| {
        if (entry.kind != .file or !std.mem.endsWith(u8, entry.basename, ".zig")) continue;
        const path = try arena.dupe(u8, entry.path);
        std.mem.replaceScalar(u8, path, '\\', '/');
        const text = try folder.readFileAllocOptions(testing.io, entry.path, arena, .unlimited, .of(u8), 0);
        try sources.append(arena, .{ .path = path, .text = text });
    }
    // Fewer means the walk found the wrong folder.
    try testing.expect(sources.items.len > 10);
    const problems = try check(arena, sources.items, @import("games/registry.zig").own_words);
    for (problems) |problem| {
        std.debug.print("src/{s}:{d}: {s}: {s}\n", .{ problem.path, problem.line, problem.kind.explain(), problem.what });
    }
    try testing.expectEqual(0, problems.len);
}
