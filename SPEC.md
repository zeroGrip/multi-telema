# MultiTelemetry — technical specification

A CSP Lua app for Assetto Corsa: live telemetry for up to four cars read from `ac.getCar(i)`,
in normal driving and in merged replays. The window resizes for 16:9 and for the full width
of a vertical (9:16) recording. There is no separate "portrait mode": the layout depends only
on the actual window size.

**Spec revision:** 2 (2026-12-01). Section numbers are stable so that ADRs and docs can cite
them; §1–2 are retired — the file tree lives in `README.md` and the manifest itself is the
source of truth for `manifest.ini`, so this page starts at §3.

## 3. Entry point and manifest

`manifest.ini` registers two windows and the update callback; `MultiTelemetry.lua` is the
entry point and its name must match the app folder. Modules load through
`require('src.<name>')`.

* `[SIM_CALLBACKS] UPDATE = update` is mandatory: without it `script.update` is never called
  at all.
* Callbacks live in the `script` table: `script.update(dt)`, `script.windowMain(dt)`,
  `script.windowSettings(dt)`.
* The settings window opens from the AC app menu and does not show itself on start.
* The widget is frameless: a title bar in a vertical recording is dead pixels. `FIXED_SIZE`
  and `AUTO_RESIZE` must not be set: the user owns the size.
* `SIZE`/`MIN_SIZE` are the start and minimum sizes. The minimum is duplicated from code via
  `ac.setWindowSizeConstraints('main', min, max)` (called once at load, under `pcall`).
* If `NO_TITLE_BAR` in the current CSP build does not let the window be dragged by its edges,
  bring back a thin header (`DARK_HEADER`) or size presets in the settings. Verification lives
  in `docs/in-game-checklist.md`.

```lua
local config = require('src.config')
local buffer = require('src.buffer')
local renderer = require('src.renderer')
local settingsUI = require('src.settings_ui')
local trail = require('src.trail')

-- Registers render.on('main.track.transparent', ...) once, at load.
require('src.trail_renderer')

local state = config.state
local windowDrawn = false
local hiddenFor = 0

function script.update(dt)
    -- The trail is independent of the widget: sampling is not gated by windowDrawn.
    trail.update(dt, state)

    if not windowDrawn then
        hiddenFor = hiddenFor + dt
        if hiddenFor > 0.25 then buffer.reset() end
        return
    end
    hiddenFor = 0
    windowDrawn = false
    buffer.update(dt)
end

function script.windowMain(dt)
    windowDrawn = state.showChannels
    renderer.draw(dt, state)
end

function script.windowSettings(dt)
    settingsUI.draw(dt, state)
end
```

* `windowDrawn` is set in `windowMain` from `state.showChannels` and consumed by `script.update`
  on the next frame. With "Show channels" off the widget draws nothing and counts as hidden,
  so the telemetry buffers reset; the trail is unaffected.
* If the widget stays hidden for longer than 0.25 s the buffers are reset: a trace must not
  show a gap "before hiding / after showing". The trail is exempt — it is not part of the
  widget.
* `config.lua` loads values and builds `state` on `require`. Loading must not fail:
  `ac.storage` is always available.

## 4. Configuration and storage (`src/config.lua`)

`ac.storage` does not support nested tables. Every key is flat. Writes go through
`StoredValue` only:

```lua
local store = {}
store.slot1Enabled = ac.storage('slot1Enabled', true)   -- :get() / :set(v)
```

`ac.storage.foo = 1` must not be used: that path stores strings only.
Values: `string | number | boolean | vec2 | vec3 | vec4 | rgb | rgbm`. `rgbm` is supported, so
colours are stored as colours, not as hex strings.

### Keys and defaults

Slots `1..4`:

| Key | Default |
| --- | --- |
| `slot1Enabled` / `slot2Enabled` | `true` / `true` |
| `slot3Enabled` / `slot4Enabled` | `false` / `false` |
| `slot1Car`..`slot4Car` | `0`, `1`, `2`, `3` |
| `slot1Color` | `rgbm(0.0314, 0.4196, 0.4627, 1.0)` `#086B76` |
| `slot2Color` | `rgbm(0.2392, 0.2314, 0.6196, 1.0)` `#3D3B9E` |
| `slot3Color` | `rgbm(0.46, 1.00, 0.01, 1.0)` Lime |
| `slot4Color` | `rgbm(1.00, 0.16, 0.52, 1.0)` Magenta |

Display:

| Key | Default |
| --- | --- |
| `showChannels` | `true` — master switch; off hides the whole telemetry widget |
| `showHeader` | `true` |
| `showGas` | `true` |
| `showBrake` | `true` |
| `showSteer` | `true` |
| `showClutch` | `false` |
| `showLiveBars` | `true` |
| `showTrails` | `true` — the main ribbon; pedal edges and apex marks toggle separately |
| `showPedalLines` | `false` — throttle/brake strips on the trail |
| `showApexMarks` | `true` — speed-minimum bars on the trail |

Style and graphs:

