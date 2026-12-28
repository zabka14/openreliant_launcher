const std = @import("std");
const Translator = @import("translate_c").Translator;
const rc = @import("rc");

const program = "openreliant-launcher";
const version = @import("build.zig.zon").version;

pub fn build(b: *std.Build) void {
    const target = b.standardTargetOptions(.{});
    const optimize = b.standardOptimizeOption(.{});
    // The releases leave the debug information out of the launcher.
    const strip = b.option(bool, "strip", "Leave the debug information out of the launcher") orelse false;

    // SDL3 for the window, the input and the drawing, the same package as OpenReliant's. Building on
    // a Mac for the other kind of Mac, SDL and the launcher need the SDK's paths: from xcrun.
    const macos_sdk: ?[]const u8 = if (target.result.os.tag == .macos and !target.query.isNative() and b.graph.host.result.os.tag == .macos)
        std.mem.trimEnd(u8, b.run(&.{ "xcrun", "--sdk", "macosx", "--show-sdk-path" }), "\n")
    else
        null;
    // SDL's own code isn't checked for undefined behaviour, and neither is Dear ImGui's. The check
    // would stop the launcher on a display without fullscreen sizes, where SDL copies 0 bytes from null.
    const sdl_dependency = if (macos_sdk) |sdk| b.dependency("sdl", .{
        .target = target,
        .optimize = optimize,
        .sanitize_c = .off,
        .system_include_path = b.graph.cwdRelativePath(b.pathJoin(&.{ sdk, "usr/include" })),
        .system_framework_path = b.graph.cwdRelativePath(b.pathJoin(&.{ sdk, "System/Library/Frameworks" })),
        .library_path = b.graph.cwdRelativePath(b.pathJoin(&.{ sdk, "usr/lib" })),
    }) else b.dependency("sdl", .{ .target = target, .optimize = optimize, .sanitize_c = .off });
    const sdl_library = sdl_dependency.artifact("SDL3");

    // Dear ImGui draws the whole interface.
    const interface = interfaceLibrary(b, target, sdl_library);
    if (macos_sdk) |sdk| addMacosSdk(b, interface.root_module, sdk);

    // One translated header holds SDL and Dear ImGui, so that the types they share, such as
    // `SDL_Renderer`, are the same Zig types.
    const translator: Translator = .init(b.dependency("translate_c", .{}), .{
        .c_source_file = b.path("src/platform/c.h"),
        .target = target,
        .optimize = optimize,
        .default_init = true,
    });
    translator.linkLibrary(interface);
    translator.linkLibrary(sdl_library);
    for (interfaceIncludes(b)) |include| translator.addIncludePath(include);

    const build_options = b.addOptions();
    build_options.addOption([]const u8, "version", version);

    const launcher = b.createModule(.{
        .root_source_file = b.path("src/main.zig"),
        .target = target,
        .optimize = optimize,
        .strip = strip,
        .imports = &.{.{ .name = "c", .module = translator.mod }},
    });
    launcher.addOptions("build_options", build_options);
    if (macos_sdk) |sdk| addMacosSdk(b, launcher, sdk);
    addFonts(b, launcher);
    addIcon(b, launcher);
    const notices = addNotices(b, target, sdl_dependency);
    launcher.addImport("notices", notices);

    const exe = b.addExecutable(.{ .name = program, .root_module = launcher });
    if (target.result.os.tag == .windows) {
        // Without this, Windows opens a console beside the launcher's window.
        exe.subsystem = .windows;
        addWindowsResources(b, exe, target, optimize);
    }
    b.installArtifact(exe);

    const run = b.addRunArtifact(exe);
    run.step.dependOn(b.getInstallStep());
    run.addPassthruArgs();
    b.step("run", "Run the launcher").dependOn(&run.step);

    // A program that plays recorded replies, which the tests run in place of the engine. Only the
    // tests know where it is, so that building the launcher doesn't build it.
    const stand_in = b.addExecutable(.{ .name = "stand-in", .root_module = b.createModule(.{
        .root_source_file = b.path("src/core/stand_in_program.zig"),
        .target = target,
        .optimize = optimize,
    }) });
    const test_options = b.addOptions();
    test_options.addOptionPath("path", stand_in.getEmittedBin());
    const tested = b.createModule(.{
        .root_source_file = b.path("src/main.zig"),
        .target = target,
        .optimize = optimize,
        .imports = &.{.{ .name = "c", .module = translator.mod }},
    });
    tested.addOptions("build_options", build_options);
    tested.addOptions("stand_in_program", test_options);
    if (macos_sdk) |sdk| addMacosSdk(b, tested, sdk);
    addFonts(b, tested);
    addIcon(b, tested);
    tested.addImport("notices", notices);

    const tests = b.addTest(.{ .root_module = tested });
    const run_tests = b.addRunArtifact(tests);
    // `src/architecture.zig` reads the sources, so the tests run from the project's folder, and run
    // again even when what they are compiled from is the same.
    run_tests.setCwd(b.path("."));
    run_tests.has_side_effects = true;
    b.step("test", "Run the tests").dependOn(&run_tests.step);

    const check = b.step("check", "Check that the program and the tests compile, without writing binaries");
    check.dependOn(&b.addTest(.{ .root_module = tested }).step);
    check.dependOn(&b.addExecutable(.{ .name = program, .root_module = launcher }).step);
}

