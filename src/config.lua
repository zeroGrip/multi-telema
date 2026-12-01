--[[
    Configuration and storage (SPEC §4).

    This is the only module that touches ac.storage. Values are bound once at load into
    StoredValue handles; config.state is a plain table the frame reads. Setters write the
    handle and state together and are only called from the settings window, never from a
    frame. Colours are copied across the storage/state boundary so the settings color
    picker, which edits its argument in place, cannot reach into a stored default.

    Slots are the exception to "config.state holds the whole frame state": they live in
    roster (see the clarification in ADR-0001). This module binds them to ac.storage and
    pushes the stored values into roster through its setters.
]]

local roster = require('src.roster')
local channels = require('src.channels')

local config = {}

local SLOT_COUNT = roster.SLOT_COUNT

config.CLUTCH_INVERT = false

local BOOL_DEFAULTS = {
    showHeader = true,
    showLiveBars = true,
    showTrails = true,
}

-- Trace toggles come from the registry, so a channel's default lives next to its field,
-- label and settings title.
for i = 1, channels.TRACE_COUNT do
    local channel = channels.TRACES[i]
    BOOL_DEFAULTS[channel.key] = channel.default
end

local NUMBER_DEFAULTS = {
    timeWindow = 5.0,
    maxSteerDeg = 180,
    lineThickness = 2.0,
    bgAlpha = 0.72,
    fontScale = 1.0,
    trailWidth = 0.25,
    -- Rendering coefficients. Brightness, height and stack are fixed in config; only width,
    -- opacity, fade and glow stay in the settings window.
    trailBrightness = 0.5,
    trailOpacity = 1.0,
    trailHeight = 0.05,
    trailStack = 0.01,
    -- Calibration for the scene tonemap: blend to an inverse curve, desaturation and
    -- exposure correction. Tuned in game against the colour swatches.
    trailCurve = 0.5,
    trailSaturation = 1.0,
    trailExposureWeight = 0.0,
    -- Additive halo around the ribbon, 0 = off, 0.1 = maximum.
    trailGlow = 0.05,
}

local function copyColor(color)
    return rgbm(color.r, color.g, color.b, color.mult)
end

-- Every key is flat: ac.storage has no nested tables. Writing through ac.storage.foo = ...
-- would store strings only, so all access goes through these handles.
local store = {}

for i = 1, SLOT_COUNT do
    local enabledKey = roster.SLOT_ENABLED_KEYS[i]
    local carKey = roster.SLOT_CAR_KEYS[i]
    local colorKey = roster.SLOT_COLOR_KEYS[i]

    store[enabledKey] = ac.storage(enabledKey, roster.defaultEnabled(i))
    store[carKey] = ac.storage(carKey, roster.defaultCar(i))
    store[colorKey] = ac.storage(colorKey, roster.defaultColor(i))
end

for key, value in pairs(BOOL_DEFAULTS) do
    store[key] = ac.storage(key, value)
end

for key, value in pairs(NUMBER_DEFAULTS) do
    store[key] = ac.storage(key, value)
end

-- Plain table, built once. buffer.lua, renderer.lua and trail.lua read only this.
local state = {}

for key in pairs(BOOL_DEFAULTS) do
    state[key] = store[key]:get()
end

for key in pairs(NUMBER_DEFAULTS) do
    state[key] = store[key]:get()
end

for i = 1, SLOT_COUNT do
    roster.setEnabled(i, store[roster.SLOT_ENABLED_KEYS[i]]:get())
    roster.setCar(i, store[roster.SLOT_CAR_KEYS[i]]:get())
    roster.setColor(i, copyColor(store[roster.SLOT_COLOR_KEYS[i]]:get()))
end

config.state = state

function config.setBool(key, value)
    if BOOL_DEFAULTS[key] == nil then
        error('config.setBool: unknown key ' .. tostring(key), 2)
    end
    if type(value) ~= 'boolean' then
        error('config.setBool: value must be a boolean', 2)
    end

    store[key]:set(value)
    state[key] = value
end

function config.setNumber(key, value)
    if NUMBER_DEFAULTS[key] == nil then
        error('config.setNumber: unknown key ' .. tostring(key), 2)
    end
    if type(value) ~= 'number' then
        error('config.setNumber: value must be a number', 2)
    end

    store[key]:set(value)
    state[key] = value
end

function config.setSlotEnabled(index, value)
    local key = roster.SLOT_ENABLED_KEYS[index]
    if key == nil then
        error('config.setSlotEnabled: slot index out of range: ' .. tostring(index), 2)
    end
    if type(value) ~= 'boolean' then
        error('config.setSlotEnabled: value must be a boolean', 2)
    end

    store[key]:set(value)
    roster.setEnabled(index, value)
end

function config.setSlotCar(index, carIndex)
    local key = roster.SLOT_CAR_KEYS[index]
    if key == nil then
        error('config.setSlotCar: slot index out of range: ' .. tostring(index), 2)
    end

    store[key]:set(carIndex)
    roster.setCar(index, carIndex)
end

function config.setSlotColor(index, color)
    local key = roster.SLOT_COLOR_KEYS[index]
    if key == nil then
        error('config.setSlotColor: slot index out of range: ' .. tostring(index), 2)
    end

    store[key]:set(copyColor(color))
    roster.setColor(index, color)
end

function config.resetDefaults()
    for i = 1, SLOT_COUNT do
        config.setSlotEnabled(i, roster.defaultEnabled(i))
        config.setSlotCar(i, roster.defaultCar(i))
        config.setSlotColor(i, roster.defaultColor(i))
    end
    for key, value in pairs(BOOL_DEFAULTS) do
        config.setBool(key, value)
    end
    for key, value in pairs(NUMBER_DEFAULTS) do
        config.setNumber(key, value)
    end
end

return config
