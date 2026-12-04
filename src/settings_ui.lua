--[[
    Settings window (SPEC §7).

    Zero-GC does not apply here: this window only redraws while the user is interacting.
    Every control writes through config.set*; ac.storage is never touched directly.
]]

local config = require('src.config')
local roster = require('src.roster')
local channels = require('src.channels')

local settingsUI = {}

local SLOT_COUNT = roster.SLOT_COUNT

local SLIDERS = {
    { key = 'timeWindow', label = 'Time window', min = 2, max = 10, format = '%.1f s' },
    { key = 'maxSteerDeg', label = 'Steering range', min = 90, max = 540, format = '%.0f deg' },
    { key = 'lineThickness', label = 'Line thickness', min = 1, max = 5, format = '%.1f px' },
    { key = 'bgAlpha', label = 'Background opacity', min = 0, max = 1, format = '%.2f' },
    { key = 'fontScale', label = 'Font scale', min = 0.8, max = 1.5, format = '%.2f' },
}

local TRAIL_SLIDERS = {
    { key = 'trailWidth', label = 'Trail width', min = 0.1, max = 2.0, format = '%.2f m' },
    { key = 'trailOpacity', label = 'Trail opacity', min = 0.0, max = 1.0, format = '%.2f' },
    { key = 'trailGlow', label = 'Glow', min = 0.0, max = 0.1, format = '%.3f' },
}

local sim = nil

local function getSim()
    if sim == nil then
        sim = ac.getSim()
    end
    return sim
end

local function carLabel(index)
    local name = ac.getDriverName(index)
    if name ~= nil and name ~= '' then
        return name
    end
    return '#' .. tostring(index)
end

local function toggle(state, key, label)
    if ui.checkbox(label, state[key]) then
        config.setBool(key, not state[key])
    end
end

local function drawCarCombo(slotIndex)
    -- Empty visible label, stable ID: the slot checkbox above already names the row, and the
    -- colour swatch then sits right next to the combo instead of after a "Car #N" caption.
    local label = '##slot' .. slotIndex .. 'Car'
    local carIndex = roster.carIndex(slotIndex)
    local preview = carLabel(carIndex)

    ui.combo(label, preview, function()
        local s = getSim()
        local carsCount = 0
        if s ~= nil then
            carsCount = s.carsCount
        end

        for i = 0, carsCount - 1 do
            local selected = i == carIndex
            if ui.selectable(carLabel(i), selected) then
                config.setSlotCar(slotIndex, i)
            end
        end
    end)
end

local function drawSlotColor(slotIndex)
    local color = roster.color(slotIndex)
    local popupID = 'slot' .. slotIndex .. 'ColorPopup'
    local flags = ui.ColorPickerFlags.NoAlpha + ui.ColorPickerFlags.NoPicker

    ui.colorButton('##slot' .. slotIndex .. 'Color', color, flags)

    -- The CSP color button does not open a picker on its own, so the popup is attached
    -- explicitly and opens on a left click.
    ui.itemPopup(popupID, ui.MouseButton.Left, function()
        if ui.colorPicker('##slot' .. slotIndex .. 'Picker', color, ui.ColorPickerFlags.NoAlpha) then
            config.setSlotColor(slotIndex, color)
        end
    end)
end

local function drawSlot(slotIndex)
    if ui.checkbox('Slot ' .. slotIndex .. ' enabled', roster.enabled(slotIndex)) then
        config.setSlotEnabled(slotIndex, not roster.enabled(slotIndex))
    end

    drawCarCombo(slotIndex)
    ui.sameLine()

    drawSlotColor(slotIndex)
end

local function drawContent(_dt, state)
    ui.text('MultiTelemetry')
    ui.separator()

    ui.text('Slots')
    for i = 1, SLOT_COUNT do
        drawSlot(i)
        ui.separator()
    end

    ui.separator()
    ui.text('Track trails')
    if ui.checkbox('Main line', state.showTrails) then
        config.setBool('showTrails', not state.showTrails)
    end
    toggle(state, 'showPedalLines', 'Pedal lines')
    toggle(state, 'showApexMarks', 'Apex marks')
    for i = 1, #TRAIL_SLIDERS do
        local slider = TRAIL_SLIDERS[i]
        -- Glow and the pedal edges overlap beside the ribbon, so the renderer suppresses the
        -- halo while the edges are on. Grey the slider out instead of letting it do nothing.
        local disabled = slider.key == 'trailGlow' and state.showPedalLines
        if disabled then
            ui.pushDisabled()
        end
        local value, changed = ui.slider(slider.label, state[slider.key], slider.min, slider.max, slider.format)
        if disabled then
            ui.popDisabled()
        end
        if changed and not disabled then
            config.setNumber(slider.key, value)
        end
    end

    ui.separator()
    ui.text('Channels')
    toggle(state, 'showChannels', 'Show channels')
    toggle(state, 'showHeader', 'Header')
    for i = 1, channels.TRACE_COUNT do
        local channel = channels.TRACES[i]
        toggle(state, channel.key, channel.title)
    end
    toggle(state, 'showLiveBars', 'Live bars')

    ui.separator()
    ui.text('Graph')
    for i = 1, #SLIDERS do
        local slider = SLIDERS[i]
        local value, changed = ui.slider(slider.label, state[slider.key], slider.min, slider.max, slider.format)
        if changed then
            config.setNumber(slider.key, value)
        end
    end

    ui.separator()
    if ui.button('Reset to defaults') then
        config.resetDefaults()
    end
end

function settingsUI.draw(dt, state)
    -- The settings list is taller than the window, so it scrolls inside a child region.
    ui.childWindow('settingsScroll', ui.availableSpace(), function()
        drawContent(dt, state)
    end)
end

return settingsUI
