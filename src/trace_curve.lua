--[[
    Monotone cubic polyline for one trace (SPEC §6).

    Fritsch–Carlson tangents keep the curve through every real sample without overshooting a
    pedal stomp, and each segment is flattened adaptively so a straight run stays straight.
    The renderer only copies the result into ui.pathLineTo; this module knows nothing about
    ui, colours or time.

    new(maxSamples) allocates every buffer once. build() writes numbers only and never builds
    a table, so it is safe in the frame (ADR-0001).
]]

local trace_curve = {}

-- A segment contributes at most 5 interior points plus its endpoint, so a polyline built from
-- n samples never exceeds 6*n points. The +2 covers the first point and off-by-one slack.
local POINTS_PER_SEGMENT = 6
-- A segment shorter than this would make the tangent division explode.
local MIN_SEGMENT = 1e-6
-- Target spacing for the adaptive subdivision, in pixels.
local STEP_PIXELS = 8
-- Keep a long segment cheap and a tiny one visibly moving.
local MIN_STEPS = 1
local MAX_STEPS = 6

local Curve = {}
Curve.__index = Curve

function trace_curve.new(maxSamples)
    local ds, ms = {}, {}
    local x, y = {}, {}
    for i = 1, maxSamples do
        ds[i] = 0
        ms[i] = 0
    end
    for i = 1, maxSamples * POINTS_PER_SEGMENT + 2 do
        x[i] = 0
        y[i] = 0
    end

    return setmetatable({
        ds = ds,
        ms = ms,
        x = x,
        y = y,
        count = 0,
    }, Curve)
end

-- Fills the tangent arrays for samples 1..n. Pure numbers; n < 2 leaves them untouched.
local function buildTangents(xs, ys, ds, ms, n)
    for i = 1, n - 1 do
        local h = xs[i + 1] - xs[i]
        if h < MIN_SEGMENT then
            h = MIN_SEGMENT
        end
        ds[i] = (ys[i + 1] - ys[i]) / h
    end

    ms[1] = ds[1]
    ms[n] = ds[n - 1]
    for i = 2, n - 1 do
        local d0, d1 = ds[i - 1], ds[i]
        if d0 * d1 <= 0 then
            ms[i] = 0
        else
            local m = (d0 + d1) * 0.5
            local limit = 3 * math.min(math.abs(d0), math.abs(d1))
            if m > limit then
                m = limit
            elseif m < -limit then
                m = -limit
            end
            ms[i] = m
        end
    end
end

-- Builds the polyline through (xs[i], ys[i]) for i = 1..n. The samples are assumed to be
-- inside [y0, y1] already; only the interpolated interior points are clamped. Writes
-- self.x/self.y and sets self.count; returns the point count. n < 2 produces no points.
function Curve:build(xs, ys, n, y0, y1)
    self.count = 0
    if n == nil or n < 2 then
        return 0
    end

    local ds, ms = self.ds, self.ms
    buildTangents(xs, ys, ds, ms, n)

    local outX, outY = self.x, self.y
    local count = 1
    outX[1] = xs[1]
    outY[1] = ys[1]

    for i = 1, n - 1 do
        local xA, xB = xs[i], xs[i + 1]
        local yA, yB = ys[i], ys[i + 1]
        local h = xB - xA
        local mA, mB = ms[i], ms[i + 1]
        local steps = math.ceil(math.max(math.abs(h), math.abs(yB - yA)) / STEP_PIXELS)
        if steps < MIN_STEPS then
            steps = MIN_STEPS
        elseif steps > MAX_STEPS then
            steps = MAX_STEPS
        end

        for j = 1, steps - 1 do
            local t = j / steps
            local t2 = t * t
            local t3 = t2 * t
            local v = (2 * t3 - 3 * t2 + 1) * yA
                + (t3 - 2 * t2 + t) * h * mA
                + (-2 * t3 + 3 * t2) * yB
                + (t3 - t2) * h * mB
            if v < y0 then
                v = y0
            elseif v > y1 then
                v = y1
            end

            count = count + 1
            outX[count] = xA + t * h
            outY[count] = v
        end

        count = count + 1
        outX[count] = xB
        outY[count] = yB
    end

    self.count = count
    return count
end

return trace_curve