| Key | Default | Range |
| --- | --- | --- |
| `timeWindow` | `5.0` | `2.0..10.0` s |
| `maxSteerDeg` | `180` | `90..540` deg |
| `lineThickness` | `2.0` | `1.0..5.0` px |
| `bgAlpha` | `0.72` | `0.0..1.0` |
| `fontScale` | `1.0` | `0.8..1.5` |
| `trailWidth` | `0.1` | `0.1..2.0` m |
| `trailBrightness` | `0.5` | `0.1..2.0` — config only |
| `trailOpacity` | `1.0` | `0.0..1.0` |
| `trailHeight` | `0.05` | `0.0..0.30` m — config only |
| `trailStack` | `0.01` | `0.0..0.05` m — config only |
| `trailCurve` | `0.5` | `0.0..1.0` — share of the tonemapping inversion |
| `trailSaturation` | `1.0` | `0.0..2.0` |
| `trailExposureWeight` | `0.0` | `0.0..2.0` |
| `trailGlow` | `0` | `0.0..0.1` — strength of the additive halo, suppressed while pedal lines are on |
| `trailPedalWidth` | `0.06` | `0.0..` m — config only, clamped to half the ribbon |
| `trailMarkOpacity` | `0.7` | `0.0..1.0` — config only, independent of `trailOpacity` |
| `trailMarkOverhang` | `0.15` | m — config only, beyond each ribbon edge |
| `trailMarkThickness` | `0.03` | m — config only, along the tangent |
| `trailMarkWindow` | `10` | samples — config only, half-width of the speed window |
| `trailMarkDrop` | `1` | km/h — config only, minimum drop from the window maximum; `0` is debug-only |
| `trailMarkTurnDeg` | `15` | deg — config only, minimum heading change |
| `trailMarkMinSpeed` | `10` | km/h — config only, below this no mark |
| `trailMarkSpacing` | `30` | m — config only, minimum distance between marks |

There are no `showDeltas` and `showSpeedTrace` keys. There are no presets.

### The `state` cache

`config.state` is a plain Lua table built once at load:

```lua
state = {
    showChannels = true, showHeader = true, showGas = true, showBrake = true,
    showSteer = true, showClutch = false, showLiveBars = true, showTrails = true,
    showPedalLines = false, showApexMarks = true,
    timeWindow = 5.0, maxSteerDeg = 180, lineThickness = 2.0,
    bgAlpha = 0.72, fontScale = 1.0,
    trailWidth = 0.1, trailBrightness = 0.5, trailOpacity = 1.0,
    trailHeight = 0.05, trailStack = 0.01,
    trailCurve = 0.5, trailSaturation = 1.0, trailExposureWeight = 0.0,
    trailGlow = 0, trailPedalWidth = 0.06,
    trailMarkOpacity = 0.7, trailMarkOverhang = 0.15, trailMarkThickness = 0.03,
    trailMarkWindow = 10, trailMarkDrop = 1, trailMarkTurnDeg = 15,
    trailMarkMinSpeed = 10, trailMarkSpacing = 30,
}
```

Slots do not live in `config.state`: `roster.lua` owns them (`roster.state.slots` —
`{ enabled, car, color }` per slot, see ADR-0001). `buffer.lua`, `renderer.lua`, `trail.lua`
and `trail_renderer.lua` read `config.state` and the slots through the roster accessors.
Setters update `ac.storage` and the state at the same time:

```lua
function config.setBool(key, value)  -- showChannels, showHeader, showTrails, showPedalLines,
                                     -- showApexMarks, ...
function config.setNumber(key, value) -- timeWindow, maxSteerDeg, lineThickness, bgAlpha, fontScale,
                                     -- trailWidth, trailBrightness, trailOpacity, trailHeight,
                                     -- trailStack, trailCurve, trailSaturation,
                                     -- trailExposureWeight, trailGlow, trailPedalWidth,
                                     -- trailMarkOpacity, trailMarkOverhang, trailMarkThickness,
                                     -- trailMarkWindow, trailMarkDrop, trailMarkTurnDeg,
                                     -- trailMarkMinSpeed, trailMarkSpacing
function config.setSlotEnabled(index, enabled)
function config.setSlotCar(index, carIndex)
function config.setSlotColor(index, color) -- color: rgbm
function config.resetDefaults()
```

Setters are called from the settings window only — never from the draw frame.

### The `CLUTCH_INVERT` constant

```lua
config.CLUTCH_INVERT = false
```

The CSP reference says `clutch` is "from 0 to 1 (1 for pedal fully depressed)", so there is no
inversion by default. If the game turns out to behave the other way, flip one constant instead
of touching the buffer code.

## 5. Ring buffer and replay (`src/buffer.lua`)

### The channel registry (`src/channels.lua`)

One ordered list of traces: THR, BRK, STR, CLT. Each record ties together everything that must
agree between modules:

| Field | Meaning |
| --- | --- |
| `key` | settings key and `config.state` key |
| `label` | axis label (`THR` …) |
| `title` | checkbox title in the settings |
| `field` | `car` field and slot array name |
| `steer` | signed scale from `maxSteerDeg`, centre line |
| `invert` | invert the sample via `config.CLUTCH_INVERT` |
| `default` | default of the bool setting |

`buffer`, `renderer`, `settings_ui` and `config` read this list and nothing else: a new trace
with a direct `car.<field>` field is one record, not four parallel edits. `showChannels`,
`showHeader`, `showLiveBars`, `showTrails`, `showPedalLines` and `showApexMarks` are not
channels: they have neither a buffer field nor a track.

### The buffer

* `SAMPLE_RATE = 60`, `SAMPLE_DT = 1 / 60`, `MAX_SAMPLES = 1200` (20 s at 60 Hz, 10 s at
  120 Hz).
* For each of the 4 slots a `time` array is preallocated, plus one array per
  `channels.TRACES` record (`gas`, `brake`, `clutch`, `steer`), all `MAX_SAMPLES` long, and
  `head = 0`, `count = 0`, `lastCarIdx = -1`. There is no `speed` array: speed plays no part
  in the traces.
* `time[i]` is the sample time in seconds on the history clock (`buffer.clock.now`). The
  renderer derives `x` from it, so a replay at 16–33 Hz does not leave artificial shelves
  between 60 Hz samples.
* `buffer.clock` is the history clock (`clock.lua`). `now` advances by `dt` (live) or by the
  replay time; the renderer computes the age as `buffer.clock.now - slot.time[i]`.
* Everything is allocated at module load. `update` creates no tables.
* The module exports `buffer.slots`, `buffer.clock`, `buffer.reset()` for the offline harness
  and debugging.

### `buffer.reset()`

Resets all 4 slots (`head = 0`, `count = 0`, `lastCarIdx = -1`), `accum = 0` and
`buffer.clock:clear()` — which zeroes the time but keeps the replay mode (otherwise a reset on
replay entry would loop).
Called on: replay entry, replay exit, a replay frame jump, hiding the window, a car change in a
slot, disabling a slot, an invalid car index.

