-- tests/unit/test_clear_dead.lua
-- Combat.checkForCombat clears iAmDead once the character is back alive (mac:489).
-- It used to return before that in manual, and never got there with DPS and melee off
-- (skipCombat 1), so those stayed DEAD after a rez until they zoned.
local M = {}

local STUBBED = { 'modules.combat.settings', 'modules.combat.radar', 'modules.combat.targeting', 'modules.combat.fight' }

function M.run(TH, MockMQ)
    TH.setSuite('test_clear_dead')
    local noop = function() end
    for _, m in ipairs(STUBBED) do
        package.loaded[m] = setmetatable({}, { __index = function() return noop end })
    end
    local Combat = require('modules.combat')
    local s      = require('modules.core.state')
    Combat.init(s, { debug = noop }, {}, nil, nil)
    s.combat.mobCount, s.combat.aggroTargetID = 0, ''

    -- Still dead after a pass? o: sick, corpses, hovering
    local function dead(role, skip, o)
        MockMQ.reset()
        MockMQ.set('TLO.Me.Hovering', function() return o.hovering == true end)
        MockMQ.set('TLO.Me.CleanName', function() return 'Me' end)
        MockMQ.set('TLO.Me.Buff', function() return { ID = function() return o.sick and 5 or nil end } end)
        MockMQ.set('TLO.SpawnCount', function() return function() return o.corpses or 0 end end)
        s.session.role, s.session.paused, s.session.iAmDead = role, o.paused == true, true
        Combat.checkForCombat(skip, 'test', 0)
        return s.session.iAmDead
    end

    local rezzed = { sick = true, corpses = 0 }
    TH.assert_false(dead('assist', 0, rezzed), 'assist, rezzed: alive')
    TH.assert_false(dead('manual', 0, rezzed), 'manual, rezzed: alive')
    TH.assert_false(dead('assist', 1, rezzed), 'DPS and melee off, rezzed: alive')
    TH.assert_false(dead('manual', 0, { sick = true, corpses = 1 }), 'rez sickness, another corpse left: alive')
    TH.assert_false(dead('manual', 0, { corpses = 0 }), 'no corpse left: alive')
    TH.assert_true(dead('manual', 0, { corpses = 1 }), 'corpse not rezzed: still dead')
    TH.assert_true(dead('manual', 0, { corpses = 0, hovering = true }), 'hovering: still dead')

    for _, m in ipairs(STUBBED) do package.loaded[m] = nil end
end

return M
