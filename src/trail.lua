--[[
    World-space trajectory trails (SPEC §9).

    One ring buffer per slot, independent of buffer.lua: the telemetry traces need a sample
    every 1/60 s, the trail only needs a point after the car has moved far enough. Sampling
    runs from script.update even while the overlay window is hidden; trail_renderer.lua only
    reads these buffers from render.on('main.track.transparent').

    Positions are stored as reported by CSP (world coordinates). The renderer passes them
    straight to render.quad, which applies sim.originShift itself; an origin shift must never
    rewrite this buffer.

    Every point also carries the pedal and speed samples used by the renderer's pedal edges
    and apex marks. They are stored at the same instant as the position, so a strip and a mark
    describe the car as it actually passed that point.
]]

local roster = require('src.roster')
local clock = require('src.clock')

local SLOT_COUNT = roster.SLOT_COUNT
local MAX_POINTS = 1200
local TRAIL_SECONDS = 20

local MIN_SPEED_KMH = 2
local MIN_DISTANCE = 1.5
local MIN_INTERVAL = 0.25
local MIN_INTERVAL_DISTANCE = 0.3
local TELEPORT_DISTANCE = 30

local function finite(v)
    return v == v and v ~= math.huge and v ~= -math.huge
end

local function clamp01(v)
    if v == nil or not finite(v) or v < 0 then
        return 0
    end
    if v > 1 then
        return 1
    end
    return v
end

local function nonNegative(v)
    if v == nil or not finite(v) or v < 0 then
        return 0
    end
    return v
end

local function newSlot()
    local x, y, z = {}, {}, {}
    local ux, uy, uz = {}, {}, {}
    local time = {}
    local gas, brake, speed = {}, {}, {}
    for i = 1, MAX_POINTS do
        x[i] = 0
        y[i] = 0
        z[i] = 0
        ux[i] = 0
        uy[i] = 1
        uz[i] = 0
        time[i] = 0
        gas[i] = 0
        brake[i] = 0
        speed[i] = 0
    end

    return {
        x = x,
        y = y,
        z = z,
        ux = ux,
        uy = uy,
        uz = uz,
        time = time,
        gas = gas,
        brake = brake,
        speed = speed,
        head = 0,
        count = 0,
        lastCarIdx = -1,
        lastX = 0,
        lastY = 0,
        lastZ = 0,
        lastTime = 0,
    }
end

local slots = { newSlot(), newSlot(), newSlot(), newSlot() }

-- The trail's timeline. Unlike buffer it advances on every frame, including while the widget
-- is hidden, which is why the two histories keep separate clocks.
local time = clock.new()

local trail = {
    SLOT_COUNT = SLOT_COUNT,
    MAX_POINTS = MAX_POINTS,
    TRAIL_SECONDS = TRAIL_SECONDS,
    -- A stationary car leaves no point. The renderer uses the same threshold for the live
    -- point at the car, so the two ideas of "moving" cannot drift apart.
    MIN_SPEED_KMH = MIN_SPEED_KMH,
    slots = slots,
    clock = time,
    enabled = false,
}

local sim = nil
local lastSessionIndex = nil
local lastTrackLength = nil
local lastTrackId = nil
local getTrackID = ac.getTrackID

function trail.resetSlot(slot)
    slot.head = 0
    slot.count = 0
    slot.lastCarIdx = -1
    slot.lastX = 0
    slot.lastY = 0
    slot.lastZ = 0
    slot.lastTime = time.now
end

function trail.resetAll()
    time:clear()
    for i = 1, SLOT_COUNT do
        trail.resetSlot(slots[i])
    end
end

-- Full reset, including the replay/session bookkeeping. Used by the offline harness; the
-- app itself only needs resetAll() when a setting or the session changes.
function trail.reset()
    trail.resetAll()
    time:restart()
    lastSessionIndex = nil
    lastTrackLength = nil
    lastTrackId = nil
    trail.enabled = false
end