/// Gives `module` the macOS SDK's headers, frameworks and libraries at `sdk`, which a build for a
/// Mac other than the host does not find by itself.
fn addMacosSdk(b: *std.Build, module: *std.Build.Module, sdk: []const u8) void {
    module.addSystemIncludePath(b.graph.cwdRelativePath(b.pathJoin(&.{ sdk, "usr/include" })));
    module.addSystemFrameworkPath(b.graph.cwdRelativePath(b.pathJoin(&.{ sdk, "System/Library/Frameworks" })));
    module.addLibraryPath(b.graph.cwdRelativePath(b.pathJoin(&.{ sdk, "usr/lib" })));
}

/// Gives the Windows executable its icon (`assets/icon`), its name and version for the file's
/// properties and the Task Manager, and its manifest (`src/platform/windows.manifest`). The rc package compiles them without the
/// system's headers, so every system builds the same bytes.
fn addWindowsResources(b: *std.Build, exe: *std.Build.Step.Compile, target: std.Build.ResolvedTarget, optimize: std.lang.Optimize) void {
    const numbers = std.SemanticVersion.parse(version) catch @panic("build.zig.zon's version isn't a semantic version");
    const files = b.addWriteFiles();
    // Beside the script, which names it.
    _ = files.addCopyFile(b.path("assets/icon/openreliant.ico"), "launcher.ico");
    const script = files.add("launcher.rc", b.fmt(
        \\1 ICON "launcher.ico"
        \\1 VERSIONINFO
        \\FILEVERSION {0d},{1d},{2d},0
        \\PRODUCTVERSION {0d},{1d},{2d},0
        \\BEGIN
        \\  BLOCK "StringFileInfo"
        \\  BEGIN
        \\    BLOCK "040904B0"
        \\    BEGIN
        \\      VALUE "ProductName", "OpenReliant Launcher"
        \\      VALUE "FileDescription", "OpenReliant Launcher"
        \\      VALUE "ProductVersion", "{3s}"
        \\      VALUE "FileVersion", "{3s}"
        \\      VALUE "OriginalFilename", "{4s}.exe"
        \\    END
        \\  END
        \\  BLOCK "VarFileInfo"
        \\  BEGIN
        \\    VALUE "Translation", 0x0409, 1200
        \\  END
        \\END
        \\
    , .{ numbers.major, numbers.minor, numbers.patch, version, program }));
    const resources: rc.Compiler = .init(b.dependency("rc", .{ .optimize = .debug }), .{
        .rc_files = &.{script},
        .manifest = .{ .file = b.path("src/platform/windows.manifest"), .for_dll = false },
        .target = target,
        .optimize = optimize,
        .rc_options = .{ .auto_includes = .none },
    });
    exe.root_module.addObjectFile(resources.getObjectFile());
}

/// Dear ImGui, Dear Bindings' C API over it, and its SDL3 and SDL_Renderer backends, as one static
/// library, built optimized whatever the launcher's own mode. SDL_Renderer draws with what the
/// system has, and in software where there is no graphics driver to use.
fn interfaceLibrary(b: *std.Build, target: std.Build.ResolvedTarget, sdl_library: *std.Build.Step.Compile) *std.Build.Step.Compile {
    const imgui = b.dependency("imgui", .{});
    const bindings = b.dependency("dear_bindings", .{});
    const library = b.addLibrary(.{
        .name = "interface",
        .linkage = .static,
        .root_module = b.createModule(.{ .target = target, .optimize = .fast, .link_libcpp = true }),
    });
    library.root_module.linkLibrary(sdl_library);
    for (interfaceIncludes(b)) |include| library.root_module.addIncludePath(include);
    const flags: []const []const u8 = &.{ "-std=c++17", "-fno-sanitize=undefined" };
    library.root_module.addCSourceFiles(.{
        .root = imgui.path("."),
        .files = &.{ "imgui.cpp", "imgui_draw.cpp", "imgui_tables.cpp", "imgui_widgets.cpp", "imgui_demo.cpp", "backends/imgui_impl_sdl3.cpp", "backends/imgui_impl_sdlrenderer3.cpp" },
        .flags = flags,
    });
    library.root_module.addCSourceFiles(.{
        .root = bindings.path("."),
        .files = &.{ "dcimgui.cpp", "backends/dcimgui_impl_sdl3.cpp", "backends/dcimgui_impl_sdlrenderer3.cpp" },
        .flags = flags,
    });
    return library;
}

