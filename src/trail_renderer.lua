--[[
    World-space trail renderer (SPEC §9).

    Registered once at load: the callback runs in the transparent track pass, so the ribbon
    is drawn on the asphalt and cars occlude it. Sampling stays in trail.lua; this module
    only reads the ring buffers and must not allocate per frame.

    Everything that can allocate is created at load: the scratch point arrays, left/right
    arrays, the vec3 and rgbm pools, the per-slot colour bands and the four quad corners.
]]

local trail = require('src.trail')
local config = require('src.config')
local roster = require('src.roster')

local renderer = {}

local SLOT_COUNT = trail.SLOT_COUNT
local MAX_POINTS = trail.MAX_POINTS
local TRAIL_SECONDS = trail.TRAIL_SECONDS

-- The stored y is the car's model origin, which can sit a few centimetres below the visual
-- asphalt; the chord between 1.5 m samples also dips under crests. A small lift plus LessEqual
-- keeps the ribbon out of the depth fight. Only width, opacity and glow are exposed in the
-- settings window; the rest is tuned in config.lua and read from state, so there is no second
-- set of defaults here.
-- Additive halo around the ribbon: a few wider quads with decreasing alpha fake a soft
-- falloff without a texture or a post-process pass. Kept small so the extra draw calls stay
-- cheap even with four full 20 s trails.
local GLOW_LAYERS = 3
local GLOW_ALPHAS = { 0.5, 0.26, 0.12 }
local GLOW_STEP_RATIO = 0.5
local GLOW_STEP_MIN = 0.03
local GLOW_STEP_MAX = 0.18
local MIN_DIR = 1e-6
local MIN_LIVE_DISTANCE = 0.05

-- Semantic colours for the pedal edges and apex marks, in sRGB like the slot picker. They go
-- through the same tonemap calibration as the ribbon but keep their hue: trailSaturation is
-- deliberately not applied to them.
local GAS_COLOR = { r = 0.13, g = 0.80, b = 0.13 }
local BRAKE_COLOR = { r = 1.00, g = 0.13, b = 0.13 }
local MARK_COLOR = { r = 1.00, g = 1.00, b = 1.00 }

-- A pedal edge fades to nothing at zero; a segment below this alpha is skipped entirely.
local PEDAL_SKIP_ALPHA = 0.004
-- The apex bar floats this far above the ribbon so ReadOnlyLessEqual cannot z-fight it.
local MARK_LIFT = 0.005

-- glVertex takes world coordinates; CSP applies sim.originShift to the scene itself (its own
-- traffic tool draws track-spline points straight into glVertex). If the ribbon ever shows an
-- origin-shift offset in game, the fix is to subtract sim.originShift here, not to rewrite
-- the trail buffer.

local function finite(v)
    return v == v and v ~= math.huge and v ~= -math.huge
end

-- Scratch points, oldest -> newest. The extra entry holds the live point at the car.
local px, py, pz = {}, {}, {}
local pux, puy, puz = {}, {}, {}
local ptime = {}
local pgas, pbrake, pspeed = {}, {}, {}
local lx, ly, lz = {}, {}, {}
local rx, ry, rz = {}, {}, {}
-- Unit side vector and vertical offset per point. They do not depend on the ribbon width,
-- so they are built once per slot and reused by the core and every glow layer.
local sx, sy, sz = {}, {}, {}
local ox, oy, oz = {}, {}, {}
for i = 1, MAX_POINTS + 1 do
    px[i] = 0
    py[i] = 0
    pz[i] = 0
    pux[i] = 0
    puy[i] = 1
    puz[i] = 0
    ptime[i] = 0
    pgas[i] = 0
    pbrake[i] = 0
    pspeed[i] = 0
    lx[i] = 0
    ly[i] = 0
    lz[i] = 0
    rx[i] = 0
    ry[i] = 0
    rz[i] = 0
    sx[i] = 0
    sy[i] = 0
    sz[i] = 1
    ox[i] = 0
    oy[i] = 0
    oz[i] = 0
end

-- One colour per slot, shared by every segment and the glow layers. rgbm() is never called
-- in the frame.
local colors = {}
for s = 1, SLOT_COUNT do
    colors[s] = rgbm(1, 1, 1, 0)
end

-- The four corners handed to render.quad. Reused and mutated: render.quad copies the values
-- when it is called, so this does not allocate per segment.
local qa = vec3()
local qb = vec3()
local qc = vec3()
local qd = vec3()

