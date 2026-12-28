# How the launcher is put together

The launcher is one Zig program on SDL3 and Dear ImGui. `src/main.zig` reads the command line
(`src/cli.zig`) and runs the window's frames, and `src/app.zig` holds the launcher's state and its
current screen.

## The parts

| Folder | Part | May import |
|---|---|---|
| `src/core/` | The core | the core |
| `src/games/` | The games | the games, the core |
| `src/ui/`, `src/screens/` | The interface | the interface, the core, Dear ImGui, the licences the build puts together |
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
  it asks for. Every screen that offers the ways has its button then. The first screen asks for them as
  answers to its question, and doesn't compile until one of its answers leads there (`src/screens/first.zig`).
- **A game** is a file in `src/games/` and a line in `modules` (`src/games/registry.zig`).
- **A setting of a game** is a line in the list its description gives, with the section and the key the
  game's file has it under. The settings screen draws it as it is. For StarLancer the list is in
  `src/games/starlancer_settings.zig`, to be read again at each release of OpenReliant.
- **A launch option of a game** is a `launch_options.Option` in the list its description gives, and a line in the
  game's `arguments`, which makes the engine's command line.
- **Something the engine can list**, such as the controllers it sees, is a line in the description's
  `listings`: its button is then on the launch options' screen.
- **A file** of any kind is also a line in `src/tests.zig`.
- **An option of an install** is a line in the list the game's description gives, with what it asks for
  (`Option.What` in `src/core/options.zig`). The options' screen draws it as it is.
- **A choice of a file or a folder** is a value in `Pick.What` (`src/screens/view.zig`): a screen sets
  `view.pick`, and `App.picked` (`src/app.zig`) does something with the path the player chose.
- **Something that can go wrong** is a field in `Problem` (`src/core/problem.zig`), with its text in
  `strings.problems`. `Problem.title` says whether it stops the player ("What goes wrong").
- **Words** go in the group of their screen in `src/core/strings.zig`. A value in a text has a named
  place, such as `{version}`, which `strings.fill` puts in.

## What the launcher knows

`src/core/launcher.zig` holds the launcher's state without its window: what the player picked, the
game while it runs, and the last problem. The screens show it. `App.update` lets it take in what its
jobs sent at each frame, and while the window is minimised.

`src/core/game.zig` says what the launcher asks of a game: its name, its engine, the media it is
installed from, what a file or a folder is, what the engine is given to play it, the options the player
can start it with, the settings the player can change, and how it keeps its mods. `src/games/` answers
for each game.

| File | Holds |
|---|---|
| `src/core/engines.zig` | What the launcher knows of an engine, with the oldest version it drives; the engines on this machine; asking a program for its version |
| `src/core/system.zig` | The version of the system, for what needs a recent one |
| `src/core/beside.zig` | The engine that comes with an installed game: finding its program |
| `src/core/library.zig` | The installations, and the one the launcher shows |
| `src/core/game_settings.zig` | The game's own settings file: reading it, and changing it safely |
| `src/core/profile.zig` | The form of that file, with the game's own rules |
| `src/core/sheet.zig` | What the settings are, from that file and the game's description, and what each choice of the player changes in it |
| `src/core/field.zig` | Something the player can set, as data |
| `src/core/launch_options.zig` | What an installation is started with: the options, which are chosen, and how long they last |
| `src/core/words.zig` | Splitting what the player types into arguments, or into names |
| `src/core/listing.zig` | Asking the engine to list something, and its answer as text |
| `src/core/mods.zig` | The mods in a game's folder: finding them, reading them, comparing an archive with its checksum file; the job that does it, and the one that reads a picture |
| `src/core/mod_manifest.zig` | What a mod says of itself, and the version of the engine it needs |
| `src/core/mod_order.zig` | Which mods are on, their order, why one won't load, which replace files of others, and the lines to write |
| `src/core/mod_list.zig` | The mods of one installation as shown, with the changes that aren't applied |
| `src/core/catalogue.zig` | The catalogue of mods: the repositories in the game's settings, reading their lists and their pictures, and what can be done with each mod |
| `src/core/repository_list.zig` | Changing which repositories a game reads: what each change writes, and why one can't be added |
| `src/core/mod_catalogue.zig` | The catalogue as shown: what was read for the installation shown, and the pictures on the screen |
| `src/core/hog.zig`, `src/core/refpack.zig` | Reading a mod's archive, and the compression of the files in it |
| `src/core/png.zig` | Reading a picture |
| `src/core/condition.zig` | What an installation's folder is like: whether the game is there, and can write there |
| `src/core/state.zig` | The states of an installation, what each offers, and its words |
| `src/core/discs.zig` | What the player gives to install the game from, a field for each medium |
| `src/core/options.zig` | The options of an install, as data, and what the player set them to |
| `src/core/drives.zig` | The game's discs that are in the machine's drives |
| `src/core/destination.zig` | The folder to install a game in: what is there, whether it can be written to, the room on its disk |
| `src/core/install.zig` | An install as a job: what a game's description tells of it, and its log |
| `src/core/flow.zig` | The course of an install, made from those events alone |
| `src/core/kept.zig` | The files kept in the folder of logs: their names, and how many stay |
| `src/core/completion.zig` | What the player gives to add to an installed game |
| `src/core/stage.zig` | Where the files for an installed game are made before they take their places |
| `src/core/copy.zig` | Copying a game's folder into a new one |
| `src/core/leftovers.zig` | The folders of copies that aren't whole yet, named in the settings |
| `src/core/delete.zig` | Deleting a folder the launcher made |
| `src/core/disk.zig` | The room left on a disk, where another disk starts, and moving a folder that another program looks at |
| `src/core/launch.zig` | Starting the game, and how it ended |
| `src/core/download.zig` | Getting an engine: the job that looks for the latest release, fetches it, checks it and gives it to the store |
| `src/core/releases.zig` | What GitHub says of an engine's releases, the names of its archives, and a release's notes as plain text |
| `src/core/updates.zig` | Looking for a newer release, GitHub's last answer, and what a release is to the player |
| `src/core/preferences.zig` | What the player chose for the launcher itself, and the fields its settings screen shows |
| `src/core/own_update.zig` | The launcher's own repository, and looking for a newer version of the launcher |
| `src/core/log.zig` | The launcher's own log: a line for each start, download, install, game and problem told. It holds the paths and reasons that those have, and nothing else of the player's. Past 256 KiB, its older half goes |
| `src/core/store.zig` | The engines the launcher keeps: adding one from its archive, wherever the archive comes from, and removing one |
| `src/core/archive.zig` | Unpacking a `.zip` or a `.tar.gz` |
| `src/core/tar.zig` | Reading the entries of a tar |
| `src/core/fetch.zig` | Fetching a file over HTTPS |
| `src/core/held.zig` | Files that a running program holds, which tell that it still runs |
| `src/core/crash.zig` | What is kept when the game stops with an error |
| `src/core/instance.zig` | One launcher at a time on a data folder |
| `src/core/process.zig` | Running another program with no console window and nothing on its standard input, and stopping it with all it started |

An engine is `managed` when it is in the launcher's own folder, and `external` when the player
picked its program: the launcher runs it where it is, and never changes or deletes it. A program is
run to ask for its version only when its name starts with the engine's, and is refused when it
answers anything else, or a version older than the oldest the launcher drives.

Nothing is changed in the folder the player picks. When it doesn't hold the game and a folder
directly in it does, the launcher takes that one.

## The first start

Until there is an installation, the home screen asks one question, where the game is
(`src/screens/first.zig`). The answers are disc images, discs in a drive, and a game that is already
installed. The first two open the install screen, which then speaks of what the player has, and the third
opens the system's dialog. Each leads to Play without coming back to the question.

The engine is prepared meanwhile. `src/screens/engine_line.zig` tells it in one line, here, on the install
screen and on the home screen: how far the download is, or that the engine is missing, with links to use a
file the player has, to download it, and to cancel.

The player doesn't have to wait for it. `Launcher.installStart` says whether an install can start `now`,
`later`, once what is on its way is there, or `never`, when something is missing that only the player can
give. `Launcher.install` then waits (`install_waits`), and `Launcher.update` starts it as soon as it can.
It also waits for the discs to be read. It stops waiting when a disc turns out wrong, when the player
cancels or leaves the screen, or when another installation is shown. A download that failed doesn't stop
the wait: the player can still give the engine.

At later starts the home screen shows the installation and Play. The versions, the folder, the launcher's
settings and About are links in one line (`first.drawFooter`).

## What goes wrong

`Launcher.report` makes a `Notice` of a `Problem`. A problem that stops the player has a title
(`Problem.title`), and `src/screens/problem.zig` then takes the place of the current screen. It says what
happened and why, gives a button for each thing the player can do, and has the log and the page to report
it where there is one. Escape, or its last button, goes back to the screen that was there.

| Stops the player | What they can do |
|---|---|
| The engine can't be downloaded, and there is none to use | Try again, or choose a file. When no release is recent enough: choose a file, or see the releases |
| The version the installation stays on is gone, and it isn't on the computer | Choose a file, or follow updates again |
| The install failed, or nothing could be added to the game | Try again |
| The game ended with an error | Play again |
| The game's program can't be started | Choose the engine, or download it |
| A copy or a deletion failed | Go back |

The others have no title, and the current screen shows their text: a folder that isn't the game's, for
one, since the player is where another is picked.

The engine's download has no log.

## The keyboard

Each page is an ImGui window of its own (`shown` in `src/ui/page.zig`), so that the keyboard starts at the
top of a screen that was just opened, or on its main button. Before the player goes from control to
control, Enter presses the button that has `ButtonOptions.enter`: Play, and the first button of a problem.
A button that takes something away never has it.

## The installation shown

