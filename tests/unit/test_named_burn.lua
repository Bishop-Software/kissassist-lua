-- tests/unit/test_named_burn.lua
-- Each named gets its own burn: Combat.combatReset clears the flag namedWatch sets
-- once it has burned on a named (mac:2236). Without that only the first one burned.
local M = {}

local STUBBED = { 'modules.combat.settings', 'modules.combat.radar', 'modules.combat.targeting', 'modules.combat.fight' }

function M.run(TH, MockMQ)
    TH.setSuite('test_named_burn')
    MockMQ.reset()

    -- The real reset and named check; the other combat files stubbed.
    local noop = function() end
    for _, m in ipairs(STUBBED) do
        package.loaded[m] = setmetatable({}, { __index = function() return noop end })
    end
    local Combat    = require('modules.combat')
    local Abilities = require('modules.combat.abilities')
    local s         = require('modules.core.state')

    local burns = 0
    local cast  = { doBurn = function() burns = burns + 1 end }
    Combat.init(s, { debug = noop, petHoldCommand = noop }, cast, {}, {})
    s.session.role, s.session.iAmMA = 'tank', true
    s.combat.burnAllNamed, s.combat.meleeDistance, s.combat.namedCheck = 1, 75, false
    s.combat.xTarAutoSet = false  -- the mock has no Group.Member

    MockMQ.set('TLO.Spawn', function()
        return setmetatable({
            Named = function() return true end, CleanName = function() return 'Big Boss' end,
            Distance = function() return 10 end, ID = function() return 100 end,
        }, { __call = function() return 'Big Boss' end })
    end)
    -- What each fight tick does (fight.lua, NamedWatch)
    local function tick(id)
        s.combat.myTargetID = id
        if not s.combat.namedCheck then Abilities.namedWatch(false) end
    end

    tick(100)
    tick(100)
    TH.assert_eq(burns, 1, 'first named: one burn, not one every tick')
    TH.assert_eq(s.combat.namedID, 100, 'and it knows which named that was')
    Combat.combatReset(0, 'test')
    TH.assert_eq(s.combat.namedCheck, false, 'combat reset: ready for the next named')
    tick(200)
    tick(200)
    TH.assert_eq(burns, 2, 'second named: its own burn')

    -- With DPS and melee off any named on XTarget counts, targeted or not
    MockMQ.set('TLO.SpawnCount', function() return function() return 1 end end)
    s.combat.namedID, s.combat.myTargetID = 0, 0
    Abilities.namedWatch(true)
    TH.assert_eq(burns, 3, 'DPS and melee off: a named on XTarget gets a burn')
    TH.assert_eq(s.combat.namedID .. ' ' .. s.combat.myTargetID, '100 0', 'it knows which one, and leaves no target behind')

    for _, m in ipairs(STUBBED) do package.loaded[m] = nil end
end

return M
