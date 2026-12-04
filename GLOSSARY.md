# MultiTelemetry

A CSP Lua app that draws live telemetry for up to four Assetto Corsa cars, in driving and in
merged replays. The vocabulary below is the one the code, the spec and the tickets use; the
module names are Latin, the definitions say what a thing is, not what it does.

## Language

**Slot**:
One telemetry cell: enabled or disabled, bound to a car by index, with its own colour.
On screen it is a header card and one bar per live trace; on the track it is one band.
There are always four.
_Avoid_: car, channel, row

**Binding**:
The link between a slot and a car: the index stored in the settings. It is not yet a handle —
a car with that index may be absent from the current session. See `roster.carIndex(index)`.
_Avoid_: assignment, connection, link

**Roster**:
The module `src/roster.lua` and the concept: the mapping "slot ↔ car". It knows how many slots
there are, which car each one holds, whether it is enabled, what colour it has, and can produce
a validated car handle (`roster.car(index, sim)`). It is the only place that holds the car
selection rule.

Not to be confused with history: the trace buffer and the trail decide for themselves what a
car change means to them (wipe the history, move the point). The roster answers "who", not
"what to do about it". It does not touch `ac.storage` — `config.lua` does.
_Avoid_: lineup, grid, drivers

**Clock**:
The module `src/clock.lua`: the clock of one history. It drives the replay car — entry and
exit, seek, frame jump, pause, playback rate — and exposes `now`, `dt`, `replay`, `ticked`,
`reset`. The buffer and the trail have their own instances: the buffer runs on drawn frames,
the trail on all of them.

`clear()` zeroes the time but remembers the replay mode (entering a replay resets the history,
and a second reset would loop); `restart()` forgets the mode — that is the full reset used by
the harness.
_Avoid_: timer, stopwatch, timebase

**Trace curve**:
The polyline of one trace. `trace_curve.new(maxSamples)` holds the preallocated buffers, and
`curve:build(xs, ys, n, y0, y1)` computes the Fritsch–Carlson tangents and writes the points
to `curve.x/curve.y`. The renderer only calls `ui.pathLineTo`; the module knows nothing about
ui, colour or time.
_Avoid_: spline, bezier, interpolator

**Layout**:
The frame geometry table preallocated in `src/renderer.lua`. `measureLayout` fills its
rectangles once per frame (`headerH`, `cardW`, `trackH`, `plotX0/plotX1/plotW`, the bar
strips), and `drawCard`/`drawTrack` only read them. These are frame numbers, not a module
layout.
_Avoid_: geometry, metrics, boxes

**Channel**:
One telemetry trace — THR, BRK, STR or CLT. `src/channels.lua` is the single list: settings
key, axis label, settings title, the `car` field and the slot array, the signed scale, the
inversion flag and the default. The buffer, the renderer, the settings UI and the config read
it; a new trace with a direct field is one record instead of four parallel edits.
_Avoid_: graph, signal, trace (the trace is what gets drawn from a channel)

**Pedal edge**:
The thin strip just outside one edge of a trail: green throttle on the driver's right, red
brake on the left. Its alpha is the pedal value at that point, linear and not multiplied by
`trailOpacity`, so a half-pressed pedal is half transparent and a released one disappears.
The side comes from the direction of travel, not the car body.
_Avoid_: rail, border, side line

**Apex mark**:
The white bar drawn perpendicular across a trail at the lowest-speed point of a corner. It is
found by a stateless window scan over the stored speed samples (prominence, heading change,
minimum speed, spacing), lives as long as its trail point and is not stored separately.
_Avoid_: marker, tick, flag, apex line