-- Mutated per glow segment: same HDR colour as the core, weaker alpha.
local haloColor = rgbm(1, 1, 1, 0)
-- Mutated per strip segment and per apex mark; the RGB is set once per slot, the alpha per
-- quad. No rgbm is created in the frame.
local gasColor = rgbm(1, 1, 1, 0)
local brakeColor = rgbm(1, 1, 1, 0)
local markColor = rgbm(1, 1, 1, 0)

local sim = nil

local function getSim()
    if sim == nil then
        sim = ac.getSim()
    end
    return sim
end

-- The color picker stores sRGB values, but render.quad with useWhiteRefPoint feeds the color
-- into the HDR pass as linear. Passing sRGB straight through gamma-lifts the mid channels, so
-- orange/lime came out washed out and too bright. Converting to linear first makes the ribbon
-- land on the picked color.
local function srgbToLinear(c)
    if c <= 0.04045 then
        return c / 12.92
    end
    return ((c + 0.055) / 1.055) ^ 2.4
end

-- The scene tonemap compresses HDR colours, so a plain `colour * whitePoint` drifts with
-- exposure. `curve` blends towards an inverse-tonemap curve (exponential tonemap assumption):
-- m = 0 keeps the old linear behaviour, m = 1 applies -ln(1 - c).
local CURVE_CLAMP = 0.9

local function curveChannel(c, m)
    if c <= 0 then
        return 0
    end
    if m <= 0 then
        return c
    end
    if c > CURVE_CLAMP then
        c = CURVE_CLAMP
    end
    local inv = -math.log(1 - c)
    return c + m * (inv - c)
end

local function applySaturation(r, g, b, s)
    if s == 1 then
        return r, g, b
    end
    local l = 0.2126 * r + 0.7152 * g + 0.0722 * b
    r = l + (r - l) * s
    g = l + (g - l) * s
    b = l + (b - l) * s
    if r < 0 then
        r = 0
    end
    if g < 0 then
        g = 0
    end
    if b < 0 then
        b = 0
    end
    return r, g, b
end

-- The whole colour chain for one raw sRGB colour: picker sRGB -> linear -> saturation ->
-- tonemap curve -> white point/exposure/brightness. The slot colour passes the user's
-- saturation; the semantic pedal/mark colours pass 1 so they keep their hue.
local function prepareColor(r, g, b, saturation, curve, scale)
    r = srgbToLinear(r)
    g = srgbToLinear(g)
    b = srgbToLinear(b)
    r, g, b = applySaturation(r, g, b, saturation)
    r = curveChannel(r, curve) * scale
    g = curveChannel(g, curve) * scale
    b = curveChannel(b, curve) * scale
    return r, g, b
end

-- White point, exposure and brightness shared by every colour in the frame.
local function frameScale(state, sim)
    -- Normalise to the current white point ourselves instead of relying on useWhiteRefPoint:
    -- that keeps the colour readable and lets the calibration curve and exposure term act on
    -- the same value. `sim.whiteReferencePoint` is the HDR brightness that looks white.
    local white = sim and sim.whiteReferencePoint or 1
    if white == nil or white ~= white or white <= 0 then
        white = 1
    end

    local exposure = 1
    if sim ~= nil then
        local cameraExposure = sim.cameraExposure
        local exposureMultiplier = sim.exposureMultiplier
        if cameraExposure ~= nil and cameraExposure > 0 then
            exposure = exposure * cameraExposure
        end
        if exposureMultiplier ~= nil and exposureMultiplier > 0 then
            exposure = exposure * exposureMultiplier
        end
    end

    local exposureWeight = state.trailExposureWeight or 0
    local exposureFactor = 1
    if exposureWeight ~= 0 and exposure > 0 then
        exposureFactor = exposure ^ -exposureWeight
    end

    return white * exposureFactor * (state.trailBrightness or 1)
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

local function updateColors(slotIndex, r, g, b, opacity)
    local c = colors[slotIndex]
    c.r = r
    c.g = g
    c.b = b
    c.mult = opacity
end

