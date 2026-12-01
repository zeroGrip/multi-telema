# In-game verification (Windows)

The offline harness cannot see a window, a font, a resize handle or the game's own replay
clock. This is the manual pass that closes the gap. Each item is either **ok** or an
observation; observations that need a spec change become a new ticket instead of edits to
`SPEC.md`.

1. Run `mise run sync`, launch Assetto Corsa, open the widget and the settings window.
   Check that every control is reachable, including the "Track trails" section; if 720 px
   is not enough the window should scroll or grow.
2. **Frameless resize**: does the window drag from the edges without a title bar? If not,
   note it and consider `DARK_HEADER` or size presets (discuss before changing the spec).
3. **Font**: is the bold weight `'Segoe UI;Weight=Bold'` applied? If not, keep
   `'Segoe UI'` and drop `;Weight=Bold` from the spec.
4. **Clutch**: press the pedal — the `CLT` bar must grow upwards. If it goes the other
   way, set `config.CLUTCH_INVERT = true`.
5. **Full-width vertical capture**: stretch the window to 1080 px wide and check the
   cards (single row), the traces and the live bars.
6. **Narrow window** at 360 px: cards wrap to two lines, nothing is clipped or overlaps.
7. **Replay**: pause — traces freeze; seek backwards — traces clear; leaving replay —
   traces start over. On a wide window the throttle/brake rise is smooth, without steps;
   on a 2–3 s window the line does not look faceted.
8. **Car change** in slot 1 with `Follow focused car` enabled: the slot 1 buffer is clean
   and the other slots are untouched.
9. **Hidden widget** for 2–3 seconds and shown again: no gap in the trace.
10. **Two cards on the same car**: both live independently.
11. **Track trails**: with `Show track trails` enabled every active car leaves a band of
    its own colour for ~20 s; the colour matches the slot swatch.
12. **Band height**: lies on the asphalt, neither floats nor sinks; behaves the same on
    kerbs, grass, gravel and in the pits. If the band floats, compare `car.position`
    against the wheel contact points.
13. **Origin shift**: drive the far part of a long track (Nordschleife, or a large mod).
    The band must not drift away from the car. If it does, subtract `sim.originShift` in
    `src/trail_renderer.lua`.
14. **Blend/depth**: the band is not drawn over the body, goes under the car properly and
    does not flicker on bumps; where bands of different slots cross, the stack is visible
    rather than mush.
15. **Width**: the 0.1–2.0 m slider changes every band at once; at 0.1 m the line is still
    readable, at 2.0 m it does not become a stripe across half the track.
16. **Fade**: the last ~6 s of the tail fade out smoothly; the seam at the 14 s mark is
    invisible.
17. **FPS**: four active cars with trails — no noticeable drop. If it drops, raise
    `MIN_DISTANCE` to 2.0 m (a constant, not a setting).
18. **Replay and trails**: seek/rewind clears the bands; pause freezes them; in slow motion
    the band grows slower, in fast-forward faster, but still covers 20 s of game time.
19. **Stationary car**: no blobs or jitter while standing still; pulling away continues
    the band from the last point.
20. **Mirrors**: bands are not drawn in the mirrors.
