# OpenReliant Launcher

OpenReliant Launcher installs and starts [OpenReliant](https://github.com/OpenReliant/openreliant), the
open-source engine reimplementation of **StarLancer**. It downloads OpenReliant, installs the game from
your own StarLancer discs or disc images, and starts it. It also sets the game's options, manages its
mods, and keeps OpenReliant up to date.

The launcher is written in **Zig** and uses **SDL3** and **Dear ImGui**. It runs on Linux, macOS and
Windows.

**[OpenReliant](https://github.com/OpenReliant/openreliant)** · **[Download](../../releases/latest)** · **[Mods](https://mods.openreliant.space/)**

---

## Legal & Asset Policy

OpenReliant Launcher is an independent, non-commercial open-source project. It has no connection with
Warthog Games, Digital Anvil or Microsoft, and they do not endorse it. StarLancer is a trademark of its
owner.

**This repository contains no copyrighted game assets**, and the launcher downloads none. To install the
game, it needs a legally owned copy of StarLancer: the retail discs, images of them, or a game that is
already installed. We do not support or accept software piracy.

---

## Current Status

The launcher is not released yet. It needs OpenReliant 1.1.0-rc.3 or later, and OpenReliant 1.1 is not
out yet. Until it is, the launcher finds no release that is recent enough to download, and you give it
a copy of OpenReliant yourself ([Before OpenReliant 1.1](#before-openreliant-11)). The
[issues](../../issues) list what is left.

- **Install**: From the StarLancer discs in a drive, or from disc images (`.iso`, `.bin` with `.cue`,
  `.img`, `.nrg`). The launcher reads each disc and says which release it comes from. OpenReliant's own
  installer copies the files, and the install can be stopped and resumed. Disc 2 and a fan translation
  can be added later.
- **An installed game**: A folder that already holds StarLancer stays where it is, and the launcher plays
  it as it is.
- **OpenReliant**: Downloaded from its GitHub releases and checked against their checksums. The launcher
  looks for updates, keeps older versions to go back to, and lets an installation stay on one version.
- **Settings**: All of the game's settings, saved in the game's own `starlancer.ini`, so the game's
  screens and the launcher always agree.
- **Launch options**: The options OpenReliant starts with, for every start or for the next one only.
- **Mods**: The mods in the game's `mods` folder: turn them on and off, set their load order, add and
  remove them. A catalogue installs and updates mods from the mod repositories.
- **Installations**: Several installations of the game, which you can duplicate, move, or delete.
- **Shortcut**: A shortcut on the desktop starts the game directly.

---

## Quickstart

1. Download the archive for your system from the [latest release](../../releases/latest) and extract
   it. There is nothing to install, and the launcher never asks for administrator rights.
2. On macOS, release builds are not signed, so macOS blocks them until you run this once in the
   extracted folder:

   ```bash
   xattr -d com.apple.quarantine openreliant-launcher
   ```

3. Start `openreliant-launcher` (`openreliant-launcher.exe` on Windows).
4. Answer **Where is your game?** with your discs, your disc images, or the folder of a game that is
   already installed. The launcher downloads OpenReliant in the meantime.
5. Install the game, then press **Play**.

OpenReliant needs Windows 10 or newer, or macOS 15 or newer. The Linux builds need glibc 2.31 or newer.

---

## Using the Launcher

### The First Start

The launcher asks one question, **Where is your game?**:

- **Disc images**: files made from the StarLancer discs. For a `.bin` with a `.cue` next to it, you can
  give either file.
- **Discs in a drive**: the StarLancer discs themselves.
- **A game already installed**: the folder that StarLancer is in. The game stays where it is.

You do not have to wait for the download of OpenReliant. An install starts by itself as soon as
OpenReliant is there.

#### Before OpenReliant 1.1

Until OpenReliant 1.1 is out, get OpenReliant 1.1.0-rc.3 or later from its
[releases page](https://github.com/OpenReliant/openreliant/releases), then click **Use a file I have**
under the line about the engine. Choose one of these:

- The archive of the release, as GitHub gives it. The launcher keeps its own copy, and compares the
  archive with the release's official checksums when it is allowed to go on the network.
- The `openreliant` program itself. The launcher runs it where it is, and never changes or deletes it.

### Installing the Game

The **Install StarLancer** screen takes the discs:

1. Choose an image of each disc, or drop it on its field. With physical discs, insert disc 1 into a
   drive: it appears by itself. The launcher reads each disc, and says which release it is from, or what
   is wrong with it.
2. Check the folder under **Install in**. By default it is a new folder in `Games`, in your home folder.
   The launcher warns you when the folder already holds files or the game, or when the disk lacks room.
3. Press **Install**. You can use the launcher while it installs.

With one drive, the install asks for disc 2 once disc 1 is done, and goes on by itself once the disc is
read. If you do not have disc 2 at hand, choose to go on without it. The game works without disc 2, but
lacks what is on it, and you can add it later.

You can cancel an install and resume it later, now or at the next start. When an install succeeds, its
last screen offers a shortcut on the desktop that starts the game directly.

**Advanced options** are for the few players who need them, such as installing from a release that the
launcher does not know. If the launcher does not recognise your disc, please open an issue on
[OpenReliant](https://github.com/OpenReliant/openreliant/issues) and say which release you have: the
launcher's screen gives a link with what it found.

On Linux, the launcher can't read a disc that the system has not mounted. Open the disc in your file
manager first.

#### Adding to the Game Later

**Discs and text**, on the home screen, adds what the installed game lacks: disc 2, or a fan
translation of the game's text. Your settings, mods and saved games stay as they are. To go back to the
original text, you need disc 1 again, from the release you installed.

### Playing

The home screen shows the game and **Play**. By default the launcher minimises itself while the game
runs, and comes back when the game ends. If the game stops with an error, the launcher shows the reason,
with a button to open a report of the crash and one to report the problem to OpenReliant.

The game goes on if you close the launcher. A launcher that you open later waits for that game to end.

To start the game without stopping at the home screen, turn on **Start the game right away** in the
launcher's settings, or start the launcher with `--play`, as the shortcut on the desktop does. A screen
counts down 3 seconds first, with a button to stay in the launcher.

### Settings and Launch Options

**Settings**, on the home screen, has all of the game's settings. The launcher saves them as you change
them, in the game's own `starlancer.ini`. It keeps the lines it does not know and the order of the file,
so the game also works without the launcher.

**Launch options**, on the home screen, are the options OpenReliant starts with. The options under
**Every start** are saved, and the options under **Next start only** are for one start. The same screen
asks OpenReliant which controllers it sees, and which of the game's missions load.

### Mods

**Mods**, on the home screen, lists the mods in the game's `mods` folder, as the game reads them:

- Turn mods on and off and change their load order, then press **Apply**. Nothing changes until you do.
  The launcher asks what to do with your changes if you play or close before that.
- **Add mod** adds a mod from a folder or an archive. You can also drop it on the window.
- **Remove** takes a mod out of the folder.
- The screen says why a mod does not load: an archive the game can't open, a newer engine that the mod
  needs, a checksum that does not match, or a mod that it needs and that is missing.

**Get mods** opens the catalogue, with the mods that the mod repositories offer, to install and update.
**Repositories** sets which repositories the launcher reads, and in which order. Without a choice, the
launcher reads the official one, as the game does.

The launcher never runs a file from a mod.

### OpenReliant Versions

The launcher looks for a newer OpenReliant when it opens, and shows **Update to** next to **Play** when
there is one. **Versions**, at the bottom of the home screen, lists the versions on your computer. There
you can use another version, go back to an older one after an update, remove a version, or
**Check for updates**.

An installation can also stay on one version, which updates do not change. Choose the version under the
engine's line on the home screen, and choose **Follow updates again** to undo it.

When a game comes with its own copy of OpenReliant, the launcher asks who looks after it. Either the
launcher keeps a copy of its own and updates it, or it uses the one that is there, which you update
yourself.

### Several Installations

The launcher keeps a list of installations. **Change**, next to the game's folder on the home screen,
opens **Installations**. The installation that you pick there is the one that **Play** and the other
screens use. You can also:

- **Duplicate** an installation, for example to try mods on a copy.
- **Copy elsewhere**, to move it to another folder or disk.
- **Find it**, when its folder has moved.
- **Remove from list**, which leaves its files where they are.
- **Delete files**, which deletes the folder and everything in it, saved games included. The launcher
  only offers this for a game that it installed or copied itself.

### Launcher Settings

**Launcher settings**, at the bottom of the home screen:

| Setting | Description |
|---|---|
| When the game starts | Keep the launcher open, minimise it, or close it while the game runs. A closed launcher comes back only to say why the game stopped with an error |
| Start the game right away | Start the game a few seconds after the launcher opens, when everything is ready |
| Check for updates | Of OpenReliant, the mods and the launcher. When off, the launcher connects only when you ask it to |
| Install engine updates automatically | Install updates of OpenReliant without asking first |
| Offer pre-releases of the engine | Offer the versions of OpenReliant that are still being tested |
| Older engine versions to keep | The versions to go back to. The others are removed after an update |

**About** shows the launcher's version and the licences of its libraries and fonts, and says when a
newer launcher is out.

### Command-Line Options

| Option | Description |
|---|---|
| `--play` | Start the game as soon as it is ready, as the shortcut on the desktop does |
| `--version` | Print the version |
| `--help` | List all the options, including those for development |

### The Launcher's Files

The launcher keeps its own files in the folder that your system gives each user for them, never next
to its program:

| System | Folder |
|---|---|
| Windows | `%APPDATA%\OpenReliant\Launcher` |
| macOS | `~/Library/Application Support/OpenReliant/Launcher` |
| Linux | `~/.local/share/OpenReliant/Launcher` |

This folder holds the launcher's settings, the list of installations, the versions of OpenReliant that it
downloaded, and its logs. The games are where you installed them, with their settings and mods in their
own folders, as the game keeps them.

To start again from nothing, close the launcher and delete this folder. Your games stay where they are,
and you can add them again as games that are already installed.

Only one launcher runs at a time. If you start a second one, it brings the window of the first one to
the front. If the first one does not answer, the second one says so and exits.

### What the Launcher Never Does

- It never ships any file of the game. You bring your own discs or your own installed game.
- It never runs a file from a disc or from a mod.
- It never deletes a folder that it did not make.
- It never asks for administrator rights, keeps no statistics, and has no account.
- It downloads over HTTPS only, downloads OpenReliant only from its official repository, and checks
  each download against its checksum before it uses it.

---

## Bugs & Feedback

Open an [issue](../../issues/new) for a problem with the launcher itself. For a problem with the game,
open an issue on [OpenReliant](https://github.com/OpenReliant/openreliant/issues) instead.

Please attach `launcher.log`, from the launcher's folder ([The Launcher's Files](#the-launchers-files)).
It has a line for each start, download, install and game, and for each problem that the launcher showed
you. **Open log**, next to a problem, opens it. For a game that stopped with an error, the `logs` folder
keeps the last 10 crash reports, and **Report** opens OpenReliant's page to report it.

---

## Building from Source

To build the launcher, you need [Zig 0.17.1](https://ziglang.org), on Linux, macOS or Windows:

```bash
zig build --release=safe
zig-out/bin/openreliant-launcher
```

The first build downloads the libraries listed in `build.zig.zon`, so it needs a network connection.
`zig build run` builds the launcher and starts it, and `zig build test` runs its tests.
`-Dtarget=x86_64-linux-gnu` builds for another system. Windows and Linux builds can be made from
Windows too, but macOS builds need a Mac, because SDL needs its SDK.

[CONTRIBUTING.md](CONTRIBUTING.md) gives the workflow to work on the launcher.
[docs/architecture.md](docs/architecture.md) describes how it is put together, and
[docs/releases.md](docs/releases.md) the builds and the releases.

---

## AI Disclosure

The launcher uses AI coding tools to work faster on the implementation. They are a tool, not the
author. The maintainer directs the work, and reads and approves every change.

- Each change comes with tests and documentation, and passes the same checks and review as any other
  change.
- Tests build their inputs by hand, and never use the game's files.
- [CONTRIBUTING.md](CONTRIBUTING.md) and [AGENTS.md](AGENTS.md) set the rules for people and coding
  agents alike.

We expect the same care from every contributor. You can use AI tools, but you are responsible for every
line you submit: understand it, test it, and make sure it meets the project's standards.

---

## License

- Source code is licensed under the [Mozilla Public License 2.0](LICENSE), as OpenReliant is.
- The libraries and fonts in the program keep their own licences. Each release archive holds them as
  `LICENSE-*.txt`, and the **About** screen shows them.
