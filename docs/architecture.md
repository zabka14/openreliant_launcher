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
- **A way to add an installation** is a field of `Add` (`src/screens/add.zig`), with its words and what
  it asks for. Every screen that offers the ways has its button then.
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
| `src/core/held.zig` | Files that a running program holds, which tell that it still runs |
| `src/core/crash.zig` | What is kept when the game stops with an error |
| `src/core/instance.zig` | One launcher at a time on a data folder |
| `src/core/process.zig` | Running another program with no console window and nothing on its standard input |

An engine is `managed` when it is in the launcher's own folder, and `external` when the player
picked its program: the launcher runs it where it is, and never changes or deletes it. A program is
run to ask for its version only when its name starts with the engine's, and is refused when it
answers anything else, or a version older than the oldest the launcher drives.

Nothing is changed in the folder the player picks. When it doesn't hold the game and a folder
directly in it does, the launcher takes that one.

## The installation shown

`Launcher.installation` is the one place that says which installation is selected. Play, and each
screen about an installation, asks it at every frame. `Launcher.select` makes it another one, and
`Launcher.shownChanged` runs each time it is another one or in another folder: what the launcher keeps
about the installation shown is read again there.

The selection stays while the game runs, and while a folder, an engine or a copy is worked on, since
those are about the installation shown.

At the start, the launcher shows the installation played last: the last one whose game Play started.
Before any was played, or once that one is off the list, it shows the one shown last.

The home screen shows the installation and its Play button. "Change" opens the list
(`src/screens/library.zig`), which gives each installation's name, folder and state. Under the one
selected are its buttons: rename it, open its folder, and take it off the list. What its state asks for,
such as finding a folder again, is on the home screen.

A new installation is named after its game, with a number where that name is taken. The player can give
two installations the same name: the folder tells them apart.

## While the game runs

`Launcher.gameRuns` is the one place that says whether the game runs. While it does, the launcher
starts no other game and changes neither the folder nor the engine. Whatever writes the game's files
or changes an engine asks it first.

The window minimizes once the game has started, and comes back when it ends. `App.while_playing` can
also make it stay or close. The launcher learns of both moments from `Launcher.takeTurn`.

The game goes on when the launcher closes. The launcher gives it a file to hold, `game.running`, and
one that is opened later finds the file held and waits for the game to end. The system lets go of
the file when the game ends, however it ends, so there is no process id to mistake for another's. On
Windows the file is open without letting others write to it, and elsewhere it has a lock that the
game shares. This has limits:

- a launcher opened during the game doesn't learn how it ended, so it keeps nothing after a crash;
- the launcher doesn't know of a game started without it, or by a launcher with another data folder;
- **Unverified:** a data folder on a network disk may not keep the lock once the launcher closes.

What the engine writes to its standard error goes to a file, since the reason a game stopped isn't
always in the engine's log. When the game ends with anything but success, the launcher shows the
engine's reason and sets one file aside in `logs/`: how the game ended, the last 64 KiB of its
standard error, and its log, of which it takes the last 8 MiB. It keeps the last 10 of these files.
A log older than the run is left out. The home screen then has a button that opens the file, and one
that opens the page to report a problem, both from the engine's description. Nothing outside the
launcher opens without a click.

## One launcher at a time

The launcher holds `launcher.lock` in its data folder while it runs. Launchers with different data
folders don't meet, and one that crashed leaves nothing in the way. A second start makes
`launcher.call`; the launcher that runs takes the file away and shows its window, and the second one
exits. If the first one closes in the meantime, the second takes its place. If it doesn't answer in
5 seconds, the second gives up. Some systems don't let a program bring its window to the front, and
only mark it as asking for attention.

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
  or mods, so Play is still offered.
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
| `launcher.lock` | Nothing. Held by the launcher while it runs |
| `launcher.call` | Nothing. There while a second start asks for the window of the first |
| `game.running` | Nothing. Held by the game while it runs, and there after |
| `logs/crash-<date>-<time>.txt` | What was set aside when the game stopped with an error, named after the time in UTC |
| `logs/game-errors.txt` | What the engine wrote to its standard error the last time the game ran |
| `engines/`, `downloads/`, `cache/`, `games/` | Named for later, and not made yet |

`src/core/settings.zig` reads `launcher.ini` and writes it, through a temporary file that then takes
its place. `src/core/ini.zig` changes the lines of the keys that change and leaves the others as they
are, so that a version of the launcher keeps the keys it doesn't know. A file that is there but can't
be read is never written over.

The settings have these sections:

| Section | Keys |
|---|---|
| `[Launcher]` | `Installation`: the id of the installation shown last. `Played`: the id of the one played last. `Engine`: the id of the engine chosen last, which a new installation gets |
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
