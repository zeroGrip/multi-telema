# MultiTelema — behaviour contract

A CSP Lua app for Assetto Corsa: live telemetry for up to four cars read from `ac.getCar(i)`,
in normal driving and in merged replays. The window resizes for 16:9 and for the full width of
a vertical (9:16) recording; there is no separate portrait mode, the layout depends only on the
actual window size. Section numbers are stable so ADRs and code can cite them.

## 3. Entry point and manifest

`manifest.ini` registers two windows and the update callback; `MultiTelema.lua` is the entry
point and its name must match the app folder. Modules load through `require('src.<name>')`.

* `[SIM_CALLBACKS] UPDATE = update` is mandatory: without it `script.update` is never called.
* Callbacks live in the `script` table: `script.update(dt)`, `script.windowMain(dt)`,
  `script.windowSettings(dt)`.
* The settings window opens from the AC app menu and does not show itself on start.
* The widget is frameless (`NO_TITLE_BAR`, `NO_BACKGROUND`, `NO_COLLAPSE`,
  `PERSIST_VISIBLE`). `FIXED_SIZE` and `AUTO_RESIZE` are not set: the user owns the size.
* `SIZE` is `540×200`, `MIN_SIZE` is `360×160`. The minimum is duplicated from code via
  `ac.setWindowSizeConstraints('main', min, max)`, called once at load under `pcall`.
* `windowDrawn` is set in `windowMain` from `state.showChannels` and consumed by
  `script.update` on the next frame. With "Show channels" off the widget draws nothing and
  counts as hidden, so the telemetry buffers reset; the trail is unaffected.
* If the widget stays hidden for longer than 0.25 s the buffers are reset: a trace must not
  show a gap before hiding and after showing. The trail is exempt — it is not part of the
  widget.
* `config.lua` loads values and builds `state` on `require`. Loading must not fail:
  `ac.storage` is always available.

## 4. Configuration and storage (`src/config.lua`)

`ac.storage` does not support nested tables. Every key is flat and writes go through
`StoredValue` only (`ac.storage(key, default)` with `:get()` / `:set(v)`); `ac.storage.foo = 1`
must not be used because that path stores strings only. Values are `string | number | boolean |
vec2 | vec3 | vec4 | rgb | rgbm`; colours are stored as `rgbm`.

Slots `1..4`: `slot1Enabled`/`slot2Enabled` default `true`, `slot3Enabled`/`slot4Enabled`
`false`; `slot1Car`..`slot4Car` default `0`, `1`, `2`, `3`; colours default `#086B76`
(`rgbm(0.0314, 0.4196, 0.4627, 1.0)`), `#3D3B9E` (`rgbm(0.2392, 0.2314, 0.6196, 1.0)`),
Lime (`rgbm(0.46, 1.00, 0.01, 1.0)`) and Magenta (`rgbm(1.00, 0.16, 0.52, 1.0)`).

Display keys: `showChannels`, `showHeader`, `showGas`, `showBrake`, `showSteer`,
`showLiveBars`, `showTrails` and `showApexMarks` default `true`; `showClutch` and
`showPedalLines` default `false`. `showChannels` is the master switch, `showTrails` is the
main ribbon, `showPedalLines` the throttle/brake strips, `showApexMarks` the speed-minimum
bars.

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
| `trailGlow` | `0` | `0.0..0.1` — additive halo, suppressed while pedal lines are on |
| `trailPedalWidth` | `0.06` | `0.0..` m — config only, clamped to half the ribbon |
| `trailMarkOpacity` | `0.7` | `0.0..1.0` — config only, independent of `trailOpacity` |
| `trailMarkOverhang` | `0.15` | m — config only, beyond each ribbon edge |
| `trailMarkThickness` | `0.03` | m — config only, along the tangent |
| `trailMarkWindow` | `10` | samples — config only, half-width of the speed window |
| `trailMarkDrop` | `1` | km/h — config only, minimum drop from the window maximum |
| `trailMarkTurnDeg` | `15` | deg — config only, minimum heading change |
| `trailMarkMinSpeed` | `10` | km/h — config only, below this no mark |
| `trailMarkSpacing` | `30` | m — config only, minimum distance between marks |