-- Copies the visible part of the ring into the scratch arrays and appends the live point
-- at the current car position. Returns the number of points (0 or 1 means no ribbon).
local function preparePoints(slotIndex, slot, now, sim)
    local count = slot.count
    local head = slot.head
    local n = 0

    while n < count do
        local idx = ((head - n - 1) % MAX_POINTS) + 1
        if now - slot.time[idx] > TRAIL_SECONDS then
            break
        end
        n = n + 1
    end

    if n == 0 then
        return 0
    end

    for i = 1, n do
        local k = n - i
        local idx = ((head - k - 1) % MAX_POINTS) + 1

        local x, y, z = slot.x[idx], slot.y[idx], slot.z[idx]
        if not (finite(x) and finite(y) and finite(z)) then
            -- A bad sample must not become a NaN vertex: that can take the driver down.
            if i > 1 then
                x, y, z = px[i - 1], py[i - 1], pz[i - 1]
            else
                x, y, z = 0, 0, 0
            end
        end

        local ux, uy, uz = slot.ux[idx], slot.uy[idx], slot.uz[idx]
        if not (finite(ux) and finite(uy) and finite(uz)) then
            ux, uy, uz = 0, 1, 0
        end

        px[i] = x
        py[i] = y
        pz[i] = z
        pux[i] = ux
        puy[i] = uy
        puz[i] = uz
        ptime[i] = slot.time[idx]
        pgas[i] = clamp01(slot.gas[idx])
        pbrake[i] = clamp01(slot.brake[idx])
        pspeed[i] = nonNegative(slot.speed[idx])
    end

    -- The stored point can be up to MIN_DISTANCE behind the car. Connect the ribbon to the
    -- car without writing this point into the buffer.
    local car = roster.car(slotIndex, sim)
    if car ~= nil and (car.speedKmh or 0) >= trail.MIN_SPEED_KMH then
        local p = car.position
        local u = car.up
        if p ~= nil and u ~= nil and finite(p.x) and finite(p.y) and finite(p.z) then
            local dx = p.x - px[n]
            local dy = p.y - py[n]
            local dz = p.z - pz[n]
            if dx * dx + dy * dy + dz * dz > MIN_LIVE_DISTANCE * MIN_LIVE_DISTANCE then
                local ux, uy, uz = u.x, u.y, u.z
                if not (finite(ux) and finite(uy) and finite(uz)) then
                    ux, uy, uz = 0, 1, 0
                end

                n = n + 1
                px[n] = p.x
                py[n] = p.y
                pz[n] = p.z
                pux[n] = ux
                puy[n] = uy
                puz[n] = uz
                ptime[n] = now
                pgas[n] = clamp01(car.gas)
                pbrake[n] = clamp01(car.brake)
                pspeed[n] = nonNegative(car.speedKmh)
            end
        end
    end

    return n
end

-- Builds the width-independent part of every point: the unit side vector and the vertical
-- offset (height + slot stack). Runs once per slot per frame.
local function buildFrames(n, slotIndex, height, stack)
    local offset = height + (slotIndex - 1) * stack
    local lastTx, lastTy, lastTz = 0, 0, 1

    for i = 1, n do
        local tx, ty, tz
        if i == 1 then
            tx = px[2] - px[1]
            ty = py[2] - py[1]
            tz = pz[2] - pz[1]
        elseif i == n then
            tx = px[n] - px[n - 1]
            ty = py[n] - py[n - 1]
            tz = pz[n] - pz[n - 1]
        else
            tx = px[i + 1] - px[i - 1]
            ty = py[i + 1] - py[i - 1]
            tz = pz[i + 1] - pz[i - 1]
        end

        local len = math.sqrt(tx * tx + ty * ty + tz * tz)
        if len ~= len or len < MIN_DIR then
            tx, ty, tz = lastTx, lastTy, lastTz
        else
            tx = tx / len
            ty = ty / len
            tz = tz / len
            lastTx, lastTy, lastTz = tx, ty, tz
        end

        local ux, uy, uz = pux[i], puy[i], puz[i]
        local nx = uy * tz - uz * ty
        local ny = uz * tx - ux * tz
        local nz = ux * ty - uy * tx
        local nlen = math.sqrt(nx * nx + ny * ny + nz * nz)

        if nlen ~= nlen or nlen < MIN_DIR then
            -- Degenerate: up and tangent are parallel. Fall back to world-up x tangent.
            nx = tz
            ny = 0
            nz = -tx
            nlen = math.sqrt(nx * nx + nz * nz)
            if nlen ~= nlen or nlen < MIN_DIR then
                nx, ny, nz = 1, 0, 0
                nlen = 1
            end
        end

        sx[i] = nx / nlen
        sy[i] = ny / nlen
        sz[i] = nz / nlen
        ox[i] = ux * offset
        oy[i] = uy * offset
        oz[i] = uz * offset
    end
end

