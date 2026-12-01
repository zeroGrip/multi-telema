--[[
    Playback clock (SPEC §5, §9).

    One instance per history: buffer advances only on drawn frames while trail runs on every
    frame, so they cannot share a clock. The module owns the replay state machine — entering
    and leaving replay, seeking back, jumping a frame, pause, playback rate — and the clamped
    step. Everything is allocated at load: step() writes fields on the instance and never
    builds tables.

    The clock takes the sim table as an argument instead of caching ac.getSim(), so the harness
    drives it with a fake session. It knows nothing about histories: reset is an event, and the
    consumer decides whether that means "drop my samples" or "drop my line".
]]

local clock = {}

local Clock = {}
Clock.__index = Clock

-- Wall time beyond this is not trusted (loading hitch, alt-tab): the clock advances by at most
-- this much so a single hitch cannot stretch the x-axis.
clock.MAX_STEP = 0.1
-- A replay frame jump larger than this is a seek, not playback.
clock.REPLAY_JUMP_FRAMES = 30

function clock.new()
    return setmetatable({
        -- Seconds on the history's timeline: replay seconds while replaying, wall seconds live.
        now = 0,
        -- How far step() moved now on this call; 0 while paused or on a reset.
        dt = 0,
        -- True while the session is replaying.
        replay = false,
        -- True when a replay frame advanced: the consumer should take one sample.
        ticked = false,
        -- True when the history must be dropped (enter/exit replay, seek, frame jump).
        reset = false,
        wasReplay = false,
        lastReplayFrame = -1,
    }, Clock)
end

-- Clears the timeline without forgetting the mode. Entering a replay runs this through the
-- consumer's reset, and the machine must still remember that replay is on. The event field is
-- `reset`; the method cannot share the name without shadowing it.
function Clock:clear()
    self.now = 0
end

-- Full reset, including the replay bookkeeping. Used only when a fresh scenario starts.
function Clock:restart()
    self.now = 0
    self.dt = 0
    self.replay = false
    self.ticked = false
    self.reset = false
    self.wasReplay = false
    self.lastReplayFrame = -1
end

function Clock:step(dt, sim)
    self.dt = 0
    self.ticked = false
    self.reset = false

    if sim == nil then
        self.replay = false
        return
    end

    local replay = sim.isReplayActive == true
    self.replay = replay

    if replay ~= self.wasReplay then
        self.wasReplay = replay
        self.lastReplayFrame = sim.replayCurrentFrame or -1
        self.now = 0
        self.reset = true
        return
    end

    local paused = sim.isPaused == true

    if replay then
        local frame = sim.replayCurrentFrame or -1
        local lastFrame = self.lastReplayFrame

        if frame < lastFrame or (frame - lastFrame) > clock.REPLAY_JUMP_FRAMES then
            self.lastReplayFrame = frame
            self.now = 0
            self.reset = true
            return
        end

        local rate = sim.replayPlaybackRate or 0
        self.lastReplayFrame = frame
        if paused or rate == 0 or dt <= 0 then
            return
        end

        self.dt = math.min(dt * math.abs(rate), clock.MAX_STEP)
        self.now = self.now + self.dt
        self.ticked = frame ~= lastFrame
        return
    end

    if paused or dt <= 0 then
        return
    end

    self.dt = math.min(dt, clock.MAX_STEP)
    self.now = self.now + self.dt
end

return clock