### The clock (`src/clock.lua`)

One replay-car copy per history: buffer and trail have their own instances, because the buffer
only runs on drawn frames while the trail runs on all of them. `clock:step(dt, sim)` sets the
fields: `now`, `dt`, `replay`, `ticked`, `reset`.

* `MAX_STEP = 0.1` — a longer frame (loading, alt-tab) stretches the axis by at most 0.1 s.
* `REPLAY_JUMP_FRAMES = 30` — a frame jump beyond this counts as a seek, not as playback.
* Replay entry/exit, seeking backwards and a frame jump produce `reset = true` and `now = 0`.
* `isPaused`, `replayPlaybackRate == 0` or `dt <= 0` do not move the clock; `lastReplayFrame`
  is still updated.
* `ticked` — the replay frame changed; the consumer takes exactly one sample.
* `clock:clear()` zeroes `now` while keeping the mode; `clock:restart()` forgets the mode too
  (a full reset, needed by the harness only).

### `buffer.update(dt)`

`local sim` is a module-level variable. The `ac.getSim()` handle is cached on the first call
(it is a live proxy; its fields are read fresh every frame), so `ac.getSim()` is not called
again. If `sim == nil`, return.

1. `buffer.clock:step(dt, sim)`.
2. `buffer.clock.reset` → `buffer.reset()`; return.
3. Replay (`buffer.clock.replay`): if `buffer.clock.ticked` — `sample(buffer.clock.now)`;
   return. This is replay time, not wall time: slow motion and fast-forward keep the axis in
   replay seconds. One sample per replay frame removes the zero-order-hold shelves.
4. Live: `accum = accum + buffer.clock.dt`.
5. `while accum >= SAMPLE_DT - 1e-9 do` — `sample(buffer.clock.now - accum + SAMPLE_DT)`,
   then `accum = accum - SAMPLE_DT`. A tick is stamped with the end of its interval; if one
   frame closes several ticks they still get distinct stamps.
6. `sample(time)` — for `i = 1, 4`:

```lua
local slot = slots[i]
local car, idx = roster.car(i, sim) -- slot enabled, index in range, ac.getCar ~= nil

if car == nil then
    if slot.lastCarIdx ~= -1 then resetSlot(slot) end
    slot.lastCarIdx = -1
else
    if idx ~= slot.lastCarIdx then resetSlot(slot); slot.lastCarIdx = idx end
    local h = (slot.head % MAX_SAMPLES) + 1
    slot.head = h
    if slot.count < MAX_SAMPLES then slot.count = slot.count + 1 end
    for c = 1, channels.TRACE_COUNT do
        local channel = channels.TRACES[c]
        local value = car[channel.field]
        if channel.invert and CLUTCH_INVERT then value = 1.0 - value end
        slot[channel.field][h] = value
    end
    slot.time[h] = time
end
```

Changing `maxSteerDeg` does not recompute the history: the buffer holds degrees and the scale
is applied at draw time.

## 6. Rendering (`src/renderer.lua`)

All coordinates are local: `0, 0` .. `winSize.x, winSize.y`.

### Preallocated objects (at module load)

```lua
local p1, p2, pt = vec2(), vec2(), vec2()

local COL_BG      = rgbm(0.05, 0.06, 0.08, 1.0)  -- mult = state.bgAlpha every frame
local COL_BORDER  = rgbm(1, 1, 1, 0.12)
local COL_TRACK   = rgbm(1, 1, 1, 0.03)
local COL_GRID    = rgbm(1, 1, 1, 0.08)
local COL_CENTER  = rgbm(1, 1, 1, 0.18)
local COL_TEXT    = rgbm(1, 1, 1, 0.85)
local COL_DIM     = rgbm(1, 1, 1, 0.55)

local FONT_BOLD = ui.DWriteFont('Segoe UI', '@System'):weight(ui.DWriteFont.Weight.Bold)

local SPEED_STR = {}   -- [0..450] = "0".."450"
local GEAR_STR  = {}   -- [-1..9] = "R", "N", "1".."9"
local UNIT_TEXT = 'km/h'
```

* `SPEED_STR` is built once (`tostring` at load is allowed); the value is clamped with
  `math.clampN(floor(speed + 0.5), 0, 450)`.
* `GEAR_STR`: `-1 -> "R"`, `0 -> "N"`, `1..9 -> "1".."9"`; a gear above 9 is clamped to `"9"`.
* `UNIT_TEXT` is the `"km/h"` caption: a small regular (not bold) font at `11 * fontScale`
  next to the bold digits.
* `FONT_BOLD` is the bold Segoe UI face for speed and gear; the driver name and `km/h` are
  drawn with the regular font.
* There are no `DELTA_SPD_STR` / `DELTA_DIST_STR` tables.
* `COL_BG.mult` is set from `state.bgAlpha` at the start of the frame; `rgbm()` is never called
  in a frame.

### Caches

* `driverNames[carIdx]` — updated only when `sim.carsCount` changes. `ac.getDriverName(i)` is
  not called in a frame.
* `trunc[slot]` — `{ car = -1, cardW = 0, fontScale = 0, text = '', textW = 0 }`.
  The name truncation is recomputed only when `carIdx`, `cardW` or `fontScale` changed. Inside
  the recomputation `string.sub` and `ui.measureDWriteText` are allowed.
* `activeSlots[1..4]` and `activeTracks[1..4]` — preallocated arrays plus counters. A frame
  only writes into them by index, without creating tables.

### Frame layout

