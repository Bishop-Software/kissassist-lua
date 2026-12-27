-- tests/unit/test_avoid.lua
-- Avoid list and /kactl evade (#420): when running starts and stops, where it runs to,
-- and what it holds back.
local T = {}

function T.run(TH, MockMQ)
    local Avoid = require('modules.avoid')
    local state, mobs, me
    local now = 100

    local function mobTLO(m)
        local function f(field) return function() return m and m[field] end end
        return { ID = f('id'), CleanName = f('name'), Type = f('type'), X = f('x'), Y = f('y'),
                 Distance = f('dist'), Distance3D = f('dist') }
    end
    local function dist(m) return math.sqrt((m.x - me.x)^2 + (m.y - me.y)^2) end
    local function place()
        for _, m in ipairs(mobs) do m.dist = dist(m) end
        table.sort(mobs, function(a, b) return a.dist < b.dist end)
    end
    local function setup(list)
        MockMQ.reset()
        now = 100
        me = { x = 0, y = 0 }
        mobs = {}
        state = {
            session = { paused = false, hold = false, iAmDead = false, iAmABard = false },
            combat  = { attacking = true, useMQ2Melee = false },
            dps     = { paused = false },
            avoid   = { on = false, distance = 40, listRaw = 'null', names = {}, running = false,
                        evadeID = 0, evadeDist = 0 },
        }
        Avoid.init(state)
        state.avoid.on = true
        Avoid.setList(list or 'Lucksworn Doubt')
        MockMQ.set('TLO.Me.X', function() return me.x end)
        MockMQ.set('TLO.Me.Y', function() return me.y end)
        MockMQ.set('TLO.Me.Z', 5)
        MockMQ.set('TLO.Navigation.MeshLoaded', true)
        MockMQ.set('TLO.Navigation.PathLength', function() return function() return 50 end end)
        MockMQ.set('TLO.NearestSpawn', function(i) place(); return mobTLO(mobs[i]) end)
        MockMQ.set('TLO.Spawn', function(s)
            place()
            for _, m in ipairs(mobs) do if s == 'id ' .. m.id then return mobTLO(m) end end
            return mobTLO(nil)
        end)
    end
    local function add(id, name, x) mobs[#mobs + 1] = { id = id, name = name, type = 'NPC', x = x, y = 0 } end

    Avoid.clock = function() return now end
    local ok, err = pcall(function()
        -- Spots: straight away first
        local s = Avoid.spots(0, 0, { { x = 10, y = 0 } }, 40)
        TH.assert_near(s[1].x, -40, 0.1, 'first spot is straight away (x)')
        TH.assert_near(s[1].y, 0, 0.1, 'first spot is straight away (y)')
        s = Avoid.spots(0, 0, { { x = 0, y = 0 } }, 40)
        TH.assert_near(math.sqrt(s[1].x^2 + s[1].y^2), 40, 0.1, 'mob on top of us: still a full step away')
        s = Avoid.spots(0, 0, { { x = 10, y = 0 }, { x = 0, y = 10 } }, 40)
        TH.assert_true(s[1].x < -20 and s[1].y < -20, 'two mobs: away from both')

        TH.assert_eq(Avoid.pick({ 1, 2, 3 }, function(v) return v > 1 end, 0), 2, 'pick: first reachable')
        TH.assert_eq(Avoid.pick({ 1, 2, 3 }, function(v) return v < 3 end, 2), 1, 'pick: shift wraps around')
        TH.assert_nil(Avoid.pick({ 1, 2 }, function() return false end, 0), 'pick: nothing reachable')

        -- Trigger
        setup(); add(7, 'Lucksworn Doubt', 60)
        TH.assert_false(Avoid.tick(), 'listed mob outside the distance: no run')
        mobs[1].x = 35
        TH.assert_true(Avoid.tick(), 'listed mob inside the distance: runs')
        TH.assert_true(MockMQ.cmdCalled('/squelch /attack off'), 'attack off')
        TH.assert_true(MockMQ.cmdMatched('^/squelch /nav locxyz %-%d'), 'nav away from the mob')
        TH.assert_false(state.combat.attacking, 'fight will engage again')

        -- Keeps running past the trigger distance, stops past the release distance
        me.x = -10; now = 101.5
        TH.assert_true(Avoid.tick(), 'between trigger and release: still running')
        me.x = -40; now = 103
        TH.assert_false(Avoid.tick(), 'past the release distance: done')

        setup(); add(7, 'Lucksworn Doubt', 0)
        TH.assert_true(Avoid.tick(), 'mob standing on us: runs')
        mobs = {}
        TH.assert_false(Avoid.tick(), 'mob gone: done')

        setup(); add(7, 'a wagerling', 5)
        TH.assert_false(Avoid.tick(), 'unlisted mob: no run')
        setup('lucksworn doubt'); add(7, '#Lucksworn Doubt', 5)
        TH.assert_true(Avoid.tick(), 'name match ignores case and #')
        setup(); add(7, 'Lucksworn Doubt', 5); mobs[1].type = 'Corpse'
        TH.assert_false(Avoid.tick(), 'corpse: no run')
        setup(); state.avoid.on = false; add(7, 'Lucksworn Doubt', 5)
        TH.assert_false(Avoid.tick(), 'AvoidOn off: no run')

        -- Pause, hold, death
        for _, k in ipairs({ 'paused', 'hold', 'iAmDead' }) do
            setup(); add(7, 'Lucksworn Doubt', 5)
            Avoid.tick()
            state.session[k] = true
            TH.assert_false(Avoid.tick(), k .. ': stops running')
            TH.assert_false(state.avoid.running, k .. ': running cleared')
        end

        -- Casting
        setup(); add(7, 'Lucksworn Doubt', 5); MockMQ.set('TLO.Me.Casting.ID', 99)
        Avoid.tick()
        TH.assert_true(MockMQ.cmdCalled('/stopcast'), 'drops the cast')
        setup(); add(7, 'Lucksworn Doubt', 5); MockMQ.set('TLO.Me.Casting.ID', 99); state.session.iAmABard = true
        Avoid.tick()
        TH.assert_false(MockMQ.cmdCalled('/stopcast'), 'a bard keeps singing')

        -- Stuck: the next re-plan tries another direction
        setup(); add(7, 'Lucksworn Doubt', 5)
        Avoid.tick()
        now = 102
        Avoid.tick()
        local navs = {}
        for _, c in ipairs(MockMQ.calls()) do if c:find('/nav locxyz', 1, true) then navs[#navs + 1] = c end end
        TH.assert_eq(#navs, 2, 'stuck: a second move is sent')
        TH.assert_ne(navs[2], navs[1], 'stuck: in another direction')

        -- MQ2Melee off for the run and back on after
        setup(); state.combat.useMQ2Melee = true; add(7, 'Lucksworn Doubt', 5)
        Avoid.tick()
        TH.assert_true(MockMQ.cmdCalled('/squelch /melee off'), 'MQ2Melee off while running')
        mobs = {}
        Avoid.tick()
        TH.assert_true(MockMQ.cmdCalled('/squelch /melee on'), 'MQ2Melee back on')

        -- Melee
        setup(); add(7, 'Lucksworn Doubt', 200); add(8, 'Xev Bristlebane', 10)
        TH.assert_true(Avoid.noMelee(7), 'no melee on a listed mob, however far')
        TH.assert_false(Avoid.noMelee(8), 'melee on others as usual')
        MockMQ.set('TLO.Target.ID', 7); MockMQ.set('TLO.Me.Combat', true)
        Avoid.tick()
        TH.assert_true(MockMQ.cmdCalled('/squelch /attack off'), 'attack turned off on a listed mob')

        -- Evade by hand
        setup(); state.avoid.on = false; add(8, 'Xev Bristlebane', 20)
        Avoid.evade(8, 50)
        TH.assert_true(Avoid.tick(), 'evade: runs with AvoidOn off')
        me.x = -100; now = 105
        TH.assert_false(Avoid.tick(), 'evade: stops at a distance')
        TH.assert_true(Avoid.noMove() and Avoid.noMelee(8), 'evade: still no camp return or melee')
        Avoid.evadeOff()
        TH.assert_false(Avoid.noMove(), 'evade off: free to move')
        TH.assert_true(Avoid.takeRestart(), 'evade off: fight starts over')
        TH.assert_false(Avoid.takeRestart(), 'only once')
        Avoid.evade(8, 50); mobs = {}
        Avoid.tick()
        TH.assert_eq(state.avoid.evadeID, 0, 'evade ends when the mob is gone')
    end)
    package.loaded['modules.avoid'] = nil  -- later suites get one that isn't wired
    if not ok then error(err) end
end

return T