/// The folders the interface's headers are in.
fn interfaceIncludes(b: *std.Build) [4]std.Build.LazyPath {
    const imgui = b.dependency("imgui", .{});
    const bindings = b.dependency("dear_bindings", .{});
    return .{ imgui.path("."), imgui.path("backends"), bindings.path("."), bindings.path("backends") };
}

/// The icon as the window takes it on macOS and Linux, which `src/main.zig` embeds. On Windows, the
/// program carries it (`addWindowsResources`).
fn addIcon(b: *std.Build, module: *std.Build.Module) void {
    for ([_][]const u8{ "openreliant-256.png", "openreliant-512.png" }) |file| {
        module.addAnonymousImport(file, .{ .root_source_file = b.path(b.fmt("assets/icon/{s}", .{file})) });
    }
}

/// The fonts the launcher carries, which `src/ui/fonts.zig` embeds.
fn addFonts(b: *std.Build, module: *std.Build.Module) void {
    const plex = b.dependency("plex_sans", .{});
    for ([_][]const u8{ "IBMPlexSans-Regular.ttf", "IBMPlexSans-SemiBold.ttf" }) |file| {
        module.addAnonymousImport(file, .{ .root_source_file = plex.path(b.fmt("fonts/complete/ttf/{s}", .{file})) });
    }
    // The faces of OpenReliant's website, which the repository carries.
    module.addAnonymousImport("Newtown.ttf", .{ .root_source_file = b.path("deps/newtown/Newtown.ttf") });
    module.addAnonymousImport("Rajdhani-Bold.ttf", .{ .root_source_file = b.path("deps/rajdhani/Rajdhani-Bold.ttf") });
}

/// The licence of each library and font in the program, and of the launcher itself. A library that is
/// added has a line here: its licence then goes beside the program, which it has to go with, and in
/// it, for the screen about the launcher.
fn addNotices(b: *std.Build, target: std.Build.ResolvedTarget, sdl: *std.Build.Dependency) *std.Build.Module {
    const zig_lib: std.Build.LazyPath = .zig_lib;
    const all = [_]struct { name: []const u8, id: ?[]const u8, file: std.Build.LazyPath, used: bool = true }{
        // Its file goes beside the program already.
        .{ .name = "OpenReliant Launcher", .id = null, .file = b.path("LICENSE") },
        // It gives the licences of all the code in SDL.
        .{ .name = "SDL", .id = "sdl", .file = sdl.path("LICENSE.txt") },
        .{ .name = "Dear ImGui", .id = "imgui", .file = b.dependency("imgui", .{}).path("LICENSE.txt") },
        .{ .name = "Dear Bindings", .id = "dear-bindings", .file = b.dependency("dear_bindings", .{}).path("LICENSE.txt") },
        .{ .name = "IBM Plex Sans", .id = "ibm-plex", .file = b.dependency("plex_sans", .{}).path("LICENSE.txt") },
        .{ .name = "Newtown", .id = "newtown", .file = b.path("deps/newtown/LICENSE.md") },
        .{ .name = "Rajdhani", .id = "rajdhani", .file = b.path("deps/rajdhani/LICENSE.txt") },
        .{ .name = "OpenReliant's Predator", .id = "predator", .file = b.path("deps/predator/LICENSE.txt") },
        // Zig's own is beside its folder of sources, and some systems package it without.
        .{ .name = "Zig", .id = "zig", .file = b.path("src/notices/zig.txt") },
        // What Zig links in for Dear ImGui, and in each program for Windows.
        .{ .name = "LLVM's C++ library", .id = "libcxx", .file = zig_lib.path(b, "libcxx/LICENSE.TXT") },
        .{ .name = "MinGW-w64", .id = "mingw-w64", .file = zig_lib.path(b, "libc/mingw/COPYING"), .used = target.result.os.tag == .windows },
    };
    const files = b.addWriteFiles();
    var list: []const u8 = "pub const Notice = struct { name: []const u8, text: []const u8 };\npub const all = [_]Notice{\n";
    for (all) |notice| {
        if (!notice.used) continue;
        const copy = b.fmt("{s}.txt", .{notice.id orelse "launcher"});
        _ = files.addCopyFile(notice.file, copy);
        list = b.fmt("{s}    .{{ .name = \"{s}\", .text = @embedFile(\"{s}\") }},\n", .{ list, notice.name, copy });
        if (notice.id) |id| b.getInstallStep().dependOn(&b.addInstallFile(notice.file, b.fmt("LICENSE-{s}.txt", .{id})).step);
    }
    return b.createModule(.{ .root_source_file = files.add("notices.zig", b.fmt("{s}}};\n", .{list})) });
}