`Launcher.installation` is the one place that says which installation is selected. Play, and each
screen about an installation, asks it at every frame. `Launcher.select` makes it another one, and
`Launcher.shownChanged` runs each time it is another one or in another folder: what the launcher keeps
about the installation shown is read again there.

The selection stays while the game runs, and while a folder, an engine or a copy is worked on, since
those are about the installation shown. A download lets the player go on: its engine goes to the
installation that was shown when it started.

At the start, the launcher shows the installation played last: the last one whose game Play started.
Before any was played, or once that one is off the list, it shows the one shown last.

The home screen shows the installation and its Play button. "Change" opens the list
(`src/screens/library.zig`), which gives each installation's name, folder and state. Under the one
selected are the choice of its engine's version and its buttons: rename it, duplicate it, open its folder, take it off the list, and delete its
files where the launcher made the folder. What its state asks for,
such as finding a folder again, is on the home screen.

A new installation is named after its game, with a number where that name is taken. The player can give
two installations the same name: the folder tells them apart.

## Downloading the engine

When it opens without an engine, and the player lets it go on the network, the launcher downloads the
latest release for its system and architecture. The player can go on meanwhile, cancel it, or pick an
engine that is already on the machine, which stops the download. Without a network the launcher says
so, and that choice stays.

An engine's description names its repository on GitHub, and the launcher takes no file from
elsewhere. A release of an engine has one archive for each target, and one file with their SHA-256
digests:

| File | Name |
|---|---|
| Archive | `<program>-v<version>-<system>-<architecture>`, then `.zip` for Windows and `.tar.gz` for the others |
| Checksums | `<program>-v<version>-sha256sums.txt` |

The archive holds one folder of the same name. The launcher asks GitHub for the latest release, which
is never a pre-release. With the preference `Prereleases` it asks for the last 20 of any kind, and takes the
highest version. The latest release can be older than the oldest version the launcher drives, or be
out before its files are: the launcher then says so, and fetches nothing. Nothing is installed
unchecked.

The digests come from the same place as the archive. They tell a damaged download, and not a
repository that someone else took over: the releases aren't signed.

### An archive the player has

The dialog that picks the engine takes its program or an archive of a release. `Launcher.pickEngine`
tells them apart: a file is an archive when its first bytes say so, or when its name ends with `.zip`,
`.tar.gz` or `.tgz`, so that a damaged archive is called damaged. The player can rename the archive,
since the version and the target are read from the name of the folder in it. Its engine is then
`managed`, like one that was downloaded, and the player can delete the archive.

A download goes on while an archive is checked, and stops only once the engine is added: an archive
that is refused costs nothing. A download that was cancelled holds back neither the archive nor Play,
even when it takes long to end.

Once the engine is added, the launcher compares the archive with the official one of its version,
when it may go on the network by itself (the "check for updates" preference). It asks GitHub for the
release of that version, reads its `-sha256sums.txt`, and looks for the digest of the archive by its
official name for this system, since the player may have renamed theirs. The engine is used whatever
comes of it, since the player may have built it:

- **It matches.** The launcher's log says so, and nothing is shown.
- **It differs.** A problem that doesn't stop anything says that the file isn't the official archive
  of that version: it is damaged, or was changed. The player downloads it again, unless they built it.
- **It can't be compared.** The network fails, or the release or its digest for this system isn't
  there. A problem that doesn't stop anything says so, with the reason.

Without the preference, or without a network, the archive isn't compared and nothing is shown. What
the launcher checks then is that the archive is whole and that its program answers as the engine.

### The store

`store.add` takes the archive from an open file, so a download and a file of the player's go the same
way. It unpacks the archive in a temporary folder, checks that it holds the engine for this system in
a version the launcher drives, asks the program for its version, and only then moves the folder to
`engines/<engine>/<version>`. An archive that is refused leaves the store as it was. A version that
is there already is replaced, unless its folder holds something else. The folder keeps all that the
archive holds, such as the engine's tools beside its program.

Several jobs can use the store at once: each works in a folder of its own in `downloads/`, and only
moving an engine to its place waits for the others. A launcher that is stopped meanwhile leaves its
folders there, and the next download or removal of another launcher deletes them. Their names have a number for
each run of the launcher, which tells them from the ones in use.

### Unpacking

An archive isn't trusted. It is refused as a whole when one of its entries has a path that leaves the
folder, a name that Windows takes for something else (a drive, a device, a name that ends with a dot
or a space), or is a link. It is refused too when it holds more than the caller allows, or when a
checksum in it is wrong. A zip with records of 64 bits, for more than 65534 entries or 4 GB, counts as
too large. The programs can be run once unpacked, which matters on macOS and Linux.

The standard library of Zig 0.17.1 crashes the program on numbers that no real archive has: the
largest sizes in a tar, places past the highest signed number in a zip, and headers of a zip whose
lengths go over 65535 together. `src/core/tar.zig` reads the tar in its place, and
`src/core/archive.zig` checks the zip's numbers before the library uses them.

**Unverified:** that macOS doesn't put the program in quarantine. It does so for what a browser
downloads, and the launcher doesn't ask for it.

### Fetching

`fetch.Network` is what the rest of the launcher asks for a file, and `fetch.Http` is the real one.
A request says how much it takes at most, and can report its progress. It stops when its job is
cancelled, or when nothing comes for 30 seconds, or for what the request says instead. It can also say
how long the whole may take, and that the file must be exactly as long as the limit. A server may send
to another address 5 times. Every address is HTTPS, including those that a server sends to: a repository
of mods may name a file as `http`, which is fetched over HTTPS (`fetch.Reach`). Only what a repository
on the player's own computer names may be on that computer, and be fetched over HTTP. A request names `OpenReliant-Launcher`, and says nothing else of the player or of the
machine.

Two limits come from Zig's standard library. On Windows a search for a server's address can't be
stopped, so a cancelled download ends once the system has given up on it. The player can pick an engine
and play before that, and a launcher that closes doesn't wait for it ("Closing the launcher"). The proxy that a system
sets up isn't used.

## Updating the engine

### Which engine plays

`Launcher.engineOf` is the one place that says which engine plays an installation. The player may
have chosen an external engine for it, whose id is then in its entry, or had it stay on a version.
Otherwise the entry names none, and the installation follows the version in use: one managed version for
each engine, which `Engines.use` sets and `[Versions <engine>]` keeps. That is the latest one installed,
unless the player went back. So an update, or going back, is for every installation that follows. A version that is only added to the list doesn't become the one in use.

The home screen shows the engine of the installation, and under it a link to each engine that it can
be switched to at once, from `Launcher.otherEngines`: the version in use, for an installation with an
external engine, and the external engines that can be used. When the launcher keeps no version, the
link of the first is `Launcher.manageEngine`, which downloads the latest.

### Staying on a version

An installation can stay on one version, for instance a total conversion that needs it. Its entry then
has the version (`Installation.pinned`), and not the id of an engine, so that the version is still known
once it is gone. The list of installations has the choice under the one selected, and the advanced
options have it for the next install (`src/screens/pin.zig`). It is among the managed versions on this
computer.

Going back and staying are two things, and the screens keep their words apart:

| | Going back | Staying on a version |
|---|---|---|
| Whom it is for | Every installation that follows updates | One installation |
| Where | The versions screen, "Go back to" | The list of installations or the options of an install, "Stay on" |
| It ends | With the next version the player asks for | With "Follow updates again" |
| In the code | `Launcher.goBack` | `Launcher.stayOn`, and `Launcher.manageEngine` to end it |

What happens to an installation that stays on a version:

- **An update, going back, or "Use" on the versions screen** changes the version in use for the others,
  even when it is asked for while this one is shown. The home screen says that a newer version is out,
  without a button.
- **Tidying** old versions leaves its version alone, and the one chosen for the next install.
- **Removing its version** is confirmed first, with the names of the installations that stay on it. No
  other version takes its place.
- **Duplicating** it gives a copy that stays on the same version. Moving it or finding it again changes
  nothing.
- **An engine picked for it** by hand, a program or an archive of another version, ends the stay. An
  archive of the same version only puts that version back.
- **The settings and the mods** go by the version it stays on, as `Launcher.sheet` and the list of mods ask
  `engineOf`.

When its version isn't there, the installation is without an engine (`State.no_version`). Nothing is
downloaded by itself. The player can get that version back, which `Launcher.download` asks GitHub for by
its tag and leaves the version in use alone, or follow updates again.

`Launcher.installer` gives the engine that installs: the version chosen in the options, or else the one
that will play the new installation, which doesn't take a stay from the installation shown. An install
that is started again in the same folder keeps the version its installation stays on. The choice is
forgotten once an install has succeeded, as the other options are.

### An engine that comes with a game

OpenReliant's installation guide has the player unpack the archive, and install the game in a folder
inside it. When the player adds an installed game, `beside.find` looks for a file with the engine's
exact name in the game's folder, and in the one above. The first that can be used counts, or else the
first there is.

A program that is found is run to ask for its version, on the same terms as one picked by hand
(`engines.ask`). One that isn't named as the engine isn't run, nor one that:

- is on a CD or a DVD, or on an image of one that the system shows as a disk;
- is in the folder of the mods of an installed game, since it came with a mod.

The launcher says why for one that the player picked, and nothing for one that it found. An external engine
of the list is asked again on these terms at each start.

The installation is added first, as any other. `Launcher.beside` then holds what was found, and the
program shows a question (`src/screens/beside.zig`) in place of the current screen:

| The player's choice | What it does |
|---|---|
| The launcher does it, which is recommended | `Launcher.manageEngine`: the installation follows the version in use, and the launcher downloads the latest when it has none. The program that is there isn't touched, and isn't on the list |
| The one that is there | `Launcher.useBeside`: it becomes the installation's external engine, where it is |

