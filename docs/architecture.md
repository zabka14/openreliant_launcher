# How the launcher is put together

The launcher is one Zig program on SDL3 and Dear ImGui. `src/main.zig` reads the command line
(`src/cli.zig`) and runs the window's frames, and `src/app.zig` holds the launcher's state and its
current screen.

## The parts

| Folder | Part | May import |
|---|---|---|
| `src/core/` | The core | the core |
| `src/games/` | The games | the games, the core |
| `src/ui/`, `src/screens/` | The interface | the interface, the core, Dear ImGui |
| `src/platform/` | The platform | the platform, SDL3 |
| the files in `src/` | The program, which puts the parts together | everything |

The standard library is open to all of them. The core does its work with files, other programs and
the network through the `std.Io` it is given.

`src/architecture.zig` checks these rules on the sources, as part of `zig build test`. It fails when:

- an import goes to a part it may not reach;
- a word of a game's own, listed in `own_words` in its description, appears outside `src/games/`,
  comments included;
- a screen, a widget or `src/app.zig` holds words of its own;
- a file is missing from `src/tests.zig`, which would leave its tests out.

## Adding to it

- **A screen** is a file in `src/screens/` and a line in `Screens` (`src/screens/screens.zig`). It is
  a struct that keeps its state between frames, with a `draw` that takes a `View`: what the program
  gives a screen, and where a screen asks for what it can't do itself, such as opening another one.
- **A game** is a file in `src/games/` and a line in `modules` (`src/games/registry.zig`).
- **A file** of any kind is also a line in `src/tests.zig`.
- **A choice of a file or a folder** is a value in `Pick.What` (`src/screens/view.zig`): a screen sets
  `view.pick`, and `App.picked` (`src/app.zig`) does something with the path the player chose.
- **Something that can go wrong** is a field in `Problem` (`src/core/problem.zig`), with its text in
  `strings.problems`.
- **Words** go in the group of their screen in `src/core/strings.zig`. A value in a text has a named
  place, such as `{version}`, which `strings.fill` puts in.

## What the launcher knows

`src/core/launcher.zig` holds the launcher's state without its window: what the player picked, the
game while it runs, and the last problem. The screens show it. `App.update` lets it take in what its
jobs sent at each frame, and while the window is minimised.

`src/core/game.zig` says what the launcher asks of a game: its name, its engine, whether a folder
holds it, and what the engine is given to play it. `src/games/` answers for each game.

| File | Holds |
|---|---|
| `src/core/engines.zig` | What the launcher knows of an engine, with the oldest version it drives; the engines on this machine; asking a program for its version |
| `src/core/library.zig` | The installations, and the one the launcher shows |
| `src/core/condition.zig` | What an installation's folder is like: whether the game is there, and can write there |
| `src/core/state.zig` | The states of an installation, what each offers, and its words |
| `src/core/copy.zig` | Copying a game's folder into a new one |
| `src/core/disk.zig` | The room left on a disk |
| `src/core/launch.zig` | Starting the game, and how it ended |
| `src/core/process.zig` | Running another program with no console window and nothing on its standard input |

An engine is `managed` when it is in the launcher's own folder, and `external` when the player
picked its program: the launcher runs it where it is, and never changes or deletes it. A program is
run to ask for its version only when its name starts with the engine's, and is refused when it
answers anything else, or a version older than the oldest the launcher drives.

Nothing is changed in the folder the player picks. When it doesn't hold the game and a folder directly in it
does, the launcher takes that one.

The game goes on when the launcher closes. What the engine writes to its standard error goes to a
file, since the reason a game stopped isn't always in the engine's log.

## The states of an installation

Nothing keeps an installation's state. `Launcher.init` starts a job that looks at every folder of the
list and asks every engine again, and `State.of` works the state out from what it found, the first
line that fits:

| State | When | What it offers |
|---|---|---|
| Not found | The folder is gone, or the game isn't directly in it any more | Find it, remove from the list, and open the folder where there is one |
| Incomplete | An install into the folder didn't end: the entry has the mark `Incomplete` | Open the folder, remove from the list |
| Not writable | A file can't be made in the folder | Copy elsewhere, Play, open the folder |
| No engine | None was chosen, or its program is gone, too old, or something else now | Choose the engine, open the folder |
| Ready | | Play, open the folder |

