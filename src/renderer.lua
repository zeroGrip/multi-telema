--[[
    Zero-GC renderer (SPEC §6, §8).

    Everything that can allocate is created at load: the three point pools, colours, the speed
    and gear string tables, the per-slot name-truncation cache, and the active slot/track arrays.
    A frame only writes numbers and reads pre-created strings.
]]

local buffer = require('src.buffer')
local roster = require('src.roster')
local channels = require('src.channels')
local trace_curve = require('src.trace_curve')

local renderer = {}

local SLOT_COUNT = roster.SLOT_COUNT
local LABEL_W = 30
local HEADER_H = 54
local TRACK_GAP = 6
local MIN_PLOT_W = 40
local BAR_W = 5
local BAR_STRIDE = 7
local BAR_INSET = 4

local MAX_SAMPLES = buffer.MAX_SAMPLES
-- One curve per track at a time, so a single instance is reused across the whole frame.
local curve = trace_curve.new(MAX_SAMPLES)

-- Bold face for the speed/gear readout, which should stand out from the driver name.
local FONT_BOLD = ui.DWriteFont('Segoe UI', '@System'):weight(ui.DWriteFont.Weight.Bold)

local p1, p2, pt = vec2(), vec2(), vec2()

local COL_BG = rgbm(0.05, 0.06, 0.08, 1.0) -- mult = state.bgAlpha each frame
local COL_BORDER = rgbm(1, 1, 1, 0.12)
local COL_TRACK = rgbm(1, 1, 1, 0.03)
local COL_GRID = rgbm(1, 1, 1, 0.08)
local COL_CENTER = rgbm(1, 1, 1, 0.18)
local COL_TEXT = rgbm(1, 1, 1, 0.85)
local COL_DIM = rgbm(1, 1, 1, 0.55)

local SPEED_STR = {}
for i = 0, 450 do
    SPEED_STR[i] = tostring(i)
end

local GEAR_STR = {}
GEAR_STR[-1] = 'R'
GEAR_STR[0] = 'N'
for i = 1, 9 do
    GEAR_STR[i] = tostring(i)
end

-- Small regular-weight unit next to the bold speed/gear digits. Widths are in em;
-- estimates keep ui.measureDWriteText out of the stable frame.
local UNIT_TEXT = 'km/h'
local UNIT_CHARS = #UNIT_TEXT
local DIGIT_W = 0.55
local UNIT_CHAR_W = 0.5
local UNIT_GAP = 0.25
local GEAR_GAP = 0.5

-- Active trace lanes, in channels.lua order. Entries are records, not copies; a frame only
-- writes 1..activeTrackCount.
local activeTracks = {}
for i = 1, channels.TRACE_COUNT do
    activeTracks[i] = false
end

local driverNames = {}
local lastCarsCount = -1

-- Pre-created arrays: a frame only writes entries 1..activeSlotCount.
local activeSlots = { 0, 0, 0, 0 }
local activeCars = { nil, nil, nil, nil }
local activeCarIdx = { -1, -1, -1, -1 }
local activeSlotCount = 0

-- Frame geometry, measured once per frame into these pre-created tables (no tables in the
-- frame, ADR-0001). drawCard, drawTrack and the live bars read it instead of re-deriving the
-- same arithmetic from w/h/state.
local layout = {
    x0 = 0,
    y0 = 0,
    x1 = 0,
    y1 = 0,
    headerH = 0,
    headerX0 = 0,
    cardW = 0,
    areaTop = 0,
    trackH = 0,
    plotX0 = 0,
    plotX1 = 0,
    plotW = 0,
    tracks = {},
    barX = {},
}
for i = 1, channels.TRACE_COUNT do
    layout.tracks[i] = { y0 = 0, y1 = 0 }
end
for i = 1, SLOT_COUNT do
    layout.barX[i] = 0
end

-- Trace scratch, filled per track and slot. Pre-created so the frame does not allocate.
-- The curve module owns its tangent and output buffers.
local xs, ys = {}, {}
for i = 1, MAX_SAMPLES + 1 do
    xs[i] = 0
    ys[i] = 0
end

local trunc = {
    { car = -1, cardW = 0, fontScale = 0, text = '', textW = 0 },
    { car = -1, cardW = 0, fontScale = 0, text = '', textW = 0 },
    { car = -1, cardW = 0, fontScale = 0, text = '', textW = 0 },
    { car = -1, cardW = 0, fontScale = 0, text = '', textW = 0 },
}