A program that is too old, isn't the engine or can't be started leaves the first choice alone, with
the reason. A player who closes the launcher without an answer has an installation without a choice,
and isn't asked again.

Nothing is asked when the installation is played with that program already, when the launcher keeps
that program itself, or when the program is of no use and an external engine plays the installation.
A game that is on the list already, or is found again in another folder, is asked about only when its
engine can't be used.

### Looking for a newer version

`Launcher.begin` starts a `Look` when the launcher opens with an engine, unless the player turned
`CheckUpdates` off. It holds nothing back: the window is there and the game can be played meanwhile,
and a look that fails shows nothing on the home screen. GitHub's answer is kept in `cache/`, and
stands in when GitHub can't be reached. Once it has answered it isn't asked again until the next
start: a download uses the answer that is there. GitHub is asked again only when the player asks for
it, and only when it didn't answer, or when they have no engine and the answer gave none to install.

`Launcher.offer` gives the newer release there is, and what it is to the player:

| Kind | When | The home screen |
|---|---|---|
| `update` | The launcher can install it | Says so with what it changes, and a button next to Play installs it |
| `left` | The player went back from this version or a later one | Says that they went back, and a button uses the version again |
| `external` | The game is played with an external engine | Says that it exists. The launcher doesn't update that engine |

A release that has no files for this computer yet isn't offered for a managed engine.

The notes come from the network. `releases.readable` makes plain text of them, of 4000 bytes at most,
without links. The versions screen has a button to the release's page, which opens it only in the
repository declared for the engine.

### Installing it

`Launcher.updateEngine` does it from any screen that sets `View.update_engine`, when
`Launcher.canUpdate`. It isn't possible while the game runs, while the engine reads a disc or
installs the game (`Launcher.canChangeEngines`), and the game can't be started or installed until it is
over. Going back and removing a version wait for the same. A version that is in the store already is used at once,
without a download.

`Engine.systems` names the oldest systems that the engine runs on. On an older one the launcher downloads no
engine by itself when it opens, says which system it needs in place of saying that the engine is missing, and
again when an engine can't be started. The player can still download it. **Unverified:** on macOS, and on a
system that is too old.

The launcher never updates without being asked, unless `AutomaticUpdates` is on. Even then it doesn't
for a player who went back, whatever comes out, and it tries once a start.

### Going back and removing

After an update the launcher keeps the version in use and `OlderVersions` older ones, first of all the
one that was in use before. It removes the others, except one that plays an installation, whether that
one follows the version in use or stays on its own.

The versions screen lists the engines on this computer. A button goes back to the version before.
`Engines.use` then notes the version that was left, until the player has one as recent again.

Any version can be removed. For one that plays an installation, the player first confirms, and is told
which version plays next: the latest older one, or else the latest there is. `store.remove` deletes
only the folder that `store.add` makes for the version, once links are followed. When the program is
anywhere else, the version is taken off the list and its files are left alone. A folder that holds
anything but the engine stays, with the version ("Where a game can't go"). An external engine is
only ever taken off the list.

The versions screen has a button that stops a removal (`Launcher.cancelRemoval`). A version that hasn't left
the store then stays whole. One that has is gone all the same.

The launcher doesn't ask before it closes during a removal, since a version is whole or gone at every
moment. Its folder leaves the store in one step, to a folder in `downloads/` where it is deleted. A launcher
that closes takes a version that is gone off the list. One that is killed may leave it there, without its
program, so it can't be used, and can be removed. What it left in `downloads/` goes with the next removal or
download.

## The launcher's own version

`src/core/own_update.zig` names the repository on GitHub that has the launcher, in one place. When the
launcher opens and `CheckUpdates` is on, it asks GitHub for the latest release there, as it does for the
engine, and keeps the answer in `cache/`. A newer version is said on the home screen and in About, with
a button that opens its release page. The launcher neither downloads nor replaces itself. A repository
without a release is nothing wrong: About then says that no newer launcher is out. A failure is only
said in About. Pre-releases of the launcher aren't offered: `Prereleases` is about the engine.

## What goes on the network by itself

`CheckUpdates` is the one switch for all of it. It is read in `Launcher.begin` and where a preference
changes in `Launcher.update`, for the engine and the launcher, and once more in `Launcher.update` for the
catalogue of mods, which is read when the player looks at their mods. Anything new that the launcher
fetches without being asked goes there. Turned off, it stops what the launcher is looking for, and a
download that it started by itself (`Getting.asked`). One that the player asked for goes on, and starts all the
same when it waits its turn (`Launcher.managed_due`). Turned on, the launcher looks at once. Tests start the whole launcher with a stand-in network
and count what it asks for.

## About

The About screen gives the versions, the project's pages and the licence of each library and font in the
program. `addNotices` in `build.zig` lists these licences: it puts each beside the program, and all of
them in the program, so that they can be read when the archive's files are gone.

The launcher keeps no statistics and has no account. It never asks for administrator rights: on Windows
its manifest says so.

## Starting the game right away

With `StartGame`, `Launcher.begin` starts the game by itself when all is in order: an installation is
there and `ready`, and nothing went wrong, is on its way or waits for an answer: the question about an
engine that comes with a game, or a disc that an install asks for. Otherwise the launcher opens as usual
and says what is missing.

The start waits 3 seconds. A screen of its own (`src/screens/starting.zig`) shows them, with a button to
start at once and one to stay in the launcher, and names the options kept for every start, which the game
gets as with Play. The player who wants to turn this off stays there and opens
the settings. An update of the engine that installs itself meanwhile comes first, and the seconds are counted
again after it. The launcher starts the game by itself once for each time it opens, so a game that crashes
isn't started again. It never does so when a game runs already, even once that one has ended.

`--play` on the command line does the same for this opening only, and leaves the preference as it is
(`Launcher.plays_at_start`). The shortcut on the desktop starts the launcher with it.

**Unknown:** when another launcher runs already, `--play` only brings that one to the front.

## While the game runs

`Launcher.gameRuns` is the one place that says whether the game runs. While it does, the launcher
starts no other game and changes neither the folder nor the engine. Whatever writes the game's files
or changes an engine asks it first.

The window is minimised once the game has started, and comes back when it ends. With the preference
`WhilePlaying` it can also stay, or close. The launcher learns of both moments from `Launcher.takeTurn`.

"Close" takes the window away, and the launcher goes on without it until the game ends. When the game ends
well, the launcher ends too. When it stops with an error, the window comes back with the reason. A second
start of the launcher during the game brings the window back as well, and the launcher then stays after the
game. **Unverified:** that macOS takes the launcher out of its Dock meanwhile.

The game goes on when the player closes the launcher. The launcher gives it a file to hold, `game.running`, and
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
A log older than the run is left out. The screen that says so has a button that opens the file, and one
that opens the page to report a problem, both from the engine's description. Nothing outside the
launcher opens without a click.

## The game's settings

A game keeps its settings in a file of its folder, which its description names together with the
settings to offer. The launcher has no copy of them: it shows what the file of the installation
holds, and writes each change there as the player makes it.

- The file is read again when another installation is shown or the one shown moves, when the player
  opens the settings screen, when the game ends, and before each change, so that a change made
  elsewhere in the meantime stays.
- A change writes the lines of the keys that changed, and nothing at all when the setting has that
  value already. Some choices change several lines, as below. The rest of the file stays byte for byte.
- It is written whole to a temporary file beside it, which then takes its place. A file that isn't
  there is made at the first change. A file that is there but can't be read is never written.
- Settings are offered for an installation that is ready to play, so that no file is made in a folder
  that doesn't hold the game any more.
- Nothing is written while the game is installed, copied or deleted, nor while it runs, since the
  game writes the whole file as it ends. The screen
  then shows the settings without letting the player change them. The launcher doesn't know of a game
  started without it, as said above, and a change made during that game is lost when it ends.

`src/core/profile.zig` follows OpenReliant's reader of such files, whose rules differ from those of
`launcher.ini` (`src/core/ini.zig`): there are no comments, a byte order mark hides the first section,
only the first section of a name and the first line of a key count, a value can stand between quotes,
and a new file has Windows' line endings. A key the launcher writes looks as if the game had written
it.

### What a setting is

A `Setting` (`src/core/game_settings.zig`) is a `Field` with its place in the file, the page of the
screen it is on, how the game reads its value, the first version of the engine that knows it, and what
the looks do to it. `Sheet` (`src/core/sheet.zig`) answers for all of them on a file:

- A value that the setting doesn't offer is shown in the colour of problems, with what the game does
  with it: most are left out, and a few of the game's own count all the same. It stays in the file
  until the player changes that setting.
- A setting that the engine of the installation is too old for isn't offered, and its line is left
  alone. The last page names those settings.
- What a setting needs, such as shadows needing per-pixel lighting, is said under it, and its control
  is off until then.
- The keys of the engine's section that the description doesn't have are on the last page, as text. The
  ones that the game writes for itself aren't.

What the machine can do comes from the platform as a plain value, `Machine`: the sizes that the display
offers, whether it is in HDR, and the system. The sizes are among the choices for the resolution. HDR on
a display that isn't in HDR stays offered, with a line that says it does nothing there, since it is on
by default and the display can change. The brightnesses in HDR aren't offered on macOS, where they do
nothing.

### The looks

OpenReliant has two looks, original and modern. The original one is a line of its own, `Original=1`,
under which most settings are something else as long as they have no line. The launcher follows what the
game's own screen does (`src/openreliant/settings.zig` and `options.zig` in OpenReliant):

- Choosing the original look writes `Original=1`, and takes out the lines of the settings that the look
  sets. Choosing the modern one takes `Original` out as well: it is the file without them.
- The interface's size, the brightnesses in HDR and the effects of mods go with the graphics, but a
  look leaves them as they are.
