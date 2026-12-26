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
- **Words** go in the group of their screen in `src/core/strings.zig`. A value in a text has a named
  place, such as `{version}`, which `strings.fill` puts in.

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
| `engines/`, `downloads/`, `cache/`, `logs/`, `games/` | Named for later, and not made yet |

`src/core/settings.zig` reads `launcher.ini` and writes it, through a temporary file that then takes
its place. `src/core/ini.zig` changes the lines of the keys that change and leaves the others as they
are, so that a version of the launcher keeps the keys it doesn't know. A file that is there but can't
be read is never written over.

## Drawing

Dear ImGui draws through SDL's renderer, which uses the graphics system the machine has, and draws in
software where there is none.