local function storePoint(slot, car, time)
    local p = car.position
    local u = car.up
    if p == nil or u == nil then
        return
    end
    -- A NaN or infinite sample would poison the ribbon geometry and can crash the GPU driver.
    if not (finite(p.x) and finite(p.y) and finite(p.z) and finite(u.x) and finite(u.y) and finite(u.z)) then
        return
    end

    local h = (slot.head % MAX_POINTS) + 1
    slot.head = h
    if slot.count < MAX_POINTS then
        slot.count = slot.count + 1
    end

    slot.x[h] = p.x
    slot.y[h] = p.y
    slot.z[h] = p.z
    slot.ux[h] = u.x
    slot.uy[h] = u.y
    slot.uz[h] = u.z
    slot.time[h] = time
    slot.gas[h] = clamp01(car.gas)
    slot.brake[h] = clamp01(car.brake)
    slot.speed[h] = nonNegative(car.speedKmh)

    slot.lastX = p.x
    slot.lastY = p.y
    slot.lastZ = p.z
    slot.lastTime = time
end

local function resetTo(slot, idx, car)
    trail.resetSlot(slot)
    slot.lastCarIdx = idx
    local p = car.position
    if p ~= nil and finite(p.x) and finite(p.y) and finite(p.z) then
        slot.lastX = p.x
        slot.lastY = p.y
        slot.lastZ = p.z
    end
    slot.lastTime = time.now
end

local function sample()
    for i = 1, SLOT_COUNT do
        local slot = slots[i]
        local car, idx = roster.car(i, sim)

        if car == nil then
            if slot.lastCarIdx ~= -1 then
                trail.resetSlot(slot)
            end
            slot.lastCarIdx = -1
        elseif idx ~= slot.lastCarIdx then
            -- The car in this slot changed: the old line belongs to another car.
            resetTo(slot, idx, car)
        else
            local p = car.position
            local u = car.up
            if p ~= nil and u ~= nil then
                local dx = p.x - slot.lastX
                local dy = p.y - slot.lastY
                local dz = p.z - slot.lastZ
                local dist = math.sqrt(dx * dx + dy * dy + dz * dz)

                if dist > TELEPORT_DISTANCE then
                    -- Reset to pits, replay jump, teleport: do not draw a line across the map.
                    -- Checked before the speed gate so a car teleported while standing still
                    -- clears its old line too.
                    resetTo(slot, idx, car)
                    if (car.speedKmh or 0) >= MIN_SPEED_KMH then
                        storePoint(slot, car, time.now)
                    end
                elseif (car.speedKmh or 0) >= MIN_SPEED_KMH then
                    if
                        dist >= MIN_DISTANCE
                        or (time.now - slot.lastTime >= MIN_INTERVAL and dist >= MIN_INTERVAL_DISTANCE)
                    then
                        storePoint(slot, car, time.now)
                    end
                end
            end
        end
    end
end

-- Three independent overlays read the same buffer. Sampling must run while any of them is on,
-- so hiding the main ribbon does not also freeze the pedal edges or the apex marks.
local function visible(state)
    return state.showTrails or state.showPedalLines or state.showApexMarks
end

function trail.update(dt, state)
    if sim == nil then
        sim = ac.getSim()
    end
    if sim == nil then
        return
    end

    if not visible(state) then
        if trail.enabled then
            trail.resetAll()
            trail.enabled = false
        end
        return
    end

    if not trail.enabled then
        trail.resetAll()
        trail.enabled = true
    end

    -- A new track or session must not inherit the previous trail. A track can change while the
    -- session index stays the same, so the track id is compared as well; strings are interned,
    -- so the comparison does not allocate.
    local sessionIndex = sim.currentSessionIndex or 0
    local trackLength = sim.trackLengthM or 0
    local trackId = getTrackID and getTrackID() or nil
    if sessionIndex ~= lastSessionIndex or trackLength ~= lastTrackLength or trackId ~= lastTrackId then
        trail.resetAll()
        lastSessionIndex = sessionIndex
        lastTrackLength = trackLength
        lastTrackId = trackId
    end

    time:step(dt, sim)

    if time.reset then
        trail.resetAll()
        return
    end

    if time.replay then
        if time.ticked then
            sample()
        end
        return
    end

    if time.dt > 0 then
        sample()
    end
end

return trail