- The texture detail, the graphic detail and the light maps are the original game's settings. A look
  writes them at their highest, where they aren't.
- A setting changed afterwards has a line only while it differs from the look under it. When all are
  as the look has them again, the file is that look alone, as if it had been chosen.
- The original look has the original's mixer, with neither 3D sound nor reverb. A valid line of either
  brings OpenReliant's own back, even one that says off. Choosing the original look writes what the
  sound is, so that it doesn't change with the picture. Under that look, a reset of one of the two
  takes out both lines, which gives the original's mixer.
- The settings that no look sets are written when they change, even to their default. The frame rate
  limit and the field of view lose their line then, as in the game.

A reset takes a setting's line out, which gives what the look under it has. "Reset all" does it for each
setting the launcher offers, and for the look. Keys the launcher doesn't know stay, and so do the
controls and the mods.

The launcher differs from the game's screen in one thing: that screen also takes out a line it leaves
out when another change makes the settings a look, and the launcher keeps it. The game plays the same.

### Fields

A `Field` (`src/core/field.zig`) has an id, a group, a label, an explanation, and a kind: a switch, a
choice, a range, a text or a path. `Form` (`src/ui/form.zig`) draws any list of fields and tells what
the player did. It marks a field that can be put back, and gives it a button. A path takes a file, a
folder or either, and can be cleared. A slider or a text counts as one change, once the player lets go
of it. The form knows nothing of a file or a game, so that the options of an install use it too.

## Launch options

A game's description lists its launch options (`Game.launch_options`, `src/core/launch_options.zig`). Each
is a `Field`, which the same form draws as it draws a setting, and says how long it lasts:

| Heading on screen | Lasts | Where it is |
|---|---|---|
| Every start | Until the player changes it | The installation's section of `launcher.ini`, as `Option <id>` |
| Next start only | Until the game has started, or the launcher closes | In memory, with the installation |

Only the options that differ from a plain start are kept. An option for the next start stays when the
engine can't be started at all, so that the player can try again. A duplicate of an installation gets the
options for every start. The home screen has the link to the options, and names there the ones Play starts
with. A value that the option refuses isn't used: the screen says why, and shows it until the player
corrects it or leaves.

StarLancer's options are in `src/games/starlancer.zig`. What needs the player's attention is for one start:
the original look, no mods, only some mods, and a mission. The installation's folder comes first on the
command line, since OpenReliant takes some first words for a command, and `--original` follows it, since it
undoes the options before it. After other arguments the folder is given again, because OpenReliant takes
any word that isn't an option for a folder and plays the last one.

The mods to start with are typed as text, with commas between their names: the name of a folder or of an
archive in `mods`, with the archive's `.hog`. OpenReliant leaves out a name it doesn't find, and says so only
in its log. The option has `names_mods`: the launcher then reads the mods in the folder, and names the ones
that aren't there on the options' screen and above Play (`Launcher.missingMods`). It doesn't check a path,
which OpenReliant takes too. A list of the installed mods can fill the option later.

### Other arguments

The text for other arguments never goes through a shell. `words.split` cuts it, with these rules:

- spaces and tabs come between arguments;
- what stands between double quotes keeps its spaces, also in the middle of an argument, and `""` alone is
  an empty argument;
