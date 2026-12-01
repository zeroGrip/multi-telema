--[[
    Ring buffer and replay handling (SPEC §5).

    Four independent histories. Each slot stores raw samples together with a timestamp: the
    renderer maps x from time, so a replay that advances at 16–33 Hz does not leave artificial
    flat segments between 60 Hz samples. Live mode still samples on a 60 Hz grid; replay mode
    writes one sample per replay frame. The trace fields and their transforms come from
    channels.lua. Everything is allocated at load: update() only writes numbers into
    pre-created arrays, so a frame never allocates. The buffer stores raw steering degrees;
    maxSteerDeg is applied by the renderer.
]]

local config = require('src.config')
local roster = require('src.roster')
local clock = require('src.clock')
local channels = require('src.channels')

local SAMPLE_RATE = 60
local SAMPLE_DT = 1 / SAMPLE_RATE
-- 20 s at 60 Hz, 10 s at 120 Hz. Live mode still samples at 60 Hz; replay mode writes once
-- per replay frame, so the capacity covers the 10 s window even for fast replays.
local MAX_SAMPLES = 1200
-- 60 Hz is not a whole number of frames at 144 Hz; the epsilon keeps the accumulator from
-- losing the last sample of a ten-second run to floating-point residue.
local SAMPLE_EPSILON = 1e-9

local SLOT_COUNT = roster.SLOT_COUNT

local function newSlot()
    local slot = {
        time = {},
        head = 0,
        count = 0,
        lastCarIdx = -1,
    }
    for i = 1, MAX_SAMPLES do
        slot.time[i] = 0
    end

    for c = 1, channels.TRACE_COUNT do
        local field = channels.TRACES[c].field
        local values = {}
        for i = 1, MAX_SAMPLES do
            values[i] = 0
        end
        slot[field] = values
    end

    return slot
end

local slots = { newSlot(), newSlot(), newSlot(), newSlot() }

-- The history's timeline. buffer advances it only on frames that actually drew (see the entry
-- point), which is why buffer and trail cannot share one clock.
local time = clock.new()

local buffer = {
    SAMPLE_RATE = SAMPLE_RATE,
    SAMPLE_DT = SAMPLE_DT,
    MAX_SAMPLES = MAX_SAMPLES,
    slots = slots,
    -- Current time of the history, in seconds. The renderer maps ages against clock.now.
    clock = time,
}

local sim = nil
local accum = 0

local function resetSlot(slot)
    slot.head = 0
    slot.count = 0
    slot.lastCarIdx = -1
end

function buffer.reset()
    for i = 1, SLOT_COUNT do
        resetSlot(slots[i])
    end
    accum = 0
    time:clear()
end

local function sample(time)
    -- A slot keeps its car index when the car disappears; the stored setting is not rewritten.
    for i = 1, SLOT_COUNT do
        local slot = slots[i]
        local car, idx = roster.car(i, sim)

        if car == nil then
            if slot.lastCarIdx ~= -1 then
                resetSlot(slot)
            end
            slot.lastCarIdx = -1
        else
            if idx ~= slot.lastCarIdx then
                resetSlot(slot)
                slot.lastCarIdx = idx
            end

            local h = (slot.head % MAX_SAMPLES) + 1
            slot.head = h
            if slot.count < MAX_SAMPLES then
                slot.count = slot.count + 1
            end

            for c = 1, channels.TRACE_COUNT do
                local channel = channels.TRACES[c]
                local value = car[channel.field]
                if channel.invert and config.CLUTCH_INVERT then
                    value = 1.0 - value
                end
                local values = slot[channel.field]
                values[h] = value
            end
            slot.time[h] = time
        end
    end
end

function buffer.update(dt)
    if sim == nil then
        sim = ac.getSim()
    end
    if sim == nil then
        return
    end

    time:step(dt, sim)

    if time.reset then
        buffer.reset()
        return
    end

    if time.replay then
        if time.ticked then
            sample(time.now)
        end
        return
    end

    accum = accum + time.dt
    while accum >= SAMPLE_DT - SAMPLE_EPSILON do
        -- The tick is the end of its 1/60 s interval; when a slow frame fills several ticks
        -- they still get distinct timestamps.
        sample(time.now - accum + SAMPLE_DT)
        accum = accum - SAMPLE_DT
    end
end

return buffer
