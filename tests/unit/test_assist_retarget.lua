-- tests/unit/test_assist_retarget.lua
-- assist() with the group's main assist: /target goes out only when the group
-- assist target isn't already our target, so waiting to engage doesn't repeat it.
local M = {}

local SUBMODULES = { 'modules.combat.util', 'modules.combat.radar', 'modules.combat.targeting' }

function M.run(TH, MockMQ)
    TH.setSuite('test_assist_retarget')
    MockMQ.reset()
    for _, m in ipairs(SUBMODULES) do package.loaded[m] = nil end
    package.loaded['modules.combat.radar'] = {
        validateTarget = function() return true end,
        campNpcCount   = function() return 0 end,
    }
    local Util      = require('modules.combat.util')
    local Targeting = require('modules.combat.targeting')

    local state = {
        misc     = { dmz = false },
        combat   = { meleeOn = true, dpsOn = true, myTargetID = 0, myTargetName = '', lastTargetID = 0,
                     mobCount = 1, aggroTargetID = '7', forcedTargetID = 0, manualTargetMode = false,
                     xTSlot = 0, xTarAutoSet = false, meleeDistance = 75 },
        mez      = { on = 0 },
        dps      = { paused = false },
        pull     = { pulled = false },
        session  = { role = 'assist', mainAssist = 'Tank', iAmMA = false },
        movement = { campX = 0, campY = 0 },
    }
    Util.init(state)
    Targeting.init(state, { debug = function() end }, { mobRadar = function() end })

    local currentTarget, assistTarget, sent = 0, 7, 0
    MockMQ.set('TLO.Spawn', function()
        return {
            ID       = function() return 5 end,
            Type     = function() return 'PC' end,
            Distance = function() return 10 end,
        }
    end)
    MockMQ.set('TLO.Group.MainAssist.ID', function() return 5 end)
    MockMQ.set('TLO.Me.GroupAssistTarget.ID', function() return assistTarget end)
    MockMQ.set('TLO.Target.ID', function() return currentTarget end)
    MockMQ.set('TLO.Target.CleanName', function() return 'a camp mob' end)
    local savedCmd = MockMQ.cmd
    MockMQ.cmd = function(c)
        savedCmd(c)
        local id = tonumber(c:match('/target id (%d+)'))
        if id then currentTarget, sent = id, sent + 1 end
        if c:find('/target clear', 1, true) then currentTarget = 0 end
    end

    Targeting.assist('test')
    TH.assert_eq(sent, 1, 'no target yet: targets the group assist target')
    TH.assert_eq(state.combat.myTargetID, 7, 'no target yet: myTargetID set')

    state.combat.myTargetID = 0
    Targeting.assist('test')
    Targeting.assist('test')
    TH.assert_eq(sent, 1, 'already on it: no further /target')
    TH.assert_eq(state.combat.myTargetID, 7, 'already on it: myTargetID still set')

    assistTarget = 8
    Targeting.assist('test')
    TH.assert_eq(sent, 2, 'main assist switched: targets the new mob')
    TH.assert_eq(state.combat.myTargetID, 8, 'main assist switched: myTargetID follows')

    assistTarget = 0
    Targeting.assist('test')
    TH.assert_eq(currentTarget, 0, 'main assist has no target: ours is cleared')
    TH.assert_eq(state.combat.myTargetID, 0, 'main assist has no target: myTargetID cleared')

    MockMQ.cmd = savedCmd
    for _, m in ipairs(SUBMODULES) do package.loaded[m] = nil end
end

return M
