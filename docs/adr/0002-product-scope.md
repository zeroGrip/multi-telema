# ADR-0002: Product scope after the spec grill

**Status:** accepted
**Date:** 2026-11-27
**Corrected:** 2026-12-04 — the current layout truncates names instead of wrapping cards; the
storage key count lives in `SPEC.md` §4.
**Context:** the v1 spec's scope. The §0 changelog that used to record this is retired; this
ADR is the record.

## Context

The first version of the spec described more than a vertical-clip recording needs: deltas
against slot 1, "Driving/Video" presets and a speed trace. The grill showed that deltas are
unnecessary, presets are unnecessary, and speed is enough as a number.

## Decision

1. **No deltas.** `dSpd`, `dDist`, `showDeltas`, the `DELTA_SPD_STR` and `DELTA_DIST_STR`
   tables are gone. The header does not read `splinePosition` or `trackLengthM`.
2. **No presets.** `applyPresetDriving()` and `applyPresetVideo()` are gone. Settings are
   changed by hand; the "Reset to defaults" button stays.
3. **No speed trace.** `showSpeedTrace`, the `SPD` channel, the `speed` array in the buffer and
   the `minSpd/maxSpd` normalisation are gone. Speed is a number in the header from
   `car.speedKmh`.
4. **Two windows.** `WINDOW_0` is the settings, `WINDOW_1` the frameless widget
   (`NO_TITLE_BAR`, `NO_BACKGROUND`, `NO_COLLAPSE`, `PERSIST_VISIBLE`). A window title in a
   vertical recording is dead pixels.
5. **No portrait mode.** The window resizes freely; the layout depends only on the actual
   width. Names truncate and the speed line shrinks to the card width; at `plotW < 40` traces
   are not drawn.
6. **Clutch is a constant, not a setting.** `CLUTCH_INVERT = false` by default (CSP reference:
   1 = pedal depressed). If the game turns out to behave the other way, one line changes, with
   no buffer or UI edit.

## Consequences

* Less state: `showDeltas` and `showSpeedTrace` are gone; the current key list is in
  `SPEC.md` §4.
* Rendering no longer depends on a second car: slot 1 is not a "reference" any more.
* Drawing collapses to a single pass: the SPD normalisation is gone.
* In-game verification is mandatory for two things: frameless window resize and the clutch
  sign — see `SPEC.md` §11.

## Alternatives

* Keep deltas against the first active slot — rejected by the user.
* Keep the speed trace as a "cheap" channel — rejected: speed is already a number, and
  vertical space in 9:16 is more expensive.