The geometry is measured once per frame into a preallocated `layout` table by
`measureLayout(state, w, h, activeTrackCount)`; `drawCard(cardIndex, state)` and
`drawTrack(track, state, t)` read its fields (`x0,y0,x1,y1`, `headerH`, `headerX0`, `cardW`,
`areaTop`, `trackH`, `plotX0/plotX1/plotW`, `tracks[t].y0/y1`, `barX[s]`) and do not redo the
arithmetic. `measureLayout` returns `true` if `plotW >= MIN_PLOT_W` (`40`) — traces are drawn
only then. Named constants: `HEADER_H = 54`, `TRACK_GAP = 6`, `BAR_W = 5`, `BAR_STRIDE = 7`,
`BAR_INSET = 4`, `LABEL_W = 30`.

### The frame

1. If `state.showChannels == false`, return without drawing: the whole widget is hidden and
   only the on-track trails remain. Otherwise `local size = ui.windowSize()`;
   `local w, h = size.x, size.y`. If `w < 64` or `h < 48`, return.
2. Background: `p1:set(0, 0)`, `p2:set(w, h)`, `ui.drawRectFilled(p1, p2, COL_BG, 0)`.
   Border: `ui.drawRect(p1, p2, COL_BORDER, 0, ui.CornerFlags.All, 1)`. Corners are not
   rounded. Inner padding `pad = 8`: `x0 = 8`, `y0 = 8`, `x1 = w - 8`, `y1 = h - 8`.
3. Active slots: the slot is enabled and `ac.getCar(idx) ~= nil` (index within
   `0..sim.carsCount-1`). If `activeSlotCount == 0`, return (only the background is drawn).
4. Header (`showHeader == true`); `headerH`/`headerX0`/`cardW` come from `measureLayout`:
   * `headerH = 0`; with `showHeader`, `headerH = math.floor(54 * state.fontScale)`, and with
     `activeTrackCount == 0` — `headerH = y1 - y0` (the header takes the full height).
   * `cardW = (x1 - headerX0) / activeSlotCount`; card `i` starts at
     `cx = headerX0 + (i - 1) * cardW`. When there are active traces,
     `headerX0 = x0 + 30` (the width of the `THR`/`BRK`/`STR`/`CLT` label column); otherwise
     `headerX0 = x0` so the colour stripe and the first driver's name start where the plot
     starts.
   * Colour stripe on the left: 4 px over the full card height, inset 4 px top and bottom,
     no rounding.
   * Two lines per card: the name on top, below it the speed with the small regular `"km/h"`
     and the gear — all left-aligned, starting at the colour stripe. The name is truncated to
     `cardW - 24`; the speed line shrinks to the card width if it does not fit.
   * Speed: `SPEED_STR[clamp(floor(car.speedKmh + 0.5), 0, 450)]`, gear:
     `GEAR_STR[clamp(car.gear, -1, 9)]`, size `20 * fontScale`, bold `FONT_BOLD`.
     `"km/h"` is `11 * fontScale`, regular font, between the speed and the gear.
   * No deltas: the header does not read `splinePosition` or `trackLengthM`.
5. Traces (`areaTop`/`trackH`/`plotX0`/`plotX1`/`plotW`/`barX` come from `measureLayout`):
   * `activeTracks` are the `channels.TRACES` records for which `state[channel.key]` is set,
     in registry order. `channel.field` is the slot array, `channel.label` the axis label,
     `channel.steer` the signed scale. `activeTrackCount` is the number of active channels.
   * `areaTop = y0 + headerH + 6`, `areaH = y1 - areaTop`;
     `trackH = (areaH - 6 * (activeTrackCount - 1)) / activeTrackCount`.
     Track `t`: `ty0 = areaTop + (t - 1) * (trackH + 6)`, `ty1 = ty0 + trackH`.
   * `barAreaW = 0`; with `showLiveBars`, `barAreaW = activeSlotCount * 7 + 4`.
   * `labelW = 30`, `plotX0 = x0 + labelW`, `plotX1 = x1 - barAreaW`,
     `plotW = plotX1 - plotX0`. If `plotW < 40`, do not draw traces (header only).
   * Track background: `ui.drawRectFilled((plotX0, ty0), (plotX1, ty1), COL_TRACK, 0)`.
   * Grid: horizontal lines at 0 %, 50 % and 100 % of the height — `COL_GRID`.
     For a channel with `steer = true`, additionally the 0° centre line — `COL_CENTER`.
   * Label on the left: `channel.label`, `COL_DIM`, `11 * fontScale`.
6. Curves:
   * The window is fixed: the right edge is "now" (`buffer.clock.now`). A sample's age is
     `age = buffer.clock.now - slot.time[idx]`; if `age > state.timeWindow` the sample is not
     drawn. `x = plotX1 - (age / state.timeWindow) * plotW`.
   * Ring index: `((head - k - 1) % MAX_SAMPLES) + 1`, where `k` is the offset from the newest
     sample. The buffer is first scanned newest to oldest up to the first sample older than the
     window, then the points are drawn oldest to newest.
   * `y` for a channel without `steer`: the value `v` is already `0..1`,
     `y = ty1 - v * (ty1 - ty0)`.
   * `y` for a channel with `steer`: `v = math.clampN(steer / state.maxSteerDeg, -1, 1)`,
     `y = (ty0 + ty1) / 2 - v * (ty1 - ty0) / 2`.
   * Smoothing: a monotone cubic (Fritsch–Carlson) through the real points, in
     `trace_curve.lua`. Tangents are limited to `3 * min(|d0|, |d1|)`, so peaks are neither
     inflated nor cut off. `curve:build(xs, ys, n, ty0, ty1)` writes the polyline to
     `curve.x/curve.y` and returns `curve.count`; inner points are clamped to `[ty0, ty1]`.
     A segment is subdivided into 1–6 steps by length (≈8 px per step); on a straight line the
     cubic degenerates into a straight line. The `xs`, `ys` arrays are preallocated in the
     renderer for `MAX_SAMPLES + 1`; tangents and output live in
     `trace_curve.new(MAX_SAMPLES)`.
   * Path: `ui.pathClear()` → `pt:set(curve.x[i], curve.y[i])`, `ui.pathLineTo(pt)` for every
     polyline point → `ui.pathStroke(slot.color, false, state.lineThickness)`. With `n < 2`
     the path is not drawn.
   * The last value is held to the right edge (`x = plotX1`) so the line reaches "now" between
     replay frames.
   * On the right edge: `ui.drawCircleFilled(pt, state.lineThickness + 1.2, slot.color, 10)`.
