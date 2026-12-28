-- tests/unit/test_avoid.lua
-- Avoid list and /kactl evade (#420): when running starts and stops, where it runs to,
-- and what it holds back.
local T = {}

function T.run(TH, MockMQ)
    local Avoid = require('modules.movement.avoid')
    local state, mobs, me
    local now = 100

    local function mobTLO(m)
        local function f(field) return function() return m and m[field] end end
        return { ID = f('id'), CleanName = f('name'), Type = f('type'), X = f('x'), Y = f('y'),
                 Distance = f('dist'), Distance3D = f('dist'), PctHPs = f('hp'),
                 MaxRangeTo = f('reach') }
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
            movement = { returnToCamp = false, campX = 0, campY = 0, campZone = 1 },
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

        -- Staying near the fight
        local home = { x = 0, y = 0 }
        local function near(meX, mobX, ring)
            local m = { { x = mobX, y = 0 } }
            return Avoid.nearHome(Avoid.spots(meX, 0, m, 40), home, ring, m)
        end
        s = near(0, 10, 40)
        TH.assert_near(s[1].x, -40, 0.1, 'in the fight: straight away')
        s = near(-40, -10, 40)
        TH.assert_true(math.sqrt(s[1].x^2 + s[1].y^2) < 60, 'on the ring: turns along it instead of going further out')
        s = near(-150, -120, 40)
        TH.assert_eq(s[1].deg, 90, 'far out, mob between: sideways, not further out')
        s = near(-150, -190, 40)
        TH.assert_near(s[1].x, -110, 0.1, 'far out, mob behind: back toward the fight')
        s = Avoid.nearHome(Avoid.spots(0, 0, { { x = 10, y = 0 } }, 40), home, 40, { { x = -45, y = 0 } })
        TH.assert_true(math.sqrt((s[1].x + 45)^2 + s[1].y^2) >= 40, 'not next to another mob to avoid')
        TH.assert_eq(s[#s].deg > 90, true, 'back past the mob is last')

        -- A mob that follows for `secs`, one tick each 0.1 s. Speeds are units per second.
        -- Returns our farthest distance from the start after 5 s, and the mob's closest.
        local function chase(secs, mySpeed, mobSpeed, each)
            local farthest, closest, goal = 0, 999, nil
            MockMQ.set('TLO.Navigation.Active', function() return goal ~= nil end)
            local seen = #MockMQ.calls()
            for i = 1, secs * 10 do
                now = now + 0.1
                if each then each(i / 10) end
                Avoid.tick()
                for c = seen + 1, #MockMQ.calls() do
                    local a, b = MockMQ.calls()[c]:match('/nav locxyz (%S+) (%S+)')
                    if a then goal = { x = tonumber(a), y = tonumber(b) } end
                    if MockMQ.calls()[c]:find('/nav stop', 1, true) then goal = nil end
                end
                seen = #MockMQ.calls()
                local function toward(o, to, by)
                    local d = math.sqrt((to.x - o.x)^2 + (to.y - o.y)^2)
                    local f = d > by and by / d or 1
                    o.x, o.y = o.x + (to.x - o.x) * f, o.y + (to.y - o.y) * f
                    return d <= by
                end
                if goal and toward(me, goal, mySpeed / 10) then goal = nil end
                toward(mobs[1], me, mobSpeed / 10)
                if i > 50 then farthest = math.max(farthest, math.sqrt(me.x^2 + me.y^2)) end
                closest = math.min(closest, dist(mobs[1]))
            end
            return math.floor(farthest), math.floor(closest)
        end

        -- As in game: a listed mob chases, slower than us, with the main assist at 0, 0
        for _, speeds in ipairs({ { 45, 15 }, { 45, 25 }, { 30, 20 } }) do
            local what = string.format('chased at %d by %d: ', speeds[1], speeds[2])
            setup(); add(7, 'Lucksworn Doubt', 35)
            local far, close = chase(120, speeds[1], speeds[2])
            TH.assert_true(far <= 85, what .. 'stays near the fight, got ' .. far)
            TH.assert_true(close >= 20, what .. 'never caught, closest ' .. close)
        end

        -- The main assist is there, then dies: keep to where the fight was
        setup(); add(7, 'Lucksworn Doubt', 35)
        local tank = { id = 50, name = 'Tank', type = 'PC', x = 0, y = 0 }
        state.session.mainAssist = 'Tank'
        MockMQ.set('TLO.Spawn', function(q)
            if q == '=Tank' then return mobTLO(tank) end
            place()
            for _, m in ipairs(mobs) do if q == 'id ' .. m.id then return mobTLO(m) end end
            return mobTLO(nil)
        end)
        local far = chase(120, 45, 15, function(t) if t == 20 then tank = nil end end)
        TH.assert_true(far <= 85, 'main assist dies: does not drift off, got ' .. far)

        -- By hand
        setup(); state.avoid.on = false; add(8, 'Follower', 10)
        Avoid.evade(8, 50)
        local evFar, evClose = chase(120, 45, 20)
        TH.assert_true(evFar <= 105, 'evade 50: stays near the start, got ' .. evFar)
        TH.assert_true(evClose >= 9, 'evade 50: never caught, closest ' .. evClose)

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

        -- Rejoining: a run ends out of melee range of the fight
        local function ran()
            setup(); add(7, 'Lucksworn Doubt', 5); add(8, 'Xev Bristlebane', 10)
            Avoid.tick()
            me.x, now = -48, 105          -- Xev is 58 away, out of the 40 melee range
            for _, m in ipairs(mobs) do m.x = m.id == 7 and 200 or 10 end
        end
        ran()
        TH.assert_false(Avoid.canRejoin(8), 'rejoin: not while still running')
        Avoid.tick()
        TH.assert_true(Avoid.canRejoin(8), 'rejoin: clear of it, back to the fight')
        TH.assert_false(Avoid.canRejoin(7), 'rejoin: never to the avoided mob')
        TH.assert_false(Avoid.waitClear(8), 'wait: nothing to wait for')
        local function doubtAt(x) for _, m in ipairs(mobs) do if m.id == 7 then m.x = x end end end
        doubtAt(45)
        TH.assert_false(Avoid.canRejoin(8), 'rejoin: not while the avoided mob stands by the fight')
        doubtAt(65)   -- 55 from Xev: past the 40 trigger, inside the 60 release distance
        TH.assert_false(Avoid.canRejoin(8), 'rejoin: not until it is the release distance from the fight')
        TH.assert_true(Avoid.waitClear(8), 'wait: the avoided mob is near the fight')
        doubtAt(75)
        TH.assert_true(Avoid.canRejoin(8), 'rejoin: the avoided mob has moved off')
        doubtAt(65); now = 200
        TH.assert_false(Avoid.waitClear(8), 'wait: only soon after a run')
        ran(); Avoid.tick(); now = 200
        TH.assert_false(Avoid.canRejoin(8), 'rejoin: only soon after a run')
        setup(); add(8, 'Xev Bristlebane', 58)
        Avoid.loadZoneList()
        TH.assert_false(Avoid.canRejoin(8), 'rejoin: no run, no rejoin')

        -- ... and fight() then counts the mob as in range
        package.loaded['modules.combat.fight'] = nil  -- one that uses this Avoid
        local Util, Fight = require('modules.combat.util'), require('modules.combat.fight')
        local maSpawn
        local function inRange(o)
            o = o or {}
            ran(); Avoid.tick()
            state.session.mainAssist, state.session.iAmMA = 'Tank', o.iAmMA or false
            state.movement.returnToCamp, state.movement.campRadius = o.camp or false, 40
            state.movement.campX, state.movement.campY = 900, 900
            state.combat.forcedTargetID, state.combat.meleeOn = o.forced or 0, o.melee ~= false
            for _, m in ipairs(mobs) do
                if m.id == 7 then m.x = o.doubtX or 200 else m.reach = 18 end
            end
            me.x = o.meX or me.x
            maSpawn = { id = o.noTank and 0 or 50, name = 'Tank', type = 'PC', x = o.tankX or 0, y = 0 }
            MockMQ.set('TLO.Spawn', function(q)
                place()
                if q == '=Tank' then return mobTLO(maSpawn) end
                for _, m in ipairs(mobs) do if q == 'id ' .. m.id then return mobTLO(m) end end
                return mobTLO(nil)
            end)
            Util.init(state)
            Fight.init(state, { debug = function() end })
            return (Fight.rangeCheck(8, 40))
        end
        TH.assert_true(inRange(), 'fight: goes back to the mob the main assist is on')
        TH.assert_false(inRange({ tankX = 300 }), 'fight: not when the main assist is elsewhere')
        TH.assert_false(inRange({ noTank = true }), 'fight: not without a main assist')
        TH.assert_false(inRange({ iAmMA = true }), 'fight: the main assist keeps its own range rule')
        TH.assert_false(inRange({ camp = true }), 'fight: with a camp, camp range decides')
        -- 30 from Xev, inside melee range, with the avoided mob 55 from Xev
        TH.assert_true(inRange({ meX = -20 }), 'fight: in melee range, the avoided mob far off: goes in')
        TH.assert_false(inRange({ meX = -20, doubtX = 65 }), 'fight: in melee range but the avoided mob is near it: waits')
        TH.assert_true(inRange({ meX = -5, doubtX = 65 }), 'fight: already in reach of the mob: keeps fighting')
        TH.assert_true(inRange({ meX = -20, doubtX = 65, melee = false }), 'fight: a caster does not wait')
        TH.assert_true(inRange({ meX = -20, doubtX = 65, iAmMA = true }), 'fight: the main assist does not wait')
        TH.assert_true(inRange({ meX = -20, doubtX = 65, forced = 8 }), 'fight: a forced target is not held back')

        -- /kactl set AvoidOn on save: the config knows the section to write to
        local Config, Control = require('modules.core.config'), require('modules.control')
        Control.init(state, Config)
        for _, k in ipairs({ 'AvoidOn', 'AvoidDistance' }) do
            local section, saveKey = Control.sectionOf(k)
            TH.assert_eq(section, 'General', k .. ': saved under [General]')
            TH.assert_eq(saveKey, k, k .. ': saved under its own name')
        end
        TH.assert_eq(Config.defaultCfg().General.AvoidOn, '0', 'AvoidOn: off by default')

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
    package.loaded['modules.combat.fight'] = nil
    package.loaded['modules.movement.avoid'] = nil  -- later suites get one that isn't wired
    if not ok then error(err) end
end

return T
