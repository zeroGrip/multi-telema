--[[
    The CSP stand-in used by tests/run.lua.

    Every global the app reaches for (ac, ui, vec2, vec3, rgbm, render, the math
    helpers) is installed here, next to the mock state the checks mutate: one sim
    table, a car list, driver names, a flat storage and counters for the renderer.
    The exports are the harness API; tests/run.lua only reaches the app through them.
]]

--[[ ------------------------------------------------------------------ stubs --]]

-- table.clear() in CSP is a table wipe at the C level, where the table itself
-- stays; the plain interpreter the harness runs on has no such function.
if not table.clear then
    function table.clear(tbl)
        for key in pairs(tbl) do
            tbl[key] = nil
        end
    end
end

-- math.clamp / math.clampN come from CSP. clampN is the numeric-only variant.
function math.clamp(value, minValue, maxValue)
    if value < minValue then return minValue end
    if value > maxValue then return maxValue end
    return value
end

math.clampN = math.clamp

-- vec2: the app keeps a pool and calls :set() in the frame. The metatable makes the
-- stub behave the same way, including :clone() for the settings window.
local Vec2 = {}
Vec2.__index = Vec2

function Vec2:set(x, y)
    self.x = x or 0
    self.y = y or 0
    return self
end

function Vec2:clone()
    return vec2(self.x, self.y)
end

local function newVec2(x, y)
    return setmetatable({ x = x or 0, y = y or 0 }, Vec2)
end

-- In CSP vec2 is a callable userdata; a table with __call behaves the same way here
-- and still lets vec2.new / vec2.tmp hang off it.
vec2 = setmetatable({ new = newVec2, tmp = function() return newVec2() end }, {
    __call = function(_, x, y) return newVec2(x, y) end,
})

-- vec3: used by trail_renderer for glVertex/isVisible scratch. Same pool semantics as vec2.
local Vec3 = {}
Vec3.__index = Vec3

function Vec3:set(x, y, z)
    self.x = x or 0
    self.y = y or 0
    self.z = z or 0
    return self
end

function Vec3:clone()
    return vec3(self.x, self.y, self.z)
end

local function newVec3(x, y, z)
    return setmetatable({ x = x or 0, y = y or 0, z = z or 0 }, Vec3)
end

vec3 = setmetatable({ new = newVec3, tmp = function() return newVec3() end }, {
    __call = function(_, x, y, z) return newVec3(x, y, z) end,
})

-- rgbm: only the fields the app reads are modelled.
local Rgbm = {}
Rgbm.__index = Rgbm

function Rgbm:clone()
    return rgbm(self.r, self.g, self.b, self.mult)
end

local function newRgbm(r, g, b, mult)
    return setmetatable({ r = r or 0, g = g or 0, b = b or 0, mult = mult or 1 }, Rgbm)
end

rgbm = setmetatable({ new = newRgbm }, {
    __call = function(_, r, g, b, mult) return newRgbm(r, g, b, mult) end,
})

-- ac: one mutable sim table, a car table, driver names and a flat key-value store.
local sim = {
    carsCount = 0,
    focusedCar = 0,
    isReplayActive = false,
    isPaused = false,
    replayCurrentFrame = 0,
    replayPlaybackRate = 1,
    trackLengthM = 4000,
}

local cars = {}
local drivers = {}
local trackId = 'ks_test'
local storageValues = {}
local storageReads = 0

local function storage(key, default)
    if storageValues[key] == nil then
        storageValues[key] = default
    end
    return {
        get = function()
            storageReads = storageReads + 1
            return storageValues[key]
        end,
        set = function(_, value)
            storageValues[key] = value
        end,
    }
end

ac = {
    getSim = function() return sim end,
    getCar = function(index) return cars[index] end,
    getDriverName = function(index) return drivers[index] end,
    getTrackID = function() return trackId end,
    storage = storage,
    setWindowSizeConstraints = function() end,
    log = function() end,
}