7. Live bars (`showLiveBars`): area `[plotX1 + 4, x1]`. For every active slot a 5 px bar with
   a 2 px gap, bottom-up, value from the channel's last sample (`steer = false`: `0..1`;
   `steer = true`: `(v + 1) / 2`). Colour is `slot.color`.
8. Font: `ui.pushDWriteFont('Segoe UI')` at the start of the frame, `ui.popDWriteFont()` at the
   end. Bold via `;Weight=Bold` is not confirmed — if it does not work the default stays.

## 7. Settings window (`src/settings_ui.lua`)

Zero-GC is not required here: the window draws only while being interacted with. The control
list:

* Slots 1..4: `ui.checkbox` — enabled; `ui.combo` — car (driver name from `ac.getDriverName`,
  fallback `#<idx>`), the combo has no visible label (`##slotNCar`), so the colour square
  `ui.colorButton` goes right next to it; `ui.itemPopup` on a left click opens a popup with
  `ui.colorPicker` (`ui.ColorPickerFlags.NoAlpha`).
* "Track trails" section (after the slots, before the channels): the "Main line" checkbox
  (`showTrails`), the "Pedal lines" checkbox (`showPedalLines`), the "Apex marks" checkbox
  (`showApexMarks`) and the sliders "Trail width" (`trailWidth`, 0.1..2.0 m, `%.2f m`),
  "Trail opacity" (`trailOpacity`, 0..1, `%.2f`) and "Glow" (`trailGlow`, 0..0.1, `%.3f`).
  The Glow slider is greyed out while "Pedal lines" is on (the halo is suppressed, see §9).
  `trailBrightness`, `trailHeight`, `trailStack`, `trailCurve`,
  `trailSaturation`, `trailExposureWeight` and every `trailPedal*`/`trailMark*` value are gone
  from the window: the values are tuned and live in `config.lua`. There is no age fade: the
  whole band inside the 20 s is drawn with the single `trailOpacity`.
* Channels: `showChannels` (master switch: off hides the whole widget), `showHeader`, then
  the four `channels.TRACES` records (checkbox `channel.title`, key `channel.key`), then
  `showLiveBars`.
* Sliders: `timeWindow` (2..10), `maxSteerDeg` (90..540), `lineThickness` (1..5),
  `bgAlpha` (0..1), `fontScale` (0.8..1.5).
* "Reset to defaults" button — `config.resetDefaults()`.
* The whole list is wrapped in `ui.childWindow('settingsScroll', ui.availableSpace(), content)`:
  there are more controls than fit into a 420×720 window, and without the child area the bottom
  sliders and the reset button would be clipped. The child area scrolls.

There are no presets. There is no delta toggle. There is no speed trace toggle.

`ui.checkbox(label, value)` only reports "clicked"; the code writes the new value:
`if ui.checkbox('Gas', state.showGas) then config.setBool('showGas', not state.showGas) end`.
`ui.colorButton` draws only the colour square (it does not open the picker itself), so the
popup is attached explicitly with `ui.itemPopup(id, ui.MouseButton.Left, content)`; inside is
`ui.colorPicker` with `ui.ColorPickerFlags.NoAlpha`, mutating the colour in place and saving it
on `true`.

## 8. Zero allocation per frame

Inside `script.update`, `script.windowMain`, `renderer.draw`, `trail.update` and
`trail_renderer.draw` it is forbidden to:

1. Create `vec2()`, `rgbm()` or any `{}` tables. Only the module pools `p1`, `p2`, `pt` with
   `:set(x, y)`.
2. Call `tostring()`, `string.format()` or `..` on numbers. Strings come only from
   `SPEED_STR`, `GEAR_STR`, `UNIT_TEXT` and the preallocated `channel.label` of
   `channels.TRACES`.
3. Call `ac.getDriverName(i)` or `ac.storage` — names are cached by `sim.carsCount`, settings
   are read from `config.state`.
4. Call `ui.measureDWriteText` without need — the result is cached per slot by
   `(carIdx, cardW, fontScale)`.
5. Create closures, call `pcall` in a frame, or use `table.insert`/`table.sort`.

Allowed: `math.clampN`, `math.floor`, arithmetic, reading `car`/`sim` fields, `ui.*` calls with
preallocated objects. `ac.getCar(idx)` is called in a frame (live proxy, cheap); `ac.getSim()`
is called once per module lifetime.

## 9. On-track trails (`src/trail.lua`, `src/trail_renderer.lua`)

Every enabled car leaves a flat band of its own colour on the surface for the last 20 seconds.
The trails do not depend on the widget window. There are three independent switches:
`showTrails` (the main ribbon and its glow, on by default), `showPedalLines` (off) and
`showApexMarks` (on); the buffer keeps sampling while any of them is on. These are separate
modules and `buffer.lua` is not extended: telemetry needs a sample every 1/60 s, the trail
needs a point only once the car has moved far enough.

### The buffer (`src/trail.lua`)

* `MAX_POINTS = 1200` per slot (20 s at 60 points/s; the 1.5 m threshold covers ~324 km/h).
* Arrays `x, y, z, ux, uy, uz, time, gas, brake, speed` plus `head`, `count`, `lastCarIdx`,
  `lastX/Y/Z`, `lastTime`. Everything is allocated at load; no tables are created in a frame.
* A point is the world position `car.position` and `car.up` (the surface normal). According to
  the docs `car.position` corresponds to the model-space zero, i.e. road level.