- inside double quotes, two double quotes give one;
- every other character is itself. So is a backslash: `"C:\My Mods\"` is the path `C:\My Mods\`.

A double quote that isn't closed is refused.

### What the engine lists

The launch options' screen has a button for each of the game's `listings`: the controllers the game sees,
and its missions with whether each loads. The launcher runs the engine in a job, and shows what it wrote as
text that can be selected and copied. The engine is stopped after 60 seconds or 256 KiB, or when the player
leaves the screen. Its program and the folder can't be changed meanwhile, and Play waits.

**Unverified:** the lists of a real game and of a real controller. The checks used a made-up folder.

## The mods

A game that has mods describes how it keeps them (`Description` in `src/core/mods.zig`): the name of the
folder, what the names of the archives end with, the manifest and its keys, and the sections of the
settings file. OpenReliant's is in `src/games/openreliant.zig`.

The rules are the game's own, so that its screen and the launcher's agree:

- A mod is a folder or an archive in the folder of the mods. Names that start with a dot are left out.
- A section of the settings file has a line for each mod, in the order they load. Only the value `0`
  turns one off. The mods without a line are on, and load after the others in the order of their names.
- A mod whose name can't be a key of the file is always on, and loads with those.
- A mod doesn't load when the game can't open it, when it needs a newer engine, when its archive doesn't
  match its checksum file, when it was downloaded and that file is gone, or when a mod it needs doesn't
  load before it. The screen says which, in that order, also for the mods the game's screen leaves out.
- A folder and an archive of the same name are two mods, and both load. The screen points them out.
- The game's screen lists a fixed number of mods. The launcher shows the same ones, says how many more
  there are, and leaves their lines as they are.

A version with one dot, such as `1.1`, stands for `1.1.0`. Another text that isn't a version asks for
nothing.

**Changes** wait in the `ModList` until the player applies them. They are kept by the names of the mods:
when the folder or the file is read again, what the player changed is made again on what is there now.
A mod that goes away keeps its change in case it comes back. The launcher keeps the changes of the
installations that aren't shown too. It asks what becomes of them before it starts the game, closes, or
takes the installation off the list (`Launcher.question`, `src/screens/unapplied.zig`). The question before
the files of an installation are deleted says that there are some.

**Applying** reads the settings file again and writes all the lines in one go. The file then has a line
for each mod, as the game's screen writes them. Lines that are in order already keep their place, and
the lines of mods that aren't in the folder stay, where the game's screen would drop them. Nothing is
written while the game runs.

**The folder is read** in a job when the screen opens, when the player asks, and when they come back to
the launcher's window. The list shows first, and the archives are compared with their checksum files
after that. An archive that has the size and the date it had isn't compared again.

A mod isn't trusted. There is a limit to what is read of it: 256 KiB of a manifest, 8 MiB of an archive's
list, 65,536 files in a folder, 64 MiB of names for all the mods, and 16 MiB and 16 million pixels of a
picture. Nothing of it is ever run.

## Adding and removing a mod

`Launcher.addMod` adds a mod that the player gives, from the system's dialog or dropped anywhere on the
screen, and `Launcher.removeMod` removes one. Both run in a job (`src/core/mod_change.zig`), one at a
time, and never with an install, a copy or a deletion, nor while the game runs or the engine lists
something. `Launcher.canPick` and `Launcher.canChangeMods` see to it, both ways.

**What can be given** (`src/core/mod_source.zig` finds the mod in it):

| Given | What happens |
|---|---|
| An archive of the game's format | It is added as it is. When its checksum file is beside it, the two are compared and both are added |
| A mod's folder | It is copied with all it holds. The game leaves out the folders in a mod, which the launcher then says |
| A folder that holds one mod | That mod is added |
| A `.zip` that holds a mod's folder or an archive of the game's | It is unpacked, and that mod is added |
| A `.zip` with a mod's files at its top | The mod gets the name of the `.zip` |
| A folder or a `.zip` that holds several mods | It is refused, with their names |
| Anything that holds no mod | It is refused |

A folder is a mod when it has a manifest, or else a file that can replace one of the game's. Documents,
such as a readme, don't count. Files beside an archive, or beside a folder with a manifest, are left out.
Without a manifest, a folder with files and with other folders that have
some is refused: which of them is the mod can't be told.

What is given isn't trusted. An archive that the game wouldn't open is refused, and a `.zip` goes through
`archive.unpack`, with at most 4 GiB or what the disk has room for. A folder is searched down to 8 folders
and 20,000 names, without following its links. A folder that holds the game's folder of mods is refused,
and so is a name that the game's settings can't hold, that the game leaves out, or that Windows can't have.

**A mod of the same name**, in any case, is replaced only when the player says so. The new one keeps the
spelling, and so its line in the settings and what it saved. When the name is there as an archive and
the new mod is a folder, or the other way round, the new one is refused: the game would load both, and
the player removes one first.

**Putting a mod in place** is `Place` in `src/core/mod_place.zig`, the only code that adds to the folder of
the mods or takes from it, for what the player gives and for what is downloaded:

1. `Place.open` makes `.launcher` in the folder of the mods, which the game leaves out as any name that
   starts with a dot.
2. The mod is made in `Place.making`, so on the same disk, under any name.
3. `Place.put` moves the mod that is replaced and its checksum file to `.launcher`, writes the new
   checksum file, then moves the new mod to its name. When a step fails or the job is cancelled, the old
   ones come back. It refuses a name that is taken, unless it is given the name to replace.
4. `Place.close` deletes `.launcher`, also after a cancel.

A launcher that was stopped halfway leaves `.launcher`. At the next start, the job that looks at the
installations puts the mod that was being replaced back if the new one isn't there, and deletes the rest
(`mod_place.mend`). It does so before the game can be played or copied, and leaves out a folder that can't
be written to, and every one while the game still runs: the next change does it there. `origin.txt` in
`.launcher` names the repository of a download that is being put in place, so that the game's settings get
their line even when the launcher was stopped just before it. When `.launcher` holds something the launcher didn't
put there, nothing is done.

Before `put`, the line of a downloaded archive goes from the settings (`Event.ready`). The game doesn't load
an archive that has the line and no checksum file. When the settings can't be written, the mod isn't added.
A new mod gets no line in the order: it is on, and loads after the others.

**Removing a mod** asks first, and names what goes: the mod, its checksum file and its lines in the
settings. A box, off at first, deletes what the mod saved too (`Description.savedFile`): the name of that
file is the mod's as its folder spells it, extension included. `Place.take` only takes a name that is
exactly that of a mod directly in the folder, and moves it to `.launcher` in one step. `Place.close` then
deletes it by the rules of `src/core/delete.zig`. The game never finds half a mod, and one that another program holds stays
whole. A link is removed, and what it leads to stays. A folder and an archive of the same name are two
mods, and only the chosen one goes.

The changes that aren't applied stay through both. Until the folder is read again, they can't be applied
(`ModList.stale`), so that no line is written for a mod that went.

Limits: what a mod saved in a saved game stays there.
**Unverified:** all of this on macOS.

## The catalogue of mods

A repository is the address of a list of mods, `mods.json`. The game reads the repositories from a section
of its settings file (`Description.repositories`), and so does the launcher, by the game's rules
(`catalogue.repositories`):

- without the section, the game's official repository is read alone;
- with it, those it lists are read, in its order, and an empty section means no catalogue;
- the first repository that lists a mod wins, whatever the case of its id;
- the repositories are asked at the same time, and the mods of each are shown as it answers, still by the
  order of the list. What was read whole stays on the screen until the new reading is whole too. The
  screen names those that are awaited, and Cancel stops that. `Catalogue.pending` keeps them;
- a repository that fails doesn't stop the others. `Catalogue.failed` keeps it with the reason, and the
  screen names it. One whose list is in a later format asks the player to update the launcher.

**Choosing them** (`src/screens/repositories.zig`): the player adds, removes and moves repositories, and
each change is written at once (`Launcher.setRepositories`), when the game's settings can be changed and
no mod is being added. `repository_list.plan` gives the lines:

- the first one added to a file without the section also writes the official one, which the game would
  leave out otherwise. A list that is there and empty stays without it, since the player took it out;
- one that is added goes last, so that it takes no mod from the others;
- removing the last one leaves the section there and empty, so there is no catalogue, in the launcher or
  in the game. The Mods screen then leads to the repositories in place of the catalogue, and a button
  puts the official one back;
- moving one writes its line again, with those that follow the first of the two places. The lines that
  name no repository stay.

A name must be able to be a key of the file, and be in the list once, in any case. An address must be one
that the game asks (`fetch.isAddress`): HTTPS, or HTTP, which both ask over HTTPS, or one on this
computer. Whether a list is there is only known once the catalogue is read, and a change reads nothing by
itself when the launcher may not look for updates. A repository that couldn't be read is named with the
reason in the catalogue and in the list.

**When it is read**: once when the player looks at their mods, if the launcher may go on the network by
itself, to tell which have a newer version; when the player opens the catalogue; and when they press
Refresh. Opening it again doesn't read it again, unless a repository failed or was awaited when the player
stopped it.

**What can be done** with a mod is `catalogue.actionOf`, by the game's rules. A mod that is there as an
archive can be updated when the catalogue has a newer version, and installed again when one of the two
versions can't be read. One that is there as a folder was put there by the player, and is left alone. One
that needs a newer engine can't be installed: the screen offers what helps (`Launcher.remedyFor`).

A mod that was downloaded has its repository in the game's settings. While that one is in the list and
can't be read, or didn't answer yet, another repository's version of the mod isn't offered, and the screens
of the mods and of the catalogue say which can't be read. This is stricter than the game. Once it is off
the list, the first that lists the mod counts, as in the game.

An archive without such a line is the player's own. Installing or updating it from the catalogue asks before
it is replaced, as adding a file does. "Update all" leaves it out, and names it.

**Installing** (`mod_change.get`) downloads the archive to `Place.making`, stops as soon as more comes
than the list says, compares the size and the SHA-256 digest, checks that the game can open it, and puts it
in place with its checksum file. A folder of the mod that the player added meanwhile is left alone. The
settings then get the line that says which repository it comes from,
as the game writes it. The line comes last, since the game refuses a downloaded archive without a checksum
file. "Update all" does this for each mod in turn; when one fails, the others are still updated. A
download that is cancelled leaves nothing, and stops those that follow.

**A repository isn't trusted.** A list may have 4 MiB and 4,096 mods, and may take a minute, 15 seconds of
them without an answer. A mod is left out when its id can't be the name of a file on every system, or when
it lacks its archive, its size or its digest. Texts are cut, lose the characters that aren't text, and are
shown as they are. A picture may have 2 MiB and a million pixels. The browser opens a mod's page only when
the player asks, and only an `http` or `https` address.

The pictures are kept in the data folder under a name made from their address and the mod's digest. Those
of mods that no repository lists any more are deleted when all could be read. Only the pictures of the
mods on the screen are fetched, 4 at a time.

## One launcher at a time

The launcher holds `launcher.lock` in its data folder while it runs. Launchers with different data
folders don't meet, and one that crashed leaves nothing in the way. A second start makes
`launcher.call`; the launcher that runs takes the file away and shows its window, and the second one
exits. If the first one closes in the meantime, the second takes its place. If it doesn't answer in
5 seconds, the second gives up, and says so in a box of the system's: the player may have started it
from a shortcut, without a console. Some systems don't let a program bring its window to the front, and
only mark it as asking for attention.

## The states of an installation

Nothing keeps an installation's state. `Launcher.init` starts a job that looks at every folder of the
list and asks every engine again, and `State.of` works the state out from what it found, the first
line that fits:

| State | When | What it offers |
|---|---|---|
| Not found | The folder is gone, or the game isn't directly in it any more | Find it, remove from the list, and open the folder where there is one |
| Incomplete | An install into the folder, or its deletion, didn't end: the entry has the mark `Incomplete`, or the folder has one of its own | Resume the install, delete the files where the launcher made the folder, open the folder, remove from the list |
| Not writable | A file can't be made in the folder | Copy elsewhere, Play, open the folder |
| No engine | None was chosen, or its program is gone, too old, or something else now | Download the engine, choose one already on the machine, open the folder |
| No engine, for one that stays on a version | That version isn't on the computer | Get the version back, follow updates again, choose an engine, open the folder |
| Without the movies | The folder lacks the part of a medium, which the game can do without. The words are the game's own | Play, add them, change the settings, change the mods, open the folder |
| Ready | | Play, change the settings, change the mods, open the folder |

`Launcher.state` is null until the job has looked at what decides it, and Play waits for that. When the
folder of an install that stopped lacks files, the installation is incomplete, not lost.

- **Writing** is tried by making a file with a random name in the folder and removing it at once, which
  a cancel can't interrupt. The game runs from a folder it can't write to, but keeps no settings, saves
  or mods, so Play is still offered.
- **An external engine** is asked for its version again, since the player may have replaced its program.
  A new version is kept in the settings. A managed engine only has to be there.
- **What the folder lacks** (`Installation.missing`) is worked out from the folder each time, also for a
  folder the player added, and never kept in the settings. For StarLancer, an archive counts as there when
  its size is the one that its header gives, so one that is half copied counts as missing.
- **`Incomplete`** is for the install to set before it starts (`Library.New.incomplete` or
  `Library.setIncomplete`), and to take off once it has succeeded. Deleting the files sets it too.
- **The folder's own mark** (`src/core/mark.zig`) is the file `launcher-unfinished.txt`, which is there as
  long as an install or a deletion hasn't ended. It says so of the folder itself, also once the folder is
  off the list, moved, or added again. A folder without it that holds a whole game holds a game, whatever the
  settings say: nothing is installed over it.
- **Finding it** gives the installation another folder and keeps the rest. It then counts as a folder
  the launcher didn't make, and is incomplete only when that folder has the mark.
- **Removing** takes the entry out of the settings and leaves the files alone.

## Recognising a disc

The player gives a file for each medium that the game's description names, with the system's dialog or
by dropping it on the field. The launcher never searches a folder for images. The game's `inspect`
says what the file is, in a job of its own (`src/core/game.zig`):

| Answer | What it is |
|---|---|
| `medium` | One of the game's media, with its release: known, unknown, or not told by this medium |
| `installed`, `missing` | A folder with the installed game, or the first file it lacks |
| `nothing` | No use for an install, and why: not an image, a file that only describes a disc, another disc, a damaged one |
| `no_folder`, `unreadable` | Nothing is there, or the system can't read it |

`src/games/starlancer.zig` knows a disc by the files on it and the release by the size of one of them,
as OpenReliant's installer does. `src/games/disc.zig` gets the files from `sltool cd ls`, the tool in
OpenReliant's archive, which knows an image by what it holds: neither the name nor the extension of the
file counts. Without an engine an image can't be read. It waits, and is read once there is one. It
waits as well while an archive of the engine is added, since that may replace the tool.

A folder that holds a disc's files is recognised as well, by the launcher itself.

The extension counts for one thing: when the tool finds no image in a `.cue`, a `.ccd`, a `.sub` or a
`.mds`, the file only describes a disc, and `src/games/description.zig` looks for the image:

| File | Its image |
|---|---|
| `.cue` | The first data file that it names. Files of sound, and those whose tracks are all music, are skipped |
| `.ccd`, `.sub` | The `.img` of the same name, or else the `.bin`, then the `.iso` |
| `.mds` | The `.mdf` of the same name, when the tool can read it. Otherwise the launcher asks for another file |

The image is only looked for in the description's own folder. Where a `.cue` gives a folder, be it on
another machine or beside its own, only the file's name counts, so a `.cue` never leads elsewhere. A name
matches in any case on every system. A `.cue` in an old encoding, which it doesn't name, matches a file
with some letter outside ASCII at each place where it has one, unless two files do.
Encodings where a letter takes several bytes, such as Shift JIS, aren't matched.

`Nothing.description` holds the answer, and `Discs` goes to the image from there, once. The field then
holds the image, and shows its path. When the image isn't there, the field says which file it needs.

`Discs` (`src/core/discs.zig`) holds the fields:

- A second file given to a field takes the place of the first, which stops being read.
- A disc in the wrong field goes to its own. What was there comes in exchange, or is dropped when it
  isn't a disc of the game.
- When its own field holds that disc already, it stays where it is and is said to be given twice.
- An installed game is offered as one to add to the list.

`Discs.request` gives what an install needs: the path of each medium, and the release. It is null
while a medium is missing or being read, or when the release isn't known and the player didn't accept
that. A release on one disc needs no second, and a medium the player leaves out isn't in it. With a disc
in a drive, a medium that is missing is asked for during the install (`Request.asks`), unless the release
or the player needs none.

**Unverified:** the checks used images made by hand, with the sizes OpenReliant gives. A disc image
that was cut short is recognised, since the tool reads only the disc's folders.

## Discs in a drive

`src/platform/drives.zig` lists the places where the system shows a disc, each with a number that tells
one disc from the next in the same drive:

| System | What counts | What tells the disc |
|---|---|---|
| Windows | Drives of the type CD-ROM with a disc in them. A disc image that Windows mounts is one too | Its serial number and label |
| Linux | What `/proc/self/mounts` has with the type `iso9660` or `udf`. A CD drive in `/sys/block` with a disc that isn't mounted counts too, with its device for a path | The date of its root and the names there |
| macOS | The folders in `/Volumes` | The same |

`Drives` (`src/core/drives.zig`) asks for that list every 2 seconds, in a job of its own, and gives each new
disc to the game's `inspect`, as a folder. A disc that isn't mounted isn't read: the screens say to open it
in the file manager, which mounts it. Linux tells whether a drive holds a disc when the launcher may open
its device, as the user who sits at the machine may on most systems. That is done once, or up to 3 times when it can't be read,
and nothing on the disc stays open between two looks. It looks while the install screen, its options or
the screen that completes an installation are shown and while an install waits for a disc, and at no other time. An install starts once the looking has
stopped.

On the install screen, a disc of the game goes in its field when that is empty, and leaves it with the
drive. What the player chose stays, and the drives that no field holds are listed with a button to use them.

With the first disc in a drive and no second one, the second field says that it is asked for later:

1. The installer runs with disc 1 alone. OpenReliant's installer never asks for a disc without a
   terminal.
2. Once it has ended, nothing holds disc 1. The install asks for disc 2 through `Run.medium`, and the
   launcher shows the screen that asks and makes its window call for attention.
3. `Launcher.updateDrives` answers when a drive holds disc 2, and the installer runs again with it alone.
   The player can also go on without it, which is a success with a warning.
4. A translation goes to the last run, without a disc: OpenReliant leaves it out, without a word, when it
   adds disc 2 to a game.

The options of an install count here too. An unknown release that the player accepts is installed from its
drive, and its disc 2 is asked for. A disc that the player leaves out isn't asked for, and one that is in
another drive isn't listed. The root of a drive that is given as a folder counts as the disc in it.

The installation keeps its mark until the end. When the player goes on without disc 2, or left it out,
where an install had stopped, the archive that it left is deleted, since it may be cut short.

**Unverified:** the drives were tried with images that Windows mounts, and on Linux with an image mounted
by hand, not with real discs. A disc in a drive that Linux hasn't mounted wasn't tried. macOS wasn't
tried.

## Installing the game

`Launcher.install` installs the game shown from what `Discs.request` gives, in `Launcher.destination`.
It may wait first ("The first start").

1. `src/core/destination.zig` looks at the folder again, and makes it if it isn't there. It refuses a
   folder that holds the game, that is in the launcher's own data, that can't be written to, or whose disk
   lacks the room that the game's description asks for (`Game.room`) and a margin of 200 MB.
2. The installation goes on the list with its mark `Incomplete`, and the list is saved. If it can't be
   saved, nothing is installed. `Made` is `yes` only when step 1 made the folder: an empty folder that
   was there isn't the launcher's. `MadeFolder` then says which folder it was: the number that the system
   gives it on its disk, and when it was made. Another folder put at that path isn't the launcher's.
3. `src/core/install.zig` puts the folder's own mark, then runs the game's `install`, a job of its own.
4. Both marks go only when `install` returned `done` and the game is directly in the folder. After a
   failure, a cancel, or a launcher that stopped halfway, they stay, whatever the folder holds.

The launcher proposes `Games/<the game's folder>` in the user's home, on every system, with a number after
it where that one is taken. It is where other launchers put games: it needs no administrator's rights, the
game can write in it, and the player finds it. `Launcher.games_folder` holds it, which the program sets
(`src/platform/user_folder.zig`). With `--data-dir`, and when the system gives no home, the launcher
proposes `games/<the game's folder>` in its data folder instead.

