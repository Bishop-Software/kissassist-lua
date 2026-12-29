-- tests/unit/test_walk_to_gone_mob.lua
-- Movement.checkStick walks to the mob with /nav and waits until it's in range, up to
-- 30 seconds. A mob that died or vanished on the way never gets in range, so the
-- character stood there re-sending /nav for the whole time.
local M = {}

function M.run(TH, MockMQ)
    TH.setSuite('test_walk_to_gone_mob')
    package.loaded['modules.core.config'] = { get = function(_, _, d) return d end }
    local Movement = require('modules.movement')
    local realDelay = MockMQ.delay

    -- Walks to a mob 100 away; onStep(step, mob, state) changes things on the way.
    -- Returns the number of steps; step 20 ends the walk by pausing.
    local function walk(onStep)
        MockMQ.reset()
        local mob   = { id = 42, type = 'NPC', dist = 100 }
        local steps = 0
        local state = {
            session  = { role = 'assist', paused = false, hold = false, mainAssist = 'MA', chaseAssist = false },
            combat   = { forcedTargetID = 0, myTargetID = 42, meleeDistance = 75, useMQ2Melee = false },
            movement = { returnToCamp = false, campX = 0, campY = 0, campRadius = 30, stickHow = 'snaproll' },
            pull     = { moveUse = 'nav' },
        }
        Movement.init(state)
        local function alive(v) return function() return mob.id and v() or nil end end
        MockMQ.set('TLO.Spawn', function()
            return {
                ID = function() return mob.id end, Type = alive(function() return mob.type end),
                X = alive(function() return 0 end), Y = alive(function() return 0 end),
                MaxRangeTo = alive(function() return 14 end), Distance = alive(function() return mob.dist end),
                LineOfSight = function() return false end,
            }
        end)
        MockMQ.set('TLO.Navigation.Active', function() return true end)
        MockMQ.set('TLO.Me.Combat', function() return false end)
        MockMQ.set('TLO.Me.State', function() return 'STAND' end)
        MockMQ.set('TLO.Target.ID', function() return 99 end)  -- something else is targeted by now
        MockMQ.delay = function()
            steps = steps + 1
            if steps >= 20 then state.session.paused = true end
            onStep(steps, mob)
        end
        local ok, err = pcall(Movement.checkStick, 1, 1)
        MockMQ.delay = realDelay
        if not ok then error(err, 0) end
        return steps
    end

    local function gone(what, onStep)
        TH.assert_eq(walk(onStep), 3, what .. ': the walk ends')
        TH.assert_true(MockMQ.cmdMatched('/nav stop'), what .. ': stops moving')
        TH.assert_false(MockMQ.cmdCalled('/squelch /attack on'), what .. ': does not attack another target')
    end
    gone('mob vanished', function(n, mob) if n == 3 then mob.id = nil end end)
    gone('mob died', function(n, mob) if n == 3 then mob.type = 'Corpse' end end)

    TH.assert_eq(walk(function(n, mob) if n == 6 then mob.dist = 10 end end), 6, 'mob alive: walks until in range')
    TH.assert_true(MockMQ.cmdCalled('/squelch /attack on'), 'mob alive: attacks on arrival')

    package.loaded['modules.core.config'] = nil
    package.loaded['modules.movement'] = nil
end

return M