* `gas` and `brake` are `car.gas`/`car.brake` clamped to `0..1`; `speed` is `car.speedKmh`
  clamped to `>= 0`. A nil or non-finite sample becomes 0. They are stored at the same instant
  as the position, so a pedal edge and an apex mark describe the car as it passed that point.
* `trail.clock` is the trail clock (`clock.lua`), independent of `buffer.clock`: the trail
  runs on every frame, the buffer only on drawn ones. Step, pause, replay, seek and clamping
  follow the same rules as §5; `trail` uses `clock.ticked` to decide when to take a point.
* `trail.resetAll()` calls `trail.clock:clear()`: it zeroes time and points but keeps the mode
  — otherwise entering a replay would reset the clock a second time. The full
  `trail.reset()` (harness) calls `trail.clock:restart()`.
* `trail.update(dt, state)` is called from `script.update` **before** the `windowDrawn` check,
  so the trail lives while the widget is hidden. It only samples; the renderer writes nothing.

Car selection — the rule lives in `roster.car(index, sim)`: the slot is enabled, the `car`
index is within `0..sim.carsCount-1`, `ac.getCar(idx) ~= nil`. A car change, a disabled slot
or a vanished car yield `nil, -1`, and the trail decides for itself what to do about it.

Point recording thresholds:

| Constant | Value | Meaning |
| --- | --- | --- |
| `MIN_SPEED_KMH` | `2` | a standing car leaves no blob; the renderer's live point uses the same threshold |
| `MIN_DISTANCE` | `1.5` m | the normal step |
| `MIN_INTERVAL` | `0.25` s | slow movement |
| `MIN_INTERVAL_DISTANCE` | `0.3` m | together with the interval: one point per 0.25 s |
| `TELEPORT_DISTANCE` | `30` m | a jump into the pits / replay must not draw a line across the map |

A point is recorded if `dist >= 1.5` **or** (`trail.clock.now - lastTime >= 0.25` and
`dist >= 0.3`). A jump with `dist > 30` resets the slot; the new first point is recorded only
if the car is already moving (otherwise the old line simply disappears and waits for movement).

Resets:

| Event | Behaviour |
| --- | --- |
| Car change in a slot | reset the slot |
| Slot disabled or car gone | reset the slot |
| Replay entry/exit | reset everything |
| Seek backwards or a frame jump > 30 | reset everything |
| Session, track (`ac.getTrackID`) or track length change | reset everything |
| `showTrails`, `showPedalLines`, `showApexMarks` all `false` | reset everything, sampling stops |
| Pause | no new points, the trail stands still |

### Geometry and rendering (`src/trail_renderer.lua`)

* Once at load: `render.on('main.track.transparent', cb)`. The callback only draws.
* The visible points of the last 20 s are copied into scratch arrays (oldest → newest). If the
  car is moving (speed at or above `trail.MIN_SPEED_KMH`) and the last point is more than
  0.05 m behind it, a live point at the current position is appended — the band reaches the
  car without being written to the buffer.
* For point `i`: `tangent = normalize(p[i+1] - p[i-1])` (on the ends — the adjacent segment),
  `side = normalize(cross(up, tangent))`, `offset = trailHeight + trailStack * (slot - 1)`
  along `up`. `side` and `offset` do not depend on width, so they are computed once per slot
  (`buildFrames`), and `buildSides(half)` only assembles the edges:
  `L = p + side*half + up*offset`, `R = p - side*half + up*offset`; a segment is the quad
  `L[i], R[i], R[i+1], L[i+1]`. Height and stack come from the settings.
* Glow (`trailGlow` > 0): under the main band three wider additive layers are drawn
  (`BlendAdd`) with widths `half + step * layer`, `step = clamp(half * 0.5, 0.03, 0.18)`, and
  layer alpha `opacity * trailGlow * {0.5, 0.26, 0.12}`. The halo is drawn first, so the core
  covers its centre and the glow shows outside the edges. No textures and no post-processing
  are needed. Then the mode returns to `AlphaBlend` and the core is drawn. The halo is
  suppressed while `showPedalLines` is on: the two overlays fight for the same few centimetres
  beside the ribbon. The stored `trailGlow` is not changed, so the halo returns as soon as
  the pedal lines are turned off.
* No fade: every visible core segment (age up to 20 s) is drawn with the single alpha
  `trailOpacity` from `rgbm.mult`; the pedal edges are the exception and use the pedal value
  as their alpha. Points older than 20 s are simply dropped while copying, so the band ends at
  the 20th second.
* Colour is `roster.color(i)` converted from sRGB to linear
  (`c <= 0.04045 ? c/12.92 : ((c+0.055)/1.055)^2.4`), then:
  1. `trailSaturation` — saturation around luma `0.2126r + 0.7152g + 0.0722b`;
  2. `trailCurve` — `c + m * (-ln(1 - c) - c)`, an approximate inversion of the tonemapping
     (the input is clamped to `0.9`; with `m = 0` this is the previous linear behaviour);
  3. multiplied by `sim.whiteReferencePoint` and by `exposure^(-trailExposureWeight)`,
     where `exposure = sim.cameraExposure * sim.exposureMultiplier`;
  4. `trailBrightness` — the overall multiplier.

  `sim.whiteReferencePoint` is the HDR brightness that looks white on screen. We multiply by it
  ourselves and pass `useWhiteRefPoint = false`: `true` would do the same but without access to
  the intermediate value needed for the curve and exposure.
* Why the curve is needed: the band is drawn before tonemapping, and tonemapping is non-linear
  and compresses saturated colours differently at different exposures. `trailCurve` compensates
  for that compression, `trailExposureWeight` for the residual difference between the white
  point and the actual exposure.