-- ui: everything is a no-op. windowSize and measureDWriteText hand back a shared vec2
-- the way the engine does, so a correct renderer does not allocate through them.
local windowW, windowH = 540, 200
local windowSizeVec = vec2(windowW, windowH)
local measureVec = vec2(0, 0)

local function setWindow(w, h)
    windowW, windowH = w, h
    windowSizeVec:set(w, h)
end

local DWriteFontStub = {}
DWriteFontStub.__index = DWriteFontStub

function DWriteFontStub:weight()
    return self
end

function DWriteFontStub:style()
    return self
end

function DWriteFontStub:stretch()
    return self
end

local DWriteFont = setmetatable({ Weight = { Bold = 'Bold' } }, {
    __call = function(_, name, dir)
        return setmetatable({ name = name, dir = dir }, DWriteFontStub)
    end,
})

ui = {
    CornerFlags = { All = 15 },
    ColorPickerFlags = { NoAlpha = 2, NoPicker = 4 },
    MouseButton = { Left = 0, Right = 1 },
    DWriteFont = DWriteFont,
    windowSize = function() return windowSizeVec end,
    measureDWriteText = function(text, size)
        measureVec:set(#text * (size or 14) * 0.5, size or 14)
        return measureVec
    end,
    drawRectFilled = function() end,
    drawRect = function() end,
    drawLine = function() end,
    drawCircleFilled = function() end,
    pushDWriteFont = function() end,
    popDWriteFont = function() end,
    dwriteDrawText = function() end,
    text = function() end,
    separator = function() end,
    button = function() return false end,
    checkbox = function() return false end,
    slider = function(_, value) return value, false end,
    colorButton = function() return false end,
    sameLine = function() end,
    itemPopup = function() end,
    combo = function(_, _, content)
        if type(content) == 'function' then content() end
    end,
    selectable = function() return false end,
    availableSpace = function() return vec2(100, 100) end,
    childWindow = function(_, _, a, _, e)
        local content = type(a) == 'function' and a or e
        if type(content) == 'function' then content() end
    end,
    pathClear = function() end,
    pathLineTo = function() end,
    pathStroke = function() end,
    disabledDepth = 0,
    pushDisabled = function()
        ui.disabledDepth = ui.disabledDepth + 1
    end,
    popDisabled = function()
        ui.disabledDepth = ui.disabledDepth - 1
    end,
}

-- render: only the calls trail_renderer makes. The callback is captured so tests can invoke
-- the transparent pass directly; counters prove geometry was emitted. Vertex/colour recording
-- is opt-in: it allocates, so the frame-budget check must run with capture off.
local renderCallbacks = {}
local renderStats = { quads = 0, vertices = 0, colors = 0, blendMode = 1 }
local renderCapture = false
local renderPoints = {}
local renderColors = {}

local function resetRenderStats()
    renderStats.quads = 0
    renderStats.vertices = 0
    renderStats.colors = 0
    renderStats.blendMode = 1
end

local function beginRenderCapture()
    renderCapture = true
    renderPoints = {}
    renderColors = {}
    resetRenderStats()
end

local function endRenderCapture()
    renderCapture = false
    return renderPoints, renderColors
end

local function drawTransparentPass()
    local callback = renderCallbacks['main.track.transparent']
    if callback == nil then
        error('trail_renderer did not register main.track.transparent', 2)
    end
    callback()
end

render = {
    BlendMode = { AlphaBlend = 1, BlendAdd = 4, BlendAccurate = 13 },
    CullMode = { None = 2 },
    DepthMode = { ReadOnly = 1, ReadOnlyLessEqual = 4 },
    GLPrimitiveType = { Lines = 0, LinesStrip = 1, Triangles = 2, Quads = 3 },
    on = function(event, callback)
        renderCallbacks[event] = callback
        return { dispose = function() end }
    end,
    setBlendMode = function(mode)
        renderStats.blendMode = mode
    end,
    setCullMode = function() end,
    setDepthMode = function() end,
    quad = function(p1, p2, p3, p4, color)
        renderStats.quads = renderStats.quads + 1
        renderStats.vertices = renderStats.vertices + 4
        renderStats.colors = renderStats.colors + 1
        if renderCapture then
            renderPoints[#renderPoints + 1] = { x = p1.x, y = p1.y, z = p1.z }
            renderPoints[#renderPoints + 1] = { x = p2.x, y = p2.y, z = p2.z }
            renderPoints[#renderPoints + 1] = { x = p3.x, y = p3.y, z = p3.z }
            renderPoints[#renderPoints + 1] = { x = p4.x, y = p4.y, z = p4.z }
            renderColors[#renderColors + 1] =
                { r = color.r, g = color.g, b = color.b, mult = color.mult, blend = renderStats.blendMode }
        end
    end,
}

--[[ --------------------------------------------------------------- harness --]]

local passed, failed = 0, 0

local function check(name, fn)
    local ok, err = pcall(fn)
    if ok then
        passed = passed + 1
        print('ok   ' .. name)
    else
        failed = failed + 1
        print('FAIL ' .. name)
        print('     ' .. tostring(err))
    end
end

local function assertEqual(actual, expected, what)
    if actual ~= expected then
        error((what or 'value') .. ': expected ' .. tostring(expected) .. ', got ' .. tostring(actual), 2)
    end
end

local function assertTrue(value, what)
    if not value then
        error((what or 'value') .. ': expected truthy, got ' .. tostring(value), 2)
    end
end

-- collectgarbage('count') is in kilobytes.
local function measureAlloc(fn, frames)
    collectgarbage('collect')
    collectgarbage('collect')
    local before = collectgarbage('count')
    fn(frames)
    local after = collectgarbage('count')
    return (after - before) * 1024 / frames
end

-- Measured baseline is ~0 B/frame. The spec ceiling is 1 KB; this is deliberately stricter
-- so that one small table ({} is ~64 B, vec2 ~144 B, rgbm ~224 B) trips the check.
local ALLOC_BUDGET_BYTES = 32

--[[ ------------------------------------------------------------- exports --]]

local function setTrack(id) trackId = id end

local function resetSim()
    sim.carsCount = 2
    sim.focusedCar = 0
    sim.isReplayActive = false
    sim.isPaused = false
    sim.replayCurrentFrame = 0
    sim.replayPlaybackRate = 1
    sim.trackLengthM = 4000
    sim.currentSessionIndex = 0
    sim.originShift = vec3(0, 0, 0)
    sim.whiteReferencePoint = 1
    sim.cameraExposure = 1
    sim.exposureMultiplier = 1
    trackId = 'ks_test'
    cars[0] = {
        gas = 0.5,
        brake = 0.0,
        clutch = 0.0,
        steer = 10,
        speedKmh = 100,
        gear = 3,
        splinePosition = 0.10,
        position = vec3(0, 0, 0),
        up = vec3(0, 1, 0),
    }
    cars[1] = {
        gas = 0.2,
        brake = 0.1,
        clutch = 0.0,
        steer = -5,
        speedKmh = 90,
        gear = 2,
        splinePosition = 0.20,
        position = vec3(0, 0, 10),
        up = vec3(0, 1, 0),
    }
    drivers[0] = 'Alice'
    drivers[1] = 'Bob'
end

local function report()
    print('')
    print(string.format('%d passed, %d failed', passed, failed))
    if failed > 0 then
        os.exit(1)
    end
end

return {
    sim = sim,
    cars = cars,
    drivers = drivers,
    setWindow = setWindow,
    setTrack = setTrack,
    resetSim = resetSim,
    resetRenderStats = resetRenderStats,
    beginRenderCapture = beginRenderCapture,
    endRenderCapture = endRenderCapture,
    drawTransparentPass = drawTransparentPass,
    renderStats = renderStats,
    check = check,
    assertEqual = assertEqual,
    assertTrue = assertTrue,
    measureAlloc = measureAlloc,
    ALLOC_BUDGET_BYTES = ALLOC_BUDGET_BYTES,
    report = report,
}