-- Writes the left/right edge of every point for one width. Cheap enough to call once for
-- the core and once per glow layer: no sqrt, no allocation.
local function buildSides(n, halfWidth)
    for i = 1, n do
        local sxi, syi, szi = sx[i], sy[i], sz[i]
        local oxi, oyi, ozi = ox[i], oy[i], oz[i]
        local pxi, pyi, pzi = px[i], py[i], pz[i]

        lx[i] = pxi + sxi * halfWidth + oxi
        ly[i] = pyi + syi * halfWidth + oyi
        lz[i] = pzi + szi * halfWidth + ozi
        rx[i] = pxi - sxi * halfWidth + oxi
        ry[i] = pyi - syi * halfWidth + oyi
        rz[i] = pzi - szi * halfWidth + ozi
    end
end

-- Draws a white bar across the ribbon at every local speed minimum that sits in a corner.
-- The scan is stateless: it looks at the speed window around each point, so a mark appears
-- once the car has moved one window past the apex and disappears with its point.
local function drawApexMarks(n, half, state)
    local window = math.floor((state.trailMarkWindow or 0) + 0.5)
    if window < 1 or n < window * 2 + 3 then
        return
    end

    local drop = state.trailMarkDrop
    local minSpeed = state.trailMarkMinSpeed
    local spacing = state.trailMarkSpacing
    local overhang = state.trailMarkOverhang
    local thickness = state.trailMarkThickness
    local opacity = state.trailMarkOpacity
    local turn = state.trailMarkTurnDeg
    if
        drop == nil
        or minSpeed == nil
        or spacing == nil
        or overhang == nil
        or thickness == nil
        or opacity == nil
        or turn == nil
    then
        return
    end

    local cosTurn = math.cos(math.rad(turn))
    local halfLength = half + overhang
    local halfThick = thickness * 0.5
    local spacingSq = spacing * spacing
    local lastX, lastZ = nil, nil

    -- Apex marks are a reference, not part of the ribbon: trailOpacity must not fade them.
    markColor.mult = opacity

    for i = window + 2, n - window - 1 do
        local s = pspeed[i]
        if s >= minSpeed then
            local isMin = true
            local maxS = s
            for j = i - window, i + window do
                local v = pspeed[j]
                if v < s then
                    isMin = false
                    break
                end
                if v > maxS then
                    maxS = v
                end
            end

            if isMin and maxS - s >= drop then
                -- Heading at the two edges of the window. The difference is the total turn
                -- across the window, so a medium-radius corner still qualifies; comparing the
                -- two halves instead would measure only half of it.
                local ax = px[i - window + 1] - px[i - window - 1]
                local ay = py[i - window + 1] - py[i - window - 1]
                local az = pz[i - window + 1] - pz[i - window - 1]
                local bx = px[i + window + 1] - px[i + window - 1]
                local by = py[i + window + 1] - py[i + window - 1]
                local bz = pz[i + window + 1] - pz[i + window - 1]
                local la = math.sqrt(ax * ax + ay * ay + az * az)
                local lb = math.sqrt(bx * bx + by * by + bz * bz)

                if la > MIN_DIR and lb > MIN_DIR then
                    local cosA = (ax * bx + ay * by + az * bz) / (la * lb)
                    local farEnough = true
                    if lastX ~= nil then
                        local dx = px[i] - lastX
                        local dz = pz[i] - lastZ
                        if dx * dx + dz * dz < spacingSq then
                            farEnough = false
                        end
                    end

                    if cosA < cosTurn and farEnough then
                        -- Tangent = side x up: the bar is perpendicular to the ribbon.
                        local tx = sy[i] * puz[i] - sz[i] * puy[i]
                        local ty = sz[i] * pux[i] - sx[i] * puz[i]
                        local tz = sx[i] * puy[i] - sy[i] * pux[i]
                        local tl = math.sqrt(tx * tx + ty * ty + tz * tz)

                        if tl > MIN_DIR then
                            tx = tx / tl
                            ty = ty / tl
                            tz = tz / tl

                            local cx = px[i] + ox[i] + pux[i] * MARK_LIFT
                            local cy = py[i] + oy[i] + puy[i] * MARK_LIFT
                            local cz = pz[i] + oz[i] + puz[i] * MARK_LIFT
                            local ex = sx[i] * halfLength
                            local ey = sy[i] * halfLength
                            local ez = sz[i] * halfLength
                            local fx = tx * halfThick
                            local fy = ty * halfThick
                            local fz = tz * halfThick

                            qa:set(cx + ex + fx, cy + ey + fy, cz + ez + fz)
                            qb:set(cx - ex + fx, cy - ey + fy, cz - ez + fz)
                            qc:set(cx - ex - fx, cy - ey - fy, cz - ez - fz)
                            qd:set(cx + ex - fx, cy + ey - fy, cz + ez - fz)
                            render.quad(qa, qb, qc, qd, markColor, nil, false)

                            lastX, lastZ = px[i], pz[i]
                        end
                    end
                end
            end
        end
    end
