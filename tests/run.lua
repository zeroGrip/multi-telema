--[[
    Offline checks for MultiTelemetry.

    There is no Assetto Corsa and no UI here: the harness replaces the few globals the
    app reaches for (ac, ui, vec2, rgbm, the CSP math helpers) and then runs the modules
    over made-up numbers. It can be run from anywhere:

        mise run check
        lua5.1 tests/run.lua

    A failed check makes the return code non-zero. The CSP stand-ins live in
    `tests/harness.lua`; the checks here only walk the real modules.

    What it deliberately does not cover: anything that needs a real window (resize,
    fonts, the game's own replay clock). Those live in `docs/in-game-checklist.md`.
]]

local scriptPath = (arg and arg[0]) or 'tests/run.lua'
local root = scriptPath:match('^(.*)/tests/[^/]+$') or '.'
package.path = root .. '/?.lua;' .. root .. '/?/init.lua;' .. package.path

local H = require('tests.harness')

local sim, cars, drivers = H.sim, H.cars, H.drivers
local setWindow, setTrack = H.setWindow, H.setTrack
local beginRenderCapture, endRenderCapture = H.beginRenderCapture, H.endRenderCapture
local drawTransparentPass = H.drawTransparentPass
local renderStats = H.renderStats
local resetSim = H.resetSim
local check, assertEqual, assertTrue = H.check, H.assertEqual, H.assertTrue
local measureAlloc = H.measureAlloc
local ALLOC_BUDGET_BYTES = H.ALLOC_BUDGET_BYTES

--[[ ---------------------------------------------------------- self-checks --]]

check('stub: vec2 pool set/clone', function()
    local a = vec2()
    a:set(3, 4)
    assertEqual(a.x, 3, 'x')
    assertEqual(a.y, 4, 'y')
    local b = a:clone()
    b:set(5, 6)
    assertEqual(a.x, 3, 'clone is independent')
end)

check('stub: rgbm mult', function()
    local color = rgbm(1, 0.5, 0, 0.25)
    assertEqual(color.mult, 0.25, 'mult')
    assertEqual(color:clone().g, 0.5, 'clone')
end)

check('stub: math.clamp', function()
    assertEqual(math.clamp(5, 0, 3), 3, 'high')
    assertEqual(math.clamp(-5, 0, 3), 0, 'low')
end)

check('stub: ac.storage round-trip', function()
    local handle = ac.storage('checkKey', 42)
    assertEqual(handle:get(), 42, 'default')
    handle:set(7)
    assertEqual(ac.storage('checkKey', 42):get(), 7, 'written value')
end)

check('stub: ui.windowSize is shared', function()
    setWindow(800, 300)
    local first = ui.windowSize()
    local second = ui.windowSize()
    assertTrue(first == second, 'same object')
    assertEqual(first.x, 800, 'width')
end)

--[[ --------------------------------------------------------- app checks --]]

local clock = require('src.clock')
local channels = require('src.channels')
local traceCurve = require('src.trace_curve')
local config = require('src.config')
local roster = require('src.roster')
local buffer = require('src.buffer')
local renderer = require('src.renderer')
local settingsUI = require('src.settings_ui')
local trail = require('src.trail')
require('src.trail_renderer')

-- The entry point is not a module: CSP calls into the `script` table it defines.
script = {}
local chunk, loadErr = loadfile(root .. '/MultiTelemetry.lua')
assertTrue(chunk ~= nil, 'MultiTelemetry.lua: ' .. tostring(loadErr))
local entryOk, entryErr = pcall(chunk)
assertTrue(entryOk, 'MultiTelemetry.lua failed to load: ' .. tostring(entryErr))

local state = config.state

local function tick(count, dt)
    dt = dt or (1 / 60)
    for _ = 1, count do
        buffer.update(dt)
    end
end

-- The replay clock advances one frame per tick unless the check freezes it.
local function tickReplay(count, _rate, step)
    for _ = 1, count do
        sim.replayCurrentFrame = sim.replayCurrentFrame + (step or 1)
        buffer.update(1 / 60)
    end
end

-- Trail sampling runs from script.update in the app; the checks drive it directly.
local function tickTrail(count, dt)
    dt = dt or (1 / 60)
    for _ = 1, count do
        trail.update(dt, state)
    end
end

local function moveCar(index, dx, dy, dz)
    local p = cars[index].position
    p:set(p.x + (dx or 0), p.y + (dy or 0), p.z + (dz or 0))
end

-- Latches the slot on the current car, then walks it forward `points` times.
local function primeTrail(carIndex, points, step)
    trail.update(1 / 60, state)
    for _ = 1, points do
        moveCar(carIndex, step, 0, 0)
        trail.update(1 / 60, state)
    end
end

check('clock: live time advances by the clamped frame time', function()
    resetSim()
    local c = clock.new()
    c:step(1 / 60, sim)
    assertEqual(c.replay, false, 'live')
    assertEqual(c.reset, false, 'no reset')
    assertEqual(c.ticked, false, 'the live clock does not tick')
    assertTrue(c.dt > 0.016 and c.dt < 0.017, 'dt is the frame time')
    local before = c.now
    c:step(1, sim)
    assertEqual(c.dt, clock.MAX_STEP, 'a long frame is clamped')
    assertTrue(c.now - before < 0.101, 'now moved by the clamped step')
end)

check('clock: a live pause freezes now without a reset', function()
    resetSim()
    local c = clock.new()
    c:step(1 / 60, sim)
    local before = c.now
    sim.isPaused = true
    c:step(1 / 60, sim)
    assertEqual(c.now, before, 'now frozen')
    assertEqual(c.dt, 0, 'no step while paused')
    assertEqual(c.reset, false, 'a pause is not a reset')
end)

check('clock: entering and leaving replay reset the timeline', function()
    resetSim()
    local c = clock.new()
    c:step(1 / 60, sim)
    assertTrue(c.now > 0, 'live time accumulated')

    sim.isReplayActive = true
    sim.replayCurrentFrame = 10
    c:step(1 / 60, sim)
    assertEqual(c.reset, true, 'entering a replay resets')
    assertEqual(c.replay, true, 'replay mode')
    assertEqual(c.now, 0, 'replay starts at zero')

    sim.isReplayActive = false
    c:step(1 / 60, sim)
    assertEqual(c.reset, true, 'leaving a replay resets')
    assertEqual(c.replay, false, 'live mode')
    assertEqual(c.now, 0, 'live restarts at zero')
end)

check('clock: one tick per replay frame, frozen while paused', function()
    resetSim()
    local c = clock.new()
    sim.isReplayActive = true
    sim.replayCurrentFrame = 10
    c:step(1 / 60, sim) -- enter the replay
    c:step(1 / 60, sim) -- same frame
    assertEqual(c.ticked, false, 'a frozen frame does not tick')
    local before = c.now
    sim.replayCurrentFrame = 11
    c:step(1 / 60, sim)
    assertEqual(c.ticked, true, 'a new frame ticks')
    assertTrue(c.now > before, 'replay time advances')

    before = c.now
    sim.isPaused = true
    sim.replayCurrentFrame = 12
    c:step(1 / 60, sim)
    assertEqual(c.ticked, false, 'a paused frame does not tick')
    assertEqual(c.now, before, 'a paused replay freezes now')
end)

check('clock: rewinding or jumping frames resets the timeline', function()
    resetSim()
    local c = clock.new()
    sim.isReplayActive = true
    sim.replayCurrentFrame = 100
    c:step(1 / 60, sim)
    sim.replayCurrentFrame = 101
    c:step(1 / 60, sim)
    assertTrue(c.now > 0, 'replay time accumulated')

    sim.replayCurrentFrame = 50
    c:step(1 / 60, sim)
    assertEqual(c.reset, true, 'a rewind resets')
    assertEqual(c.now, 0, 'rewind clears now')

    sim.replayCurrentFrame = 50 + clock.REPLAY_JUMP_FRAMES + 1
    c:step(1 / 60, sim)
    assertEqual(c.reset, true, 'a jump over the limit resets')
    assertEqual(c.now, 0, 'jump clears now')
end)

check('clock: clear keeps the replay mode, restart forgets it', function()
    resetSim()
    local c = clock.new()
    sim.isReplayActive = true
    sim.replayCurrentFrame = 10
    c:step(1 / 60, sim)
    assertEqual(c.reset, true, 'entered the replay')

    c:clear()
    assertEqual(c.now, 0, 'clear drops the timeline')
    c:step(1 / 60, sim)
    assertEqual(c.reset, false, 'clear must not re-trigger the replay reset')

    c:restart()
    assertEqual(c.now, 0, 'restart drops the timeline')
    c:step(1 / 60, sim)
    assertEqual(c.reset, true, 'restart forgets the replay mode')
end)

check('channels: four traces with unique keys, fields and labels', function()
    assertEqual(channels.TRACE_COUNT, 4, 'trace count')
    assertEqual(#channels.TRACES, channels.TRACE_COUNT, 'records match the count')

    local keys, fields, labels = {}, {}, {}
    for i = 1, channels.TRACE_COUNT do
        local channel = channels.TRACES[i]
        assertTrue(type(channel.key) == 'string', 'key ' .. i)
        assertTrue(type(channel.field) == 'string', 'field ' .. i)
        assertTrue(type(channel.label) == 'string', 'label ' .. i)
        assertTrue(type(channel.title) == 'string', 'title ' .. i)
        assertTrue(not keys[channel.key], 'duplicate key ' .. tostring(channel.key))
        assertTrue(not fields[channel.field], 'duplicate field ' .. tostring(channel.field))
        assertTrue(not labels[channel.label], 'duplicate label ' .. tostring(channel.label))
        keys[channel.key] = true
        fields[channel.field] = true
        labels[channel.label] = true
    end
end)

check('channels: only steering is signed, only clutch is inverted', function()
    for i = 1, channels.TRACE_COUNT do
        local channel = channels.TRACES[i]
        assertEqual(channel.steer, channel.field == 'steer', 'steer flag on ' .. channel.field)
        assertEqual(channel.invert, channel.field == 'clutch', 'invert flag on ' .. channel.field)
        assertEqual(type(channel.default), 'boolean', 'default on ' .. channel.field)
    end
end)

check('channels: every slot carries one array per trace field', function()
    resetSim()
    buffer.reset()
    tick(1)
    for s = 1, roster.SLOT_COUNT do
        local slot = buffer.slots[s]
        assertEqual(type(slot.time), 'table', 'time array')
        for i = 1, channels.TRACE_COUNT do
            local channel = channels.TRACES[i]
            assertEqual(type(slot[channel.field]), 'table', 'array for ' .. channel.field)
            assertEqual(#slot[channel.field], buffer.MAX_SAMPLES, 'length for ' .. channel.field)
        end
    end
end)

check('channels: sampling copies every car field, clutch through the invert gate', function()
    resetSim()
    cars[0].gas = 0.11
    cars[0].brake = 0.22
    cars[0].clutch = 0.33
    cars[0].steer = -17
    buffer.reset()
    tick(1)
    local slot = buffer.slots[1]
    assertEqual(slot.gas[slot.head], 0.11, 'gas')
    assertEqual(slot.brake[slot.head], 0.22, 'brake')
    assertEqual(slot.clutch[slot.head], 0.33, 'clutch')
    assertEqual(slot.steer[slot.head], -17, 'raw steer degrees')

    config.CLUTCH_INVERT = true
    tick(1)
    assertEqual(slot.clutch[slot.head], 1 - 0.33, 'inverted clutch')
    config.CLUTCH_INVERT = false
end)

check('channels: config defaults and setters follow the registry', function()
    config.resetDefaults()
    for i = 1, channels.TRACE_COUNT do
        local channel = channels.TRACES[i]
        assertEqual(config.state[channel.key], channel.default, 'default for ' .. channel.key)
        config.setBool(channel.key, not channel.default)
        assertEqual(config.state[channel.key], not channel.default, 'setter for ' .. channel.key)
    end
    config.resetDefaults()
end)

check('config: defaults are present', function()
    config.resetDefaults()
    local s = config.state
    assertEqual(s.timeWindow, 5.0, 'timeWindow')
    assertEqual(s.maxSteerDeg, 180, 'maxSteerDeg')
    assertEqual(s.lineThickness, 2.0, 'lineThickness')
    assertEqual(s.bgAlpha, 0.72, 'bgAlpha')
    assertEqual(s.fontScale, 1.0, 'fontScale')
    assertEqual(s.showChannels, true, 'showChannels')
    assertEqual(s.showHeader, true, 'showHeader')
    assertEqual(s.showLiveBars, true, 'showLiveBars')
    assertEqual(s.showTrails, true, 'showTrails')
    assertEqual(s.trailWidth, 0.1, 'trailWidth')
    assertEqual(s.trailBrightness, 0.5, 'trailBrightness')
    assertEqual(s.trailOpacity, 1.0, 'trailOpacity')
    assertEqual(s.trailHeight, 0.05, 'trailHeight')
    assertEqual(s.trailStack, 0.01, 'trailStack')
    assertEqual(s.trailCurve, 0.5, 'trailCurve')
    assertEqual(s.trailSaturation, 1.0, 'trailSaturation')
    assertEqual(s.trailExposureWeight, 0.0, 'trailExposureWeight')
    assertEqual(s.trailGlow, 0, 'trailGlow')
    assertEqual(s.showPedalLines, false, 'showPedalLines')
    assertEqual(s.showApexMarks, true, 'showApexMarks')
    assertEqual(s.trailPedalWidth, 0.06, 'trailPedalWidth')
    assertEqual(s.trailMarkOpacity, 0.7, 'trailMarkOpacity')
    assertEqual(s.trailMarkOverhang, 0.15, 'trailMarkOverhang')
    assertEqual(s.trailMarkThickness, 0.03, 'trailMarkThickness')
    assertEqual(s.trailMarkWindow, 10, 'trailMarkWindow')
    assertEqual(s.trailMarkDrop, 1, 'trailMarkDrop')
    assertEqual(s.trailMarkTurnDeg, 15, 'trailMarkTurnDeg')
    assertEqual(s.trailMarkMinSpeed, 10, 'trailMarkMinSpeed')
    assertEqual(s.trailMarkSpacing, 30, 'trailMarkSpacing')
    assertEqual(roster.enabled(1), true, 'slot1 enabled')
    assertEqual(roster.enabled(2), true, 'slot2 enabled')
    assertEqual(roster.enabled(3), false, 'slot3 enabled')
    assertEqual(roster.enabled(4), false, 'slot4 enabled')
    assertEqual(roster.carIndex(1), 0, 'slot1 car')
    assertEqual(roster.carIndex(4), 3, 'slot4 car')
    assertEqual(roster.color(1).r, 0.0314, 'slot1 color r')
    assertEqual(roster.color(2).g, 0.2314, 'slot2 color g')
    assertEqual(roster.color(1).mult, 1.0, 'slot color is rgbm')
    assertEqual(config.CLUTCH_INVERT, false, 'clutch invert')
end)

check('config: setters update state and storage', function()
    config.resetDefaults()
    local s = config.state

    config.setNumber('timeWindow', 7)
    assertEqual(s.timeWindow, 7, 'state timeWindow')
    assertEqual(ac.storage('timeWindow', 5.0):get(), 7, 'stored timeWindow')

    config.setBool('showGas', false)
    assertEqual(s.showGas, false, 'state showGas')

    config.setBool('showTrails', false)
    assertEqual(s.showTrails, false, 'state showTrails')

    config.setBool('showChannels', false)
    assertEqual(s.showChannels, false, 'state showChannels')

    config.setNumber('trailWidth', 0.9)
    assertEqual(s.trailWidth, 0.9, 'state trailWidth')

    config.setNumber('trailBrightness', 0.4)
    assertEqual(s.trailBrightness, 0.4, 'state trailBrightness')
    config.setNumber('trailOpacity', 0.5)
    assertEqual(s.trailOpacity, 0.5, 'state trailOpacity')
    config.setNumber('trailCurve', 0.7)
    assertEqual(s.trailCurve, 0.7, 'state trailCurve')

    config.setBool('showPedalLines', true)
    assertEqual(s.showPedalLines, true, 'state showPedalLines')
    config.setBool('showApexMarks', true)
    assertEqual(s.showApexMarks, true, 'state showApexMarks')
    config.setNumber('trailPedalWidth', 0.1)
    assertEqual(s.trailPedalWidth, 0.1, 'state trailPedalWidth')

    config.setSlotEnabled(3, true)
    assertEqual(roster.enabled(3), true, 'state slot3 enabled')

    config.setSlotCar(2, 5)
    assertEqual(roster.carIndex(2), 5, 'state slot2 car')

    config.setSlotColor(4, rgbm(0.1, 0.2, 0.3, 1.0))
    assertEqual(roster.color(4).r, 0.1, 'state slot4 color r')
end)

check('config: resetDefaults restores defaults', function()
    config.resetDefaults()
    local s = config.state
    assertEqual(s.timeWindow, 5.0, 'timeWindow')
    assertEqual(s.showGas, true, 'showGas')
    assertEqual(s.showPedalLines, false, 'showPedalLines reset')
    assertEqual(s.showApexMarks, true, 'showApexMarks reset')
    assertEqual(roster.carIndex(2), 1, 'slot2 car')
    assertEqual(roster.enabled(3), false, 'slot3 enabled')
    assertEqual(roster.color(4).b, 0.52, 'slot4 color b')
end)

check('config: values survive a module reload', function()
    config.resetDefaults()
    config.setNumber('timeWindow', 7)
    config.setSlotColor(1, rgbm(0.1, 0.2, 0.3, 1.0))

    local original = config
    package.loaded.config = nil
    local reloaded = require('src.config')
    assertEqual(reloaded.state.timeWindow, 7, 'reloaded timeWindow')
    assertEqual(roster.color(1).r, 0.1, 'reloaded color r')

    package.loaded.config = original
    original.resetDefaults()
end)

check('roster: defaults fill every slot', function()
    config.resetDefaults()
    assertEqual(roster.SLOT_COUNT, 4, 'slot count')
    assertEqual(roster.enabled(1), true, 'slot 1 enabled')
    assertEqual(roster.enabled(3), false, 'slot 3 enabled')
    assertEqual(roster.carIndex(4), 3, 'slot 4 car')
    assertEqual(roster.color(2).g, 0.2314, 'slot 2 colour')
end)

check('roster: an enabled slot in range resolves a car and index', function()
    resetSim()
    config.resetDefaults()
    local car, idx = roster.car(1, sim)
    assertTrue(car == cars[0], 'car handle')
    assertEqual(idx, 0, 'index')
end)

check('roster: off, out of range and missing cars resolve to -1', function()
    resetSim()
    config.resetDefaults()

    local car, idx = roster.car(3, sim)
    assertEqual(car, nil, 'disabled slot car')
    assertEqual(idx, -1, 'disabled slot index')

    config.setSlotCar(1, 5)
    car, idx = roster.car(1, sim)
    assertEqual(car, nil, 'out-of-range car')
    assertEqual(idx, -1, 'out-of-range index')
    assertEqual(roster.carIndex(1), 5, 'configured binding survives')

    cars[1] = nil
    config.setSlotCar(2, 1)
    car, idx = roster.car(2, sim)
    assertEqual(car, nil, 'missing car')
    assertEqual(idx, -1, 'missing car index')
end)

check('roster: setters change only their slot', function()
    config.resetDefaults()
    config.setSlotEnabled(2, false)
    config.setSlotCar(2, 7)
    local picked = rgbm(0.1, 0.2, 0.3, 1.0)
    config.setSlotColor(2, picked)

    assertEqual(roster.enabled(2), false, 'enabled')
    assertEqual(roster.carIndex(2), 7, 'car')
    assertTrue(roster.color(2) == picked, 'the colour table is the live one')
    assertEqual(roster.enabled(1), true, 'slot 1 untouched')
    assertEqual(roster.carIndex(1), 0, 'slot 1 car untouched')
end)

check('settings: draws without errors', function()
    resetSim()
    config.resetDefaults()
    settingsUI.draw(1 / 60, state)
end)

check('settings: color square writes the picked color', function()
    resetSim()
    config.resetDefaults()
    local originalPopup = ui.itemPopup
    local originalPicker = ui.colorPicker
    ui.itemPopup = function(_, _, content)
        content()
    end
    ui.colorPicker = function(_, color)
        color.r = 0.25
        return true
    end
    local ok, err = pcall(settingsUI.draw, 1 / 60, state)
    ui.itemPopup = originalPopup
    ui.colorPicker = originalPicker
    if not ok then error(err, 0) end
    assertEqual(roster.color(1).r, 0.25, 'slot 1 color r')
end)

check('settings: trail overlay checkboxes toggle their flags', function()
    resetSim()
    config.resetDefaults()
    local original = ui.checkbox
    ui.checkbox = function(label)
        return label == 'Show channels' or label == 'Main line' or label == 'Pedal lines' or label == 'Apex marks'
    end
    local ok, err = pcall(settingsUI.draw, 1 / 60, state)
    ui.checkbox = original
    if not ok then error(err, 0) end
    assertEqual(state.showChannels, false, 'channels off')
    assertEqual(state.showTrails, false, 'main line off')
    assertEqual(state.showPedalLines, true, 'pedal lines on')
    assertEqual(state.showApexMarks, false, 'apex marks off')
    config.resetDefaults()
end)

check('settings: glow slider is disabled while pedal lines are on', function()
    resetSim()
    config.resetDefaults()
    state.showPedalLines = true
    ui.disabledDepth = 0
    local original = ui.slider
    local glowDepth, otherDepth = nil, nil
    ui.slider = function(label, value)
        if label == 'Glow' then
            glowDepth = ui.disabledDepth
        elseif otherDepth == nil then
            otherDepth = ui.disabledDepth
        end
        return value, false
    end
    local ok, err = pcall(settingsUI.draw, 1 / 60, state)
    ui.slider = original
    if not ok then error(err, 0) end
    assertEqual(glowDepth, 1, 'glow slider is disabled')
    assertEqual(otherDepth, 0, 'other sliders stay enabled')
    config.resetDefaults()
end)

check('buffer: 1200 samples at 60 fps', function()
    resetSim()
    buffer.reset()
    tick(1200)
    assertEqual(buffer.slots[1].count, 1200, 'slot 1 count')
end)

check('buffer: 120 Hz replay for 10 s fills the buffer without dropping the window', function()
    resetSim()
    buffer.reset()
    sim.isReplayActive = true
    sim.replayCurrentFrame = 0
    sim.replayPlaybackRate = 1
    buffer.update(1 / 120) -- enter the replay, the buffers reset

    for _ = 1, 1200 do
        sim.replayCurrentFrame = sim.replayCurrentFrame + 1
        buffer.update(1 / 120)
    end

    local slot = buffer.slots[1]
    assertEqual(slot.count, 1200, 'slot 1 count')
    local oldest = slot.time[((slot.head - slot.count) % buffer.MAX_SAMPLES) + 1]
    local newest = slot.time[slot.head]
    assertTrue(newest - oldest >= 9.99, 'ten seconds of history, got ' .. (newest - oldest))

    -- Leave the replay so the module's wasReplay flag does not eat the first tick of the
    -- next check.
    sim.isReplayActive = false
    buffer.update(1 / 120)
end)

check('buffer: high frame rate still samples at 60 Hz', function()
    resetSim()
    buffer.reset()
    tick(1440, 1 / 144)
    assertEqual(buffer.slots[1].count, 600, 'slot 1 count')
end)

check('buffer: a 30 Hz replay writes one sample per frame at 144 fps', function()
    resetSim()
    buffer.reset()
    sim.isReplayActive = true
    sim.replayCurrentFrame = 0
    sim.replayPlaybackRate = 1
    buffer.update(1 / 144) -- enter the replay, the buffers reset

    for i = 1, 144 do
        if i % 5 == 0 then
            sim.replayCurrentFrame = sim.replayCurrentFrame + 1
        end
        buffer.update(1 / 144)
    end

    local slot = buffer.slots[1]
    assertTrue(slot.count >= 28 and slot.count <= 30, 'one sample per replay frame, got ' .. slot.count)
    local newest = slot.time[slot.head]
    local older = slot.time[((slot.head - 2) % buffer.MAX_SAMPLES) + 1]
    local spacing = newest - older
    assertTrue(spacing > 0.030 and spacing < 0.040, 'replay frame spacing, got ' .. spacing)
end)

check('buffer: replay pause writes nothing', function()
    resetSim()
    buffer.reset()
    sim.isReplayActive = true
    sim.replayCurrentFrame = 10
    sim.replayPlaybackRate = 0
    tickReplay(60, 0)
    assertEqual(buffer.slots[1].count, 0, 'slot 1 count')
end)

check('buffer: frozen replay frame writes nothing', function()
    resetSim()
    buffer.reset()
    sim.isReplayActive = true
    sim.replayCurrentFrame = 10
    sim.replayPlaybackRate = 1
    tickReplay(1, 1) -- enter the replay, the buffers reset
    tickReplay(60, 1, 0) -- frame stays put: a pause
    assertEqual(buffer.slots[1].count, 0, 'slot 1 count')
end)

check('buffer: rewind clears every slot', function()
    resetSim()
    buffer.reset()
    sim.isReplayActive = true
    sim.replayCurrentFrame = 100
    sim.replayPlaybackRate = 1
    tickReplay(1, 1)
    tickReplay(60, 1)
    assertTrue(buffer.slots[1].count > 0, 'samples were written')
    sim.replayCurrentFrame = 50
    tickReplay(1, 1)
    assertEqual(buffer.slots[1].count, 0, 'slot 1 after rewind')
    assertEqual(buffer.slots[2].count, 0, 'slot 2 after rewind')
    assertEqual(buffer.slots[3].count, 0, 'slot 3 after rewind')
    assertEqual(buffer.slots[4].count, 0, 'slot 4 after rewind')
end)

check('buffer: a replay frame jump over 30 clears every slot', function()
    resetSim()
    buffer.reset()
    sim.isReplayActive = true
    sim.replayCurrentFrame = 100
    sim.replayPlaybackRate = 1
    tickReplay(1, 1)
    tickReplay(60, 1)
    assertTrue(buffer.slots[1].count > 0, 'samples were written')
    sim.replayCurrentFrame = sim.replayCurrentFrame + 40
    tickReplay(1, 1)
    assertEqual(buffer.slots[1].count, 0, 'slot 1 after jump')
    assertEqual(buffer.slots[2].count, 0, 'slot 2 after jump')
    assertEqual(buffer.slots[3].count, 0, 'slot 3 after jump')
    assertEqual(buffer.slots[4].count, 0, 'slot 4 after jump')
end)

check('buffer: entering and leaving a replay resets', function()
    resetSim()
    buffer.reset()
    tick(30)
    sim.isReplayActive = true
    tick(1)
    assertEqual(buffer.slots[1].count, 0, 'slot 1 after entering')
    sim.isReplayActive = false
    tick(1)
    assertEqual(buffer.slots[1].count, 0, 'slot 1 after leaving')
end)

check('buffer: a shrinking car list deactivates the slot', function()
    resetSim()
    buffer.reset()
    tick(30)
    assertTrue(buffer.slots[2].count > 0, 'slot 2 sampled')
    sim.carsCount = 1
    tick(1)
    assertEqual(buffer.slots[2].count, 0, 'slot 2 reset')
end)

check('buffer: disabling a slot clears it', function()
    resetSim()
    buffer.reset()
    tick(30)
    config.setSlotEnabled(2, false)
    tick(1)
    assertEqual(buffer.slots[2].count, 0, 'slot 2 reset')
    config.setSlotEnabled(2, true)
end)

check('buffer: clutch follows CLUTCH_INVERT', function()
    resetSim()
    buffer.reset()
    cars[0].clutch = 0.25
    tick(1)
    local slot = buffer.slots[1]
    local expected = config.CLUTCH_INVERT and 0.75 or 0.25
    assertEqual(slot.clutch[slot.head], expected, 'clutch sample')
end)

check('buffer: steer is stored in degrees', function()
    resetSim()
    buffer.reset()
    cars[0].steer = 45
    tick(1)
    local slot = buffer.slots[1]
    assertEqual(slot.steer[slot.head], 45, 'steer sample')
end)

local function assertNear(actual, expected, what, epsilon)
    epsilon = epsilon or 1e-9
    if math.abs(actual - expected) > epsilon then
        error((what or 'value') .. ': expected ' .. tostring(expected) .. ', got ' .. tostring(actual), 2)
    end
end

check('trace curve: passes through every sample', function()
    local curve = traceCurve.new(8)
    local xs = { 0, 10, 20, 30 }
    local ys = { 0, 5, 10, 15 }
    local count = curve:build(xs, ys, 4, -100, 100)
    assertTrue(count >= 4, 'at least one point per sample')
    assertNear(curve.x[1], 0, 'first x')
    assertNear(curve.y[1], 0, 'first y')
    assertNear(curve.x[count], 30, 'last x')
    assertNear(curve.y[count], 15, 'last y')
end)

check('trace curve: a straight run stays straight', function()
    local curve = traceCurve.new(8)
    local xs = { 0, 10, 20, 30 }
    local ys = { 0, 5, 10, 15 }
    local count = curve:build(xs, ys, 4, -100, 100)
    for i = 1, count do
        assertNear(curve.y[i], curve.x[i] * 0.5, 'point on the line', 1e-6)
    end
end)

check('trace curve: a step does not overshoot', function()
    local curve = traceCurve.new(8)
    local xs = { 0, 10, 20, 30 }
    local ys = { 0, 0, 10, 10 }
    local count = curve:build(xs, ys, 4, -100, 100)
    for i = 1, count do
        assertTrue(curve.y[i] >= -1e-9 and curve.y[i] <= 10 + 1e-9, 'inside the data range')
    end
end)

check('trace curve: duplicate samples do not produce NaN', function()
    local curve = traceCurve.new(8)
    local xs = { 5, 5, 5 }
    local ys = { 1, 2, 1 }
    local count = curve:build(xs, ys, 3, 0, 10)
    for i = 1, count do
        assertTrue(curve.x[i] == curve.x[i], 'x is a number')
        assertTrue(curve.y[i] == curve.y[i], 'y is a number')
    end
end)

check('trace curve: fewer than two samples produces nothing', function()
    local curve = traceCurve.new(4)
    assertEqual(curve:build({ 1 }, { 2 }, 1, 0, 10), 0, 'one sample')
    assertEqual(curve.count, 0, 'count')
end)

check('trace curve: the output buffer covers the worst case', function()
    local curve = traceCurve.new(4)
    local xs, ys = {}, {}
    for i = 1, 4 do
        xs[i] = (i - 1) * 100
        ys[i] = (i % 2) * 100
    end
    local count = curve:build(xs, ys, 4, 0, 100)
    assertTrue(count <= #curve.x, 'count fits the buffer')
    assertEqual(#curve.x, 4 * 6 + 2, 'capacity')
end)

check(
    'trail: the moving-speed threshold is part of the interface',
    function()
        assertEqual(trail.MIN_SPEED_KMH, 2, 'MIN_SPEED_KMH')
    end
)

check('trail: writes a point only after 1.5 m', function()
    resetSim()
    config.resetDefaults()
    trail.reset()
    config.setSlotEnabled(2, false)

    trail.update(1 / 60, state) -- latches slot 1 on car 0
    assertEqual(trail.slots[1].count, 0, 'nothing on the latch frame')

    moveCar(0, 1.0, 0, 0)
    trail.update(1 / 60, state)
    assertEqual(trail.slots[1].count, 0, '1 m is below the distance threshold')

    moveCar(0, 0.6, 0, 0)
    trail.update(1 / 60, state)
    local slot = trail.slots[1]
    assertEqual(slot.count, 1, '1.6 m stores a point')
    assertEqual(slot.x[slot.head], 1.6, 'stored x')
end)

check('trail: slow movement still writes a point after 0.25 s', function()
    resetSim()
    config.resetDefaults()
    trail.reset()
    config.setSlotEnabled(2, false)

    trail.update(1 / 60, state)
    for _ = 1, 10 do
        moveCar(0, 0.05, 0, 0)
        trail.update(1 / 60, state)
    end
    assertEqual(trail.slots[1].count, 0, '0.17 s is too soon')

    for _ = 1, 6 do
        moveCar(0, 0.05, 0, 0)
        trail.update(1 / 60, state)
    end
    local slot = trail.slots[1]
    assertEqual(slot.count, 1, 'a point is written once 0.25 s have passed')
    -- The exact frame depends on float accumulation: 15 or 16 frames after the latch.
    assertTrue(slot.x[slot.head] >= 0.70 and slot.x[slot.head] <= 0.80, 'stored x')
end)

check('trail: a stationary car leaves no points', function()
    resetSim()
    config.resetDefaults()
    trail.reset()
    config.setSlotEnabled(2, false)

    trail.update(1 / 60, state)
    cars[0].speedKmh = 0
    moveCar(0, 5, 0, 0)
    trail.update(1 / 60, state)
    assertEqual(trail.slots[1].count, 0, 'below 2 km/h nothing is written')

    cars[0].speedKmh = 100
    moveCar(0, 2, 0, 0)
    trail.update(1 / 60, state)
    assertEqual(trail.slots[1].count, 1, 'moving again writes a point')
end)

check('trail: a teleport while stationary clears the line', function()
    resetSim()
    config.resetDefaults()
    trail.reset()
    config.setSlotEnabled(2, false)

    primeTrail(0, 3, 2)
    assertTrue(trail.slots[1].count > 0, 'points were written')

    cars[0].speedKmh = 0
    moveCar(0, 100, 0, 0)
    trail.update(1 / 60, state)
    local slot = trail.slots[1]
    assertEqual(slot.count, 0, 'old line cleared')
    assertEqual(slot.lastCarIdx, 0, 'still latched to the same car')
    assertEqual(slot.lastX, 106, 'last position follows the teleport')
end)

check('trail: a jump over 30 m restarts the line', function()
    resetSim()
    config.resetDefaults()
    trail.reset()
    config.setSlotEnabled(2, false)

    primeTrail(0, 5, 2)
    assertEqual(trail.slots[1].count, 5, 'five points on the line')

    moveCar(0, 100, 0, 0)
    trail.update(1 / 60, state)
    local slot = trail.slots[1]
    assertEqual(slot.count, 1, 'teleport keeps only the new point')
    assertEqual(slot.x[slot.head], 110, 'the line starts at the new position')
end)

check('trail: changing the car in a slot clears it', function()
    resetSim()
    config.resetDefaults()
    trail.reset()
    config.setSlotEnabled(2, false)

    primeTrail(0, 3, 2)
    assertTrue(trail.slots[1].count > 0, 'points were written')

    config.setSlotCar(1, 1)
    trail.update(1 / 60, state)
    assertEqual(trail.slots[1].count, 0, 'slot 1 reset for the new car')
end)

check('trail: a missing car clears the slot', function()
    resetSim()
    config.resetDefaults()
    trail.reset()
    config.setSlotEnabled(2, false)

    primeTrail(0, 3, 2)
    assertTrue(trail.slots[1].count > 0, 'points were written')

    cars[0] = nil
    trail.update(1 / 60, state)
    assertEqual(trail.slots[1].count, 0, 'slot 1 reset')
end)

check('trail: disabling a slot clears it', function()
    resetSim()
    config.resetDefaults()
    trail.reset()
    config.setSlotEnabled(2, false)

    primeTrail(0, 3, 2)
    assertTrue(trail.slots[1].count > 0, 'points were written')

    config.setSlotEnabled(1, false)
    trail.update(1 / 60, state)
    assertEqual(trail.slots[1].count, 0, 'slot 1 reset')
end)

check('trail: all overlays off clears and pauses sampling', function()
    resetSim()
    config.resetDefaults()
    trail.reset()
    config.setSlotEnabled(2, false)

    primeTrail(0, 3, 2)
    assertTrue(trail.slots[1].count > 0, 'points were written')

    state.showTrails = false
    state.showApexMarks = false
    trail.update(1 / 60, state)
    assertEqual(trail.slots[1].count, 0, 'toggle off clears the line')
    assertEqual(trail.clock.now, 0, 'clock reset')

    moveCar(0, 5, 0, 0)
    trail.update(1 / 60, state)
    assertEqual(trail.slots[1].count, 0, 'nothing is sampled while off')

    state.showTrails = true
    trail.update(1 / 60, state)
    moveCar(0, 2, 0, 0)
    trail.update(1 / 60, state)
    assertEqual(trail.slots[1].count, 1, 'the line starts fresh when back on')
end)

check('trail: pedal lines keep sampling while the main line is off', function()
    resetSim()
    config.resetDefaults()
    trail.reset()
    config.setSlotEnabled(2, false)

    state.showTrails = false
    state.showPedalLines = true
    primeTrail(0, 3, 2)
    assertTrue(trail.slots[1].count > 0, 'points are still written')

    state.showTrails = false
    state.showPedalLines = false
    state.showApexMarks = false
    trail.update(1 / 60, state)
    assertEqual(trail.slots[1].count, 0, 'all overlays off clears the line')
end)

check('trail: apex marks keep sampling while the main line is off', function()
    resetSim()
    config.resetDefaults()
    trail.reset()
    config.setSlotEnabled(2, false)

    state.showTrails = false
    state.showApexMarks = true
    primeTrail(0, 3, 2)
    assertTrue(trail.slots[1].count > 0, 'points are still written')
end)

check('trail: replay entry, seek and exit reset every slot', function()
    resetSim()
    config.resetDefaults()
    trail.reset()

    primeTrail(0, 3, 2)
    assertTrue(trail.slots[1].count > 0, 'live points were written')

    sim.isReplayActive = true
    trail.update(1 / 60, state)
    assertEqual(trail.slots[1].count, 0, 'entering a replay clears the trail')
    assertEqual(trail.slots[2].count, 0, 'slot 2 cleared too')

    -- The first replay frame after the reset only latches the car.
    for _ = 1, 11 do
        sim.replayCurrentFrame = sim.replayCurrentFrame + 1
        moveCar(0, 2, 0, 0)
        trail.update(1 / 60, state)
    end
    assertEqual(trail.slots[1].count, 10, 'one point per replay frame after latching')

    local beforePause = trail.clock.now
    sim.isPaused = true
    trail.update(1 / 60, state)
    assertEqual(trail.clock.now, beforePause, 'a paused replay freezes the clock')
    sim.isPaused = false

    sim.replayCurrentFrame = 2
    trail.update(1 / 60, state)
    assertEqual(trail.slots[1].count, 0, 'a rewind clears the trail')
    assertEqual(trail.clock.now, 0, 'rewind resets the clock')

    sim.isReplayActive = false
    trail.update(1 / 60, state)
    assertEqual(trail.slots[1].count, 0, 'leaving the replay clears the trail')
end)

check('trail: a live pause freezes the clock', function()
    resetSim()
    config.resetDefaults()
    trail.reset()

    tickTrail(10)
    local beforePause = trail.clock.now
    sim.isPaused = true
    tickTrail(10)
    assertEqual(trail.clock.now, beforePause, 'clock frozen')
    sim.isPaused = false
    tickTrail(1)
    assertTrue(trail.clock.now > beforePause, 'clock resumes')
end)

check('trail: a session or track change resets the trail', function()
    resetSim()
    config.resetDefaults()
    trail.reset()
    config.setSlotEnabled(2, false)

    primeTrail(0, 3, 2)
    assertTrue(trail.slots[1].count > 0, 'points were written')

    sim.currentSessionIndex = 1
    trail.update(1 / 60, state)
    assertEqual(trail.slots[1].count, 0, 'session change cleared the trail')

    primeTrail(0, 3, 2)
    assertTrue(trail.slots[1].count > 0, 'points were written again')

    setTrack('ks_other')
    trail.update(1 / 60, state)
    assertEqual(trail.slots[1].count, 0, 'track change cleared the trail')
end)

check('trail: the ring buffer wraps at MAX_POINTS', function()
    resetSim()
    config.resetDefaults()
    trail.reset()
    config.setSlotEnabled(2, false)

    trail.update(1 / 60, state)
    for _ = 1, 1300 do
        moveCar(0, 2, 0, 0)
        trail.update(1 / 60, state)
    end

    local slot = trail.slots[1]
    assertEqual(slot.count, trail.MAX_POINTS, 'ring is full')
    assertEqual(slot.head, ((1300 - 1) % trail.MAX_POINTS) + 1, 'head wrapped')
    assertEqual(slot.x[slot.head], 2600, 'newest point')
end)

check('trail: stores gas, brake and speed with every point', function()
    resetSim()
    config.resetDefaults()
    trail.reset()
    config.setSlotEnabled(2, false)

    cars[0].gas = 0.42
    cars[0].brake = 0.17
    cars[0].speedKmh = 123
    primeTrail(0, 1, 2)

    local slot = trail.slots[1]
    local h = slot.head
    assertEqual(slot.gas[h], 0.42, 'gas')
    assertEqual(slot.brake[h], 0.17, 'brake')
    assertEqual(slot.speed[h], 123, 'speed')
end)

check('trail: clamps pedal samples to 0..1', function()
    resetSim()
    config.resetDefaults()
    trail.reset()
    config.setSlotEnabled(2, false)

    cars[0].gas = 1.5
    cars[0].brake = -0.2
    cars[0].speedKmh = 80
    primeTrail(0, 1, 2)

    local slot = trail.slots[1]
    local h = slot.head
    assertEqual(slot.gas[h], 1, 'gas clamped to 1')
    assertEqual(slot.brake[h], 0, 'brake clamped to 0')
end)

check('trail renderer: the live point uses the trail speed threshold', function()
    resetSim()
    config.resetDefaults()
    trail.reset()
    config.setSlotEnabled(2, false)
    state.trailGlow = 0
    state.trailWidth = 1.0

    primeTrail(0, 3, 2) -- three stored points behind the car

    moveCar(0, 5, 0, 0)
    cars[0].speedKmh = trail.MIN_SPEED_KMH - 1
    beginRenderCapture()
    drawTransparentPass()
    local slowPoints = endRenderCapture()

    cars[0].speedKmh = trail.MIN_SPEED_KMH + 1
    beginRenderCapture()
    drawTransparentPass()
    local fastPoints = endRenderCapture()

    assertTrue(#fastPoints > #slowPoints, 'the live point appears only above the threshold')
end)

check('trail renderer: builds a quad ribbon on the track', function()
    resetSim()
    config.resetDefaults()
    trail.reset()
    config.setSlotEnabled(2, false)
    state.trailWidth = 1.0
    state.trailBrightness = 1.0
    state.trailCurve = 0.0
    state.trailGlow = 0.0

    primeTrail(0, 4, 2) -- points at x = 2, 4, 6, 8

    beginRenderCapture()
    drawTransparentPass()
    local points, colors = endRenderCapture()

    assertEqual(renderStats.quads, 3, 'one quad per segment')
    assertEqual(#points, 12, 'three segments, four vertices each')
    assertEqual(#colors, 3, 'one colour per segment')

    assertNear(points[1].x, 2, 'L1 x')
    assertNear(points[1].y, 0.05, 'L1 offset')
    assertNear(points[1].z, -0.5, 'L1 side')
    assertNear(points[2].z, 0.5, 'R1 side')
    assertNear(points[3].x, 4, 'R2 x')
    assertNear(points[4].z, -0.5, 'L2 side')

    -- The picker stores sRGB; the renderer converts to linear for the HDR pass.
    assertNear(colors[1].r, 0.00243034, 'slot colour r (sRGB -> linear)', 1e-6)
    assertNear(colors[1].g, 0.147021, 'slot colour g (sRGB -> linear)', 1e-3)
    assertNear(colors[1].b, 0.181126, 'slot colour b (sRGB -> linear)', 1e-3)
    assertNear(colors[1].mult, 1.0, 'alpha')
end)

check('trail renderer: the width slider scales the ribbon', function()
    resetSim()
    config.resetDefaults()
    trail.reset()
    config.setSlotEnabled(2, false)
    state.trailWidth = 2.0
    state.trailGlow = 0.0

    primeTrail(0, 3, 2)

    beginRenderCapture()
    drawTransparentPass()
    local points = endRenderCapture()

    assertNear(points[1].z, -1.0, 'left edge at half width')
    assertNear(points[2].z, 1.0, 'right edge at half width')
end)

check('trail renderer: each slot is stacked a centimetre higher', function()
    resetSim()
    config.resetDefaults()
    trail.reset()
    state.trailWidth = 0.5

    primeTrail(0, 3, 2)
    primeTrail(1, 3, 2)

    beginRenderCapture()
    drawTransparentPass()
    local points = endRenderCapture()

    local minY, maxY = math.huge, -math.huge
    for i = 1, #points do
        if points[i].y < minY then minY = points[i].y end
        if points[i].y > maxY then maxY = points[i].y end
    end
    assertNear(minY, 0.05, 'slot 1 offset')
    assertNear(maxY, 0.06, 'slot 2 offset')
end)

check('trail renderer: brightness, opacity, height and stack are tunable', function()
    resetSim()
    config.resetDefaults()
    trail.reset()
    state.trailWidth = 0.5
    state.trailBrightness = 0.5
    state.trailOpacity = 0.4
    state.trailHeight = 0.12
    state.trailStack = 0.03
    state.trailCurve = 0.0
    state.trailGlow = 0.0

    primeTrail(0, 3, 2)
    primeTrail(1, 3, 2)

    beginRenderCapture()
    drawTransparentPass()
    local points, colors = endRenderCapture()

    assertNear(colors[1].g, 0.147021 * 0.5, 'brightness scales the colour', 1e-3)
    assertNear(colors[1].mult, 0.4, 'opacity sets the base alpha')

    local minY, maxY = math.huge, -math.huge
    for i = 1, #points do
        if points[i].y < minY then minY = points[i].y end
        if points[i].y > maxY then maxY = points[i].y end
    end
    assertNear(minY, 0.12, 'height lifts the ribbon')
    assertNear(maxY, 0.15, 'stack separates the slots')
end)

check('trail renderer: the tonemap curve and white point scale the colour', function()
    resetSim()
    config.resetDefaults()
    trail.reset()
    config.setSlotEnabled(2, false)
    state.trailWidth = 0.5
    state.trailOpacity = 1.0
    state.trailBrightness = 1.0
    state.trailCurve = 1.0
    state.trailSaturation = 1.0
    state.trailExposureWeight = 0.0
    state.trailGlow = 0.0
    sim.whiteReferencePoint = 2.0

    primeTrail(0, 3, 2)

    beginRenderCapture()
    drawTransparentPass()
    local _, colors = endRenderCapture()

    -- linear(0.4196) = 0.147021; curve m=1 -> -ln(1 - 0.147021) = 0.159021; * white 2 = 0.318042
    assertNear(colors[1].g, 0.318042, 'curve + white point', 1e-3)
    assertNear(colors[1].mult, 1.0, 'opacity')
end)

check('trail renderer: the exposure weight compensates scene exposure', function()
    resetSim()
    config.resetDefaults()
    trail.reset()
    config.setSlotEnabled(2, false)
    state.trailWidth = 0.5
    state.trailOpacity = 1.0
    state.trailBrightness = 1.0
    state.trailCurve = 0.0
    state.trailSaturation = 1.0
    state.trailExposureWeight = 1.0
    state.trailGlow = 0.0
    sim.whiteReferencePoint = 1.0
    sim.cameraExposure = 2.0
    sim.exposureMultiplier = 1.0

    primeTrail(0, 3, 2)

    beginRenderCapture()
    drawTransparentPass()
    local _, colors = endRenderCapture()

    -- scale = white * exposure^(-q) = 1 * 2^-1 = 0.5; g = 0.147021 * 0.5
    assertNear(colors[1].g, 0.0735107, 'exposure weight', 1e-3)
end)

check('trail renderer: saturation 0 turns the ribbon grey', function()
    resetSim()
    config.resetDefaults()
    trail.reset()
    config.setSlotEnabled(2, false)
    state.trailWidth = 0.5
    state.trailOpacity = 1.0
    state.trailBrightness = 1.0
    state.trailCurve = 0.0
    state.trailSaturation = 0.0
    state.trailGlow = 0.0

    primeTrail(0, 3, 2)

    beginRenderCapture()
    drawTransparentPass()
    local _, colors = endRenderCapture()

    -- luma(0.00243, 0.14702, 0.18113) = 0.11874
    assertNear(colors[1].r, 0.118744, 'grey r', 1e-3)
    assertNear(colors[1].g, 0.118744, 'grey g', 1e-3)
    assertNear(colors[1].b, 0.118744, 'grey b', 1e-3)
end)

check('trail renderer: glow adds additive halo quads around the core', function()
    resetSim()
    config.resetDefaults()
    trail.reset()
    config.setSlotEnabled(2, false)
    state.trailWidth = 0.5
    state.trailBrightness = 1.0
    state.trailCurve = 0.0
    state.trailOpacity = 0.85
    state.trailGlow = 1.0

    primeTrail(0, 3, 2) -- two segments

    beginRenderCapture()
    drawTransparentPass()
    local points, colors = endRenderCapture()

    -- Three halo layers plus the core, two segments each.
    assertEqual(renderStats.quads, 8, 'halo layers plus core')
    assertEqual(colors[1].blend, render.BlendMode.BlendAdd, 'the halo is additive')
    assertEqual(colors[7].blend, render.BlendMode.AlphaBlend, 'the core is alpha blended')

    -- width 0.5 -> half 0.25, step 0.125: layer 1 is 0.375 wide, layer 3 is 0.625.
    assertNear(points[1].z, -0.375, 'inner halo edge')
    assertNear(points[17].z, -0.625, 'outer halo edge')
    assertNear(points[25].z, -0.25, 'core edge')

    -- halo alpha = opacity * glow * layer alpha
    assertNear(colors[1].mult, 0.85 * 0.5, 'inner halo alpha', 1e-3)
    assertNear(colors[5].mult, 0.85 * 0.12, 'outer halo alpha', 1e-3)
    assertNear(colors[7].mult, 0.85, 'core alpha', 1e-3)
end)

check('trail renderer: pedal lines suppress the glow and release it again', function()
    resetSim()
    config.resetDefaults()
    trail.reset()
    config.setSlotEnabled(2, false)
    state.showTrails = true
    state.showPedalLines = true
    state.showApexMarks = false
    state.trailWidth = 0.5
    state.trailOpacity = 1.0
    state.trailGlow = 1.0
    cars[0].gas = 0.5
    cars[0].brake = 0
    cars[0].speedKmh = 100

    primeTrail(0, 3, 2)

    beginRenderCapture()
    drawTransparentPass()
    local _, withPedals = endRenderCapture()
    local halo = false
    for i = 1, #withPedals do
        if withPedals[i].blend == render.BlendMode.BlendAdd then
            halo = true
        end
    end
    assertEqual(halo, false, 'no halo while the pedal lines are on')

    state.showPedalLines = false
    beginRenderCapture()
    drawTransparentPass()
    local _, withoutPedals = endRenderCapture()

    assertEqual(withoutPedals[1].blend, render.BlendMode.BlendAdd, 'the halo returns with the pedal lines off')
end)

check('trail renderer: glow 0 draws only the core', function()
    resetSim()
    config.resetDefaults()
    trail.reset()
    config.setSlotEnabled(2, false)
    state.trailWidth = 0.5
    state.trailGlow = 0.0

    primeTrail(0, 3, 2)

    beginRenderCapture()
    drawTransparentPass()
    local _, colors = endRenderCapture()

    assertEqual(renderStats.quads, 2, 'no halo quads')
    assertEqual(colors[1].blend, render.BlendMode.AlphaBlend, 'core only')
end)

check('trail renderer: the whole trail uses the same opacity', function()
    resetSim()
    config.resetDefaults()
    trail.reset()
    config.setSlotEnabled(2, false)
    state.trailWidth = 0.5
    state.trailOpacity = 0.4
    state.trailGlow = 0.0

    primeTrail(0, 960, 2) -- oldest point is 16 s old

    beginRenderCapture()
    drawTransparentPass()
    local _, colors = endRenderCapture()

    assertTrue(#colors > 1, 'the trail has many segments')
    for i = 1, #colors do
        assertNear(colors[i].mult, 0.4, 'segment ' .. i .. ' alpha', 1e-9)
    end
end)

check('trail renderer: pedal edges sit outside the ribbon and follow the pedal', function()
    resetSim()
    config.resetDefaults()
    trail.reset()
    config.setSlotEnabled(2, false)
    state.showPedalLines = true
    state.showApexMarks = false
    state.trailWidth = 1.0
    state.trailPedalWidth = 0.06
    state.trailOpacity = 0.3
    state.trailGlow = 0.0
    state.trailBrightness = 1.0
    state.trailCurve = 0.0
    cars[0].gas = 0.5
    cars[0].brake = 0.25
    cars[0].speedKmh = 100

    primeTrail(0, 4, 2) -- three segments

    beginRenderCapture()
    drawTransparentPass()
    local points, colors = endRenderCapture()

    assertEqual(renderStats.quads, 9, 'core + brake + gas per segment')
    assertNear(colors[1].mult, 0.3, 'core alpha')
    assertNear(colors[4].mult, 0.25, 'brake alpha is the pedal, not trailOpacity * pedal')
    assertTrue(colors[4].r > colors[4].g, 'brake is red')
    assertNear(colors[5].mult, 0.5, 'gas alpha is the pedal')
    assertTrue(colors[5].g > colors[5].r, 'gas is green')

    assertNear(points[13].z, -0.5, 'brake inner edge')
    assertNear(points[14].z, -0.56, 'brake outer edge')
    assertNear(points[17].z, 0.56, 'gas outer edge')
    assertNear(points[18].z, 0.5, 'gas inner edge')
end)

check('trail renderer: pedal edge width is clamped to half the ribbon', function()
    resetSim()
    config.resetDefaults()
    trail.reset()
    config.setSlotEnabled(2, false)
    state.showPedalLines = true
    state.showApexMarks = false
    state.trailWidth = 0.1
    state.trailPedalWidth = 0.06
    state.trailGlow = 0.0
    cars[0].gas = 0
    cars[0].brake = 1
    cars[0].speedKmh = 100

    primeTrail(0, 3, 2) -- two segments

    beginRenderCapture()
    drawTransparentPass()
    local points = endRenderCapture()

    -- half = 0.05, the strip is clamped to 0.05, so the outer edge is at 0.1.
    assertNear(points[9].z, -0.05, 'inner edge')
    assertNear(points[10].z, -0.1, 'outer edge')
end)

check('trail renderer: a zero pedal draws no edge quad', function()
    resetSim()
    config.resetDefaults()
    trail.reset()
    config.setSlotEnabled(2, false)
    state.showPedalLines = true
    state.showApexMarks = false
    state.trailGlow = 0.0
    state.trailWidth = 0.5
    cars[0].gas = 0
    cars[0].brake = 0
    cars[0].speedKmh = 100

    primeTrail(0, 4, 2)

    beginRenderCapture()
    drawTransparentPass()
    endRenderCapture()

    assertEqual(renderStats.quads, 3, 'core only')
end)

local function fillCurveSlot(count, speedMin, radius, spacing)
    local slot = trail.slots[1]
    radius = radius or 20
    spacing = spacing or ((math.pi * 0.5 * radius) / (count - 1))
    slot.count = count
    slot.head = count
    slot.lastCarIdx = 0
    for i = 1, count do
        local a = ((i - 1) * spacing) / radius
        slot.x[i] = radius * math.sin(a)
        slot.y[i] = 0
        slot.z[i] = radius * (1 - math.cos(a))
        slot.ux[i] = 0
        slot.uy[i] = 1
        slot.uz[i] = 0
        slot.time[i] = 1
        slot.gas[i] = 0.5
        slot.brake[i] = 0
        slot.speed[i] = 100
    end
    slot.speed[16] = speedMin
    trail.clock.now = 1
end

check('trail renderer: apex marks a speed minimum in a corner', function()
    resetSim()
    config.resetDefaults()
    trail.reset()
    config.setSlotEnabled(2, false)
    state.showPedalLines = false
    state.showApexMarks = true
    state.trailWidth = 0.5
    state.trailOpacity = 1.0
    state.trailBrightness = 1.0
    state.trailCurve = 0.0
    state.trailGlow = 0.0
    cars[0].speedKmh = 0 -- no live point

    fillCurveSlot(31, 40)

    beginRenderCapture()
    drawTransparentPass()
    local points, colors = endRenderCapture()

    assertEqual(renderStats.quads, 31, '30 core segments and one mark')
    local mark = colors[31]
    assertNear(mark.r, 1, 'mark is white')
    assertNear(mark.g, 1, 'mark is white')
    assertNear(mark.b, 1, 'mark is white')
    assertNear(mark.mult, 0.7, 'mark alpha')
    assertNear(points[121].y, 0.055, 'mark is lifted above the ribbon')
end)

check('trail renderer: a straight speed dip is not an apex', function()
    resetSim()
    config.resetDefaults()
    trail.reset()
    config.setSlotEnabled(2, false)
    state.showPedalLines = false
    state.showApexMarks = true
    state.trailWidth = 0.5
    state.trailGlow = 0.0
    cars[0].speedKmh = 0 -- no live point

    local slot = trail.slots[1]
    local count = 31
    slot.count = count
    slot.head = count
    slot.lastCarIdx = 0
    for i = 1, count do
        slot.x[i] = (i - 1) * 2
        slot.y[i] = 0
        slot.z[i] = 0
        slot.ux[i] = 0
        slot.uy[i] = 1
        slot.uz[i] = 0
        slot.time[i] = 1
        slot.gas[i] = 0
        slot.brake[i] = 0
        slot.speed[i] = 100
    end
    slot.speed[16] = 40
    trail.clock.now = 1

    beginRenderCapture()
    drawTransparentPass()
    endRenderCapture()

    assertEqual(renderStats.quads, 30, 'no mark on a straight')
end)

check('trail renderer: apex marks a medium-radius corner', function()
    resetSim()
    config.resetDefaults()
    trail.reset()
    config.setSlotEnabled(2, false)
    state.showTrails = false
    state.showPedalLines = false
    state.showApexMarks = true
    state.trailWidth = 0.5
    state.trailGlow = 0.0
    cars[0].speedKmh = 0 -- no live point

    -- 1.5 m samples on a 100 m radius: the turn across the window is ~17 deg, which only the
    -- full-window heading measure catches.
    fillCurveSlot(41, 40, 100, 1.5)

    beginRenderCapture()
    drawTransparentPass()
    endRenderCapture()

    assertEqual(renderStats.quads, 1, 'one mark on a fast corner')
end)

check('trail renderer: a constant-speed corner is not an apex', function()
    resetSim()
    config.resetDefaults()
    trail.reset()
    config.setSlotEnabled(2, false)
    state.showTrails = false
    state.showPedalLines = false
    state.showApexMarks = true
    state.trailWidth = 0.5
    state.trailGlow = 0.0
    cars[0].speedKmh = 0 -- no live point

    -- Every point is a local minimum here, so the drop gate is what keeps the spacing gate
    -- from painting a bar every 30 m through the corner.
    fillCurveSlot(41, 100)

    beginRenderCapture()
    drawTransparentPass()
    endRenderCapture()

    assertEqual(renderStats.quads, 0, 'no mark without a speed drop')
end)

check('trail renderer: apex marks are drawn after every main line', function()
    resetSim()
    config.resetDefaults()
    trail.reset()
    state.showTrails = true
    state.showPedalLines = false
    state.showApexMarks = true
    state.trailWidth = 0.5
    state.trailGlow = 0.0
    cars[0].speedKmh = 0
    cars[1].speedKmh = 0

    fillCurveSlot(31, 40)

    -- Slot 2: a straight ribbon on the second car, crossing the first car's apex.
    local slot = trail.slots[2]
    local count = 31
    slot.count = count
    slot.head = count
    slot.lastCarIdx = 1
    for i = 1, count do
        slot.x[i] = (i - 1) * 2
        slot.y[i] = 0
        slot.z[i] = 5.86
        slot.ux[i] = 0
        slot.uy[i] = 1
        slot.uz[i] = 0
        slot.time[i] = 1
        slot.gas[i] = 0
        slot.brake[i] = 0
        slot.speed[i] = 100
    end

    beginRenderCapture()
    drawTransparentPass()
    local _, colors = endRenderCapture()

    assertEqual(renderStats.quads, 61, '30 + 30 core quads and one mark')
    assertNear(colors[61].mult, 0.7, 'the mark is the last quad')
    assertNear(colors[60].mult, 1.0, 'the second ribbon is drawn before the mark')
end)

check('trail renderer: the main line can be hidden while pedal lines stay', function()
    resetSim()
    config.resetDefaults()
    trail.reset()
    config.setSlotEnabled(2, false)
    state.showTrails = false
    state.showPedalLines = true
    state.showApexMarks = false
    state.trailWidth = 1.0
    state.trailGlow = 0.0
    cars[0].gas = 0.5
    cars[0].brake = 0.25
    cars[0].speedKmh = 100

    primeTrail(0, 4, 2) -- three segments

    beginRenderCapture()
    drawTransparentPass()
    local _, colors = endRenderCapture()

    assertEqual(renderStats.quads, 6, 'brake and gas per segment, no core')
    assertNear(colors[1].mult, 0.25, 'brake alpha')
    assertNear(colors[2].mult, 0.5, 'gas alpha')
end)

check('trail renderer: apex marks survive the main line being off', function()
    resetSim()
    config.resetDefaults()
    trail.reset()
    config.setSlotEnabled(2, false)
    state.showTrails = false
    state.showPedalLines = false
    state.showApexMarks = true
    state.trailWidth = 0.5
    state.trailGlow = 0.0
    cars[0].speedKmh = 0 -- no live point

    fillCurveSlot(31, 40)

    beginRenderCapture()
    drawTransparentPass()
    local _, colors = endRenderCapture()

    assertEqual(renderStats.quads, 1, 'only the mark is drawn')
    assertNear(colors[1].mult, 0.7, 'mark alpha')
end)

check('trail renderer: trail opacity does not fade apex marks', function()
    resetSim()
    config.resetDefaults()
    trail.reset()
    config.setSlotEnabled(2, false)
    state.showTrails = false
    state.showPedalLines = false
    state.showApexMarks = true
    state.trailWidth = 0.5
    state.trailGlow = 0.0
    state.trailOpacity = 0.0
    cars[0].speedKmh = 0 -- no live point

    fillCurveSlot(31, 40)

    beginRenderCapture()
    drawTransparentPass()
    local _, colors = endRenderCapture()

    assertEqual(renderStats.quads, 1, 'only the mark is drawn')
    assertNear(colors[1].mult, 0.7, 'mark alpha is independent of trail opacity')
end)

check('trail renderer: all overlays off and disabled slots draw nothing', function()
    resetSim()
    config.resetDefaults()
    trail.reset()
    config.setSlotEnabled(2, false)

    primeTrail(0, 3, 2)

    state.showTrails = false
    beginRenderCapture()
    drawTransparentPass()
    assertEqual(#endRenderCapture(), 0, 'all overlays off draws nothing')
    state.showTrails = true

    config.setSlotEnabled(1, false)
    beginRenderCapture()
    drawTransparentPass()
    assertEqual(#endRenderCapture(), 0, 'disabled slot draws nothing')
    config.setSlotEnabled(1, true)
end)

check('trail renderer: long trails emit one quad per segment', function()
    resetSim()
    config.resetDefaults()
    trail.reset()
    config.setSlotEnabled(2, false)
    state.trailGlow = 0.0

    primeTrail(0, 100, 2) -- 99 segments

    beginRenderCapture()
    drawTransparentPass()
    local points = endRenderCapture()

    assertEqual(renderStats.quads, 99, 'one quad per segment')
    assertEqual(#points, 99 * 4, 'all segments are emitted')
end)

check('trail renderer: duplicate points produce no NaN', function()
    resetSim()
    config.resetDefaults()
    trail.reset()
    config.setSlotEnabled(2, false)
    cars[0].speedKmh = 0 -- no live point, exactly two stored points

    local slot = trail.slots[1]
    slot.count = 2
    slot.head = 2
    slot.x[1], slot.y[1], slot.z[1] = 5, 0, 5
    slot.x[2], slot.y[2], slot.z[2] = 5, 0, 5
    slot.time[1], slot.time[2] = 0, 0
    trail.clock.now = 1

    beginRenderCapture()
    drawTransparentPass()
    local points = endRenderCapture()

    assertTrue(#points > 0, 'a degenerate segment is still emitted')
    for i = 1, #points do
        assertTrue(points[i].x == points[i].x, 'x is a number')
        assertTrue(points[i].y == points[i].y, 'y is a number')
        assertTrue(points[i].z == points[i].z, 'z is a number')
    end
end)

check('trail renderer: four full trails allocate nothing per frame', function()
    resetSim()
    config.resetDefaults()
    trail.reset()
    state.showPedalLines = true
    state.showApexMarks = true
    sim.carsCount = 4
    for i = 0, 3 do
        cars[i] = {
            gas = 0.5,
            brake = 0,
            clutch = 0,
            steer = 0,
            speedKmh = 200,
            gear = 4,
            splinePosition = 0,
            position = vec3(i * 100, 0, 0),
            up = vec3(0, 1, 0),
        }
    end
    config.setSlotEnabled(3, true)
    config.setSlotEnabled(4, true)
    config.setSlotCar(1, 0)
    config.setSlotCar(2, 1)
    config.setSlotCar(3, 2)
    config.setSlotCar(4, 3)

    trail.update(1 / 60, state)
    -- A gentle circle with a varying speed, so the same frame exercises the pedal strips and
    -- the apex scan (a straight line would never produce a mark).
    for frame = 1, 240 do
        for i = 0, 3 do
            local angle = frame * 0.04 + i
            local p = cars[i].position
            p:set(p.x + math.cos(angle) * 2, p.y, p.z + math.sin(angle) * 2)
            cars[i].speedKmh = 100 + 40 * math.sin(frame * 0.3 + i)
        end
        trail.update(1 / 60, state)
    end

    -- Prove the measurement below actually covers both overlays: a gas strip per segment and
    -- at least one apex mark, whose alpha is trailMarkOpacity, independent of trailOpacity.
    beginRenderCapture()
    drawTransparentPass()
    local _, colors = endRenderCapture()
    local strips, marks = 0, 0
    for i = 1, #colors do
        local mult = colors[i].mult
        if math.abs(mult - 0.5) < 1e-9 then
            strips = strips + 1
        elseif math.abs(mult - 0.7) < 1e-9 then
            marks = marks + 1
        end
    end
    assertTrue(strips > 0, 'pedal strips are drawn')
    assertTrue(marks > 0, 'apex marks are drawn')

    local bytes = measureAlloc(function(frames)
        for _ = 1, frames do
            drawTransparentPass()
        end
    end, 30)
    print(string.format('     %.1f B per frame (budget %d B)', bytes, ALLOC_BUDGET_BYTES))
    assertTrue(
        bytes < ALLOC_BUDGET_BYTES,
        string.format('allocated %.1f B per frame, budget %d B', bytes, ALLOC_BUDGET_BYTES)
    )
end)

check('renderer: all channels off keeps the header and does not crash', function()
    resetSim()
    buffer.reset()
    config.resetDefaults()
    state.showGas = false
    state.showBrake = false
    state.showSteer = false
    state.showClutch = false
    setWindow(360, 200)
    renderer.draw(1 / 60, state)
    config.resetDefaults()
end)

check('renderer: show channels off draws nothing', function()
    resetSim()
    buffer.reset()
    config.resetDefaults()
    config.setBool('showChannels', false)
    setWindow(800, 300)

    local draws = 0
    local original = ui.drawRectFilled
    ui.drawRectFilled = function(...)
        draws = draws + 1
        return original(...)
    end
    local ok, err = pcall(renderer.draw, 1 / 60, state)
    ui.drawRectFilled = original
    if not ok then error(err, 0) end

    assertEqual(draws, 0, 'no background or cards')
    config.resetDefaults()
end)

check('renderer: four narrow cards at fontScale 1.5 do not crash', function()
    resetSim()
    buffer.reset()
    config.resetDefaults()
    sim.carsCount = 4
    for i = 0, 3 do
        cars[i] = { gas = 0.5, brake = 0, clutch = 0, steer = 0, speedKmh = 450, gear = 5, splinePosition = 0 }
        drivers[i] = 'Driver' .. i
    end
    config.setSlotEnabled(3, true)
    config.setSlotEnabled(4, true)
    state.fontScale = 1.5
    setWindow(360, 200)
    renderer.draw(1 / 60, state)
    config.resetDefaults()
end)

check('renderer: plotW below 40 skips traces', function()
    resetSim()
    buffer.reset()
    config.resetDefaults()
    setWindow(100, 200)
    renderer.draw(1 / 60, state)
end)

check('renderer: 1200 samples across four slots stay inside the window', function()
    resetSim()
    buffer.reset()
    config.resetDefaults()
    sim.carsCount = 4
    for i = 0, 3 do
        cars[i] = { gas = 0.5, brake = 0.1, clutch = 0.2, steer = i * 10, speedKmh = 200, gear = 4, splinePosition = 0 }
        drivers[i] = 'Driver' .. i
    end
    config.setSlotEnabled(3, true)
    config.setSlotEnabled(4, true)
    state.showClutch = true
    state.timeWindow = 10.0
    setWindow(1600, 400)
    tick(1200)

    local points = 0
    local originalLineTo = ui.pathLineTo
    ui.pathLineTo = function(p)
        points = points + 1
        assertTrue(p.x >= 0 and p.x <= 1600, 'x inside the window')
        assertTrue(p.y >= 0 and p.y <= 400, 'y inside the window')
    end
    local ok, err = pcall(renderer.draw, 1 / 60, state)
    ui.pathLineTo = originalLineTo
    if not ok then error(err, 0) end

    assertTrue(points > 1000, 'traces were emitted, got ' .. points)
    config.setSlotEnabled(3, false)
    config.setSlotEnabled(4, false)
    config.resetDefaults()
end)

check('renderer: time-based gas trace stays in the track and is monotone', function()
    resetSim()
    buffer.reset()
    config.resetDefaults()
    state.showHeader = false
    state.showBrake = false
    state.showSteer = false
    state.showClutch = false
    state.showLiveBars = false
    state.timeWindow = 2.0
    config.setSlotEnabled(2, false)
    setWindow(1200, 300)

    for i = 1, 180 do
        cars[0].gas = i / 180
        tick(1)
    end

    local points = {}
    local originalLineTo = ui.pathLineTo
    ui.pathLineTo = function(p)
        points[#points + 1] = { x = p.x, y = p.y }
    end
    local ok, err = pcall(renderer.draw, 1 / 60, state)
    ui.pathLineTo = originalLineTo
    if not ok then error(err, 0) end

    assertTrue(#points > 100, 'subdivided path was emitted, got ' .. #points)
    for i = 1, #points do
        assertTrue(points[i].x >= 0 and points[i].x <= 1200, 'x inside the window')
        assertTrue(points[i].y >= 0 and points[i].y <= 300, 'y inside the window')
        if i > 1 then
            assertTrue(points[i].y <= points[i - 1].y + 0.001, 'gas ramp is monotone in y')
        end
    end
    config.resetDefaults()
end)

check('entry: script.update samples only after windowMain drew', function()
    resetSim()
    buffer.reset()
    config.resetDefaults()

    script.update(1 / 60)
    assertEqual(buffer.slots[1].count, 0, 'no sample while hidden')

    script.windowMain(1 / 60)
    script.update(1 / 60)
    assertEqual(buffer.slots[1].count, 1, 'one sample after a drawn frame')
end)

check('entry: hiding the widget for over 0.25 s resets buffers', function()
    resetSim()
    buffer.reset()
    config.resetDefaults()

    for _ = 1, 60 do
        script.windowMain(1 / 60)
        script.update(1 / 60)
    end
    assertTrue(buffer.slots[1].count > 0, 'samples were written')

    for _ = 1, 16 do
        script.update(1 / 60)
    end
    assertEqual(buffer.slots[1].count, 0, 'buffers reset after hiding')
end)

check('entry: show channels off hides the widget but keeps the trail', function()
    resetSim()
    buffer.reset()
    config.resetDefaults()
    trail.reset()
    config.setBool('showChannels', false)

    for _ = 1, 16 do
        script.windowMain(1 / 60)
        script.update(1 / 60)
    end
    assertEqual(buffer.slots[1].count, 0, 'telemetry buffer stays empty')

    moveCar(0, 2, 0, 0)
    script.update(1 / 60)
    assertTrue(trail.slots[1].count >= 1, 'the trail keeps sampling')
    config.resetDefaults()
end)

check('entry: the trail samples while the widget is hidden', function()
    resetSim()
    buffer.reset()
    config.resetDefaults()
    trail.reset()

    script.update(1 / 60)
    moveCar(0, 2, 0, 0)
    script.update(1 / 60)
    assertTrue(trail.slots[1].count >= 1, 'trail sampled without windowMain')
    assertEqual(buffer.slots[1].count, 0, 'the telemetry buffer stays gated')
end)

check('entry: 600-frame allocation budget under 32 B', function()
    resetSim()
    buffer.reset()
    config.resetDefaults()
    setWindow(540, 200)

    local bytes = measureAlloc(function(frames)
        for _ = 1, frames do
            script.windowMain(1 / 60)
            script.update(1 / 60)
        end
    end, 600)
    print(string.format('     %.1f B per frame (budget %d B)', bytes, ALLOC_BUDGET_BYTES))
    assertTrue(
        bytes < ALLOC_BUDGET_BYTES,
        string.format('allocated %.1f B per frame, budget %d B', bytes, ALLOC_BUDGET_BYTES)
    )
end)

H.report()
