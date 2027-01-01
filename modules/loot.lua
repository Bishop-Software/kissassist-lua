-- modules/loot.lua — bridge to an external looter (#391).
--
-- The mac's corpse-walking loot (Ninjadvloot.inc) is not ported. With LootOn=1,
-- kissassist starts the looter named by [General] LootWith and lets it loot,
-- fights included; turning LootOn off pauses it. Switching LootWith stops the
-- old looter if kissassist started it (#403). The looter itself is not changed:
-- each one is a provider in modules/loot/ (see luascript.lua for the
-- interface; plugin.lua builds them for MQ plugins), listed in PROVIDERS below.
-- The bridge checks the looter is running before every command, so it is silent
-- when the looter isn't installed, was stopped, or exited at startup.
--
-- Loot.isInstalled and Loot.isRunning are looked up at call time so tests can
-- stub them.
local Loot = {}

-- LootWith value (lower case) -> provider module
local PROVIDERS = {
    lootly         = 'modules.loot.lootly',
    mq2lootmanager = 'modules.loot.mq2lootmanager',
    yalm           = 'modules.loot.yalm',
}

local _state
local _provider    -- the selected provider, nil = none (LootWith unknown)
local _key         -- its LootWith value (lower case), nil = none
local _managed     -- LootOn has been on this session; until then the looter is left alone
local _sent        -- last setting sent ('on'/'off'), nil = unknown
local _wasRunning  -- the looter was running at the last tick
local _startTried  -- start sent, or the looter seen running, since LootOn last turned on
local _lastOn      -- LootOn at the last tick
local _startSent   -- start() sent and the looter not seen running since
local _ours        -- the running looter was started by kissassist, not by hand

local function resetTracking()
    _managed    = false
    _sent       = nil
    _wasRunning = false
    _startTried = false
    _lastOn     = false
    _startSent  = false
    _ours       = false
end

-- providerName: the LootWith setting; defaults to lootly.
function Loot.init(state, providerName)
    _state    = state
    _provider = nil
    _key      = nil
    resetTracking()
    if not Loot.setProvider(providerName or 'lootly') then
        printf('\ar[KissAssist] LootWith=%s is not a known looter; loot is off.\aw Known: %s',
            tostring(providerName), Loot.providerNames())
    end
end

-- LootOn, CorpseRadius and SpamLootInfo from the config into State. config: the Config
-- module (passed in so tests needn't load it). LootWith goes through setProvider.
function Loot.loadSettings(config)
    local l = _state.loot
    l.on       = tonumber(config.get('General', 'LootOn',       '1')) or 1
    l.radius   = tonumber(config.get('General', 'CorpseRadius', '100')) or 100
    l.spamInfo = tonumber(config.get('General', 'SpamLootInfo', '1')) or 1
end

-- Switch looter (LootWith, from the GUI or /kactl set). Returns the key, or nil
-- for an unknown name, which changes nothing. The old looter is stopped if
-- kissassist started it (#403), so two looters don't work the Advanced Loot
-- window at once. One the user started is handed back as at shutdown (resumed
-- if kissassist paused it), left running, and a warning says so. The new one
-- is started on the next tick if LootOn is on.
function Loot.setProvider(name)
    local key = string.lower(tostring(name or ''))
    local path = PROVIDERS[key]
    if not path then return nil end
    if key == _key then return key end
    if _provider then
        if Loot.isRunning() then
            if _ours then
                _provider.stop()
            else
                Loot.shutdown()
                printf('\ay[KissAssist] %s is still running (not started by kissassist).\aw Stop it by hand if %s should loot alone.',
                    _provider.name, require(path).name)
            end
        end
    end
    _provider = require(path)
    _key      = key
    resetTracking()
    return key
end

-- LootWith values, sorted.
function Loot.providerKeys()
    local keys = {}
    for k in pairs(PROVIDERS) do keys[#keys + 1] = k end
    table.sort(keys)
    return keys
end

function Loot.providerNames()
    return table.concat(Loot.providerKeys(), ', ')
end

-- Display name of a LootWith value, or of the selected looter with no argument.
function Loot.providerName(key)
    if key == nil then return _provider and _provider.name or nil end
    local path = PROVIDERS[key]
    return path and require(path).name or nil
end

function Loot.providerKey()
    return _key
end

-- One-line description of a LootWith value, for the GUI.
function Loot.providerDesc(key)
    local path = PROVIDERS[key]
    return path and require(path).desc or ''
end

-- For the GUI: what the bridge knows about the selected looter.
--   installed, running  the provider's checks
--   managed             LootOn has been on this session
--   sent                last setting sent: 'on', 'off' or nil
function Loot.status()
    if not _provider then return nil end
    return {
        installed = Loot.isInstalled(),
        running   = Loot.isRunning(),
        managed   = _managed,
        sent      = _sent,
    }
end

function Loot.isInstalled()
    return _provider ~= nil and _provider.isInstalled()
end

function Loot.isRunning()
    return _provider ~= nil and _provider.isRunning()
end

-- The setting kissassist wants. Fights don't matter: the looters use the Advanced
-- Loot window, so nobody walks to a corpse.
function Loot.wanted()
    return _state.loot.on == 1 and 'on' or 'off'
end

local function send(want)
    _sent = want
    if want == 'on' then _provider.resume() else _provider.pause() end
end

-- Called every main-loop pass, and by Control.set as soon as LootOn changes
-- (a fight blocks the main loop).
function Loot.tick()
    if not _provider then return end
    local on = _state.loot.on == 1
    if on and not _lastOn then _startTried = false end  -- LootOn turned on: may start again
    _lastOn = on
    if on then _managed = true end
    -- LootOn has been off all session: a looter the user runs by hand is theirs.
    if not _managed then return end

    if not Loot.isRunning() then
        _wasRunning = false
        if on and not _startTried and Loot.isInstalled() then
            _startTried = true
            _startSent  = true
            _provider.start()
        end
        return
    end

    -- The looter (re)started: what was sent before is out of date, so send
    -- the current setting again. It is ours if our start() brought it up;
    -- one that came up without it was started by hand.
    if not _wasRunning then
        _wasRunning = true
        _sent = nil
        _ours = _startSent
        _startSent = false
    end
    -- Seen running: if it stops later (stopped by hand, a crash) it isn't
    -- started again until LootOn is turned off and on.
    _startTried = true

    local want = Loot.wanted()
    if want ~= _sent then send(want) end
end

-- kissassist is stopping: don't leave the looter paused.
function Loot.shutdown()
    if _provider and _managed and _sent == 'off' and Loot.isRunning() then
        _provider.resume()
    end
    _sent = nil
end

return Loot