end

local function drawSlot(state, slotIndex, now)
    local slot = trail.slots[slotIndex]
    local color = roster.color(slotIndex)
    local sim = getSim()
    local n = preparePoints(slotIndex, slot, now, sim)

    if n < 2 then
        return
    end

    local width = state.trailWidth
    if width == nil or width <= 0 then
        return
    end

    local opacity = state.trailOpacity
    local height = state.trailHeight
    local stack = state.trailStack
    local curve = state.trailCurve
    local saturation = state.trailSaturation
    local pedalWidth = state.trailPedalWidth
    local showTrails = state.showTrails
    local showPedalLines = state.showPedalLines

    local scale = frameScale(state, sim)

    local cr, cg, cb = prepareColor(color.r, color.g, color.b, saturation, curve, scale)
    local gasR, gasG, gasB = prepareColor(GAS_COLOR.r, GAS_COLOR.g, GAS_COLOR.b, 1, curve, scale)
    local brakeR, brakeG, brakeB = prepareColor(BRAKE_COLOR.r, BRAKE_COLOR.g, BRAKE_COLOR.b, 1, curve, scale)

    gasColor.r, gasColor.g, gasColor.b = gasR, gasG, gasB
    brakeColor.r, brakeColor.g, brakeColor.b = brakeR, brakeG, brakeB

    -- Pedal edges and the additive halo fight for the same few centimetres beside the ribbon,
    -- so the pedal lines win: glow is suppressed while they are visible. The stored value is
    -- kept, so turning the pedal lines off brings the halo straight back.
    local glow = state.trailGlow
    if showPedalLines then
        glow = 0
    end

    buildFrames(n, slotIndex, height, stack)
    updateColors(slotIndex, cr, cg, cb, opacity)

    -- One documented render.quad per segment. This deliberately avoids glBegin/glVertex:
    -- CSP's immediate-mode GLRenderer only holds 36 vertices per batch and dropping vertices
    -- from a long trail produced gaps, shimmering and driver crashes.
    --
    -- useWhiteRefPoint is false because `scale` already multiplies by sim.whiteReferencePoint;
    -- doing both would apply the white point twice.
    local color = colors[slotIndex]

    -- Glow first: additive light around the ribbon, then the core on top. Drawing the halo
    -- under the core keeps the centre from doubling up and leaves a soft edge past the ribbon.
    if showTrails and glow > 0 then
        local half = width * 0.5
        local step = half * GLOW_STEP_RATIO
        if step < GLOW_STEP_MIN then
            step = GLOW_STEP_MIN
        elseif step > GLOW_STEP_MAX then
            step = GLOW_STEP_MAX
        end

        render.setBlendMode(render.BlendMode.BlendAdd)
        for layer = 1, GLOW_LAYERS do
            buildSides(n, half + step * layer)
            haloColor.r = color.r
            haloColor.g = color.g
            haloColor.b = color.b
            haloColor.mult = color.mult * glow * GLOW_ALPHAS[layer]
            for i = 1, n - 1 do
                qa:set(lx[i], ly[i], lz[i])
                qb:set(rx[i], ry[i], rz[i])
                qc:set(rx[i + 1], ry[i + 1], rz[i + 1])
                qd:set(lx[i + 1], ly[i + 1], lz[i + 1])
                render.quad(qa, qb, qc, qd, haloColor, nil, false)
            end
        end
        render.setBlendMode(render.BlendMode.AlphaBlend)
    end

    -- The pedal strips reuse the core edges, so the sides are built even when the core itself
    -- is hidden. The apex marks only need the frames.
    if showTrails or showPedalLines then
        buildSides(n, width * 0.5)
    end

    if showTrails then
        for i = 1, n - 1 do
            qa:set(lx[i], ly[i], lz[i])
            qb:set(rx[i], ry[i], rz[i])
            qc:set(rx[i + 1], ry[i + 1], rz[i + 1])
            qd:set(lx[i + 1], ly[i + 1], lz[i + 1])
            render.quad(qa, qb, qc, qd, color, nil, false)
        end
    end

    -- Pedal edges: thin strips just outside the ribbon. The alpha is the pedal itself, not
    -- trailOpacity: at half throttle the strip is already half transparent, and multiplying
    -- by the ribbon's opacity would dim it twice.
    if showPedalLines and pedalWidth ~= nil and pedalWidth > 0 then
        local strip = pedalWidth
        local maxStrip = width * 0.5
        if strip > maxStrip then
            strip = maxStrip
        end

        for i = 1, n - 1 do
            local brakeAlpha = (pbrake[i] + pbrake[i + 1]) * 0.5
            if brakeAlpha > PEDAL_SKIP_ALPHA then
                brakeColor.mult = brakeAlpha
                qa:set(lx[i], ly[i], lz[i])
                qb:set(lx[i] + sx[i] * strip, ly[i] + sy[i] * strip, lz[i] + sz[i] * strip)
                qc:set(lx[i + 1] + sx[i + 1] * strip, ly[i + 1] + sy[i + 1] * strip, lz[i + 1] + sz[i + 1] * strip)
                qd:set(lx[i + 1], ly[i + 1], lz[i + 1])
                render.quad(qa, qb, qc, qd, brakeColor, nil, false)
            end

            local gasAlpha = (pgas[i] + pgas[i + 1]) * 0.5
            if gasAlpha > PEDAL_SKIP_ALPHA then
                gasColor.mult = gasAlpha
                qa:set(rx[i] - sx[i] * strip, ry[i] - sy[i] * strip, rz[i] - sz[i] * strip)
                qb:set(rx[i], ry[i], rz[i])
                qc:set(rx[i + 1], ry[i + 1], rz[i + 1])
                qd:set(rx[i + 1] - sx[i + 1] * strip, ry[i + 1] - sy[i + 1] * strip, rz[i + 1] - sz[i + 1] * strip)
                render.quad(qa, qb, qc, qd, gasColor, nil, false)
            end
        end
    end