`config.state` is a plain Lua table built once at load from these keys. Slots do not live in
it: `roster.state.slots` owns `{ enabled, car, color }` per slot (ADR-0001). Setters update
`ac.storage` and the state together and are called from the settings window only, never from a
draw frame: `config.setBool`, `config.setNumber`, `config.setSlotEnabled`,
`config.setSlotCar`, `config.setSlotColor`, `config.resetDefaults`.

`config.CLUTCH_INVERT = false`: CSP reports clutch `1` for a fully depressed pedal. If the game
behaves the other way, flip this one constant instead of touching the buffer code.

## 5. Ring buffer and replay (`src/buffer.lua`)

`src/channels.lua` is the single ordered registry of traces: THR, BRK, STR, CLT. Each record
ties together the settings key, axis label, settings title, `car` field and slot array,
signed-steering flag, inversion flag and default. `buffer`, `renderer`, `settings_ui` and
`config` read this list and nothing else. `showChannels`, `showHeader`, `showLiveBars`,
`showTrails`, `showPedalLines` and `showApexMarks` are not channels: they have neither a buffer
field nor a track.

* `SAMPLE_RATE = 60`, `SAMPLE_DT = 1/60`, `MAX_SAMPLES = 1200` (20 s at 60 Hz, 10 s at
  120 Hz). Each of the 4 slots has a preallocated `time` array plus one array per channel
  (`gas`, `brake`, `clutch`, `steer`), all `MAX_SAMPLES` long, with `head = 0`, `count = 0`,
  `lastCarIdx = -1`. There is no `speed` array.
* `time[i]` is the sample time on the history clock (`buffer.clock.now`); the renderer derives
  `x` from it. Everything is allocated at module load; `update` creates no tables.
* `buffer.clock` is an instance of `clock.lua`. `now` advances by `dt` live or by replay time;
  the renderer computes a sample's age as `buffer.clock.now - slot.time[i]`.

`buffer.reset()` clears all 4 slots, `accum = 0` and `buffer.clock:clear()` — which zeroes the
time but keeps the replay mode. It is called on replay entry, replay exit, a replay frame
jump, hiding the window, a car change in a slot, disabling a slot and an invalid car index.

`clock.lua` holds one replay-car copy per history; the buffer and the trail have their own
instances because the buffer runs only on drawn frames while the trail runs on all of them.
`clock:step(dt, sim)` sets `now`, `dt`, `replay`, `ticked`, `reset`.

* `MAX_STEP = 0.1` — a longer frame stretches the axis by at most 0.1 s.
* `REPLAY_JUMP_FRAMES = 30` — a frame jump beyond this is a seek, not playback.
* Replay entry/exit, seeking backwards and a frame jump produce `reset = true` and `now = 0`.
* `isPaused`, `replayPlaybackRate == 0` or `dt <= 0` do not move the clock;
  `lastReplayFrame` is still updated.
* `ticked` means the replay frame changed; the consumer takes exactly one sample.
* `clear()` zeroes `now` while keeping the mode; `restart()` forgets the mode too (a full
  reset, needed by the harness only).

`buffer.update(dt)` caches the `ac.getSim()` handle on the first call and returns if it is
`nil`. It steps the clock, resets on `clock.reset`, takes one sample per `clock.ticked` in
replay, or accumulates `clock.dt` and closes 60 Hz ticks live. A tick is stamped with the end
of its interval; several ticks closed in one frame still get distinct stamps. For each slot
`roster.car(i, sim)` returns a car and index or `nil, -1`; a missing car or a changed index
resets the slot, then the channel values are written with the timestamp. Changing
`maxSteerDeg` does not recompute the history: the buffer holds degrees and the scale is applied
at draw time.

## 6. Rendering (`src/renderer.lua`)