A folder that holds other files gives a warning. A folder that has the mark of its own is installed
over, and the installation keeps its entry, so installing there again is how an install is resumed.
`Games` is made when an install starts, and only the game's folder counts as made by the launcher.

While it runs, the installation stays selected, and nothing else may use its folder or the engine
(`Launcher.canPick`). The player can go to the other screens.

### The shortcut on the desktop

Once an install has succeeded, the launcher makes a shortcut on the desktop, called after the game, and
its screen shows a box for it, ticked. The shortcut starts the launcher with `--play`, so the game starts
as soon as it is ready. Unticking the box takes away the shortcut that the launcher made; ticking it makes
it again. Completing an installation offers none.

The core decides when (`src/core/desktop.zig`), and the program makes the file
(`src/platform/shortcut.zig`), by hand on each system, with no administrator's rights and no other program:

| System | Shortcut |
|---|---|
| Windows | A Shell Link (`<game>.lnk`, the format Microsoft's MS-SHLLINK describes): its LinkInfo and its EnvironmentVariableDataBlock hold the launcher's path, and its strings the working folder, `--play` and the icon, which is the launcher's. The shell starts no link whose only target is the LinkInfo. A path of 260 characters or more doesn't fit, and the launcher says it can't write the shortcut |
| Linux | A desktop entry (`<game>.desktop`), executable, with `Exec` quoted as the Desktop Entry Specification says and `Terminal=false` |
| macOS | A small bundle (`<game>.app`) whose program is a shell script that starts the launcher |

The desktop folder is the one SDL gives (`user_folder.desktop`). The launcher never writes over a file
there. Where a file has the shortcut's name, it tries `<game> 2`, `<game> 3` and so on up to 9, and says
so when none is free. A shortcut that is the same as the one it would make is taken as it is, so a second
install doesn't add a second shortcut. With `--data-dir`, or for a picture, it makes none.

**Unverified:** that the Finder starts the bundle, which has no icon of its own and isn't signed.

### Stopping and resuming

`Launcher.cancelInstall` stops the installer. The installing screen and the home screen have its button.
What was written stays, and so does the installation, with its mark.

`Launcher.resumeInstall` takes an install up again, also after the launcher was closed. The settings keep
the path of each disc that the install was given, and its advanced options, from before it starts until it has succeeded. The
launcher looks at these discs and at the folder again, on the screen that installs. The install then starts
by itself, over what is there. When a disc is gone or isn't the same any more, its field says so, and the
player gives another one and starts the install. The same goes for an engine that is missing. An install
isn't started by itself once the player has changed a disc or the folder, or left the screen. After an
install that failed, "Try again" shows the same screen and waits for the player, since what the install was
given may be what was wrong.

On Linux and macOS the installer goes on when the launcher is killed, since the system has no job object
to stop it with the launcher, and Zig's standard library gives no way to ask Linux for a signal when the
launcher ends (`PR_SET_PDEATHSIG` needs code run in the new process before the installer starts). So the
install holds `install.running` in the data folder while it runs, and `process.followHolding` gives the
file to the installer, which holds it until it ends, as the game holds `game.running`. A launcher that
opens and finds the file held waits (`Launcher.installLeftRuns`): the home screen says that an earlier
install still runs, and nothing can be picked, played, resumed or deleted, so nothing writes in the
folder at the same time. The launcher looks at the file a few times a second, and once it is free the
install can be resumed as usual. The launcher doesn't learn how it ended, so the installation keeps its
mark, and resuming goes over what the installer did. On Windows the installer ends with the launcher, and
the file is free at once.

The install goes over everything again, unless disc 1 was copied whole. The settings then keep `Whole1`,
which is written once the install has stopped, so not when the launcher is killed. The next install is told
(`Order.whole`) when it is given the same disc 1 and the same version of the engine. StarLancer's description makes sure
that the game's files are still there, and that `CD1.HOG` has the size it has on the disc. It then gives
the installer disc 2 alone, which the installer adds to the game. With one
drive, it asks for disc 2 at once. When disc 1 isn't where it was, as when disc 2 took its place in the only
drive, the install goes on without it (`Discs.copied`): the header of `CD1.HOG` then tells whether it is whole,
and an install that finds it isn't asks for disc 1. Everything is copied again when the player takes back a translation, which
may have replaced files. The files on their own wouldn't be
enough: `CD1.HOG` may be one of a game that was in the folder before.

An installation that stays on a version is resumed with that one, which `resumeInstall` chooses as the options
would. When it is gone, the install waits: the player gets that version back, or chooses in the advanced
options that the installation follows updates.

An install that is resumed keeps what is known of who made the folder: `Made` stays `no` for a folder that
was there before. The files of an incomplete installation are only offered for deletion where it is `yes`.

### What a game tells

`Game.install` is given an `Order`: the media, the engine's program and the folder. It tells a `Run` what
it does, and returns how it ended.

| Event | What it says |
|---|---|
| `steps`, then `step` | What the install does, and which part has started |
| `progress` | How far that part is, in bytes |
| `line` | A line of the log, which also goes to the file |
| `medium` | The install waits for a medium. `Launcher.answerInstall` gives it, or passes over it |
| `whole` | All that a medium holds is in the folder |
| `passed` | A step that isn't done, since the player passed over its medium |
| `warning` | Something the player should know, which stops nothing |
| `making`, `left` | A folder is about to be made, for the settings to name it, or couldn't be removed |
| `held` | That folder holds files of the game that couldn't be put back |
| `looked` | What the game's folder is like at the end |
| `missing` | The media whose part the folder lacks at the end |
| `ended` | `done`, or a `Failure`: a reason that the launcher has words for, with the installer's own beside it |

`Flow` (`src/core/flow.zig`) takes these in and holds what a screen shows. It does no work of its own, so
its tests play lists of events.

A new thing to install with is a field of `Request`, a step of the game's `install`, and a reason in
`Failure.Why` where it can be refused. The translation is one.

### The options of an install

A game's description lists its options (`Game.options`), each a `Field` with what it asks for. None asks
for anything at its default. They are behind "Advanced options", under the folder to install in, where
the ones that are on are named. `Discs` holds what they are set to, since they change what an install
needs, and forgets them once an install has succeeded. The settings don't keep them.

| `Option.What` | What it does |
|---|---|
| `without` | Leaves a medium out. Its field goes away, and what it held isn't used |
| `unknown_release` | Accepts a medium whose release the launcher doesn't know: `Request.release` is then null |
| `folders` | Adds a button to each field that chooses a folder. A folder dropped on a field works without it |
| `translation` | `Request.translation`: the folder that holds a translation's files, or the program that installs it |

`Discs.needs` says which fields to show. A release on one disc needs no other, so the second field goes
away once the first is recognised.

For a release the launcher doesn't know, the field shows the size it found, with a link that opens the
list of issues of the engine (`Engine.issues`).

OpenReliant reads the program of a translation and never runs it, and the launcher only passes its path
on. It is added last, so the launcher looks at a translation's folder before the install starts: one that
lacks a file is refused then. A program that OpenReliant can't read is refused only at the end, after the
discs were copied. The game is then installed all the same with its own text, and the player is told why
the translation isn't there (`Warning.without_translation`). They can add one later.

The same goes for a translation that stops for another reason, such as a full disk, once the installer may
have written half of the game's text. Before the last run, the game's description copies the files that a
translation replaces to the folder `launcher.text` in the game's folder, and puts them back when the run
fails for a reason that isn't the translation's. The folder goes once the run has ended. When the text can't
be set aside, the translation isn't tried, and the game is installed without it. Only when the text can't be
put back is the install unfinished, and it can be resumed. A launcher that is killed during the last run
leaves the copy. An install that is resumed without unpacking disc 1 keeps it as the game's text, since the
text that is there may be half translated, and one that unpacks disc 1 again makes a new one.

### OpenReliant's installer

`src/games/installer.zig` runs `openreliant install --from <disc> ... <folder>` and reads what it writes.
It adds `--force` for an unknown release. A translation always has a last run of its own,
`openreliant install --translation <path> <folder>`.

- It writes a line for each file, once the file is whole. The line that announces disc 2's archive comes
  only when that archive is copied, so the line `CD1.HOG` starts that step.
- Nothing announces the first archive. Its step starts when the size of `CD1.HOG` in the folder changes.
- How far an archive is comes from its size in the folder and on the disc. The unpacking has no size to go
  by, and shows the last file.
- The reasons it gives on its standard error are matched to the launcher's own. One the launcher doesn't
  know is shown as it is.

An install succeeded when the installer's code is 0, the folder holds the game's files, and each archive
that was asked for is there. The folder alone proves nothing: the files that tell the game are there
before the archives are.

`process.follow` runs the installer and gives its lines as they come. When the job is cancelled, it stops
the program and all that the program started: with a job object on Windows, which also stops them when the
launcher is killed, and with a process group elsewhere. On Linux and macOS a launcher that is killed
leaves the installer to finish, and the installation keeps its mark. The next launcher waits for it
(see "Stopping and resuming").

**Unverified:** the messages were recorded from OpenReliant 1.1.0-rc.9 with discs made by hand. A full
disk, the Russian release and real discs weren't tried.

## Completing an installation

`Launcher.complete` adds to the installation shown what `Completion.request` gives: a disc that its install
left out, a translation, or the game's own text. A game that allows it says how in `Game.completion`. The
screen, `src/screens/complete.zig`, opens from "Add the movies" on the home screen, and from "Discs
and text" in the list of installations. A disc whose part is there can be given again, to repair it.

A disc in a drive goes in its field by itself only when the installation lacks its part, or when the original
text is asked for.

It runs with the engine that plays the installation, which may not be the one a new install would use.

It runs as an install does, with the same events, log and screen, but the installation stays one that can be
played, so **it never gets the mark `Incomplete`**, and whatever stops it leaves the game as it was:

1. The launcher looks at the folder again: the game has to be there, the folder writable, and the disk
   needs the room of what is added and the margin of an install.
2. `Stage` makes the folder `launcher.partial` in the game's folder, so on the same disk, and the settings
   name it as they do the folder of a copy ("Copying a game"). A launcher that is killed leaves that
   folder, which the next start deletes.
3. OpenReliant's installer writes there. It adds disc 2 or a translation to any folder that has the game's
   files, whatever they hold, so the stage has empty ones. The translation goes first: one that is wrong
   stops it before the discs are read.
4. The files that were asked for are moved into the game's folder, each in one step, once all are whole.
   When one can't be moved, those before it are put back. A cancel waits for the end of this. A launcher that
   is killed here leaves a list of the files on the stage, `placing.txt`, and copies of those it replaced: the
   next start puts them back before it deletes the stage (`stage.putBack`). A stage whose files can't be put
   back stays, the launcher names it, and the next start tries again.

Only those files change: the archives of the discs given, and the text for a translation or for the game's
own text. The settings, the mods, the saved games and the rest are never opened. `Made` stays as it was, so
a folder that the player added is still theirs.

A translation replaces the game's text, and OpenReliant keeps no copy of it. **The original text comes back
only from disc 1**, which the screen says and asks for. The whole disc is unpacked on the stage for it, so
this takes the time and the room of an install. The text is that of the disc given: the launcher doesn't know
which release was installed.

**Unverified:** real discs and real translations weren't tried. OpenReliant 1.1.0-rc.9 writes a translation to
`LANGUAGE.DLL`, and reads `RANGUAGE.DLL` first where there is one, so a translation is expected to change
nothing in the Russian release.

## Closing the launcher

When the window is asked to close during an install, a completion, a copy, a deletion or a download,
or while a mod or an archive of the engine is added, the launcher asks first (`src/screens/confirm.zig`).
`Launcher.unfinished` says what would stop halfway. The question goes away when that is over. The game isn't in it, since it goes on without the launcher. Changes to the mods that
aren't applied are asked about after that ("The mods").

Once the window is hidden, `Launcher.stop` stops the jobs that change files and waits for them, and takes
in all that they say (`Launcher.finish`): a mod, a copy or a version that was in its place or gone by then
is recorded as such. An archive on its way to the store gets there or goes.

The rest only reads, and `Launcher.deinit` stops it. The program waits 2 seconds for that, then ends
without waiting more, and the log says so. What is left waits for a call to the system that can't be
stopped, such as a search for a server's address on Windows, or a drive that is slow to answer.

## Where a game can't go

The launcher replaces and deletes what is in its data folder, such as `engines/<engine>/<version>` when
that version is added again. `DataFolder.reserves` (`src/core/data_folder.zig`) is the one place that tells
whether a folder is in there. An install, a copy and a duplicate all ask it before they write anything, and
refuse such a folder. `games/` is the exception.

The folder is compared with the links followed, for the part of its path that is there. Each folder on its
way up is compared by its path and by the number that the system gives it on its disk, so that a link, a
junction, another case, a short name or a share of the same computer all lead to the same answer. The
folders in the data folder may be links themselves. When this can't be told, the folder is refused.

The store has a check of its own (`src/core/store.zig`), for a game that got there all the same. When it
adds a version, it lists the files of the engine in `.launcher-files`, in the version's folder. It replaces
or removes that folder only when all it holds is on the list, or in the archive that replaces it. It
doesn't remove one with an installation of the list in it either, whatever is there. Otherwise nothing is
moved, and the launcher names what isn't the engine's. When older versions are removed after an update, the
version stays without a word, and is tried again after the next update.

## Copying a game

`src/core/copy.zig` is a job that copies a folder into a new one, which it makes:

- It counts the files, then checks that the disk has room for them and a margin, before it writes
  anything.
- The copy never goes over a folder that is there: it takes the next free name, such as `Game 2`.
- The files go two folders down in `<name>.partial`, where looking for a game doesn't find them. The
  copy gets its own name in one step, once it is whole. When it fails or is cancelled, the job removes
  what it made.
- The settings name the `.partial` folder from before it is made until it is gone. The next start of a
  launcher that was killed deletes it, and so does the one after a copy that couldn't remove it. When
  the folder holds something else too, the launcher leaves it, says so once, and forgets it.
- The copies get the rights of new files, so that a game copied from a disc can be written to.
- What a launcher that was stopped left of a completion, `launcher.partial`, isn't copied. Neither is the
  `.launcher` folder that a stopped change of the mods left, where the start couldn't put it right ("Adding
  and removing a mod").
- A link to a file is copied as the file. A link to a folder, such as a `mods` folder that several
  installations share, stops the copy and is named. Copying the link would make both installations write
  to the same files, and copying what it leads to could copy anything.

A folder with the mark of an install or a deletion that didn't end isn't copied.

After "Copy elsewhere", the installation is in the new folder, and the old one stays as it was. After
"Duplicate", the copy is an installation of its own, with the same engine or staying on the same version, and with the launch options for every start. It is the one shown. An
incomplete installation can't be duplicated.

## Deleting an installation's files

`Launcher.delete` is the only way to delete an installation's files, and `src/core/delete.zig` the only
code that does it. One mod is removed another way ("Adding and removing a mod"). `Launcher.delete` takes
an installation of the list, never a bare path. The screens ask first
(`src/screens/confirm.zig`): the question gives the folder's full path, and says that the saved games go
with it.

The job looks at the folder itself before anything is deleted, and refuses when:

- the entry doesn't say that the launcher made the folder (`Made`), whatever its state, or the folder there
  isn't the one it made (`MadeFolder`);
- the path isn't a full one, or the folder is the root of a disk, on Linux and macOS also a folder where
  another disk is mounted;
- the folder itself is a link to another one;
- the folder is, or holds, a place that has to stay: a folder of the user's (home, documents, desktop and
  the others the system names), the launcher's program or data folder, the folder of another
  installation, even one of a game this version doesn't know, or an engine's program. The paths are
  compared as they are written, then once their links are followed;
