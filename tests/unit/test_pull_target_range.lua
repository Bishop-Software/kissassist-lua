-- tests/unit/test_pull_target_range.lua
-- #457: pullCheck targets the mob before moving only when it is within 360.
-- The mac also does it for a farther mob in line of sight; the port doesn't.
local M = {}

local MOB = 55

function M.run(TH, MockMQ)
    TH.setSuite('test_pull_target_range')
    MockMQ.reset()
    local Pull = require('modules.pull')

    local state = {
        session  = { role = 'puller', infoFileName = '', zoneName = '' },
        pull     = { mob = MOB },
        timers   = {},
        dps      = { paused = false },
        heal     = { medOn = false },
        combat   = { aggroTargetID = '' },
        cast     = { failCounter = 0, failMax = 5 },
        pet      = { attackRange = 100 },
        movement = { campX = 1, campY = 1, campZone = 9, campRadius = 30, checkOnReturn = false },
    }
    -- Refuses every mob, so pullCheck stops right after the part under test.
    local validated
    local combat = { validateTarget = function(id) validated = id; return false end }
    Pull.init(state, { debug = function() end, zoneIniGet = function() return nil end }, nil, nil, combat)

    local function check(moveUse, dist, los)
        MockMQ.reset()
        MockMQ.set('TLO.Zone.ID', 9)
        MockMQ.set('TLO.Me.Buff', function() return { ID = function() return 0 end } end)
        MockMQ.set('TLO.Spawn', function()
            return setmetatable({
                Distance3D  = function() return dist end,
                LineOfSight = function() return los end,
            }, { __call = function() return 'mob' end })
        end)
        state.pull.mob, state.pull.moveUse, validated = MOB, moveUse, nil
        Pull.pullCheck()
        return MockMQ.cmdCalled('/target id ' .. MOB)
    end

    for _, moveUse in ipairs({ 'nav', 'los' }) do
        TH.assert_true(check(moveUse, 200, false), moveUse .. ': 200 away, targeted')
        TH.assert_true(check(moveUse, 360, true), moveUse .. ': 360 away, targeted')
        TH.assert_false(check(moveUse, 361, true), moveUse .. ': 361 away in line of sight, not targeted')
        TH.assert_eq(validated, MOB, moveUse .. ': the far mob is still validated')
        TH.assert_false(check(moveUse, 900, false), moveUse .. ': 900 away out of sight, not targeted')
    end
end

return M