All coordinates are local: `0, 0` .. `winSize.x, winSize.y`. Objects that can allocate are
created at load: `p1`, `p2`, `pt`, the colours, `FONT_BOLD` (`ui.DWriteFont('Segoe UI',
'@System'):weight(ui.DWriteFont.Weight.Bold)`), `SPEED_STR[0..450]`, `GEAR_STR[-1..9]` and
`UNIT_TEXT = 'km/h'`.

Caches: `driverNames[carIdx]` is refreshed only when `sim.carsCount` changes;
`trunc[slot]` is keyed by `(carIdx, cardW, fontScale)` and recomputes name truncation only
then; `activeSlots` and `activeTracks` are preallocated arrays with counters; `layout` holds
the frame geometry. A frame only writes into these by index.

Frame:

1. If `state.showChannels == false`, return. Otherwise read `ui.windowSize()`; if `w < 64` or
   `h < 48`, return.
2. Background `ui.drawRectFilled((0,0), (w,h), COL_BG, 0)` with `COL_BG.mult = state.bgAlpha`;
   border `ui.drawRect(..., COL_BORDER, 0, ui.CornerFlags.All, 1)`; inner padding `pad = 8`.
3. Active slots are enabled and `ac.getCar(idx) ~= nil`; if none, return after the background.
4. Header (`showHeader`): `headerH = floor(54 * fontScale)`, or the full inner height when
   there are no active tracks. `headerX0 = x0 + 30` with tracks, otherwise `x0`;
   `cardW = (x1 - headerX0) / activeSlotCount`. Each card has a 4 px colour stripe, the driver
   name on top and, below it, bold speed, small regular `km/h` and bold gear. The name is
   truncated to `cardW - 24`; the speed line shrinks to fit. The header does not read
   `splinePosition` or `trackLengthM`.
5. Traces: `activeTracks` are the enabled channel records in registry order.
   `areaTop = y0 + headerH + 6`, `areaH = y1 - areaTop`,
   `trackH = (areaH - 6 * (activeTrackCount - 1)) / activeTrackCount`. With live bars,
   `barAreaW = activeSlotCount * 7 + 4`; `plotX0 = x0 + 30`, `plotX1 = x1 - barAreaW`,
   `plotW = plotX1 - plotX0`. If `plotW < 40`, draw the header only. Each track has a
   background, grid lines at 0/50/100 %, a centre line for steering and its label.
6. Curves: the right edge is `buffer.clock.now`; a sample with
   `age = clock.now - slot.time[idx] > timeWindow` is not drawn, and
   `x = plotX1 - (age / timeWindow) * plotW`. The ring index is
   `((head - k - 1) % MAX_SAMPLES) + 1`; scan newest to oldest to the window edge, then draw
   oldest to newest. Unsigned channels use `y = ty1 - v * (ty1 - ty0)`; steering uses
   `v = clamp(steer / maxSteerDeg, -1, 1)` and `y = mid - v * (ty1 - ty0) / 2`.
7. Smoothing is a monotone cubic (Fritsch–Carlson) in `trace_curve.lua`: tangents are limited
   to `3 * min(|d0|, |d1|)`, inner points are clamped to `[ty0, ty1]`, and a segment is
   subdivided by length (about 8 px per step). The polyline is stroked with
   `ui.pathStroke(slot.color, false, state.lineThickness)`; the newest value is held to
   `plotX1`, and a filled dot marks it.
8. Live bars (`showLiveBars`): `[plotX1 + 4, x1]`, one 5 px bar per active slot with a 2 px
   gap, bottom-up, from the last sample (`steer` is mapped to `(v + 1) / 2`).
9. Font: `ui.pushDWriteFont('Segoe UI')` at the start of the frame, `ui.popDWriteFont()` at the
   end. Speed and gear switch to `FONT_BOLD` around their draw calls.

Named constants: `HEADER_H = 54`, `TRACK_GAP = 6`, `BAR_W = 5`, `BAR_STRIDE = 7`,
`BAR_INSET = 4`, `LABEL_W = 30`, `MIN_PLOT_W = 40`.

