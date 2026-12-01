--[[
    Trace channels (SPEC §5, §6, §7).

    The one ordered list of telemetry traces. A record ties together everything that must
    agree across modules: the config key, the axis label, the settings title, the car/slot
    field, whether the value is signed steering, whether it must be inverted, and its default.
    buffer, renderer, settings_ui and config only read this table, so adding a trace is one
    record instead of four parallel edits.

    Plain data, allocated once at load: consumers loop it in place and never build per-frame
    tables.
]]

local channels = {}

-- Fixed order: THR, BRK, STR, CLT. `field` is both the car field and the slot array name.
-- `invert` is gated by config.CLUTCH_INVERT (clutch 1 = pedal fully depressed).
channels.TRACES = {
    {
        key = 'showGas',
        label = 'THR',
        title = 'Gas trace',
        field = 'gas',
        steer = false,
        invert = false,
        default = true,
    },
    {
        key = 'showBrake',
        label = 'BRK',
        title = 'Brake trace',
        field = 'brake',
        steer = false,
        invert = false,
        default = true,
    },
    {
        key = 'showSteer',
        label = 'STR',
        title = 'Steering trace',
        field = 'steer',
        steer = true,
        invert = false,
        default = true,
    },
    {
        key = 'showClutch',
        label = 'CLT',
        title = 'Clutch trace',
        field = 'clutch',
        steer = false,
        invert = true,
        default = false,
    },
}

channels.TRACE_COUNT = 4

return channels
