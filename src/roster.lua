--[[
    Slot roster (SPEC §4, §7).

    The slot layer: how many slots exist, which car each one is bound to, its colour and whether
    it is enabled. The rule "is this slot live, and which car handle does it point at" lives
    here; buffer, trail, both renderers and the settings window ask roster instead of repeating
    it.

    roster never touches ac.storage: config.lua owns persistence and pushes values in through
    the setters. Per ADR-0001 the frame only reads pre-created tables: car() allocates nothing
    and reads the live proxy fields itself, never caching them.
]]

local roster = {}

local SLOT_COUNT = 4

roster.SLOT_COUNT = SLOT_COUNT

-- Storage keys are part of the slot vocabulary; config.lua binds them to ac.storage.
roster.SLOT_ENABLED_KEYS = { 'slot1Enabled', 'slot2Enabled', 'slot3Enabled', 'slot4Enabled' }
roster.SLOT_CAR_KEYS = { 'slot1Car', 'slot2Car', 'slot3Car', 'slot4Car' }
roster.SLOT_COLOR_KEYS = { 'slot1Color', 'slot2Color', 'slot3Color', 'slot4Color' }

-- Defaults live next to the vocabulary they describe, so a new slot needs one edit.
local ENABLED_DEFAULTS = { true, true, false, false }
local CAR_DEFAULTS = { 0, 1, 2, 3 }
local COLOR_DEFAULTS = {
    { 0.0314, 0.4196, 0.4627, 1.0 }, -- #086B76
    { 0.2392, 0.2314, 0.6196, 1.0 }, -- #3D3B9E
    { 0.46, 1.00, 0.01, 1.0 }, -- Lime
    { 1.00, 0.16, 0.52, 1.0 }, -- Magenta
}

local function defaultColor(index)
    local c = COLOR_DEFAULTS[index]
    return rgbm(c[1], c[2], c[3], c[4])
end

function roster.defaultEnabled(index)
    return ENABLED_DEFAULTS[index]
end

function roster.defaultCar(index)
    return CAR_DEFAULTS[index]
end

function roster.defaultColor(index)
    return defaultColor(index)
end

local slots = {}
for i = 1, SLOT_COUNT do
    slots[i] = {
        enabled = ENABLED_DEFAULTS[i],
        car = CAR_DEFAULTS[i],
        color = defaultColor(i),
    }
end

-- The frame state beside config.state (ADR-0001): plain tables, no ac.storage reads.
roster.state = { slots = slots }

function roster.enabled(index)
    return slots[index].enabled
end

-- Returns the live rgbm. The settings color picker edits it in place; that is the only
-- mutation outside the setters. Everything else goes through setEnabled/setCar/setColor.
function roster.color(index)
    return slots[index].color
end

-- Configured car index, not validated against the current session. The settings combo needs
-- it to show the stored choice even when that car is missing.
function roster.carIndex(index)
    return slots[index].car
end

-- Validated car handle for the current session. Returns nil, -1 when the slot is off, the
-- index is out of range, or CSP reports no car. Consumers compare the index with their own
-- lastCarIdx to decide what a change means for their history.
function roster.car(index, sim)
    local slot = slots[index]
    if slot == nil or not slot.enabled then
        return nil, -1
    end

    local idx = slot.car
    if sim == nil or idx == nil or idx < 0 or idx >= sim.carsCount then
        return nil, -1
    end

    local car = ac.getCar(idx)
    if car == nil then
        return nil, -1
    end

    return car, idx
end

function roster.setEnabled(index, value)
    slots[index].enabled = value
end

function roster.setCar(index, carIndex)
    slots[index].car = carIndex
end

function roster.setColor(index, color)
    slots[index].color = color
end

return roster
