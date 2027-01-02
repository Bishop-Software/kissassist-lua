-- tests/unit/test_load_settings.lua
-- Every module's loadSettings() (#470): run again with another config, it puts the new
-- settings into State and leaves alone what init() sets once (snapshots, counters,
-- one-time commands), so a config import won't need a restart.
---@diagnostic disable: duplicate-set-field
local M = {}

local INIT_ONLY = {  -- { module, State sub-table, field }
    { 'modules.movement', 'movement', 'lookForward' }, { 'modules.healing', 'heal', 'medStat' },
    { 'modules.pull', 'misc', 'origRanged' },          { 'modules.pull', 'misc', 'tempAmmo' },
    { 'modules.cast', 'cast', 'reMemMiscSpell' },      { 'modules.cast', 'cast', 'reMemMiscSpellLW' },
    { 'modules.cc.mez', 'mez', 'mezCount' },           { 'modules.cc.charm', 'charm', 'slotTimers' },
    { 'modules.combat', 'combat', 'xTSlot' },          { 'modules.pet', 'pet', 'toysGave' },
    { 'modules.bard', 'bard', 'medleyQuiet' },         { 'modules.merc', 'merc', 'inGroup' },
    { 'modules.pull.groupwatch', 'heal', 'gwWatchName' },
}

-- { module, section, key, value, State sub-table, field, expected }
local SETTINGS = {
    { 'modules.movement', 'General', 'CampRadius', '45', 'movement', 'campRadius', 45 },
    { 'modules.movement', 'General', 'ReturnToCamp', '1', 'movement', 'returnToCamp', true },
    { 'modules.movement', 'Melee', 'StickHow', 'behind', 'movement', 'dStickHow', 'behind' },
    { 'modules.healing', 'Heals', 'HealsOn', '2', 'heal', 'healsOn', 2 },
    { 'modules.healing', 'Cures', 'CuresOn', '1', 'heal', 'curesOn', 1 },
    { 'modules.healing', 'General', 'MedStart', '33', 'heal', 'medStart', 33 },
    { 'modules.buffs', 'Buffs', 'BuffsOn', '2', 'buffs', 'buffGroupPets', true },
    { 'modules.buffs', 'Buffs', 'RebuffOn', '0', 'buffs', 'rebuffOn', false },
    { 'modules.buffs', 'Buffs', 'CheckBuffsTimer', '25', 'buffs', 'checkBuffsTimer', 25 },
    { 'modules.buffs', 'Buffs', 'PowerSource', 'Core', 'buffs', 'powerSource', 'Core' },
    { 'modules.buffs', 'General', 'MountOn', '0', 'misc', 'mountOn', false },
    { 'modules.buffs', 'Pet', 'PetBuffsOn', '1', 'buffs', 'petBuffsOn', true },
    { 'modules.buffs', 'Pet', 'PetOn', '1', 'pet', 'on', true },
    { 'modules.buffs', 'Pet', 'PetShrinkOn', '1', 'pet', 'shrinkOn', true },
    { 'modules.buffs', 'Pet', 'PetShrinkSpell', 'Tiny', 'pet', 'shrinkSpell', 'Tiny' },
    { 'modules.buffs', 'Pet', 'PetToysOn', '1', 'pet', 'toysOn', true },
    { 'modules.pet', 'Pet', 'PetSpell', 'Warder', 'pet', 'spell', 'Warder' },
    { 'modules.pet', 'Pet', 'PetFocus', 'Ring', 'pet', 'focus', 'Ring' },
    { 'modules.pet', 'Pet', 'PetHoldOn', '0', 'pet', 'holdOn', 0 },
    { 'modules.pet', 'Pet', 'PetSuspend', '1', 'pet', 'suspend', true },
    { 'modules.pet', 'Pet', 'PetTauntOverride', '1', 'pet', 'tauntOverride', true },
    { 'modules.pet', 'Pet', 'PetRampPullWait', '1', 'pet', 'petRampageOn', true },
    { 'modules.pet', 'Pet', 'PetForceHealOnMed', '1', 'pet', 'forceHealOnMed', true },
    { 'modules.pet', 'Pet', 'MoveWhenHit', '1', 'pet', 'moveWhenHit', true },
    { 'modules.cast', 'Spells', 'MiscGem', '5', 'cast', 'miscGem', 5 },
    { 'modules.cast', 'Spells', 'CheckStuckGem', '0', 'cast', 'checkStuckGem', false },
    { 'modules.cc.mez', 'Mez', 'MezSpell', 'Bliss|4', 'mez', 'singleCount', 4 },
    { 'modules.cc.mez', 'Mez', 'MezAESpell', 'Wave|3', 'mez', 'aeSpell', 'Wave' },
    { 'modules.cc.charm', 'Charm', 'CharmSpell', 'Beguile', 'charm', 'spell', 'Beguile' },
    { 'modules.cc.debuff', 'Debuff', 'DebuffOn', '1', 'debuff', 'on', 1 },
    { 'modules.bard', 'General', 'MeleeMedley', 'fight', 'bard', 'meleeMedley', 'fight' },
    { 'modules.pull', 'Pull', 'MaxRadius', '500', 'pull', 'maxRadius', 500 },
    { 'modules.pull', 'PullAdvanced', 'PullLocsOn', '1', 'pull', 'pullLocsOn', true },
    { 'modules.combat', 'Melee', 'AssistAt', '88', 'combat', 'assistAt', 88 },
    { 'modules.combat', 'DPS', 'DPSOn', '2', 'combat', 'dpsOnOoc', true },
    { 'modules.merc', 'Merc', 'MercAssistAt', '70', 'merc', 'assistAt', 70 },
    { 'modules.misc', 'General', 'RezAcceptOn', '0|50', 'misc', 'rezAcceptOn', '0|50' },
    { 'modules.afk', 'AFKTools', 'AFKPCRadius', '250', 'afk', 'pcRadius', 250 },
    { 'modules.movement.avoid', 'General', 'AvoidDistance', '60', 'avoid', 'distance', 60 },
    { 'modules.movement.campfire', 'AFKTools', 'ClickBacktoCamp', '1', 'afk', 'clickBacktoCamp', 1 },
    { 'modules.pull.groupwatch', 'General', 'GroupWatchOn', '2|35', 'heal', 'groupWatchPct', 35 },
    { 'modules.control.comms', 'General', 'ChatRelay', '1', 'session', 'chatRelay', 1 },
    { 'modules.loot', 'General', 'CorpseRadius', '60', 'loot', 'radius', 60 },
}