## 7. Settings window (`src/settings_ui.lua`)

Zero-GC is not required here: the window draws only while being interacted with. The control
list:

* Slots 1..4: `ui.checkbox` — enabled; `ui.combo` — car (driver name from `ac.getDriverName`,
  fallback `#<idx>`), with no visible label (`##slotNCar`) so the colour square goes right
  next to it; `ui.colorButton` plus `ui.itemPopup` on a left click opens `ui.colorPicker` with
  `ui.ColorPickerFlags.NoAlpha + ui.ColorPickerFlags.NoPicker`.
* "Track trails": "Main line" (`showTrails`), "Pedal lines" (`showPedalLines`), "Apex marks"
  (`showApexMarks`), then the sliders "Trail width" (`trailWidth`, 0.1..2.0 m, `%.2f m`),
  "Trail opacity" (`trailOpacity`, 0..1, `%.2f`) and "Glow" (`trailGlow`, 0..0.1, `%.3f`).
  Glow is greyed out while pedal lines are on because the halo is suppressed (see §9).
* Channels: `showChannels` (master switch), `showHeader`, the four `channels.TRACES` records,
  then `showLiveBars`.
* Graph sliders: `timeWindow` (2..10), `maxSteerDeg` (90..540), `lineThickness` (1..5),
  `bgAlpha` (0..1), `fontScale` (0.8..1.5).
* "Reset to defaults" calls `config.resetDefaults()`.
* The list is wrapped in `ui.childWindow('settingsScroll', ui.availableSpace(), content)` so
  the bottom controls are reachable in the 420×720 window.

`ui.checkbox(label, value)` only reports "clicked"; the code writes the new value.
`ui.colorButton` draws only the colour square, so the popup is attached explicitly with
`ui.itemPopup(id, ui.MouseButton.Left, content)`.

## 8. Zero allocation per frame

Inside `script.update`, `script.windowMain`, `renderer.draw`, `trail.update` and
`trail_renderer.draw` it is forbidden to:

1. Create `vec2()`, `rgbm()` or any `{}` tables. Only the module pools `p1`, `p2`, `pt` are
   used, with `:set(x, y)`.
2. Call `tostring()`, `string.format()` or `..` on numbers. Strings come only from
   `SPEED_STR`, `GEAR_STR`, `UNIT_TEXT` and the preallocated `channel.label`.
3. Call `ac.getDriverName(i)` or `ac.storage` — names are cached by `sim.carsCount`, settings
   are read from `config.state`.
4. Call `ui.measureDWriteText` without need — the result is cached per slot by
   `(carIdx, cardW, fontScale)`.
5. Create closures, call `pcall` in a frame, or use `table.insert`/`table.sort`.

Allowed: `math.clampN`, `math.floor`, arithmetic, reading `car`/`sim` fields and `ui.*` calls
with preallocated objects. `ac.getCar(idx)` is called in a frame (a cheap live proxy);
`ac.getSim()` is called once per module lifetime.

## 9. On-track trails (`src/trail.lua`, `src/trail_renderer.lua`)

Every enabled car leaves a flat band of its own colour on the surface for the last 20 seconds.
The trails do not depend on the widget window. Three independent switches: `showTrails` (the
main ribbon and its glow, on by default), `showPedalLines` (off) and `showApexMarks` (on); the
buffer keeps sampling while any of them is on. Telemetry needs a sample every 1/60 s, the trail
needs a point only once the car has moved far enough, so these are separate modules.

`src/trail.lua` has `MAX_POINTS = 1200` per slot and arrays `x, y, z, ux, uy, uz, time, gas,
brake, speed` plus `head`, `count`, `lastCarIdx`, `lastX/Y/Z`, `lastTime`. Everything is
allocated at load. A point is the world position `car.position` and `car.up`; `gas` and
`brake` are clamped to `0..1`, `speed` to `>= 0`, and a nil or non-finite sample becomes `0`.
They are stored at the same instant as the position, so a pedal edge and an apex mark describe
the car as it passed that point.

