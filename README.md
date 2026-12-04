# MultiTelema

A Custom Shaders Patch Lua app for Assetto Corsa: telemetry for up to four cars at once, read
from `ac.getCar(i)`. It works in normal driving and in merged replays, and the overlay resizes
for 16:9 as well as for the full width of a vertical (9:16) recording — there is no separate
portrait mode.

Each slot has a colour; the header card shows the driver, speed and gear, the tracks below show
throttle, brake, steering and (optionally) clutch, and every enabled car leaves a flat band of
its colour on the track for the last 20 seconds.

## Requirements

- Assetto Corsa with Custom Shaders Patch.
- Lua 5.1 and [mise](https://mise.jdx.dev) for the development tasks.

## Install

Download `MultiTelema-<version>.zip` from [Releases](../../releases/latest) and drag it onto
Content Manager, or copy the content of `dist/` into `assettocorsa/apps/lua/MultiTelema/`.
In-game, open the `MultiTelema` app from the app list; its settings window opens separately.

## Development

```
mise run sdk        # link the game's CSP Lua SDK into .sdk for LuaLS
mise run build      # assemble the app into dist/
mise run package    # build and pack MultiTelema-<version>.zip for Content Manager
mise run sync       # build and copy dist/ into the game
mise run watch      # sync on every change
mise run check      # offline harness: lua5.1 tests/run.lua
mise run lint       # selene against the Lua 5.1 + CSP standard
mise run fmt        # stylua
```

`AC_APP_DIR` points at the app folder inside Assetto Corsa and must be set in `mise.local.toml`
(gitignored), which mise reads automatically:

```toml
[env]
AC_APP_DIR = "/path/to/assettocorsa/apps/lua/MultiTelema"
```

The sync only ever copies `dist/`, so the game folder is exactly what ships.

## Layout

```
manifest.ini           window and callback registration
icon.png               app icon, 128x128
MultiTelema.lua        entry point; the name must match the app folder
src/config.lua         ac.storage, the state cache, setters, reset
src/roster.lua         slots: car binding, colour, car handle
src/channels.lua       trace registry: key, label, field, default
src/clock.lua          history clock: replay, pause, seek, step clamping
src/buffer.lua         60 Hz ring buffer, replay, resets
src/trace_curve.lua    monotone cubic polyline of one trace
src/renderer.lua       zero-GC drawing of the window, header, traces and live bars
src/trail.lua          ring buffer of world-space trail points, sampling, resets
src/trail_renderer.lua world-space band in main.track.transparent
src/settings_ui.lua    settings window
tests/run.lua          offline harness with CSP mocks
docs/                  ADRs, in-game checklist, agent notes
```

Modules load through `require('src.<name>')`. `dist/` is a build artifact and is never edited by
hand.

## Docs

- [`SPEC.md`](SPEC.md) — the behaviour contract: settings, buffer, rendering, trails, edge cases.
- [`GLOSSARY.md`](GLOSSARY.md) — the vocabulary the code, the spec and the tickets share.
- [`docs/adr/`](docs/adr) — why the app is built the way it is.
- [`docs/in-game-checklist.md`](docs/in-game-checklist.md) — the manual pass the offline harness
  cannot cover.
- [`AGENTS.md`](AGENTS.md) — instructions for coding agents.

## License

MIT, see [`LICENSE`](LICENSE).
