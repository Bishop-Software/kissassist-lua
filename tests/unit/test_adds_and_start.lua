-- tests/unit/test_adds_and_start.lua
-- #505: Combat.checkForCombat (mac:484), what has to be true before a fight starts and who
-- picks the target, Combat.checkForAdds (mac:2333) and getting into line of sight (mac:627).
-- Assist, target picking and the fight itself are stand-ins that write down their name; they
-- have tests of their own.
---@diagnostic disable: duplicate-set-field
local M = {}

local CLEAR = { 'modules.combat', 'modules.combat.util', 'modules.combat.settings', 'modules.combat.abilities',
    'modules.combat.radar', 'modules.combat.targeting', 'modules.combat.fight', 'modules.movement.avoid' }
local MOB, ADD, MA = 100, 101, 50
local CAMP = 1000  -- X of the camp; every x below is the distance from it

function M.run(TH, MockMQ)
    TH.setSuite('test_adds_and_start')
    local eq, yes, no = TH.assert_eq, TH.assert_true, TH.assert_false
    local realClock, realDelay, realPrintf = os.clock, MockMQ.delay, printf
    local noop = function() end
    local function val(v) return function() return v end end

    local s, w, now, said  -- State, the world, the clock (seconds), what was printed
    local log = {}         -- who was called, in order
    local function note(what) return function() log[#log + 1] = what end end

    for _, m in ipairs(CLEAR) do package.loaded[m] = nil end
    package.loaded['modules.combat.settings'] = { load = noop, findXTSlots = noop }
    package.loaded['modules.combat.abilities'] = {
        init = noop, namedWatch = function(ignore) log[#log + 1] = ignore and 'namedAny' or 'named' end,
        groupEscape = noop, rogueHide = noop, feignAggroCheck = note('feign'),
    }
    package.loaded['modules.combat.radar'] = {
        init = noop, campNpcCount = function() return w.campNpcs end,
        mobRadar = function() s.combat.mobCount, s.combat.aggroTargetID = w.count, w.aggro ~= 0 and tostring(w.aggro) or '' end,
    }
    package.loaded['modules.combat.targeting'] = {
        init = noop,
        assist = function() log[#log + 1] = 'assist'; return w.assist and w.assist() end,
        getCombatTarget = function() log[#log + 1] = 'pick'; if w.pick then w.pick() end end,
    }
    package.loaded['modules.combat.fight'] = { init = noop, fight = function() log[#log + 1] = 'fight'; if w.fight then w.fight() end end }
    package.loaded['modules.movement.avoid'] = {
        noMove = function() return w.noMove end, isAvoided = function(id) return w.avoided == id end,
        tick = function() return w.running end, running = function() return w.running end,
    }
    local Combat = require('modules.combat')

    -- One mob; dist is from me, x from the camp
    local function mob(o)
        o = o or {}
        return { type = o.type or 'NPC', x = o.x or 10, dist = o.dist or 10, los = o.los ~= false, reach = o.reach or 14 }
    end

    local function setup(change)
        MockMQ.reset()
        now, said, log = 1000, {}, {}
        w = { count = 1, aggro = MOB, campNpcs = 0, spawns = { [MOB] = mob(), [ADD] = mob() }, target = 0, x = 0,
              ma = MA, stick = false, mesh = true, nav = false }
        s = {
            session = { role = 'assist', iAmMA = false, mainAssist = 'Tank', chaseAssist = false },
            combat  = { dpsOn = true, meleeOn = true, meleeDistance = 75, myTargetID = 0, mobCount = 0, aggroTargetID = '',
                        forcedTargetID = 0, namedCheck = false, namedID = 0, burnOn = true, burnID = 0, burnActive = false },
            misc = {}, mez = { mobFlag = false }, dps = {}, buffs = {}, timers = {},
            pull = { chainPull = 0, moveUse = 'nav' },
            movement = { campRadius = 30, campX = CAMP, campY = 0, whoToChase = 'Tank' },
        }
        local none = { ID = val(0), Type = val(nil), X = val(nil), Y = val(nil), Distance3D = val(nil), LineOfSight = val(false), MaxRangeTo = val(nil) }
        local function spawn(q)
            if q == '=Tank' then return { ID = val(w.ma) } end
            local m = w.spawns[tonumber(tostring(q):match('^id (%d+)$')) or -1]
            if not m then return none end
            local id = tonumber(q:match('%d+'))
            return { ID = val(id), Type = val(m.type), X = val(CAMP + m.x), Y = val(0), Distance = val(m.dist), Distance3D = val(m.dist),
                     LineOfSight = val(m.los), MaxRangeTo = val(m.reach) }
        end
        MockMQ.set('TLO.Spawn', spawn)
        MockMQ.set('TLO.Target.ID', function() return w.target end)
        MockMQ.set('TLO.Target.Type', function() return (w.spawns[w.target] or {}).type or w.targetType end)
        MockMQ.set('TLO.Me.CleanName', val('Me'))
        MockMQ.set('TLO.Me.Y', val(0))
        MockMQ.set('TLO.Me.X', function() return CAMP + w.x end)
        for k, f in pairs({ Moving = 'moving', Hovering = 'hovering', Feigning = 'feigning', Invis = 'invis', InInstance = 'instance' }) do
            MockMQ.set('TLO.Me.' .. k, function() return w[f] == true end)
        end
        MockMQ.set('TLO.Me.Buff', function() return { ID = val(nil) } end)
        MockMQ.set('TLO.SpawnCount', function(q)
            if q:find('^pccorpse') then return val(1) end
            if q == 'xtarhater' then return val(w.haters or 0) end
            w.counted = q
            return val(w.near and w.near() or 0)
        end)
        MockMQ.set('TLO.Stick.Active', function() return w.stick end)
        MockMQ.set('TLO.Navigation.MeshLoaded', function() return w.mesh end)
        MockMQ.set('TLO.Navigation.Active', function() return w.nav end)
        MockMQ.set('TLO.MoveTo.Moving', function() return w.walking == true end)
        if change then change() end
        Combat.init(s, { debug = noop }, { doBurn = function() log[#log + 1] = 'burn:' .. s.combat.myTargetID end },
            { checkHealth = function(from) log[#log + 1] = 'health:' .. from end, checkCures = note('cures') },
            { doWeChase = note('chase'), doWeMove = note('camp') }, nil, nil,
            { check = note('mez'), aeCheck = note('aemez') }, nil, nil,
            { announce = function(t) log[#log + 1] = 'announce:' .. t end })
    end
    rawset(os, 'clock', function() return now end)
    rawset(_G, 'printf', function(f, ...) said[#said + 1] = f:format(...) end)
    MockMQ.delay = function(ms, cond)  -- the world moves on while waiting
        local t = 0
        repeat
            if cond and cond() then return end
            now, t = now + 0.05, t + 50
            if w.tick then w.tick(now - 1000) end
        until t >= ms
    end

    local realReset, realAdds = Combat.combatReset, Combat.checkForAdds
    local function engage() s.combat.myTargetID = MOB end
    -- One pass, as the names of what ran. The adds check is a stand-in here.
    local function pass(change, skip, wait)
        setup(change)
        Combat.checkForAdds = note('adds')
        Combat.combatReset  = function(_, from) log[#log + 1] = 'reset:' .. from; s.combat.myTargetID = 0 end
        Combat.checkForCombat(skip or 0, 'test', wait or 0)
        Combat.checkForAdds, Combat.combatReset = realAdds, realReset
        return table.concat(log, ' ')
    end
    local function ma(role) s.session.role, s.session.iAmMA, w.pick = role or 'tank', true, engage end
    local function cmds() return table.concat(MockMQ.calls(), '; ') end

    local ok, err = pcall(function()
        -- ── checkForCombat: before a fight ─────────────────────────────────────
        local REST = ' mez aemez adds'
        local FOUGHT = 'chase assist health:CheckForCombat fight' .. REST
        eq(pass(function() w.assist = engage end), FOUGHT, 'an assist gets a target from the main assist and fights it')
        eq(pass(), 'chase assist health:CheckForCombat' .. REST, 'no target yet: no fight')
        eq(pass(ma), 'chase pick fight' .. REST, 'the main assist picks its own')
        eq(pass(function() ma(); w.pick = nil end), 'chase pick' .. REST, 'and fights nothing when there is nothing')

        for what, f in pairs({
            ['manual']            = function() s.session.role = 'manual' end,
            ['paused']            = function() s.session.paused = true end,
            ['on the move behind the one it follows'] = function() s.session.chaseAssist, w.moving = true, true end,
            ['on the move, followed but not the main assist'] = function() s.session.chaseAssist, w.moving, s.movement.whoToChase = true, true, 'Me' end,
            ['a main assist following somebody']      = function() ma(); s.session.chaseAssist, w.moving = true, true end,
        }) do eq(pass(f), '', 'nothing at all: ' .. what) end
        eq(pass(function() w.moving = true; w.assist = engage end), FOUGHT, 'moving without following is fine')
        eq(pass(function() s.session.chaseAssist = true; w.assist = engage end), FOUGHT, 'and so is following and standing still')
        eq(pass(function() ma(); s.session.chaseAssist, w.moving, s.movement.whoToChase = true, true, 'Me' end),
            'chase pick fight' .. REST, 'a main assist the others follow fights on the move')

        for what, f in pairs({
            ['no mobs']                 = function() w.count, w.aggro = 0, 0 end,
            ['hovering']                = function() w.hovering = true end,
            ['dead, nothing on me']     = function() s.session.iAmDead = true; w.aggro = 0 end,
            ['a no-fight zone']         = function() s.misc.dmz = true end,
            ['DPS and melee both off']  = function() s.combat.dpsOn, s.combat.meleeOn = false, false end,
        }) do eq(pass(function() w.assist = engage; f() end), 'chase', 'no fight: ' .. what) end
        for what, f in pairs({
            ['mobs in camp but none on me'] = function() w.aggro = 0 end,
            ['one on me out of reach']      = function() w.count = 0 end,
            ['dead with a mob on me']       = function() s.session.iAmDead = true end,
            ['an instance of a no-fight zone'] = function() s.misc.dmz, w.instance = true, true end,
            ['only DPS on']                 = function() s.combat.meleeOn = false end,
            ['only melee on']               = function() s.combat.dpsOn = false end,
            ['a forced target far away']    = function() w.count, w.aggro, s.combat.forcedTargetID = 0, 0, MOB end,
        }) do eq(pass(function() w.assist = engage; f() end), FOUGHT, 'a fight: ' .. what) end
        eq(pass(function() w.count, w.aggro, s.combat.forcedTargetID = 0, 0, 999 end), 'chase', 'a forced target that is gone does not count')

        -- Mezzed mobs that dropped off the extended target window
        local function mezzed() ma(); w.count, w.aggro, w.campNpcs, s.mez.mobFlag = 0, 0, 1, true end
        eq(pass(mezzed), 'chase pick fight' .. REST, 'the tank looks for mezzed mobs left in camp')
        eq(pass(function() mezzed(); w.campNpcs = 0 end), 'chase', 'none there')
        eq(pass(function() mezzed(); s.mez.mobFlag = false end), 'chase', 'nothing was mezzed')
        eq(pass(function() mezzed(); s.session.iAmMA = false end), 'chase', 'not for somebody who assists')

        -- ── The wait for the main assist ───────────────────────────────────────
        local function count(t, what) local _, n = t:gsub(what, ''); return n end
        local function late() w.assist = function() if now >= 1000.2 then engage() end end end
        local got = pass(late, 0, 200)
        yes(count(got, 'assist') > 1 and got:find('fight', 1, true) ~= nil, 'an assist with a mob on it keeps asking for a target')
        eq(count(got, 'health:CheckForCombat'), count(got, 'assist'), 'and heals after every try')
        eq(count(pass(late), 'assist'), 1, 'only once without a wait')
        eq(count(pass(function() late(); w.aggro = 0 end, 0, 200), 'assist'), 1, 'only once with nothing on it')
        eq(count(pass(function() late(); s.session.role = 'puller' end, 0, 200), 'assist'), 1, 'only once in another role')
        pass(nil, 0, 200)
        yes(now > 1009.9 and now < 1010.2, 'it gives up after 10 seconds')

        -- Offtank
        local TAKE = '/kactl ma Me tank group'
        local function off() s.session.role = 'offtank' end
        eq(pass(function() off(); w.assist = engage end), FOUGHT, 'an offtank assists while the main assist lives')
        no(MockMQ.cmdCalled(TAKE), 'and does not take over')
        eq(pass(function() off(); w.ma = 0 end), 'chase' .. REST, 'it does not assist a main assist that is gone')
        yes(MockMQ.cmdCalled(TAKE), 'it takes over')
        eq(pass(function() off(); w.assist = function() return 'switch' end end), 'chase assist' .. REST, 'the main assist is too far away')
        yes(MockMQ.cmdCalled(TAKE), 'it takes over then too')
        pass(function() w.ma = 0 end)
        no(MockMQ.cmdCalled(TAKE), 'an assist never does')

        -- ── The main assist waits for the mob to arrive ─────────────────────────
        local function arrives(after) return function() ma(); w.near = function() return now >= 1000 + after and 1 or 0 end end end
        got = pass(function() arrives(2)(); w.count = 0 end, 0, 200)
        yes(now > 1001.9 and now < 1002.2 and got == 'chase pick fight' .. REST, 'it picks a target when the mob is in camp')
        eq(s.combat.mobCount, 1, 'and counts it')
        eq(w.counted, 'xtarhater loc 1000 0 radius 75 zradius 50', 'counted around the camp')
        pass(function() arrives(0)(); w.x = 200 end, 0, 200)
        eq(w.counted, 'xtarhater radius 75 zradius 50', 'or around itself when it is away from camp')
        pass(function() arrives(0)(); s.movement.campX, s.movement.campY = CAMP + 5, 7 end, 0, 200)
        eq(w.counted, 'xtarhater loc 1005 7 radius 75 zradius 50', 'the camp is given as X Y')
        pass(arrives(99), 0, 200)
        yes(now > 1009.9 and now < 1010.2, 'it stops waiting after 10 seconds')
        pass(arrives(99)); eq(now, 1000, 'no wait on the first pass')
        pass(function() arrives(99)(); w.tick = function(t) if t > 1 then w.spawns[MOB].type = 'Corpse' end end end, 0, 200)
        yes(now < 1001.2, 'it stops waiting when the mob dies')
        pass(function() arrives(99)(); w.aggro = 0 end, 0, 200); eq(now, 1000, 'no wait with nothing on it')
        pass(function() arrives(99)(); s.combat.forcedTargetID = MOB end, 0, 200); eq(now, 1000, 'no wait with a forced target')
        for _, role in ipairs({ 'pullertank', 'pullerpettank', 'hunter', 'hunterpettank' }) do
            pass(function() arrives(99)(); s.session.role = role end, 0, 200); eq(now, 1000, 'no wait for a ' .. role)
        end

        got = pass(function() arrives(99)(); w.tick = function(t) if t > 1 then w.count, w.aggro = 0, 0 end end end, 0, 200)
        yes(now < 1001.2 and got == 'chase pick fight' .. REST, 'it stops waiting when nothing is on it any more')
        pass(function() arrives(99)(); w.tick = function(t) if t > 1 then w.aggro = ADD; w.spawns[MOB] = nil end end end, 0, 200)
        yes(now > 1009.9, 'but not while something else is')
        local events, realEvents = 0, MockMQ.doevents
        MockMQ.doevents = function() events = events + 1 end
        pass(arrives(99), 0, 200)
        yes(events > 100, 'game events are handled during the wait'); MockMQ.doevents = realEvents

        -- Something else comes first during either wait
        for what, f in pairs({
            ['paused']             = function() s.session.paused = true end,
            ['dead']               = function() w.hovering = true end,
            ['running from a mob'] = function() w.running = true end,
        }) do
            local function at1(t) if t > 1 then f() end end
            got = pass(function() w.assist = function() if now >= 1002 then engage() end end; w.tick = at1 end, 0, 200)
            yes(now < 1001.2 and not got:find('fight', 1, true) and not got:find('adds', 1, true), 'an assist stops waiting: ' .. what)
            got = pass(function() arrives(2)(); w.tick = at1 end, 0, 200)
            yes(now < 1001.2 and got == 'chase', 'the main assist stops waiting: ' .. what)
        end
        eq(pass(function() ma(); w.pick = function() engage(); s.session.paused = true end end), 'chase pick', 'paused while picking a target: no fight')
        eq(pass(function() ma(); w.fight = function() s.session.paused = true end end), 'chase pick fight', 'paused during the fight: nothing after it')

        -- ── After the fight ────────────────────────────────────────────────────
        for _, k in ipairs({ 'feigning', 'invis' }) do
            eq(pass(function() ma(); w[k] = true end), 'chase pick fight feign' .. REST, k .. ' after the fight: wait before standing up')
        end
        eq(pass(function() ma(); w.fight = function() s.pull.chainPull = 2 end end), 'chase pick fight', 'a chain puller that is done goes straight on')
        eq(pass(function() w.assist = engage; w.fight = function() w.spawns[MOB].type = 'Corpse' end end),
            FOUGHT .. ' reset:test_targetDead', 'a dead target ends the fight')
        eq(pass(function() w.assist = engage; w.fight = function() w.spawns[MOB] = nil end end),
            FOUGHT .. ' reset:test_targetDead', 'and so does one that is gone')
        eq(pass(function() ma(); w.fight = function() w.spawns[MOB] = nil end end), 'chase pick fight' .. REST, 'a tank picks the next one itself')
        for role, camp in pairs({ tank = true, pullertank = true, pettank = false }) do
            got = pass(function() ma(role); s.movement.returnToCamp, w.x = true, 40; w.pick = function() w.count, s.combat.mobCount = 0, 0 end end)
            eq(got:find('camp', 1, true) ~= nil, camp, 'back to camp between fights: ' .. role)
        end

        -- DPS and melee off
        eq(pass(nil, 1), 'mez aemez cures health:SkipCombat namedAny adds', 'DPS and melee off: mez, cures, heals and a look for a named')
        eq(pass(function() s.combat.namedCheck, s.combat.namedID, w.haters = true, MOB, 1 end, 1), 'mez aemez cures health:SkipCombat adds', 'no second burn on the same named')
        eq(pass(function() s.session.role = 'manual' end, 1), '', 'nothing in manual')
        local NAMED = 'mez aemez cures health:SkipCombat namedAny adds'
        eq(pass(function() s.combat.namedCheck, s.combat.namedID, w.haters = true, 999, 1 end, 1), NAMED, 'the next named gets a burn when the first one died')
        eq(pass(function() s.combat.namedCheck, s.combat.namedID = true, MOB end, 1), NAMED, 'and when the fight is over')
        for haters, want in pairs({ [0] = false, [1] = true }) do
            pass(function() s.combat.burnActive, w.haters = true, haters end, 1)
            eq(s.combat.burnActive, want, 'a burn lasts until the fight is over, haters: ' .. haters)
        end
        eq(pass(function() s.combat.burnID = ADD end, 1), 'mez aemez cures health:SkipCombat burn:101 namedAny adds', 'a called burn runs on its mob')
        eq(s.combat.burnID .. ' ' .. s.combat.myTargetID, '0 0', 'once, and it leaves no target behind')
        eq(pass(function() s.combat.burnID = 999 end, 1), NAMED, 'not on a mob that is gone')
        eq(s.combat.burnID, 0, 'and that one is forgotten')
        eq(pass(function() s.combat.burnID, s.combat.burnOn = ADD, false end, 1), NAMED, 'not with Burn off')
        eq(pass(function() s.combat.burnID, w.assist = ADD, engage end), FOUGHT, 'in a fight the fight itself burns')

        -- ── Into line of sight ─────────────────────────────────────────────────
        local function hidden() w.assist = engage; s.combat.losBeforeCombat = true; w.spawns[MOB].los = false; w.spawns[MOB].dist = 40 end
        -- Nav starts on the command and brings the mob into view after a while
        local realCmdf = MockMQ.cmdf
        local function walk(seconds)
            MockMQ.cmdf = function(f, ...)
                realCmdf(f, ...)
                if f:find('/nav id', 1, true) then w.nav = true end
                if f:find('/moveto id', 1, true) then w.walking = true end
            end
            w.tick = function(t) if (w.nav or w.walking) and t >= seconds then w.spawns[MOB].los, w.spawns[MOB].dist = true, 10 end end
        end
        eq(pass(function() hidden(); walk(1) end), FOUGHT, 'it still fights')
        eq(cmds(), '/squelch /nav id 100 dist=12 los=on log=off; /squelch /nav stop', 'it walks until it sees the mob, then stops')
        yes(now < 1002, 'without waiting longer')
        pass(function() hidden(); walk(99) end)
        yes(now > 1004.9 and now < 1005.6, 'at most 5 seconds')
        pass(function() hidden(); walk(1); s.combat.meleeOn = false end)
        yes(MockMQ.cmdCalled('/squelch /nav id 100 dist=73 los=on log=off'), 'a caster only needs its casting distance')
        pass(function() hidden(); walk(1); w.stick = true end)
        eq(MockMQ.calls()[1], '/squelch /stick off', 'it lets go of a stick first')
        pass(function() hidden(); walk(1); w.mesh = false end)
        eq(cmds(), '/squelch /moveto id 100 dist 12; /squelch /moveto off', 'without a mesh it uses moveto')
        pass(function() hidden(); walk(1); s.pull.moveUse = 'los' end)
        yes(MockMQ.cmdCalled('/squelch /moveto id 100 dist 12'), 'and when nav is not used')
        pass(function() hidden(); w.tick = function() w.spawns[MOB].los = true end; s.combat.meleeOn = true end)
        yes(MockMQ.cmdCalled('/squelch /moveto id 100 dist 12'), 'in sight but out of reach: moveto for the rest')
        yes(now > 1004.9, 'after giving nav its time')
        for what, f in pairs({
            ['it sees the mob']     = function() w.spawns[MOB].los = true end,
            ['the setting is off']  = function() s.combat.losBeforeCombat = false end,
            ['nothing on it']       = function() w.aggro = 0 end,
            ['no target']           = function() w.assist = nil end,
            ['DPS paused']          = function() s.dps.paused = true end,
            ['holding']             = function() s.session.hold = true end,
            ['keeping away']        = function() w.noMove = true end,
            ['an avoided mob']      = function() w.avoided = MOB end,
            ['a target that is gone'] = function() w.spawns[MOB] = nil end,
        }) do pass(function() hidden(); walk(1); f() end); eq(cmds(), '', 'no walking: ' .. what) end
        pass(function() hidden(); walk(1); w.tick = function(t) if t >= 1 then w.running = true end end end)
        yes(now < 1002 and not MockMQ.cmdCalled('/squelch /nav stop'), 'running from a mob takes over')
        -- Far away: up to 3 seconds to arrive
        pass(function() hidden(); w.spawns[MOB].dist = 90 end)
        eq(cmds(), '', 'a mob that stays far away is not walked to')
        yes(now > 1002.9 and now < 1003.2 and #said == 1, 'after 3 seconds it says so')
        pass(function() hidden(); w.spawns[MOB].dist = 90; w.tick = function(t) if t >= 1 then w.spawns[MOB].dist = 40 end end end)
        yes(MockMQ.cmdMatched('/nav id 100'), 'one that arrives in time is')
        MockMQ.cmdf = realCmdf

        -- ── checkForAdds ───────────────────────────────────────────────────────
        -- Two mobs in camp and no target
        local ANN = 'announce:Add(s) in camp detected'
        local POP = '/popup Add(s) in camp detected'
        local function adds(role, change)
            setup(function()
                w.count, s.session.role = 2, role or 'assist'
                if change then change() end
            end)
            Combat.checkForAdds('test')
            return table.concat(log, ' ')
        end
        eq(adds(), '', 'an assist does not announce adds')
        eq(cmds(), POP, 'it only shows them')
        for _, role in ipairs({ 'tank', 'pullertank', 'pettank', 'pullerpettank' }) do
            eq(adds(role), ANN, 'announced by a ' .. role)
            yes(MockMQ.cmdCalled('/squelch /target id 100'), 'which targets the nearest one: ' .. role)
        end
        for _, role in ipairs({ 'hunter', 'hunterpettank' }) do
            eq(adds(role), '', 'not announced by a ' .. role); yes(MockMQ.cmdCalled('/squelch /target id 100'), 'but targeted: ' .. role)
        end
        eq(adds('assist', function() s.session.iAmMA = true end), ANN, 'announced by any main assist')
        adds('tank'); MockMQ.reset(); setup(function() w.count, s.session.role, s.timers.addSpam = 2, 'tank', 1005 end)
        now = 1004.9; Combat.checkForAdds('test'); no(MockMQ.cmdCalled(POP), 'not again within 5 seconds')
        now = 1005; Combat.checkForAdds('test'); yes(MockMQ.cmdCalled(POP), 'again after that')
        eq(s.timers.addSpam, 1010, 'and 5 seconds from then')
        for role, want in pairs({ pullertank = false, pullerpettank = false, tank = true, puller = true }) do
            adds(role, function() s.pull.pulled = true end)
            eq(s.pull.pulled, want, 'pulled after adds: ' .. role)
        end

        local COUNTS = {
            ['one mob']         = function() w.count = 1 end,
            ['a no-fight zone'] = function() s.misc.dmz = true end,
            ['pulling']         = function() s.pull.pulling = true end,
            ['DPS and melee off'] = function() s.combat.dpsOn, s.combat.meleeOn = false, false end,
            ['dead']            = function() s.session.iAmDead = true end,
            ['chain pull done'] = function() s.pull.chainPull = 2 end,
            ['DPS paused']      = function() s.dps.paused = true end,
            ['a puller out of camp'] = function() s.session.role, w.x = 'pullertank', 30 end,
        }
        for what, f in pairs(COUNTS) do eq(adds('tank', f), '', 'no adds: ' .. what); eq(cmds(), '', 'no commands: ' .. what) end
        eq(adds('tank', function() w.x = 30 end), ANN, 'a tank out of camp still looks')
        eq(adds('pullertank', function() w.x = 29 end), ANN, 'a puller in camp too')
        eq(adds('tank', function() s.misc.dmz, w.instance = true, true end), ANN, 'an instance of a no-fight zone')
        eq(adds('tank', function() s.combat.dpsOn = false end), ANN, 'only melee on')
        eq(adds('tank', function() w.spawns[MOB].x = 31 end), '', 'a mob outside the camp radius is not an add')
        eq(adds('tank', function() w.spawns[MOB].x = 30 end), ANN, 'one on the edge is')
        eq(adds('tank', function() w.aggro = 0 end), '', 'nothing on me: no adds')
        eq(adds('tank', function() w.aggro, s.movement.campX = 0, 1 end), '', 'also with a camp near 0,0')

        -- Without a camp it is the distance from me that counts
        local function noCamp(near, mine) return function()
            s.movement.campX, w.spawns[MOB].dist, w.spawns[ADD].dist = 0, near, near
            if mine then s.combat.myTargetID = ADD end
        end end
        eq(adds('tank', noCamp(30)), ANN, 'no camp: a mob near me is an add')
        eq(adds('tank', noCamp(31)), '', 'no camp: one further away is not')
        eq(adds('pullertank', noCamp(10)), ANN, 'no camp: for a puller too')
        yes(MockMQ.cmdCalled('/squelch /target id 100'), 'and it targets it')
        adds('pullertank', function() noCamp(10)(); s.pull.pulled, s.timers.addSpam = true, 9999 end)
        eq(cmds(), '/squelch /target id 100', 'no camp: there is no way back to finish first')
        adds('assist', noCamp(29, true)); eq(cmds(), '/squelch /target id 101', 'no camp: its own mob near me is targeted again')
        adds('assist', noCamp(30, true)); eq(cmds(), '/squelch /target clear', 'no camp: not one further away')

        -- A target already
        adds('assist', function() s.combat.myTargetID = ADD end)
        eq(cmds(), '/squelch /target id 101', 'its own mob in camp is targeted again')
        adds('assist', function() s.combat.myTargetID = ADD; w.spawns[ADD].x = 30 end)
        eq(cmds(), '/squelch /target clear', 'not one outside the camp')
        eq(s.combat.myTargetID, ADD, 'but it stays its mob')
        adds('assist', function() s.combat.myTargetID, w.target = ADD, ADD end)
        eq(cmds(), '', 'nothing to do with the mob targeted')
        adds('assist', function() s.combat.myTargetID, w.target, w.targetType = ADD, MA, 'PC' end)
        eq(cmds(), '/squelch /target clear', 'a player target is dropped during a fight')
        adds('assist', function() w.target, w.targetType = MA, 'PC' end)
        no(MockMQ.cmdCalled('/squelch /target clear'), 'but not without a mob of its own')
        adds('assist', function() s.combat.myTargetID, w.target = ADD, ADD; w.spawns[ADD].type = 'Corpse' end)
        eq(s.combat.myTargetID .. ' ' .. s.combat.lastTargetID, '0 101', 'a dead mob is no longer its target')
        eq(cmds(), '/squelch /target clear', 'and the corpse is let go')

        -- Forced target and manual targeting
        adds('tank', function() s.combat.forcedTargetID = ADD; w.spawns[ADD].x = 500 end)
        eq(cmds(), '/squelch /target id 101', 'a forced target is targeted again wherever it is')
        adds('tank', function() s.combat.forcedTargetID, w.target = ADD, ADD end)
        eq(cmds(), '', 'once')
        adds('tank', function() s.combat.manualTargetMode = true end)
        eq(cmds(), POP, 'manual targeting: adds are shown but not targeted')
        adds('tank', function() s.combat.manualTargetMode, s.combat.myTargetID = true, ADD end)
        eq(cmds(), '', 'manual targeting: no target is set or cleared')
        adds('tank', function() s.combat.manualTargetMode, s.combat.myTargetID = true, ADD; w.spawns[ADD] = nil end)
        eq(s.combat.myTargetID .. ' ' .. cmds(), '0 ', 'manual targeting: a mob that is gone is still forgotten')

        -- A puller still on its way back
        local function back(x) return function() s.pull.pulled, w.x, w.aggro = true, x, MOB; s.timers.addSpam = 9999 end end
        adds('pullertank', back(15)); eq(cmds(), '', 'a puller on its way back does not stop for adds')
        adds('pullertank', back(14)); eq(cmds(), '/squelch /target id 100', 'it does once it is there')
        adds('pullertank', function() back(15)(); s.pull.pulled = false end)
        eq(cmds(), '/squelch /target id 100', 'and further out when it has not pulled')
    end)

    rawset(os, 'clock', realClock); rawset(_G, 'printf', realPrintf)
    MockMQ.delay = realDelay
    Combat.checkForAdds, Combat.combatReset = realAdds, realReset
    for _, m in ipairs(CLEAR) do package.loaded[m] = nil end
    if not ok then error(err, 0) end
end

return M