`trail.clock` is a separate clock instance: the trail runs on every frame, the buffer only on
drawn ones. `trail.resetAll()` clears time and points but keeps the replay mode; the full
`trail.reset()` (harness) also restarts the clock. `trail.update(dt, state)` is called from
`script.update` before the `windowDrawn` check, so the trail lives while the widget is hidden.

Car selection is `roster.car(index, sim)`: the slot is enabled, the index is within
`0..sim.carsCount-1`, and `ac.getCar(idx) ~= nil`. A car change, a disabled slot or a vanished
car yield `nil, -1`, and the trail decides what that means for its history.

Point recording thresholds:

| Constant | Value | Meaning |
| --- | --- | --- |
| `MIN_SPEED_KMH` | `2` | a standing car leaves no blob; the live point uses the same threshold |
| `MIN_DISTANCE` | `1.5` m | the normal step |
| `MIN_INTERVAL` | `0.25` s | slow movement |
| `MIN_INTERVAL_DISTANCE` | `0.3` m | together with the interval: one point per 0.25 s |
| `TELEPORT_DISTANCE` | `30` m | a jump into the pits or a replay must not draw across the map |

A point is recorded if `dist >= 1.5` or (`clock.now - lastTime >= 0.25` and `dist >= 0.3`). A
jump with `dist > 30` resets the slot; the new first point is recorded only if the car is
already moving. Resets happen on: car change in a slot, slot disabled or car gone, replay
entry/exit, seek backwards or a frame jump > 30, session/track (`ac.getTrackID`)/track length
change, all three overlays off, and pause (no new points, the band stands still).

Geometry and rendering:

* `render.on('main.track.transparent', cb)` is registered once at load; the callback only
  draws.
* Visible points of the last 20 s are copied into scratch arrays oldest to newest. If the car
  is moving and the last point is more than 0.05 m behind it, a live point at the current
  position is appended so the band reaches the car without being written to the buffer.
* For point `i`: `tangent = normalize(p[i+1] - p[i-1])`, `side = normalize(cross(up, tangent))`,
  `offset = trailHeight + trailStack * (slot - 1)` along `up`. `side` and `offset` do not
  depend on width, so they are built once per slot; `buildSides(half)` assembles
  `L = p + side*half + up*offset` and `R = p - side*half + up*offset`, and a segment is the
  quad `L[i], R[i], R[i+1], L[i+1]`.
* Glow (`trailGlow > 0`): three wider additive layers (`BlendAdd`) with widths
  `half + step * layer`, `step = clamp(half * 0.5, 0.03, 0.18)`, and alpha
  `opacity * trailGlow * {0.5, 0.26, 0.12}`. The halo is drawn first, the core covers its
  centre, and the blend mode returns to `AlphaBlend`. The halo is suppressed while
  `showPedalLines` is on; the stored `trailGlow` is unchanged.
* No fade: every visible core segment (age up to 20 s) uses the single `trailOpacity`. Points
  older than 20 s are dropped while copying.
* Colour: `roster.color(i)` is converted from sRGB to linear, then `trailSaturation` around
  luma `0.2126r + 0.7152g + 0.0722b`, then `trailCurve` (`c + m * (-ln(1 - c) - c)`, input
  clamped to `0.9`), then multiplied by `sim.whiteReferencePoint` and by
  `exposure^(-trailExposureWeight)` where `exposure = sim.cameraExposure *
  sim.exposureMultiplier`, then by `trailBrightness`. `useWhiteRefPoint = false` because the
  scale is applied here.
* Pedal edges (`showPedalLines`): two flat strips just outside the core edges, from `half` to
  `half + trailPedalWidth` (clamped to `half`), at the same offset. Left is brake (red), right
  is throttle (green). Segment alpha is `(pedal[i] + pedal[i+1]) / 2`, linear, not multiplied
  by `trailOpacity`; a segment with alpha ≤ `0.004` is skipped. Fixed sRGB values go through
  the same chain with saturation 1.
