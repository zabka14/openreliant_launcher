# OpenReliant Launcher

A launcher for [OpenReliant](https://github.com/OpenReliant/openreliant), the open-source
reimplementation of StarLancer's engine. It gets OpenReliant, installs the game from your own
discs, and starts it.

It also sets the game's options, adds and updates its mods, and keeps OpenReliant up to date.

**Status:** not released yet. It works with OpenReliant 1.1.0-rc.3 or later, and OpenReliant 1.1 isn't
out: until then its download finds no release that is recent enough, and you give the launcher a copy of
OpenReliant yourself (see [OpenReliant before its release](#openreliant-before-its-release)). The
[issues](../../issues) hold what is left.

The launcher ships nothing of the game: you need your own copy of StarLancer.

## Contents

- [Getting the launcher](#getting-the-launcher)
- [The first start](#the-first-start)
- [Installing the game](#installing-the-game)
- [Playing](#playing)
- [The game's settings and launch options](#the-games-settings-and-launch-options)
- [Mods](#mods)
- [OpenReliant's versions](#openreliants-versions)
- [Several installations](#several-installations)
- [The launcher's settings](#the-launchers-settings)
- [When something goes wrong](#when-something-goes-wrong)
- [The launcher's files](#the-launchers-files)
- [What the launcher never does](#what-the-launcher-never-does)
- [Building it](#building-it)

## Getting the launcher

Each release has an archive for Windows, Linux and macOS, on x86_64 and on ARM, with a file of their
SHA-256 checksums. Unpack the archive anywhere and run the program in it: there is nothing to install,
and the launcher never asks for administrator rights.

| System | Archive | Program |
|---|---|---|
| Windows | `openreliant-launcher-v<version>-windows-x86_64.zip` | `openreliant-launcher.exe` |
| Linux | `openreliant-launcher-v<version>-linux-x86_64.tar.gz` | `openreliant-launcher` |
| macOS | `openreliant-launcher-v<version>-macos-aarch64.tar.gz` | `openreliant-launcher` |

The programs for macOS aren't signed with an Apple certificate, so macOS blocks them once downloaded.
Allow yours once with:

```bash
xattr -d com.apple.quarantine openreliant-launcher
```

OpenReliant needs Windows 10 or macOS 15 or later. The Linux programs need glibc 2.31 or later. Until the first release, [build it](#building-it)
yourself.

## The first start

The launcher asks one question: **Where is your game?**

- **Disc images**: files made from the StarLancer discs, such as `.iso`, `.bin`, `.img` or `.nrg`. A
  `.cue` file leads to the image beside it.
- **Discs in a drive**: the StarLancer discs themselves.
- **A game already installed**: the folder StarLancer is in. It stays where it is, and the launcher
  uses it as it is.

Meanwhile the launcher downloads OpenReliant from its GitHub releases, and checks it against the
release's checksums. You don't have to wait for it: an install starts by itself once OpenReliant is
there.

### OpenReliant before its release

Until OpenReliant 1.1 is out, the download finds no release that is recent enough. Get a build of
OpenReliant 1.1.0-rc.3 or later yourself, then use the link **Use a file I have** under the line about
the engine, and choose either:

- the archive of a release, as GitHub gives it: the launcher keeps its own copy, and compares the file
  with the release's official checksums when it may go on the network;
- or the OpenReliant program itself: the launcher runs it where it is, and never changes or deletes
  it.

## Installing the game

The **Install StarLancer** screen takes the discs, from images or from a drive.

1. Choose an image of each disc, or drop it on its field. With discs, put disc 1 in a drive: it shows
   by itself. The launcher reads each disc, and says which release it is from, or what is wrong with it.
2. Choose the folder under **Install in**. By default it is a folder in `~/Games` (`Games` in your
   user folder on Windows). The launcher says when the folder already holds files, holds the game, or
   lacks room.
3. Press **Install**. OpenReliant's own installer does the work, and you can use the launcher
   meanwhile.

With one drive, the install asks for disc 2 once disc 1 is done, and goes on by itself once the disc is
read. You can also go on without disc 2: the game works without it, but lacks what is on it, and you can
add it later.

**Advanced options** are for the few players who need them, such as installing from a release the
launcher doesn't know.

An install can be cancelled, and resumed later, now or at the next start. Once an install has succeeded,
its last screen offers a shortcut on the desktop, which starts the game right away.

On Linux, a disc that the system hasn't mounted can't be read: open it in your file manager first.

### Adding to the game later

**Discs and text**, on the home screen, adds what the installed game lacks: disc 2, or a fan
translation of the game's text. Your settings, mods and saved games stay as they are. Going back to the
original text needs disc 1 again, of the release you installed.

## Playing

The home screen shows the game and **Play**. The launcher minimises itself while the game runs, and
comes back when it ends. When the game stops with an error, the launcher says why, and keeps a file
about it in its `logs` folder, with a button to open it and one to report the problem to OpenReliant.

The game goes on if you close the launcher. A launcher opened later waits for that game to end.

To start the game without stopping at the home screen, turn on **Start the game right away** in the
launcher's settings, or start the launcher with `--play`, as the shortcut on the desktop does. The game
starts after 3 seconds, which a screen counts, with a button to stay in the launcher.

## The game's settings and launch options

**Settings**, on the home screen, has all of the game's settings: graphics, sound, controls and the
rest. They are saved as you change them, in the game's own `starlancer.ini`, so the game's screens and
the launcher always agree, and the game still works without the launcher. The launcher keeps the lines
it doesn't know, and the file's order.

**Launch options**, on the home screen, are the options OpenReliant is started with. Those under
**Every start** are saved; those under **Next start only** are for one start. The same screen asks
OpenReliant for the controllers the game sees, and for the game's missions with whether each loads.

## Mods

**Mods**, on the home screen, lists the mods in the game's `mods` folder, as the game reads them:

- turn a mod on or off, and change the order they load in, then press **Apply**. Nothing is written
  until then, and the launcher asks before you play or close with changes that aren't applied;
- **Add mod** adds a mod from a folder or an archive, which you can also drop on the window;
- **Remove** takes a mod out of the folder;
- the screen says why a mod doesn't load: an archive the game can't open, a newer engine that it needs,
  a checksum that doesn't match, or a mod it needs that is missing.

**Get mods** opens the catalogue: the mods that the repositories of mods offer, to install and to
update. **Repositories** chooses which repositories are read, in which order. The launcher reads them
from the game's settings, as the game does: without a choice, the official one alone.

The launcher never runs a file from a mod.

## OpenReliant's versions

The launcher looks for a newer OpenReliant when it opens, and shows **Update to** beside Play when there
is one. **Versions**, at the bottom of the home screen, lists the versions on your computer:

- use another one, or go back to an older one after an update;
- remove a version;
- **Check for updates** looks again at once.

An installation can also stay on one version, which updates don't change: choose it under the engine's
version on the home screen, and **Follow updates again** to undo that. A game that came with its own
copy of OpenReliant asks who looks after it: the launcher, which keeps a copy of its own and updates it,
or you, with the one that is there.

## Several installations

The launcher keeps a list of installations. **Change**, beside the game's folder on the home screen,
opens **Installations**, where you pick the one that Play and the other screens use. From there an
installation can be:

- **Duplicate**d, to try mods on a copy, for one;
- **Copy elsewhere**, to move it to another folder or disk;
- **Find it**, when its folder moved;
- **Remove from list**, which leaves its files where they are;
- **Delete files**, which deletes the folder with everything in it, saved games included. The launcher
  only offers that for a game it installed or copied itself.

## The launcher's settings

**Launcher settings**, at the bottom of the home screen:

| Setting | What it does |
|---|---|
| When the game starts | Whether the launcher stays open, minimises, or closes while the game runs. A closed launcher comes back only to say why the game stopped with an error |
| Start the game right away | Starts the game a few seconds after the launcher opens, when everything is in order |
| Check for updates | Of OpenReliant, the mods and the launcher. When off, the launcher connects only when you ask it to |
| Install engine updates automatically | Without asking first |
| Offer pre-releases of the engine | Versions still being tested |
| Older engine versions to keep | To go back to. The others are removed after an update |

**About** gives the launcher's version and the licences of what is in it, and says when a newer
launcher is out.

## When something goes wrong

The launcher says what happened, why, and what you can do, with a button for each. For more:

- `launcher.log`, in the launcher's folder, has a line for each start, download, install and game, and
  for each problem you were told of. **Open log**, beside a problem, opens it;
- each install keeps its own log, which the screen of a failed install opens;
- the `logs` folder keeps the last 10 files about a game that stopped with an error;
- **Report** opens the page to report a problem to OpenReliant.

Only one launcher runs at a time. Starting a second one brings the first one's window to the front. If
the first one doesn't answer, the second says so and stops.

## The launcher's files

The launcher keeps its files in the folder your system gives each user for them, never beside its
program:

| System | Folder |
|---|---|
| Windows | `%APPDATA%\OpenReliant\Launcher` |
| macOS | `~/Library/Application Support/OpenReliant/Launcher` |
| Linux | `~/.local/share/OpenReliant/Launcher` |

It holds the launcher's settings, the list of installations, the versions of OpenReliant it
downloaded, and the logs. The games themselves are where you installed them, and their settings and
mods are in their own folders, as the game keeps them.

To start afresh, close the launcher and delete that folder. Your games stay where they are, and the
next start can find them as games already installed.

### The command line

| Option | What it does |
|---|---|
| `--play` | Starts the game as soon as it is ready, as the shortcut on the desktop does |
| `--version` | Prints the version |
| `--help` | Lists every option, including those for development |

## What the launcher never does

- It ships nothing of the game: you bring your discs or your installed game.
- It never runs a file from a disc or a mod.
- It never deletes a folder it didn't make, or one that holds something else than the game.
- It never asks for administrator rights, keeps no statistics, and has no account.
- It downloads over HTTPS only, OpenReliant only from its own repository, and checks what it downloads
  against its checksum before using it.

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

[CONTRIBUTING.md](CONTRIBUTING.md) describes how to work on the launcher, and
[docs/architecture.md](docs/architecture.md) how it is put together.
[docs/releases.md](docs/releases.md) describes the builds and the releases.

## Licence

[Mozilla Public License 2.0](LICENSE), as OpenReliant. The libraries and fonts in the program keep their
own licences, which each archive holds as `LICENSE-*.txt`.