- the game isn't in the folder any more, unless the installation is incomplete;
- one of these can't be told.

An install, a completion, a copy, a deletion and adding an archive of the engine never run together (`Launcher.canPick`),
and no install starts while what a copy left is deleted. The folder of an install that runs has to stay too.
A download can end meanwhile: its engine goes in the data folder, which has to stay.

It then asks the launcher a last time, which answers no while the game runs, and which saves the mark
`Incomplete` first. Nothing is deleted when the settings can't be saved. The folder gets its own mark before
the first file goes, and loses it last, so what a launcher that stops halfway leaves is incomplete, in the
list or out of it.

A link in the folder is deleted, and what it leads to stays, on Windows junctions included. A disk mounted
in the folder stops the deletion. So does the first file that can't be deleted: on Windows it is tried
again for 2 seconds, since an antivirus may hold it. The installation then stays in the list, with the
name of that file. It is incomplete when something was deleted, and as it was otherwise.

Limits: the launcher doesn't know of a game started without it, and a folder that the player removed from
the list then added again counts as theirs. **Unverified:** all of this on macOS.

## Slots

A screen starts a `Page` (`src/ui/page.zig`) with the slots it uses, and puts its controls in them:

| Slot | Holds |
|---|---|
| `title` | The screen's title |
| `text` | What the screen says |
| `content` | What the screen is for, when that isn't text: fields, a list |
| `progress` | How far a long operation is |
| `buttons` | What the player can do |

