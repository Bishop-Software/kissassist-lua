-- modules/loot.lua — bridge to Lootly (lua/lootly), an Advanced Loot script (#391).
--
-- The mac's corpse-walking loot (Ninjadvloot.inc) is not ported. With LootOn=1,
-- kissassist starts Lootly, pauses it while fighting and turns it back on after.
-- Lootly itself is not changed: the bridge only uses its existing interface
-- (/lua run lootly, /lootly on|off) and checks the script is running before
-- every command, so it is silent when Lootly isn't installed, was stopped, or
-- exited at startup because MQ2DanNet isn't loaded.
--
-- Loot.isInstalled and Loot.isRunning are looked up at call time so tests can
-- stub them.
local mq = require('mq')

local Loot = {}

local SCRIPT = 'lootly'

local _state
local _managed     -- LootOn has been on this session; until then Lootly is left alone
local _sent        -- last /lootly command sent ('on'/'off'), nil = unknown
local _wasRunning  -- Lootly was running at the last tick
local _startTried  -- /lua run lootly sent, or Lootly seen running, since LootOn last turned on
local _lastOn      -- LootOn at the last tick

function Loot.init(state)
    _state      = state
    _managed    = false
    _sent       = nil
    _wasRunning = false
    _startTried = false
    _lastOn     = false
end

function Loot.isInstalled()
    local dir = mq.luaDir
    if not dir then return false end
    local f = io.open(dir .. '/' .. SCRIPT .. '/init.lua', 'r')
    if not f then return false end
    f:close()
    return true
end

function Loot.isRunning()
    local s = mq.TLO.Lua.Script(SCRIPT)
    return s ~= nil and s.Status() == 'RUNNING'
end

-- The /lootly setting kissassist wants: on with LootOn and no fight, else off.
function Loot.wanted()
    if _state.loot.on == 1 and not _state.combat.combatStart then return 'on' end
    return 'off'
end

-- Called every main-loop pass, and by fight() as soon as combat starts.
function Loot.tick()
    local on = _state.loot.on == 1
    if on and not _lastOn then _startTried = false end  -- LootOn turned on: may start again
    _lastOn = on
    if on then _managed = true end
    -- LootOn has been off all session: a Lootly the user runs by hand is theirs.
    if not _managed then return end

    if not Loot.isRunning() then
        _wasRunning = false
        if on and not _startTried and Loot.isInstalled() then
            _startTried = true
            mq.cmd('/lua run ' .. SCRIPT)
        end
        return
    end

    -- Lootly (re)started: it always starts switched on, so what was sent
    -- before is out of date. Send the current setting again.
    if not _wasRunning then
        _wasRunning = true
        _sent = nil
    end
    -- Seen running: if it stops later (/lua stop lootly, a crash) it isn't
    -- started again until LootOn is turned off and on.
    _startTried = true

    local want = Loot.wanted()
    if want ~= _sent then
        _sent = want
        mq.cmd('/squelch /lootly ' .. want)
    end
end

-- kissassist is stopping: don't leave Lootly paused.
function Loot.shutdown()
    if _managed and _sent == 'off' and Loot.isRunning() then
        mq.cmd('/squelch /lootly on')
    end
    _sent = nil
end

return Loot