local sim = nil

local function getSim()
    if sim == nil then
        sim = ac.getSim()
    end
    return sim
end

local function refreshDriverNames(s)
    if s.carsCount == lastCarsCount then
        return
    end

    lastCarsCount = s.carsCount
    for i = 0, s.carsCount - 1 do
        driverNames[i] = ac.getDriverName(i) or ''
    end

    -- Names changed, so any truncated name cached for the old name is stale.
    for i = 1, SLOT_COUNT do
        trunc[i].car = -1
    end
end

local function buildActiveTracks(state)
    local count = 0
    for i = 1, channels.TRACE_COUNT do
        local channel = channels.TRACES[i]
        if state[channel.key] then
            count = count + 1
            activeTracks[count] = channel
        end
    end
    return count
end

local function truncatedName(slotIndex, carIdx, cardW, fontScale, maxW, fontSize)
    local cache = trunc[slotIndex]
    if cache.car == carIdx and cache.cardW == cardW and cache.fontScale == fontScale then
        return cache.text
    end

    local text = driverNames[carIdx] or ''
    local width = ui.measureDWriteText(text, fontSize).x
    while width > maxW and #text > 0 do
        text = string.sub(text, 1, #text - 1)
        width = ui.measureDWriteText(text, fontSize).x
    end

    cache.car = carIdx
    cache.cardW = cardW
    cache.fontScale = fontScale
    cache.text = text
    cache.textW = width
    return text
end

-- Measure the frame once into `layout` (no allocation, ADR-0001): every rectangle below is
-- derived from these numbers, so drawCard and drawTrack do not re-derive them from w/h/state.
-- Returns true when the plot is wide enough to draw traces.
local function measureLayout(state, w, h, trackCount)
    local x0, y0, x1, y1 = 8, 8, w - 8, h - 8
    layout.x0, layout.y0, layout.x1, layout.y1 = x0, y0, x1, y1

    local headerH = 0
    if state.showHeader then
        headerH = math.floor(HEADER_H * state.fontScale)
        if trackCount == 0 then
            headerH = y1 - y0
        end
    end
    layout.headerH = headerH

    -- Align the first card with the start of the traces: the THR/BRK labels keep the left
    -- column, and the driver colour strip + name begin where the plot begins.
    local headerX0 = x0
    if trackCount > 0 then
        headerX0 = x0 + LABEL_W
    end
    layout.headerX0 = headerX0
    layout.cardW = (x1 - headerX0) / activeSlotCount

    layout.areaTop = y0 + headerH + TRACK_GAP
    layout.trackH = 0
    layout.plotX0, layout.plotX1, layout.plotW = 0, 0, 0

    local areaH = y1 - layout.areaTop
    if trackCount > 0 and areaH > 0 then
        local trackH = (areaH - TRACK_GAP * (trackCount - 1)) / trackCount
        layout.trackH = trackH
        if trackH > 0 then
            local barAreaW = 0
            if state.showLiveBars then
                barAreaW = activeSlotCount * BAR_STRIDE + BAR_INSET
            end

            local plotX0 = x0 + LABEL_W
            local plotX1 = x1 - barAreaW
            layout.plotX0 = plotX0
            layout.plotX1 = plotX1
            layout.plotW = plotX1 - plotX0

            for t = 1, trackCount do
                local ty0 = layout.areaTop + (t - 1) * (trackH + TRACK_GAP)
                layout.tracks[t].y0 = ty0
                layout.tracks[t].y1 = ty0 + trackH
            end
            for s = 1, activeSlotCount do
                layout.barX[s] = plotX1 + BAR_INSET + (s - 1) * BAR_STRIDE
            end
        end
    end

    return layout.plotW >= MIN_PLOT_W
end

local function drawCard(cardIndex, state)
    local slotIndex = activeSlots[cardIndex]
    local car = activeCars[cardIndex]
    local carIdx = activeCarIdx[cardIndex]
    local color = roster.color(slotIndex)

    local cx = layout.headerX0 + (cardIndex - 1) * layout.cardW
    local fontScale = state.fontScale
    local comboFont = 20 * fontScale
    local nameFont = 16 * fontScale

    -- Colour strip: 4 px wide, inset 4 px top and bottom.
    p1:set(cx, layout.y0 + 4)
    p2:set(cx + 4, layout.y0 + layout.headerH - 4)
    ui.drawRectFilled(p1, p2, color, 0)

    local speedIndex = math.clampN(math.floor(car.speedKmh + 0.5), 0, 450)
    local gearIndex = math.clampN(car.gear, -1, 9)
    local speedText = SPEED_STR[speedIndex]
    local gearText = GEAR_STR[gearIndex]

    local nameX = cx + 12
    local right = cx + layout.cardW - 12
    local nameMaxW = right - nameX
    local name = truncatedName(slotIndex, carIdx, layout.cardW, fontScale, nameMaxW, nameFont)

    -- Second row: bold speed, small regular "km/h", bold gear, all left-aligned.
    local unitFont = 11 * fontScale
    local speedW = #speedText * DIGIT_W * comboFont
    local gearW = #gearText * DIGIT_W * comboFont
    local unitW = UNIT_CHARS * UNIT_CHAR_W * unitFont
    local gap1 = UNIT_GAP * comboFont
    local gap2 = GEAR_GAP * comboFont
    local totalW = speedW + gap1 + unitW + gap2 + gearW

    local available = right - nameX
    if totalW > available and available > 0 then
        local k = available / totalW
        comboFont = comboFont * k
        unitFont = unitFont * k
        speedW = #speedText * DIGIT_W * comboFont
        gearW = #gearText * DIGIT_W * comboFont
        unitW = UNIT_CHARS * UNIT_CHAR_W * unitFont
        gap1 = UNIT_GAP * comboFont
        gap2 = GEAR_GAP * comboFont
    end

    local rowH = layout.headerH / 2
    local rowY = layout.y0 + rowH
    local comboY = rowY + (rowH - comboFont) / 2
    local unitX = nameX + speedW + gap1
    local gearX = unitX + unitW + gap2

    pt:set(nameX, layout.y0 + (rowH - nameFont) / 2)
    ui.dwriteDrawText(name, nameFont, pt, COL_TEXT)

    pt:set(unitX, rowY + (rowH - unitFont) / 2)
    ui.dwriteDrawText(UNIT_TEXT, unitFont, pt, COL_TEXT)

    ui.pushDWriteFont(FONT_BOLD)
    pt:set(nameX, comboY)
    ui.dwriteDrawText(speedText, comboFont, pt, COL_TEXT)
    pt:set(gearX, comboY)
    ui.dwriteDrawText(gearText, comboFont, pt, COL_TEXT)
    ui.popDWriteFont()
end

local function steerNorm(raw, maxSteerDeg)
    return math.clampN(raw / maxSteerDeg, -1, 1)
end

local function sampleY(track, raw, ty0, ty1, maxSteerDeg)
    if track.steer then
        local v = steerNorm(raw, maxSteerDeg)
        return (ty0 + ty1) / 2 - v * (ty1 - ty0) / 2
    end
    return ty1 - raw * (ty1 - ty0)
end

local function barValue(track, raw, maxSteerDeg)
    if track.steer then
        return (steerNorm(raw, maxSteerDeg) + 1) / 2
    end
    return raw
end

local function drawTrack(track, state, trackIndex)
    local ty0 = layout.tracks[trackIndex].y0
    local ty1 = layout.tracks[trackIndex].y1
    local trackH = ty1 - ty0
    local mid = (ty0 + ty1) / 2
    local plotX0 = layout.plotX0
    local plotX1 = layout.plotX1
    local plotW = layout.plotW
    local maxSteerDeg = state.maxSteerDeg
    local timeWindow = state.timeWindow
    local lineThickness = state.lineThickness

    p1:set(plotX0, ty0)
    p2:set(plotX1, ty1)
    ui.drawRectFilled(p1, p2, COL_TRACK, 0)

    -- 0 %, 50 % and 100 % grid; STR also gets a brighter zero line.
    p1:set(plotX0, ty1)
    p2:set(plotX1, ty1)
    ui.drawLine(p1, p2, COL_GRID, 1)
    p1:set(plotX0, mid)
    p2:set(plotX1, mid)
    ui.drawLine(p1, p2, COL_GRID, 1)
    p1:set(plotX0, ty0)
    p2:set(plotX1, ty0)
    ui.drawLine(p1, p2, COL_GRID, 1)
    if track.steer then
        p1:set(plotX0, mid)
        p2:set(plotX1, mid)
        ui.drawLine(p1, p2, COL_CENTER, 1)
    end

    local labelFont = 11 * state.fontScale
    pt:set(layout.x0 + 4, ty0 + (trackH - labelFont) / 2)
    ui.dwriteDrawText(track.label, labelFont, pt, COL_DIM)

    local now = buffer.clock.now

    for s = 1, activeSlotCount do
        local slotIndex = activeSlots[s]
        local color = roster.color(slotIndex)
        local slot = buffer.slots[slotIndex]
        local count = slot.count
        local head = slot.head

        if count >= 1 then
            -- Newest first: stop at the first sample older than the window.
            local n = 0
            while n < count do
                local idx = ((head - n - 1) % MAX_SAMPLES) + 1
                if now - slot.time[idx] > timeWindow then
                    break
                end
                n = n + 1
            end

            if n >= 1 then
                -- Oldest -> newest, x from time. The newest point may be slightly left of
                -- the right edge while the replay clock runs between frames.
                for i = 1, n do
                    local k = n - i
                    local idx = ((head - k - 1) % MAX_SAMPLES) + 1
                    local age = now - slot.time[idx]
                    if age < 0 then
                        age = 0
                    end
                    xs[i] = plotX1 - (age / timeWindow) * plotW
                    ys[i] = sampleY(track, slot[track.field][idx], ty0, ty1, maxSteerDeg)
                end

                if n >= 2 then
                    local count = curve:build(xs, ys, n, ty0, ty1)

                    ui.pathClear()
                    for i = 1, count do
                        pt:set(curve.x[i], curve.y[i])
                        ui.pathLineTo(pt)
                    end

                    -- Hold the newest value to "now" so the line reaches the right edge
                    -- instead of ending at the last replay frame.
                    if xs[n] < plotX1 then
                        pt:set(plotX1, ys[n])
                        ui.pathLineTo(pt)
                    end

                    ui.pathStroke(color, false, lineThickness)
                end

                pt:set(plotX1, ys[n])
                ui.drawCircleFilled(pt, lineThickness + 1.2, color, 10)

                if state.showLiveBars then
                    local lastIdx = ((head - 1) % MAX_SAMPLES) + 1
                    local raw = slot[track.field][lastIdx]
                    local value = barValue(track, raw, maxSteerDeg)
                    local barX = layout.barX[s]
                    p1:set(barX, ty1 - value * trackH)
                    p2:set(barX + BAR_W, ty1)
                    ui.drawRectFilled(p1, p2, color, 0)
                end
            end
        end
    end
end

function renderer.draw(_dt, state)
    -- "Show channels" is a master switch: off hides the whole widget, so only the on-track
    -- trails remain on screen.
    if not state.showChannels then
        return
    end

    local s = getSim()
    if s == nil then
        return
    end

    local size = ui.windowSize()
    local w, h = size.x, size.y
    if w < 64 or h < 48 then
        return
    end

    ui.pushDWriteFont('Segoe UI')

    COL_BG.mult = state.bgAlpha
    p1:set(0, 0)
    p2:set(w, h)
    ui.drawRectFilled(p1, p2, COL_BG, 0)
    ui.drawRect(p1, p2, COL_BORDER, 0, ui.CornerFlags.All, 1)

    refreshDriverNames(s)

    activeSlotCount = 0
    for i = 1, SLOT_COUNT do
        local car, idx = roster.car(i, s)
        if car ~= nil then
            activeSlotCount = activeSlotCount + 1
            activeSlots[activeSlotCount] = i
            activeCars[activeSlotCount] = car
            activeCarIdx[activeSlotCount] = idx
        end
    end

    if activeSlotCount == 0 then
        ui.popDWriteFont()
        return
    end

    local activeTrackCount = buildActiveTracks(state)
    local hasPlot = measureLayout(state, w, h, activeTrackCount)

    if state.showHeader then
        for i = 1, activeSlotCount do
            drawCard(i, state)
        end
    end

    if hasPlot then
        for t = 1, activeTrackCount do
            drawTrack(activeTracks[t], state, t)
        end
    end

    ui.popDWriteFont()
end

return renderer
