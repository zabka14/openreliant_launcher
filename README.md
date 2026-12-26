# OpenReliant Launcher

A launcher for [OpenReliant](https://github.com/OpenReliant/openreliant), the open-source
reimplementation of StarLancer's engine. It will get OpenReliant, install the game from your own
discs, and start it.

**Status:** the launcher downloads OpenReliant, or takes a copy that is already on the machine
(1.1.0-rc.3 or later), starts a game that is already installed, and sets its volumes. OpenReliant 1.1
isn't out yet, and until then the download finds no release recent enough. The launcher doesn't install
the game yet: the [issues](../../issues) hold the plan.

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