* Pedal edges (`showPedalLines`): two flat strips just outside the core edges, from `half` to
  `half + trailPedalWidth` (clamped to `half`), at the same offset. The left strip is
  `L[i], L[i] + side*strip, L[i+1] + side*strip, L[i+1]` (brake, red); the right strip is the
  mirror (throttle, green). The segment alpha is `(pedal[i] + pedal[i+1]) / 2`, linear, and is
  **not** multiplied by `trailOpacity`; a segment with alpha ≤ `0.004` is skipped. The colours
  are fixed sRGB values (`gas 0.13, 0.80, 0.13`, `brake 1.00, 0.13, 0.13`), through the same
  chain as the ribbon but with saturation 1, so they keep their hue.
* Apex marks (`showApexMarks`): a stateless scan over the speed array. Point `i` is an apex
  when it is a local minimum in `[i - trailMarkWindow, i + trailMarkWindow]`, the drop from the
  window maximum is at least `trailMarkDrop`, the angle between the heading at `i - w` and at
  `i + w` is at least `trailMarkTurnDeg` (so a medium-radius corner still qualifies), the speed
  is at least `trailMarkMinSpeed`, and the horizontal distance from the previous mark is at
  least `trailMarkSpacing`. The mark is a white quad `2 * (half + trailMarkOverhang)` long and
  `trailMarkThickness` wide, centred on the point, perpendicular to the ribbon
  (`tangent = side × up`), lifted 5 mm above the ribbon, alpha `trailMarkOpacity`
  (independent of `trailOpacity`: the bar is a reference, not part of the ribbon). Marks are
  not stored: they appear when the window has passed the apex and disappear with the point.
  They are drawn in a second pass after every slot's ribbon and pedal edges, so one car's
  bar is not buried by another car's ribbon.
* The three overlays are independent: with `showTrails = false` the pedal edges and apex marks
  are still drawn from the same points. The core and its glow need `showTrails`; the strips
  need `showPedalLines`; the bars need `showApexMarks`. The glow additionally needs
  `showPedalLines = false`.
* Slot order 1→4: the bottom layer first.
* Every segment is drawn with one `render.quad(qa, qb, qc, qd, color, nil, false)`. The four
  `vec3` and the single `rgbm` for the halo are reused and mutated — `render.quad` copies the
  values on call, so there are no allocations.
  This is a deliberate rejection of `glBegin`/`glVertex`: the CSP immediate-mode buffer is only
  36 vertices, and a long band lost vertices (`GLRenderer::vertex3f currentIndex> 36`),
  producing dashes, shimmer and driver crashes.
* State: `AlphaBlend`, `CullMode.None` (the vertex winding depends on the turn direction),
  `DepthMode.ReadOnlyLessEqual` (test against the opaque scene, no depth writes; `LessEqual`
  together with the 5 cm lift removes z-fighting on crests). After drawing, the state is
  returned to the transparent pass defaults (`AlphaBlend`, `CullMode.Back`,
  `DepthMode.ReadOnly`) so that later passes do not inherit our settings.
* All settings are read from `config.state` directly: there are no second defaults in the
  renderer. There is no `pcall` and no debug logging in a frame (§8); an error must be visible,
  not swallowed.
* Points with `NaN`/`inf` (position or `up`) are dropped while sampling and while copying into
  the scratch; `buildSides` additionally checks `len`/`slen`. NaN vertices are a likely cause
  of driver crashes.
* `render.quad` takes world coordinates: CSP applies `sim.originShift` itself. The buffer is
  **not** rewritten when the origin shifts. If the band turns out displaced in game, subtract
  `sim.originShift` in one place, in the renderer.
* Worst case: 4 cars × 1200 segments ≈ 4800 core `render.quad` per frame without glow; with
  `trailGlow > 0` up to 19 200 (core + 3 layers). Pedal edges add up to 2 quads per segment
  (≈9600) and apex marks a handful (one per 30 m). A zero pedal skips its quad, so the brake
  side is mostly absent. The 1.5 m threshold lowers this in practice; if the FPS drops,
  reduce `GLOW_LAYERS`, raise `MIN_DISTANCE` to 2.0 m or reduce `MAX_POINTS` — these are
  constants, not settings.
* The fixed 20 s limitation: two cars running far apart will not show the same stint. A "last
  lap" mode is a separate task and is out of scope for this iteration.

## 10. Degradation and edge cases

| Situation | Behaviour |
| --- | --- |
| `sim == nil` | No frame is drawn, the buffer is not updated |
| `carsCount == 0` | No active slots, only the background is drawn |
| Slot index outside `0..carsCount-1` | The slot is inactive, its buffer is reset, `slotNCar` is not overwritten |
| `car == nil` | Same |
| Slot disabled | The slot buffer is reset |
| Replay entry/exit, seek backwards, jump > 30 | `clock.reset` → `buffer.reset()` / `trail.resetAll()` |
| `sim.isPaused` | The history clock and the samples stand still |
| `replayPlaybackRate == 0` or the frame does not change | The clock stands, no samples are written, the buffer is kept |
| Window hidden > 0.25 s | `buffer.reset()` |
| All channels off | Header at full height, no traces and no bars |
| `count == 0` | Background and header only |
| `count == 1` | A dot without a line |
| All samples older than `timeWindow` | The trace is not drawn |
| `plotW < 40` | Traces are not drawn |
| `maxSteerDeg` changed | The history is rescaled automatically (the buffer holds degrees) |
| `timeWindow` changed | Only the display changes |
| Two cards on the same car | Allowed; the buffers are independent |
| Trail: `car == nil` / slot disabled | The trail slot is reset, the band is not drawn |
| Trail: car standing still (`< 2` km/h) | No new points, the old band stands |
| Trail: jump > 30 m | The slot is reset, a new line starts from the new point |
| Trail: `n < 2` points | The band is not drawn |
| Trail: all overlays off (`showTrails`, `showPedalLines`, `showApexMarks`) | All slots are reset, the callback returns immediately |
| Trail: degenerate segment (duplicate point) | The previous direction or world-up × tangent is used; no NaN appears |
| Trail: `trailWidth <= 0` | The band is not drawn |
| Trail: `trailOpacity = 0` | The band is invisible (alpha 0) |
| Trail: `trailHeight = 0`, `trailStack = 0` | The bands lie in the car's plane; z-fighting is possible |
| Trail: no `sim.whiteReferencePoint` / `<= 0` | `1` is substituted |
| Trail: no `sim.cameraExposure`/`exposureMultiplier` | Exposure is taken as `1` |
| Trail: `trailCurve = 1` on white | The channel is clamped to `0.9` so `-ln(1-c)` does not go to infinity |
| Trail: `trailGlow = 0` | No halo, core only |
| Trail: `trailGlow = 0.1` | Slider maximum: three additive layers at 10 % strength |

