# Contributing to OpenReliant Launcher

OpenReliant Launcher gets [OpenReliant](https://github.com/OpenReliant/openreliant), installs the
game from the player's own discs, and starts it. It follows OpenReliant's conventions for its Zig,
its documentation and its history, as OpenReliant's
[CONTRIBUTING.md](https://github.com/OpenReliant/openreliant/blob/main/CONTRIBUTING.md) gives them.
This guide gives what is the launcher's own, and is written for people and coding agents alike:
`AGENTS.md` and `CLAUDE.md` point agents here.

## Getting started

- Install [Zig 0.17.1](https://ziglang.org). The first build fetches the libraries `build.zig.zon`
  names, and builds the C and C++ ones.

  ```bash
  zig build                              # build the launcher, in zig-out/bin
  zig build run                          # build it and start it
  zig build test                         # run the tests
  zig build check -fincremental --watch  # report compile errors moments after a save
  ```
- Try the launcher on a folder of its own, so that your own settings stay as they are:
  `zig build run -- --data-dir <folder>`.
- Check how a screen looks without opening a window. The picture is the same on every display:

  ```bash
  zig-out/bin/openreliant-launcher --screenshot home.png --screen home
  ```

  `--size 640x480` and `--scale 2` draw it in another window and on another display. `--help` lists
  the options.
- Install the pre-commit hook once. It keeps the game's files out of the repository:

  ```bash
  printf '#!/bin/sh\nexec scripts/check-files.sh --staged\n' > .git/hooks/pre-commit
  chmod +x .git/hooks/pre-commit
  ```
- Bring your own copy of the game to try an install
  ([installation guide](https://github.com/OpenReliant/openreliant/blob/main/docs/guide/installation.md)).

## Working on an issue

Every change beyond a trivial one has an issue, and its pull request closes it.

1. Read the issue together with its comments: `gh issue view 6 --comments`. Read the issues that
   block it too, and start only once they are closed.
2. Work on one issue at a time, on its own branch.
3. Give anything you find and leave for later an issue of its own, under the milestone it belongs
   to, and link it from the code where the gap is.

## How the launcher is put together

The launcher is a Zig program on SDL3 and Dear ImGui, like OpenReliant Editor. It has four parts:

| Part | What it does | Depends on |
|---|---|---|
| The core | What the launcher asks of a game, the engines, the list of installations, the steps of an install, starting the game. No interface | nothing |
| The games | One description for each game, and the list of games | the core |
| The interface | The theme, the widgets and the screens, which show what the core gives them | the core, Dear ImGui |
| The platform | The window, the system's dialogs, the drives, other programs, the network | SDL3, the standard library |

The core never imports a game or the interface, and the interface never imports a game.
`src/architecture.zig` checks it, as one of the tests. [docs/architecture.md](docs/architecture.md)
describes the parts, and how to add a screen or a game.

### Games come from their description

OpenReliant will play other games than StarLancer, so the launcher never names a game, its discs or
its files outside the games part. The screens ask the game's description for its name, its media,
its options and its settings. Adding a game is one file in the games part and one line in the list
of games.

The data is plural and the screen is singular: the launcher keeps a list of games, of engines and
of installations from the start, and shows one of each until there are more. A screen that chooses
among several is added when there are several.

### The engine is another program

The launcher downloads OpenReliant and runs it. It doesn't link OpenReliant's code, so that the
version that installs the game is the version that plays it. What the launcher knows about the
game's discs and files stays as small as it can, and goes away where OpenReliant can answer
itself.

### The launcher writes the files the game reads

The launcher has no format of its own for the game's settings or mods. It reads and writes the
files the game already reads, such as `starlancer.ini` and the `mods` folder, so that the game's
own screens and the launcher always agree, and the game still works without the launcher.

- Change only what the player changed. Keep the keys and sections you don't know, and the file's
  order and layout.
- Write a file to a temporary file first, then put it in place.

### What the launcher never does

- **It ships nothing of the game.** The player brings their discs or their installed game. The
  look of the original installer, where the launcher takes it, is read from the player's own disc.
- **It never runs a file from a disc or a mod.**
- **It never deletes a folder it didn't make.**
- **It never asks for administrator rights, keeps no statistics, and has no account.**
- **It downloads over HTTPS only**, an engine only from the repository declared for it, and checks
  what it downloads against its checksum before using it.

### Simple first

The default path asks the player as little as it can. Everything else sits behind an advanced
link. A long operation runs apart from the interface, shows where it is, and can be cancelled. An
error says what happened, why, and what the player can do.

### Text on screen

Labels and short fragments rather than sentences. Every word the launcher shows comes from one
table of strings, `src/core/strings.zig`. The text on screen uses American spelling, as OpenReliant's
screens do; docs and comments use British spelling.

## Writing Zig

Write idiomatic Zig 0.17, as OpenReliant's guide describes: name every number, give an id space an
`enum` and switch over it exhaustively, use tagged unions for variants and optionals for "none",
check invariants with `comptime`, and share code rather than copy it. The standard library changes
between releases, so check the installed `lib/std` for an API.

Add `test` blocks next to the code in the same change, with inputs built by hand so that they run
without the game's files, without a window and without a network. The core is tested with a
stand-in game that plays a list of events, and what drives OpenReliant with a stand-in program that
replays recorded output.

## Documentation

Document what the launcher does under `docs/`, in plain, present-tense reference style. Call the
engine OpenReliant and the original game StarLancer. Mark open points plainly with **Unknown:** or
**Unverified:**. The project's text uses colons, commas, parentheses or a second sentence in place
of em and en dashes, which `scripts/check-files.sh` refuses.

## Checks

Before you open a pull request, run:

```bash
zig fmt --check build.zig build.zig.zon src
zig build test
scripts/check-files.sh
```

The last one checks that nothing from the game, and no em or en dash, is in the repository. Each push
runs the same checks on Windows, Linux and macOS, and packs the archives of a release
([docs/releases.md](docs/releases.md)).

## Commits and pull requests

The rules on branches and pull requests apply once a first version of the launcher is in place.
Until then, changes can go straight to `main`.

- Branch from `main` (`feat/engine-download`, `fix/...`, `docs/...`) and open a pull request.
  `main` changes only through squash-merged pull requests.
- Title the pull request in [Conventional Commits](https://www.conventionalcommits.org) form:
  `feat: the launcher downloads OpenReliant`. `feat` is for what a player gets, `fix` for a bug
  fixed, and `docs`, `refactor`, `test`, `perf`, `build`, `ci` and `chore` for the rest.
- Keep the body short: what changed and what is left, a few lines each. End it with `Closes #N` for
  each issue it finishes.
- Commit messages explain why the change exists.
- The repository holds the launcher. The game's files, and everything extracted or derived from
  them, stay out: the pre-commit hook and `scripts/check-files.sh` see to it.