Buttons that don't fit on a line go on under it. The page keeps how many lines they took, and gives the
slot that much height at the next frame, at the cost of what is above it (`layout.raiseButtons`).

The screen never places a control in the window. `src/ui/layout.zig` gives each slot its rectangle, in
the design's pixels. The design is for
a window of 960 by 600. `gui.px` scales the design's pixels to the display.

## Long operations

What takes time runs in a `Job` (`src/core/job.zig`), on a thread of its own:

- the work sends events, which the interface reads at each frame with `next`;
- work that needs an answer waits in `ask` until the interface calls `answer`;
- `cancel` returns at once, and makes the call the work is waiting in return `error.Canceled`.

A look at a folder or a file the player picked is short, and shows no way to stop it. One that takes more
than a second (`Launcher.isCheckLong`), as on a disk that sleeps or a network that is gone, can be
cancelled (`Launcher.cancelCheck`). A folder that was made for an install is then removed again.

The window waits for the system's events when nothing happens. `window.wake`, given to a job, makes
it draw a frame when the job has something to say.

## The launcher's files

`src/core/data_folder.zig` names what the launcher keeps in its data folder. SDL gives the folder of
the user (`src/platform/user_folder.zig`).

| Name | Holds |
|---|---|
| `launcher.ini` | The settings |
| `launcher.log` | The launcher's own log, `src/core/log.zig` |
| `launcher.lock` | Nothing. Held by the launcher while it runs |
| `launcher.call` | Nothing. There while a second start asks for the window of the first |
| `game.running` | Nothing. Held by the game while it runs, and there after |
| `install.running` | Nothing. Held by an install and its installer while they run, and there after |
| `logs/crash-<date>-<time>.txt` | What was set aside when the game stopped with an error, named after the time in UTC |
| `logs/install-<date>-<time>.txt` | The log of an install or a completion. The last 10 stay |
| `logs/game-errors.txt` | What the engine wrote to its standard error the last time the game ran |
| `engines/` | The engines the launcher downloaded, as `<engine>/<version>/` |
| `downloads/` | What isn't finished yet. Deleted when it is empty |
| `cache/openreliant-launcher-releases.json` | GitHub's last answer about the launcher's latest release |
| `cache/<engine>-releases.json` | GitHub's last answer about the engine's latest release. With pre-releases, `cache/<engine>-prereleases.json` |
| `cache/thumbnails/` | The pictures of the mods in the catalogue |
| `games/` | The games installed where the launcher proposes, with `--data-dir` or without a home |

The launcher also writes the game's settings file, in the game's folder.

`src/core/settings.zig` reads `launcher.ini` and writes it, through a temporary file that then takes
its place. `src/core/ini.zig` changes the lines of the keys that change and leaves the others as they
are, so that a version of the launcher keeps the keys it doesn't know. A file that is there but can't
be read is never written over.

The settings have these sections:

| Section | Keys |
|---|---|
| `[Launcher]` | `Installation`: the id of the installation shown last. `Played`: the id of the one played last. `Engine`: the id of the engine chosen last, which a new installation gets when it is external. And the preferences below |
| `[Installation <id>]` | `Game`, `Folder`, `Name`, `Release` (the one it was installed from, where the launcher knows it), `Engine` (the id of its external engine, left out when it follows the version in use), `Version` (the version it stays on, which it has in place of `Engine`), `Made`: `yes` when the launcher made the folder, otherwise `no`, `MadeFolder`: which one it made, without which `Made` counts as `no`, `Option <id>` for each launch option that is kept, `Incomplete`: `yes` from before an install starts until it has succeeded, and as long as that `Disc1`, `Disc2` and so on: what the install was given for each of the game's media, and `Whole1`, `Whole2`: the engine and its version, for one that it had copied whole when it stopped, and `Option-` with an option's id: the advanced options that aren't at their default |
| `[Copy <id>]` | `Folder`: the folder of a copy that isn't whole yet, or the stage of a completion |
| `[Engine <id>]` | `Engine` (its description's id), `Kind` (`managed` or `external`), `Program` (its path) and `Version` |
| `[Versions <engine>]` | `Current`: the id of the managed version in use. `Previous`: the id of the one before the last update. `Left`: the version the player went back from |

The preferences are in `[Launcher]`. `Preferences.of` is the one place that reads them, and
`Launcher.setPreference` the one that changes them. The launcher's settings screen
(`src/screens/preferences.zig`) draws the list in `src/core/preferences.zig`. A new preference is a field
of `Preferences`, its key, its words and a line of that list.

| Key | Default | Meaning |
|---|---|---|
| `CheckUpdates` | `yes` | The launcher may go on the network by itself. With `no` it connects only when the player asks |
| `AutomaticUpdates` | `no` | An update of the engine is installed without a click |
| `Prereleases` | `no` | Pre-releases are offered too |
| `OlderVersions` | `1` | How many versions older than the one in use are kept, up to 255. The screen goes up to 10. A lower number holds from the next update on |
| `WhilePlaying` | `minimize` | What the window does when the game starts: `stay`, `minimize` or `close` |
| `StartGame` | `no` | The launcher starts the game as it opens |

An entry that this version doesn't understand stays in the file, and its id isn't given again.

## Tests that run a program

The tests run a stand-in in place of the engine, `src/core/stand_in_program.zig`, which the build
makes for them alone. `stand_in.Program` (`src/core/stand_in.zig`) puts a copy of it in a temporary
folder and gives it its replies: what it writes, the files it makes, its exit code, and whether it stays
running. An installer that outlived the launcher is a file that the test holds itself, in place of the
installer (`held.zig` tells no difference), so that this is tested on every system.

`stand_in_network.zig` stands in for the network: it answers each address with what the test gave,
and `publish` puts out a release of the stand-in engine. `stand_in_archive.zig` makes the archives.
Only `src/core/fetch.zig` is tested with a server, one of its own on this machine: tests alone may
ask it without HTTPS.

## Drawing

Dear ImGui draws through SDL's renderer, which uses the graphics system the machine has, and draws in
software where there is none.

### The look

The launcher has one look, taken from OpenReliant's website: the game's orange on a dark blue-black,
titles in Newtown, the face of the game's menus, and the words of buttons and tabs in capitals, in
Rajdhani. Buttons and panels have their top left and bottom right corners cut, and a panel under the
pointer or the keyboard shows the display's brackets in its corners. Behind every page, the ground has a
few stars and two glows, one warm and one blue. Fields, menus and scroll bars have square corners.
OpenReliant's Predator, in orange lines, sits at the right end of a page's title, 130 pixels wide, when
the title leaves room for it.

| File | What it holds |
|---|---|
| `src/ui/theme.zig` | The colours, and Dear ImGui's style set from them |
| `src/ui/fonts.zig` | The faces and their sizes. Newtown is asked at a smaller size than the others, since its capitals are taller |
| `src/ui/shapes.zig` | The cut corners, the brackets and the ground |
| `src/ui/widgets.zig` | The controls, which draw their buttons and panels with those shapes |
| `src/ui/predator.zig` | The lines of the Predator, under CC BY-SA 4.0 ([deps/predator](../deps/predator/README.md)) |

The two faces of the website are in `deps/`, beside their licences, and are the only binary files that
`scripts/check-files.sh` lets in. IBM Plex Sans, for the rest of the text, comes with the build.

The launcher has OpenReliant's icon ([assets/icon](../assets/icon/README.md)). On Windows the program
carries it, and the window takes it from there. On macOS and Linux, `src/main.zig` gives it to the window.