## 11. CSP API reference (verified against `csp-lua-sdk`)

* `ac.getSim()` — live proxy, refreshed once per frame. Fields: `carsCount`, `focusedCar`,
  `isReplayActive`, `isPaused`, `replayCurrentFrame`, `replayPlaybackRate`, `replayFrameMs`
  (ms per replay frame), `trackLengthM`. `replayFrame` and `replayTimeMultiplier` do not exist.
* `ac.getCar(idx)` — live proxy, `idx` from `0` to `sim.carsCount - 1`, may return `nil`.
  Fields: `gas` (0..1), `brake` (0..1), `clutch` (0..1, 1 = pedal fully depressed),
  `steer` (**degrees**), `speedKmh`, `gear` (-1, 0, 1..), `splinePosition` (0..1),
  `position` (world coordinates, model-space zero), `up` (normalized).
* `ac.getDriverName(idx)` -> `string|nil`; only when `carsCount` changes.
* `ac.getTrackID()` -> `string`; interned string comparison, no allocations.
* `ac.storage(key, default)` -> `StoredValue` with `:get()` / `:set(v)`; types: string, number,
  boolean, vec2/vec3/vec4, rgb/rgbm. Nested tables are not supported.
* `ac.setWindowSizeConstraints(windowID, minSize, maxSize)` — once at load.
* `ui.windowSize()` -> `vec2`.
* `ui.drawRectFilled(p1, p2, col, rounding)`
* `ui.drawRect(p1, p2, col, rounding, ui.CornerFlags.All, thickness)`
* `ui.drawLine(p1, p2, col, thickness)`
* `ui.drawCircleFilled(center, radius, col, segments)`
* `ui.pushDWriteFont(name)` / `ui.popDWriteFont()`
* `ui.dwriteDrawText(text, fontSize, pos, col)`
* `ui.measureDWriteText(text, fontSize, wrapWidth)` -> `vec2`
* `ui.checkbox(label, value)` -> `boolean` (clicked only)
* `ui.slider(label, value, min, max, format)` -> `number, boolean`
* `ui.colorButton(label, color, flags)` -> `boolean`, the colour square only, does not open the picker
* `ui.itemPopup(id, mouseButton, content)` — popup on a click of the last control
* `ui.MouseButton.Left`
* `ui.sameLine()` — the next control on the same line
* `ui.combo(label, preview, content)`; `ui.selectable(label, selected)` -> `boolean`
* `ui.pathClear()`, `ui.pathLineTo(pos)`, `ui.pathStroke(color, closed, thickness)`
* `vec2(x, y)`, `vec2:set(x, y)`, `vec3(x, y, z)`, `vec3:set(x, y, z)`,
  `rgbm(r, g, b, mult)`, `rgbm.mult` (the fourth channel: alpha/brightness)
* `math.clamp(x, min, max)`, `math.clampN(x, min, max)` (fast numeric variant)
* `render.on('main.track.transparent', fn)` -> `ac.Disposable`; the callback takes no arguments.
* `render.setBlendMode(render.BlendMode.AlphaBlend)`, `render.setCullMode(render.CullMode.None)`,
  `render.setDepthMode(render.DepthMode.ReadOnly)`. For the halo —
  `render.BlendMode.BlendAdd` (value 4); after the layers the mode returns to `AlphaBlend`.
* `render.quad(p1, p2, p3, p4, color, texture, useWhiteRefPoint)` — world-space quad.
  The preferred path for the band. `useWhiteRefPoint = true` multiplies the colour by
  `sim.whiteReferencePoint`; for calibration we do that ourselves and pass `false`.
  `render.glSetColor`/`glBegin`/`glVertex`/`glEnd` are limited to 36 vertices per batch and do
  not suit a long band.
* `sim.whiteReferencePoint` — the HDR brightness that looks white on screen.
* `sim.cameraExposure`, `sim.exposureMultiplier` — the current scene exposure; used by
  `trailExposureWeight` to compensate for brightness drift.
* `math.log(x)` — natural logarithm (LuaJIT), needed for the inverse tonemapping curve.
* `sim.originShift` -> `vec3`; no subtraction is needed in `render.quad` (CSP applies the shift
  itself).

LuaJIT / Lua 5.1: no `//`, `&`, `|`, `~`, `goto`. Internal APIs with a `_` prefix are
forbidden.

## 12. Verification

* `mise run check` — the offline harness `tests/run.lua` on `lua5.1`: mocks for
  `ac`/`ui`/`vec2`/`vec3`/`rgbm`/`render`, frame runs, replay scenarios (pause, seek,
  entry/exit, 30/120 Hz), car changes, hiding the window, smooth trace geometry, the per-frame
  allocation budget.
* Trails: the 1.5 m / 0.25 s / 2 km/h thresholds, the 30 m teleport, car/slot/focus changes,
  replay entry/exit/seek, pause, session and track changes, the ring buffer, band geometry
  (width, stack, culling, degenerate points), zero-GC across four trails.
* `mise run lint` — selene on `src/` and `tests/` with the CSP globals in `csp.yml`.
* `mise run fmt:check` — stylua.
* In game (Windows): frameless resize, font weight, clutch inversion, pause/seek behaviour,
  readability in 9:16, band height and origin shift, blend/depth modes, FPS on four cars. The
  checklist is `docs/in-game-checklist.md`.