`Launcher.state` is null until the job has looked at what decides it, and Play waits for that. When the
folder of an install that stopped lacks files, the installation is incomplete, not lost.

- **Writing** is tried by making a file with a random name in the folder and removing it at once, which
  a cancel can't interrupt. The game runs from a folder it can't write to, but keeps no settings, saves
  or mods, so Play stays there after the copy.
- **An external engine** is asked for its version again, since the player may have replaced its program.
  A new version is kept in the settings. A managed engine only has to be there.
- **`Incomplete`** is for the install to set before it starts (`Library.New.incomplete` or
  `Library.setIncomplete`), and to take off once it has succeeded.
- **Finding it** gives the installation another folder and keeps the rest. It then counts as a folder
  the launcher didn't make.
- **Removing** takes the entry out of the settings and leaves the files alone.

## Copying a game

`src/core/copy.zig` is a job that copies a folder into a new one, which it makes:

- It counts the files, then checks that the disk has room for them and a margin, before it writes
  anything.
- The copy never goes over a folder that is there: it takes the next free name, such as `Game 2`.
- The files go two folders down in `<name>.partial`, where looking for a game doesn't find them. The
  copy gets its own name in one step, once it is whole. When it fails or is cancelled, the job removes
  what it made. A launcher that is killed leaves the `.partial` folder, which the player can delete.
- The copies get the rights of new files, so that a game copied from a disc can be written to.
- A link to a file is copied as the file. A link to a folder stops the copy, since it may lead
  anywhere.

After "Copy elsewhere", the installation is in the new folder, and the old one stays as it was.

## Slots

A screen starts a `Page` (`src/ui/page.zig`) with the slots it uses, and puts its controls in them:

| Slot | Holds |
|---|---|
| `title` | The screen's title |
| `text` | What the screen says |
| `content` | What the screen is for, when that isn't text: fields, a list |
| `progress` | How far a long operation is |
| `buttons` | What the player can do |

The screen never places a control in the window. `src/ui/layout.zig` gives each slot its rectangle in
the neutral look, in the design's pixels, and another look can give its own. The design is for a
window of 960 by 600. `gui.px` scales the design's pixels to the display.

## Long operations

What takes time runs in a `Job` (`src/core/job.zig`), on a thread of its own:

- the work sends events, which the interface reads at each frame with `next`;
- work that needs an answer waits in `ask` until the interface calls `answer`;
- `cancel` returns at once, and makes the call the work is waiting in return `error.Canceled`.

The window waits for the system's events when nothing happens. `window.wake`, given to a job, makes
it draw a frame when the job has something to say.

## The launcher's files

`src/core/data_folder.zig` names what the launcher keeps in its data folder. SDL gives the folder of
the user (`src/platform/user_folder.zig`).

| Name | Holds |
|---|---|
| `launcher.ini` | The settings |
| `launcher.log` | The launcher's own log. Not written yet |
| `logs/game-errors.txt` | What the engine wrote to its standard error the last time the game ran |
| `engines/`, `downloads/`, `cache/`, `games/` | Named for later, and not made yet |

`src/core/settings.zig` reads `launcher.ini` and writes it, through a temporary file that then takes
its place. `src/core/ini.zig` changes the lines of the keys that change and leaves the others as they
are, so that a version of the launcher keeps the keys it doesn't know. A file that is there but can't
be read is never written over.

The settings have these sections:

| Section | Keys |
|---|---|
| `[Launcher]` | `Installation`: the id of the installation shown. `Engine`: the id of the engine chosen last, which a new installation gets |
| `[Installation <id>]` | `Game`, `Folder`, `Name`, `Engine` (an engine's id), `Made`: `yes` when the launcher made the folder, otherwise `no`, and `Incomplete`: `yes` from before an install starts until it has succeeded |
| `[Engine <id>]` | `Engine` (its description's id), `Kind` (`managed` or `external`), `Program` (its path) and `Version` |

An entry that this version doesn't understand stays in the file, and its id isn't given again.

## Tests that run a program

The tests run a stand-in in place of the engine, `src/core/stand_in_program.zig`, which the build
makes for them alone. `stand_in.Program` (`src/core/stand_in.zig`) puts a copy of it in a temporary
folder and gives it its replies: what it writes, its exit code, and whether it stays running.

## Drawing

Dear ImGui draws through SDL's renderer, which uses the graphics system the machine has, and draws in
software where there is none.