end

-- Apex marks are a second pass, after every slot's ribbon and pedal edges. The trail pass does
-- not write depth, so draw order alone decides which overlay is on top: drawing the marks last
-- keeps one car's bar from being buried by another car's ribbon.
local function drawSlotMarks(state, slotIndex, now)
    local slot = trail.slots[slotIndex]
    local sim = getSim()
    local n = preparePoints(slotIndex, slot, now, sim)

    if n < 2 then
        return
    end

    local width = state.trailWidth
    if width == nil or width <= 0 then
        return
    end

    buildFrames(n, slotIndex, state.trailHeight, state.trailStack)

    local scale = frameScale(state, sim)
    local r, g, b = prepareColor(MARK_COLOR.r, MARK_COLOR.g, MARK_COLOR.b, 1, state.trailCurve, scale)
    markColor.r, markColor.g, markColor.b = r, g, b

    drawApexMarks(n, width * 0.5, state)
end

local function drawAll(state, now)
    if state.showTrails or state.showPedalLines then
        for slotIndex = 1, SLOT_COUNT do
            if roster.enabled(slotIndex) then
                drawSlot(state, slotIndex, now)
            end
        end
    end

    if state.showApexMarks then
        for slotIndex = 1, SLOT_COUNT do
            if roster.enabled(slotIndex) then
                drawSlotMarks(state, slotIndex, now)
            end
        end
    end
end

function renderer.draw(state)
    -- The three overlays are independent: the main ribbon can be hidden while the pedal edges
    -- or the apex marks stay on.
    if not (state.showTrails or state.showPedalLines or state.showApexMarks) then
        return
    end

    if getSim() == nil then
        return
    end

    render.setBlendMode(render.BlendMode.AlphaBlend)
    render.setCullMode(render.CullMode.None)
    render.setDepthMode(render.DepthMode.ReadOnlyLessEqual)

    drawAll(state, trail.clock.now)

    -- Back to the transparent-pass defaults, as BrakingBad does, so the rest of the frame does
    -- not inherit our cull/depth state.
    render.setDepthMode(render.DepthMode.ReadOnly)
    render.setCullMode(render.CullMode.Back)
    render.setBlendMode(render.BlendMode.AlphaBlend)
end

local disposable = render.on('main.track.transparent', function()
    renderer.draw(config.state)
end)

renderer.disposable = disposable

return renderer
