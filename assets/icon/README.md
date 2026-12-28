# The launcher's icon

The launcher has OpenReliant's icon: the letters OR in Newtown, the face of the website's headings and
of the game's menus, on the website's dark sky. It takes nothing from the game.

| File | What it is |
|---|---|
| `openreliant.ico` | For Windows: the program carries it, and Windows shows it for the file, the window and its taskbar button |
| `openreliant-256.png`, `openreliant-512.png` | For macOS and Linux: the launcher gives them to its window, and macOS shows it in the Dock |

`build.zig` puts the `.ico` in the program (`addWindowsResources`) and embeds the PNGs (`addIcon`), which
`src/main.zig` gives to the window.

## Source and licence

The files are OpenReliant's `assets/icon/openreliant.ico`, `openreliant-256.png` and
`openreliant-512.png`, at commit `cb846205b93c00e05a734f431ad6f7767a90d33e`, where `openreliant.svg`
is their source. The icon is OpenReliant's own work, under the
[Mozilla Public License 2.0](../../LICENSE) as the launcher is. Newtown is by Roger White, from Roger's
Fonts, and is in the public domain ([deps/newtown](../../deps/newtown/LICENSE.md)).