* Apex marks (`showApexMarks`): a stateless scan over the speed array. Point `i` is an apex
  when it is a local minimum in `[i - trailMarkWindow, i + trailMarkWindow]`, the drop from the
  window maximum is at least `trailMarkDrop`, the heading change over the window is at least
  `trailMarkTurnDeg`, the speed is at least `trailMarkMinSpeed`, and the horizontal distance
  from the previous mark is at least `trailMarkSpacing`. The mark is a white quad
  `2 * (half + trailMarkOverhang)` long and `trailMarkThickness` wide, perpendicular to the
  ribbon, lifted 5 mm, with alpha `trailMarkOpacity` independent of `trailOpacity`. Marks are
  not stored; they are drawn in a second pass after every slot's ribbon and pedal edges.
* The three overlays are independent: the core and glow need `showTrails`, the strips need
  `showPedalLines`, the bars need `showApexMarks`; the glow additionally needs
  `showPedalLines = false`. Slot order is 1→4, bottom layer first.
* Each segment is one `render.quad(qa, qb, qc, qd, color, nil, false)` with reused `vec3` and
  `rgbm` objects. `glBegin`/`glVertex` is rejected: the CSP immediate-mode buffer holds only 36
  vertices, and a long band lost vertices.
* State: `AlphaBlend`, `CullMode.None`, `DepthMode.ReadOnlyLessEqual`; after drawing it is
  returned to the transparent pass defaults (`AlphaBlend`, `CullMode.Back`, `DepthMode.ReadOnly`).
* NaN/inf positions or `up` are dropped while sampling and copying; `buildSides` also checks
  the vector lengths. `render.quad` takes world coordinates and CSP applies `sim.originShift`
  itself; the buffer is never rewritten on an origin shift.
* Budget: four 1200-point trails are the worst case; the fixed 20 s window means two cars far
  apart do not show the same stint. A "last lap" mode is out of scope.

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
| Trail: `trailHeight = 0`, `trailStack = 0` | The bands lie in the car's plane; z-fighting is possible |
| Trail: no `sim.whiteReferencePoint` / `<= 0` | `1` is substituted |
| Trail: no `sim.cameraExposure`/`exposureMultiplier` | Exposure is taken as `1` |
| Trail: `trailCurve = 1` on white | The channel is clamped to `0.9` so `-ln(1-c)` stays finite |

## 11. Manual verification

The offline harness cannot see a window, a font, a resize handle or the game's replay clock.
Run this pass in game on Windows; each item is either **ok** or an observation.

1. **Window**: frameless resize and edge dragging work (if not, a thin `DARK_HEADER` is the
   fallback); the settings window scrolls and every control is reachable at 420×720.
2. **Font and narrow layout**: bold speed/gear apply; at 360 px names truncate, the speed line
   shrinks, nothing is clipped or overlaps.
3. **Clutch**: pressing the pedal grows the `CLT` bar upwards; if not, flip
   `config.CLUTCH_INVERT`.
4. **Replay**: pause freezes traces, seeking backwards clears them, leaving replay starts
   over; throttle/brake rises are smooth without steps.
5. **Hidden widget**: hide for 2–3 s and show again — no gap in the trace.
6. **Main line**: every active car leaves a band in its slot colour for ~20 s; turn it off and
   the band and glow disappear while pedal lines and apex marks stay visible.
7. **Band placement**: the band lies on the asphalt on kerbs, grass, gravel and in the pits;
   it does not drift on a long track (origin shift), flicker on bumps, or draw in mirrors;
   crossing bands stack visibly.
8. **Pedal lines / apex marks / glow**: green throttle on the driver's right, red brake on the
   left, alpha follows the pedal; apex bars cross at the slowest corner point; with pedal
   lines on, glow is greyed out and gone, and it returns when they are turned off.
9. **Show channels and FPS**: unchecking `Show channels` hides the widget but keeps the trails,
   and checking it again returns an empty trace; four active cars with trails do not drop FPS
   noticeably.
