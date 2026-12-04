local config = require('src.config')
local buffer = require('src.buffer')
local renderer = require('src.renderer')
local settingsUI = require('src.settings_ui')
local trail = require('src.trail')

-- Registers render.on('main.track.transparent', ...) once, at load.
require('src.trail_renderer')

local state = config.state
local windowDrawn = false
local hiddenFor = 0

-- The minimum also lives in the manifest; setting it from code keeps it enforced after
-- a live resize and on builds that ignore MIN_SIZE. Created once, at load.
local MIN_WINDOW_SIZE = vec2(360, 160)
local MAX_WINDOW_SIZE = vec2(10000, 10000)
pcall(ac.setWindowSizeConstraints, 'main', MIN_WINDOW_SIZE, MAX_WINDOW_SIZE)

function script.update(dt)
    -- The trail is independent of the widget: it samples even when the overlay is hidden.
    trail.update(dt, state)

    if not windowDrawn then
        hiddenFor = hiddenFor + dt
        if hiddenFor > 0.25 then buffer.reset() end
        return
    end
    hiddenFor = 0
    windowDrawn = false
    buffer.update(dt)
end

function script.windowMain(dt)
    -- With "Show channels" off the widget is fully hidden, so it counts as not drawn: the
    -- telemetry buffers reset like after closing the window, while the trail keeps sampling.
    windowDrawn = state.showChannels
    renderer.draw(dt, state)
end

function script.windowSettings(dt)
    settingsUI.draw(dt, state)
end