function M.run(TH, MockMQ)
    TH.setSuite('test_load_settings')
    MockMQ.reset()
    local saved = {}
    for name, mod in pairs(package.loaded) do
        if name:find('^modules%.') then saved[name] = mod end
    end
    for name in pairs(saved) do package.loaded[name] = nil end
    local savedActors = package.loaded['actors']
    package.loaded['actors'] = { register = function() return { send = function() end } end, send = function() end }

    -- A bard: it also mezzes and charms. Things on the character are named after `now`,
    -- so a snapshot taken a second time shows.
    local now = 'start'
    local function named() return { Name = function() return now end } end
    MockMQ.set('TLO.Me.Class.ShortName', 'BRD')
    MockMQ.set('TLO.Me.Heading.DegreesCCW', function() return now == 'start' and 90 or 180 end)
    MockMQ.set('TLO.Me.Gem', function() return { Name = function() return now end } end)
    MockMQ.set('TLO.Me.Inventory', named)
    MockMQ.set('TLO.Me.XTarget', function() return { TargetType = function() return 'Auto Hater' end } end)
    MockMQ.set('TLO.Plugin', function() return setmetatable({ IsLoaded = function() return false end },
        { __call = function() return true end }) end)
    MockMQ.set('TLO.Ini', function() return function() return nil end end)
    MockMQ.set('TLO.Spell', function() return { Range = function() return 0 end, TargetType = function() return '' end } end)
    MockMQ.set('TLO.Group.Member', function() return function() return nil end end)

    local cfg = {}
    local Config = require('modules.core.config')
    Config.get = function(section, key, default)
        local v = cfg[section] and cfg[section][key]
        if v == nil then return default end
        return v
    end
    Config.findMQCharIni = function() return 'folder', 'char.ini' end

    local state = require('modules.core.state')
    state.session.iAmABard = true
    local utils = require('modules.core.utils')
    utils.init(state)
    require('modules.core.cond').init(state, utils)
    local mods = {}
    for _, s in ipairs(SETTINGS) do mods[s[1]] = mods[s[1]] or require(s[1]) end
    local none = {}
    local Cast, Movement = mods['modules.cast'], mods['modules.movement']
    Cast.init(state, utils)
    Cast.rememberMiscGems()
    mods['modules.healing'].init(state, utils, Cast, none, Movement, none)
    Movement.init(state, utils)
    mods['modules.movement.avoid'].init(state)
    mods['modules.movement.campfire'].init(state, Movement)
    mods['modules.control.comms'].init(state, utils)
    mods['modules.buffs'].init(state, utils, Cast, none, none, none)
    mods['modules.pet'].init(state, utils, Cast, none, Movement)
    mods['modules.bard'].init(state, utils, Cast)
    mods['modules.pull'].init(state, utils, Cast, Movement, none, none, none, none, none)
    mods['modules.loot'].init(state, 'lootly')
    mods['modules.loot'].loadSettings(Config)
    mods['modules.cc.mez'].init(state, utils, Cast, none, none)
    mods['modules.cc.debuff'].init(state, utils, Cast, none, none, none)
    mods['modules.cc.charm'].init(state, utils, Cast, none, none, none)
    mods['modules.merc'].init(state, utils)
    mods['modules.misc'].init(state)
    mods['modules.combat'].init(state, utils, Cast, none, Movement, none, none, none, none, none, none, none, none)
    mods['modules.afk'].init(state, utils, none, none, Config)
    mods['modules.pull.groupwatch'].init(state, utils, none, none, none)

    local before = {}
    for i, f in ipairs(INIT_ONLY) do before[i] = state[f[2]][f[3]] end
    for _, s in ipairs(SETTINGS) do
        TH.assert_true(state[s[5]][s[6]] ~= s[7], s[3] .. ': starts with another value')
        cfg[s[2]] = cfg[s[2]] or {}
        cfg[s[2]][s[3]] = s[4]
    end

    -- ── a second load, with the new config and the character changed ─────────
    now = 'later'
    local sentBefore = #MockMQ.calls()
    for _, mod in pairs(mods) do mod.loadSettings(Config) end
    for _, s in ipairs(SETTINGS) do
        TH.assert_eq(state[s[5]][s[6]], s[7], s[1]:match('[^.]+$') .. '.loadSettings: ' .. s[3])
    end
    for i, f in ipairs(INIT_ONLY) do
        TH.assert_true(before[i] ~= nil and state[f[2]][f[3]] == before[i],
            f[1]:match('[^.]+$') .. '.loadSettings leaves ' .. f[2] .. '.' .. f[3] .. ' alone')
    end
    TH.assert_eq(state.misc.origRanged, 'start', 'the ranged item is the one from startup')
    TH.assert_eq(state.cast.reMemMiscSpell, 'start', 'the misc gem spell is the one from startup')
    local oneTime, breakdist = 0, 0
    for i = sentBefore + 1, #MockMQ.calls() do
        local c = MockMQ.calls()[i]
        if c:find('^/stick set breakdist') then breakdist = breakdist + 1
        elseif c:find('^/stick set') or c:find('^/plugin') then oneTime = oneTime + 1 end
    end
    TH.assert_eq(oneTime, 0, 'one-time commands are not sent again')
    TH.assert_eq(breakdist, 1, 'stick breakdist follows CampRadiusExceed')

    -- ── misc gem: remembered with the default gem too (init.lua used 0) ──────
    cfg.Spells = {}
    Cast.loadSettings()
    Cast.rememberMiscGems()
    TH.assert_eq(state.cast.miscGem, 8, 'no MiscGem in the config: gem 8')
    TH.assert_eq(state.cast.reMemMiscSpell, 'later', 'no MiscGem in the config: its spell is remembered')

    for name in pairs(package.loaded) do
        if name:find('^modules%.') then package.loaded[name] = nil end
    end
    for name, mod in pairs(saved) do package.loaded[name] = mod end
    package.loaded['actors'] = savedActors
    MockMQ.reset()
end

return M
