# ADR-0001: Zero GC in the frame and CSP live proxies

**Status:** accepted
**Date:** 2026-11-27
**Context:** `SPEC.md` §8

## Context

The app draws every frame into a window that sits over the game for the whole recording. Any
allocation in a frame is LuaJIT garbage-collector work during gameplay: micro-stutters and
twitchy traces. On top of that the CSP API is built so that some "obvious" optimisations (for
example caching `ac.getSim()` wholesale) break the logic: its objects are live proxies.

## Decision

1. **Handles are cached, fields are read every frame.** `ac.getSim()` and `ac.getCar(idx)`
   return proxies refreshed once per frame. Caching the handle itself is allowed and desirable
   (the call is not free), caching field values is not: `replayCurrentFrame`, `focusedCar` and
   `carsCount` change.
2. **Colours and vectors are created once at module load.** In a frame there is only
   `p1:set(x, y)` and `COL_BG.mult = alpha`. Background transparency needs no new `rgbm`.
3. **Strings are created once.** `SPEED_STR[0..450]` and `GEAR_STR[-1..9]` are built at load;
   a frame only reads them by index with `math.clampN`. `tostring`, `string.format` and `..`
   are forbidden in a frame.
4. **Driver names are cached by `sim.carsCount`.** `ac.getDriverName(i)` returns a new string;
   it must not be called in a frame.
5. **Name truncation is cached per slot** by `(carIdx, cardW, fontScale)`. Inside the
   recomputation `string.sub` and `ui.measureDWriteText` are allowed; in a stable frame they
   are not.
6. **Active slots and channels are preallocated arrays.** A frame only writes by index, with
   no `table.insert` and no table creation.
7. **The buffer stores raw steering degrees.** Normalisation by `maxSteerDeg` happens at draw
   time. This removes the dependency of `src/buffer.lua` on the settings and allows the scale
   to change without recomputing the history.

## Consequences

* `src/buffer.lua` knows nothing about `state.maxSteerDeg`; `src/renderer.lua` does.
* Any new setting that affects a frame must land in `config.state` — `ac.storage` must not be
  read in a frame.
* `tests/run.lua` measures bytes per frame; a growing budget is a reason for review, not for
  "we will optimise later".
* The settings window is out of scope: it draws only during interaction.

**Clarification 2026-11-30.** The frame state is `config.state` plus `roster.state` (the slots:
enabled, car, colour). The rule "never read `ac.storage` in a frame" does not change:
`ac.storage` is still touched by `config.lua` only, and `roster.state` holds plain tables
created at load.

## Alternatives

* Cache `ac.getSim()` in a per-frame local — no gain, the call is cheap, but it does not hurt
  either. Left to the implementation.
* Store normalised steering in the buffer (as SPEC 1.0 did) — rejected: changing
  `maxSteerDeg` produces a jump at the boundary between the old and the new scale.
