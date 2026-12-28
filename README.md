# OpenReliant Launcher

A launcher for [OpenReliant](https://github.com/OpenReliant/openreliant), the open-source
reimplementation of StarLancer's engine. It gets OpenReliant, installs the game from your own
discs, and starts it.

It also sets the game's options, adds and updates its mods, and keeps OpenReliant up to date.

**Status:** not released yet. It works with OpenReliant 1.1.0-rc.3 or later, and OpenReliant 1.1 isn't
out: until then its download finds no release that is recent enough, and you give the launcher a copy of
OpenReliant yourself. The [issues](../../issues) hold what is left.

The launcher ships nothing of the game: you need your own copy of StarLancer.

## Building it

With [Zig 0.17.1](https://ziglang.org), on Windows, macOS or Linux:

```bash
zig build --release=safe
zig-out/bin/openreliant-launcher
```

The first build fetches the libraries that `build.zig.zon` names, and needs a network. `zig build run`
builds the launcher and starts it, and `zig build test` runs its tests. `-Dtarget=x86_64-linux-gnu`
builds for another system: Windows and Linux programs build from Windows too, but building for macOS takes a
Mac, whose SDK SDL needs.

The launcher keeps its files in the folder your system gives each user for them, never beside its
program:

| System | Folder |
|---|---|
| Windows | `%APPDATA%\OpenReliant\Launcher` |
| macOS | `~/Library/Application Support/OpenReliant/Launcher` |
| Linux | `~/.local/share/OpenReliant/Launcher` |

[CONTRIBUTING.md](CONTRIBUTING.md) describes how to work on the launcher, and
[docs/architecture.md](docs/architecture.md) how it is put together.
[docs/releases.md](docs/releases.md) describes the builds and the releases.

## Licence

[Mozilla Public License 2.0](LICENSE), as OpenReliant. The libraries and fonts in the program keep their
own licences, which each archive holds as `LICENSE-*.txt`.
