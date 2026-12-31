-- combat/util.lua — small helpers shared by the combat modules. They need mq/State,
-- so they live here rather than in modules/core/helpers.lua (which stays mq-free for unit tests).

local mq      = require('mq')
local Helpers = require('modules.core.helpers')

local Util = {}
local _state

local dist2D = Helpers.dist2D

function Util.init(state)
    _state = state
end

-- True when a spawn object doesn't exist (ID 0) or is a corpse.
local function spawnGone(sp)
    return (sp.ID() or 0) == 0 or (sp.Type() or ''):lower() == 'corpse'
end

-- True when the spawn with this ID is gone or dead.
local function isDeadOrGone(id)
    return spawnGone(mq.TLO.Spawn('id ' .. tostring(id or 0)))
end

-- /squelch /target the spawn and wait (default 1s) until it is the current target.
local function targetAndWait(id, ms)
    mq.cmd('/squelch /target id ' .. id)
    mq.delay(ms or 1000, function() return (mq.TLO.Target.ID() or 0) == id end)
end

-- The forced target (/kactl target, #364) while it's alive. Once it's dead or
-- gone this clears it and returns 0, so normal target picking resumes.
local function forcedTarget()
    local id = _state.combat.forcedTargetID or 0
    if id == 0 then return 0 end
    if isDeadOrGone(id) then
        _state.combat.forcedTargetID = 0
        return 0
    end
    return id
end

-- 2D distance from the camp anchor to (y, x).
local function distFromCamp(y, x)
    local mv = _state.movement
    return dist2D(mv.campY, mv.campX, y, x)
end

-- The main assist's spawn, looked up by exact name.
local function getMASpawn()
    return mq.TLO.Spawn('=' .. (_state.session.mainAssist or ''))
end

-- When the wait after an aggro drop is over, stand up or become visible again
-- (mac Event_Timer, AggroOffTimer).
local function checkAggroOff()
    local expiry = _state.timers.aggroOff or 0
    if expiry == 0 or os.clock() < expiry then return end
    _state.timers.aggroOff = 0
    if mq.TLO.Me.Feigning() then mq.cmd('/stand') end
    if mq.TLO.Me.Invis() then mq.cmd('/makemevisible') end
end

-- Stay feigned or invisible until that wait is over. Ends early on pause or death.
local function waitAggroOff()
    checkAggroOff()
    while (_state.timers.aggroOff or 0) ~= 0 and (mq.TLO.Me.Feigning() or mq.TLO.Me.Invis()) do
        if _state.terminate or _state.session.paused or _state.session.iAmDead then return end
        mq.doevents()
        mq.delay(100)
        checkAggroOff()
    end
end

Util.checkAggroOff = checkAggroOff
Util.waitAggroOff  = waitAggroOff
Util.dist2D        = dist2D
Util.spawnGone     = spawnGone
Util.isDeadOrGone  = isDeadOrGone
Util.targetAndWait = targetAndWait
Util.forcedTarget  = forcedTarget
Util.distFromCamp  = distFromCamp
Util.getMASpawn    = getMASpawn

return Util
