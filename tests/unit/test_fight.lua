-- tests/unit/test_fight.lua
-- The fight itself: Sub Combat (mac:1036), CombatPet (mac:2056), AggroCheck (mac:2373) and
-- FeignAggroCheck (mac:14525), run against a small world with its own clock (#488).
-- AE, named burn, avoided mobs and forced targets have their own suites.
---@diagnostic disable: duplicate-set-field, redundant-parameter
local M = {}

function M.run(TH, MockMQ)
    TH.setSuite('test_fight')
    local eq, yes, no = TH.assert_eq, TH.assert_true, TH.assert_false

    local saved = {}
    local function stub(name, value) saved[name] = package.loaded[name] or false; package.loaded[name] = value end
    local avoid, chain
    stub('modules.movement.avoid', {
        tick = function() return avoid end, takeRestart = function() return false end,
        running = function() return false end, noMove = function() return false end,
        noMelee = function() return false end, isAvoided = function() return false end,
        canRejoin = function() return false end, waitClear = function() return false end,
    })
    stub('modules.movement.gothit',  { respond = function() end })
    stub('modules.movement.cantsee', { respond = function() end })
    stub('modules.pull', { chainPullNextMob = function() return chain() end })
    package.loaded['modules.core.config'] = {
        get = function(_, _, default) return default end, expandName = function(name) return name end,
    }
    local Util      = require('modules.combat.util')
    local Abilities = require('modules.combat.abilities')
    local Fight     = require('modules.combat.fight')

    local ME, TANK, PET, MOB, ADD = 1, 2, 3, 10, 11
    local s, target, mobs, log, now, tick, onTick, combat, cast, castResult

    local realClock, realDelay, realEvents, realCmd = os.clock, MockMQ.delay, MockMQ.doevents, MockMQ.cmd
    rawset(os, 'clock', function() return now end)
    MockMQ.delay = function(ms) now = now + (tonumber(ms) or 0) / 1000 end
    -- Events run once a tick. onTick plays the game; a fight that never ends is an error.
    MockMQ.doevents = function()
        tick = tick + 1
        if tick > 300 then error('the fight never ended', 0) end
        if onTick then onTick(tick) end
    end
    MockMQ.cmd = function(cmd)
        realCmd(cmd)
        local id = tonumber(cmd:match('/target id (%d+)'))
        if id then target = id end
        if cmd == '/stand' then s.feign = false; s.sitting = false end
        if cmd == '/makemevisible' then s.invis = false end
        if cmd == '/pet attack' then s.petFights = true end
    end

    local function did(what)
        local n = 0
        for _, w in ipairs(log) do if w == what then n = n + 1 end end
        return n
    end
    local function note(what, result) return function() log[#log + 1] = what; return result end end
    local called = function(cmd) return MockMQ.cmdCalled(cmd) end

    local function spawn(id)
        local m = mobs[id]
        local function get(field, default) return function() if m then return m[field] or default end end end
        return setmetatable({
            ID = function() return m and id or 0 end, Type = get('type', 'NPC'), CleanName = get('name', 'a mob'),
            PctHPs = get('hp', 100), Distance = get('dist', 10), Distance3D = get('dist', 10),
            X = get('dist', 10), Y = function() return 0 end, MaxRangeTo = get('reach', 15),
            LineOfSight = function() return not (m and m.hidden) end, Named = function() return false end,
        }, { __call = function() return m and 'spawn' or nil end })
    end

    -- A fight with MOB, which dies on tick `dies` (default 3).
    local function setup(role, change, dies)
        MockMQ.reset()
        log, now, tick, target, avoid, castResult = {}, 100, 0, MOB, false, nil
        chain = function() return 0 end
        mobs = { [ME] = { type = 'PC', name = 'Me', dist = 0 }, [TANK] = { type = 'PC', name = 'Tank' },
                 [PET] = { type = 'Pet', name = 'Pet', dist = 5 }, [MOB] = {} }
        onTick = function(t) if t >= (dies or 3) then mobs[MOB] = nil end end
        local tank = role:find('tank') ~= nil and role ~= 'offtank' or role == 'hunter'
        s = {
            session  = { role = role, iAmMA = tank, mainAssist = tank and 'Me' or 'Tank' }, misc = {}, dps = {},
            pull     = { chainPull = 0 }, mez = { on = 0 }, merc = {}, debuff = { on = 0 }, bard = {}, avoid = {},
            movement = { campX = 0, campY = 0, campRadius = 30, returnToCamp = false, faceMobOn = 0 },
            combat   = { myTargetID = MOB, meleeDistance = 20, assistAt = 95, meleeOn = true, dpsOn = true, autoFireOn = 0,
                         burnID = 0, forcedTargetID = 0, aggroArray = {}, aggroTargetID = tostring(MOB), attacking = false,
                         combatStart = false, namedCheck = true },
            pet      = { on = false, combatOn = false, assistAt = 95, attackRange = 100 },
            heal     = {}, buffs = { buffsOn = true }, timers = { aggroOff = 0 }, arrays = { beforeArray = { 'null' } },
        }
        if not tank then mobs[MOB].hp = 90 end
        MockMQ.set('TLO.Spawn', function(q)
            local id = tonumber(q:match('^id (%d+)'))
            if id then return spawn(id) end
            for i, m in pairs(mobs) do if q == '=' .. (m.name or '') then return spawn(i) end end
            return spawn(0)
        end)
        for _, f in ipairs({ 'ID', 'Type', 'PctHPs', 'Distance', 'LineOfSight', 'CleanName' }) do
            MockMQ.set('TLO.Target.' .. f, function() return spawn(target)[f]() end)
        end
        MockMQ.set('TLO.Target.Mezzed.ID', function() return mobs[target] and mobs[target].mezzed end)
        MockMQ.set('TLO.Me.ID', ME)
        MockMQ.set('TLO.Me.CleanName', 'Me')
        MockMQ.set('TLO.Me.State', 'STAND')
        MockMQ.set('TLO.Me.X', 0); MockMQ.set('TLO.Me.Y', 0)
        MockMQ.set('TLO.Me.Feigning', function() return s.feign or false end)
        MockMQ.set('TLO.Me.Invis', function() return s.invis or false end)
        MockMQ.set('TLO.Me.Sitting', function() return s.sitting or false end)
        MockMQ.set('TLO.Me.Casting.ID', function() return s.casting or 0 end)
        MockMQ.set('TLO.Me.Pet.ID', function() return s.hasPet and PET or 0 end)
        MockMQ.set('TLO.Me.Pet.CleanName', 'Pet')
        MockMQ.set('TLO.Me.Pet.X', 5); MockMQ.set('TLO.Me.Pet.Y', 0)
        MockMQ.set('TLO.Me.Pet.Stance', function() return s.stance or 'GUARD' end)
        MockMQ.set('TLO.Pet.Combat', function() return s.petFights or false end)
        MockMQ.set('TLO.Me.Skill', function() return function() return 0 end end)
        for _, f in ipairs({ 'SpellReady', 'AbilityReady', 'CombatAbilityReady' }) do
            MockMQ.set('TLO.Me.' .. f, function() return function() return false end end)
        end
        MockMQ.set('TLO.Me.AltAbilityReady', function(n) return function() return s.ready ~= nil and s.ready[n] or false end end)
        MockMQ.set('TLO.Me.AltAbility', function(n) return { ID = function() return s.ready and s.ready[n] and 77 or 0 end, Type = function() return 1 end } end)
        MockMQ.set('TLO.Me.CombatAbility', function() return { ID = function() return 0 end } end)
        MockMQ.set('TLO.FindItem', function() return { ID = function() return 0 end } end)
        MockMQ.set('TLO.Window', function() return { Open = function() return false end } end)

        combat = {
            combatTargetCheck = function() if not mobs[s.combat.myTargetID] then s.combat.myTargetID = 0 end end,
            combatReset = function(_, from)
                log[#log + 1] = 'reset'; s.resetFrom = from; s.combat.myTargetID = 0; s.combat.attacking = false
            end,
            aggroCheck = Abilities.aggroCheck, feignAggroCheck = Abilities.feignAggroCheck, mobRadar = function() end,
        }
        cast = {
            combatCast = function() log[#log + 1] = 'dps'; return s.dpsResult and s.dpsResult() end,
            castWhat = function(name, id)
                log[#log + 1] = 'cast ' .. name .. ' ' .. tostring(id)
                if s.onCast then s.onCast(name) end
                return castResult or 'CAST_SUCCESS'
            end,
            castCommand = function(name) log[#log + 1] = name end, doBurn = note('burn'),
        }
        local utils = { debug = function() end }
        local movement = { checkStick = function(_, attack) log[#log + 1] = 'stick ' .. attack end, zAxisCheck = function() end }
        local heal  = { checkCures = note('cures'), checkHealth = note('heals'), writeDebuffs = function() end }
        local mez   = { check = note('mez'), aeCheck = function() end, breakMez = note('breakmez') }
        local bard  = { doBardStuff = note('bard') }
        local debuff = { check = note('debuff') }
        local buffs = { castMana = note('mana') }
        local comms = { announce = function(msg) log[#log + 1] = msg end }
        Util.init(s)
        Abilities.init(s, utils, cast, { eval = function(n) return n ~= 9 end }, mez, combat)
        Fight.init(s, utils, cast, heal, movement, bard, mez, debuff, buffs, comms, { check = note('merc') }, combat)
        if change then change() end
    end
    local function fight(role, change, dies)
        setup(role, change, dies)
        local ok, err = pcall(Fight.fight, 'test')
        eq(ok and 'ended' or err, 'ended', role .. ': the fight ends')
    end

    -- ── Not starting ─────────────────────────────────────────────────────────
    for label, change in pairs({
        ['no mob']              = function() s.combat.myTargetID = 0 end,
        ['nothing targeted']    = function() target = 0 end,
        ['no-combat zone']      = function() s.misc.dmz = true end,
        ['out of sight']        = function() mobs[MOB].hidden = true end,
        ['DPS paused']          = function() s.dps.paused = true end,
        ['running from a mob']  = function() avoid = true end,
        ['mezzed, on assist']   = function() mobs[MOB].mezzed = 5 end,
        ['above AssistAt']      = function() mobs[MOB].hp = 96 end,
        ['out of range']        = function() mobs[MOB].dist = 60 end,
        ['a corpse']            = function() mobs[MOB].type = 'Corpse' end,
    }) do
        fight('assist', change)
        no(s.combat.combatStart, label .. ': no fight')
        eq(did('dps') + did('stick 1'), 0, label .. ': no casts or attack')
    end
    fight('hunter', function() mobs[MOB].hidden = true end)
    eq(did('dps') > 0, true, 'hunter: fights without line of sight')
    fight('tank', function() mobs[MOB].mezzed = 5 end)
    eq(did('dps') > 0, true, 'the main assist wakes a mezzed mob')
    fight('tank', function() s.misc.dmz = true; MockMQ.set('TLO.Me.InInstance', true) end)
    eq(did('dps') > 0, true, 'no-combat zone: fights in an instance')
    local function pulling() s.pull.pulling = true; MockMQ.set('TLO.Me.X', 30) end
    fight('puller', pulling); eq(did('dps'), 0, 'puller: not on the way back to camp')
    fight('assist', pulling); eq(did('dps') > 0, true, 'only pullers wait for that')
    fight('assist', function() mobs[MOB].dist, mobs[MOB].reach = 60, 65 end)
    eq(did('dps') > 0, true, 'a big mob: in range from further away')
    fight('assist', function() mobs[MOB].dist = 28 end)
    eq(did('dps') > 0, true, 'the mob and the main assist in camp: in range')

    -- ── The first engage ─────────────────────────────────────────────────────
    fight('tank')
    yes(called('/echo  ATTACKING -> a mob <-'), 'engage: said once')
    eq(did('TANKING-> a mob <- ID:10'), 1, 'engage: a tank announces it')
    eq(did('stick 1') > 0, true, 'engage: walks up and attacks')
    yes(s.mez.mobFlag, 'engage: tanks look for blurred mobs')
    eq(did('mana'), 1, 'after the fight: mana items')
    fight('assist'); eq(did('TANKING-> a mob <- ID:10'), 0, 'engage: assists do not announce')
    no(s.mez.mobFlag, 'engage: nor look for blurred mobs')
    fight('pettank', function() s.hasPet = true end)
    eq(did('Pet is TANKING-> a mob <- ID:10'), 1, "engage: a pet tank's announcement")
    local function taunt() MockMQ.set('TLO.Me.Skill', function() return function() return 100 end end)
        MockMQ.set('TLO.Me.AbilityReady', function() return function() return true end end) end
    fight('tank', taunt); yes(called('/doability Taunt'), 'engage: a tank taunts')
    fight('assist', taunt); no(called('/doability Taunt'), 'engage: an assist does not')
    fight('assist', function() s.sitting = true end); yes(called('/stand'), 'engage: stands up')
    fight('assist', function() s.combat.meleeOn = false end)
    eq(did('stick 1'), 0, 'MeleeOn off: no attack')
    eq(did('dps') > 0, true, 'MeleeOn off: still casts')
    fight('assist', function() s.combat.autoFireOn = 1 end)
    eq(did('stick 1'), 0, 'AutoFire: no melee')
    yes(called('/autofire'), 'AutoFire: turned on')
    fight('assist', function() s.combat.autoFireOn = 1; MockMQ.set('TLO.Me.AutoFire', true) end)
    no(called('/autofire'), 'AutoFire: left on')
    fight('assist', function() s.movement.faceMobOn = 1 end)
    yes(MockMQ.cmdMatched('^/squelch /face fast nolook'), 'FaceMobOn 1: fast')
    fight('assist', function() s.movement.faceMobOn = 2 end)
    yes(MockMQ.cmdMatched('^/squelch /face nolook'), 'FaceMobOn 2: turns')
    fight('assist', function() s.movement.faceMobOn, s.combat.useMQ2Melee = 1, true end)
    no(MockMQ.cmdMatched('/face'), 'MQ2Melee does the facing')
    -- BeforeAttack
    local function before(...) local list = { ... }; return function() s.arrays.beforeArray = list; s.ready = { Boon = true, Bane = true } end end
    fight('assist', before('Boon', 'Bane|cond9', 'command:/dance|cond1'))
    yes(called('/echo ## Before Attack >> Boon <<'), 'before attack: used')
    no(called('/echo ## Before Attack >> Bane <<'), 'before attack: not with a false condition')
    eq(did('command:/dance'), 1, 'before attack: commands')
    fight('assist', function() before('Boon', 'Bane|cond1')(); mobs[MOB].hp = 99 end)
    yes(called('/echo ## Before Attack >> Bane <<'), 'above AssistAt: entries with a condition')
    no(called('/echo ## Before Attack >> Boon <<'), 'above AssistAt: not the others')

    -- ── Each round of the fight ──────────────────────────────────────────────
    fight('assist', nil, 6)
    for _, what in ipairs({ 'dps', 'heals', 'cures', 'mez', 'merc', 'bard' }) do
        eq(did(what) >= 3, true, 'every round: ' .. what)
    end
    eq(s.resetFrom, 'test_inner', 'the mob died: combat is reset')
    fight('assist', function() s.casting = 5; onTick = function(t) if t >= 6 then mobs[MOB], s.casting = nil, 0 end end end)
    eq(did('dps'), 0, 'while casting: nothing else is cast')
    fight('assist', function() s.casting = 5; s.session.iAmABard = true end, 6)
    eq(did('dps') > 0, true, 'a bard sings and still fights')
    fight('assist', function() s.combat.burnOn, s.combat.burnID = true, MOB end, 6)
    eq(did('burn'), 1, 'burn: once')
    fight('assist', function() s.combat.dpsOn = false end); eq(did('dps'), 0, 'DPSOn off: no casts')
    fight('assist', function() s.dpsResult = function() return 'tcnc' end end, 6)
    eq(did('dps') > 1 and did('heals') - did('dps'), 1, 'tcnc: starts the round again')
    fight('assist', function() s.dpsResult = function() s.combat.myTargetID = 0 end end)
    eq(s.resetFrom, 'test_afterCast', 'no mob left after a cast: over')
    fight('assist', function() s.debuff.on = 1 end); eq(did('debuff') > 0, true, 'DebuffOn: debuffs')
    fight('assist', function() s.debuff.on = 1; s.combat.dpsOn = false end)
    eq(did('debuff') > 0, true, 'DebuffOn: with DPSOn off too')
    fight('assist'); eq(did('debuff'), 0, 'DebuffOn 0: none')
    -- Leaving early
    local function during(change) return function() onTick = function(t) if t == 3 then change() end end end end
    for label, case in pairs({
        ['dead']       = { function() s.session.iAmDead = true end, 'test_died' },
        ['hovering']   = { function() MockMQ.set('TLO.Me.Hovering', true) end, 'test_died' },
        ['paused']     = { function() s.session.paused = true end },
        ['stopping']   = { function() s.terminate = true end },
        ['DPS paused'] = { function() s.dps.paused = true end, 'test_inner' },
        ['avoiding']   = { function() avoid = true end },
    }) do
        fight('assist', during(case[1]))
        eq(s.resetFrom, case[2], label .. ' in the fight: it ends')
    end
    fight('assist', during(function() mobs[ADD] = {}; s.combat.forcedTargetID = ADD end))
    eq(s.combat.myTargetID, ADD, 'a forced target ends the fight')
    fight('tank', during(function() mobs[ADD] = {}; s.combat.manualTargetMode = true; target = ADD end))
    eq(s.combat.myTargetID, ADD, 'manual target: clicking another mob ends the fight')
    -- Attack and stick
    fight('assist', function() MockMQ.set('TLO.Me.Combat', true) end)
    eq(did('stick 0') > 0, true, 'attacking without a stick: sticks again')
    fight('assist', function() mobs[ADD] = {}; target = ADD; mobs[ADD].hp = 50 end)
    yes(called('/squelch /target id 10'), 'on another mob: back to ours')
    -- The next mob with TargetSwitchingOn
    fight('tank', function()
        s.combat.targetSwitchingOn = true
        s.dpsResult = function() mobs[MOB] = nil; if tick < 5 then mobs[ADD] = {}; target = ADD end end
        combat.combatTargetCheck = function() s.combat.myTargetID = mobs[ADD] and ADD or 0 end
        onTick = function(t) if t >= 6 then mobs[ADD] = nil; target = 0 end end
    end)
    eq(did('dps') > 1, true, 'TargetSwitchingOn: the main assist goes on to the next mob')
    -- Offtank
    fight('offtank', function() mobs[TANK] = nil end); yes(called('/kactl ma Me tank group'), 'offtank: takes over when the MA is gone')
    fight('offtank'); no(called('/kactl ma Me tank group'), 'offtank: not before')
    -- Chain pulling
    fight('puller', function() s.pull.chainPull = 1; chain = function() log[#log + 1] = 'chain'; return 1 end end)
    eq(did('chain'), 1, 'chain pull: the next pull ends the fight')
    eq(did('dps'), 0, 'chain pull: before any cast')
    fight('puller', function() s.pull.chainPull = 1 end); eq(did('dps') > 0, true, 'chain pull: no other mob, so fight')

    -- ── CombatPet ────────────────────────────────────────────────────────────
    local function pet(change) return function() s.hasPet, s.pet.combatOn, s.pet.on = true, true, true; if change then change() end end end
    fight('assist', pet()); yes(called('/pet attack') and called('/pet swarm'), 'pet: attacks')
    for label, change in pairs({
        ['none']            = function() s.hasPet = false end,
        ['PetCombatOn off'] = function() s.pet.combatOn = false end,
        ['above PetAssistAt'] = function() s.pet.assistAt = 80 end,
        ['already fighting'] = function() s.petFights = true end,
        ['mezzed mob']      = function() s.session.iAmMA = true; mobs[MOB].mezzed = 5 end,
    }) do
        setup('assist', pet(change)); pcall(Fight.fight, 'test')
        no(called('/pet attack'), 'pet: stays, ' .. label)
    end
    setup('assist', pet(function() mobs[MOB].dist = 120 end)); Abilities.combatPet()
    no(called('/pet attack'), 'pet: too far'); yes(called('/pet follow'), 'pet: follows instead')
    setup('assist', pet(function() mobs[MOB].dist = 120; s.stance = 'FOLLOW' end)); Abilities.combatPet()
    no(called('/pet follow'), 'pet: told once')
    setup('pettank', pet(function() mobs[MOB].mezzed = 5 end)); Abilities.combatPet()
    eq(did('breakmez'), 1, 'pet tank: breaks the mez')
    setup('pettank', pet(function() s.movement.returnToCamp = true; MockMQ.set('TLO.Me.X', 50) end)); Abilities.combatPet()
    no(called('/pet attack'), 'pet tank with a camp: not away from it'); yes(called('/pet follow'), 'pet tank with a camp: follows')
    setup('pettank', pet(function() s.movement.returnToCamp = true end)); Abilities.combatPet()
    yes(called('/pet attack'), 'pet tank with a camp: attacks in it')
    setup('puller', pet(function() s.pull.pulling = true; s.ready = { ['Summon Companion'] = true }
        MockMQ.set('TLO.Me.Pet.Distance', 80) end)); Abilities.combatPet()
    eq(did('cast Summon Companion 3'), 1, 'pulling: calls a pet that is far away')

    -- ── AggroCheck ───────────────────────────────────────────────────────────
    local function aggro(entry, mine, second, change)
        setup('assist', function()
            local list = type(entry) == 'table' and entry or { entry }
            s.ready = { Jolt = true, Taunts = true, Fade = true }
            for i, e in ipairs(list) do s.combat.aggroArray[i] = { name = e, condNo = tonumber(e:match('|cond(%d+)')) } end
            MockMQ.set('TLO.Me.PctAggro', mine); MockMQ.set('TLO.Target.SecondaryPctAggro', second or 0)
        end)
        if change then change() end
        Abilities.aggroCheck()
        local out = {}
        for _, w in ipairs(log) do out[#out + 1] = w:match('^cast (.*)') end
        return table.concat(out, ',')
    end
    eq(aggro('Taunts|100|<', 90), 'Taunts 10', 'aggro <: below the level')
    eq(aggro('Taunts|100|<', 100), '', 'aggro <: not at it')
    eq(aggro('Jolt|80|>', 80), 'Jolt 10', 'aggro >: from the level up')
    eq(aggro('Jolt|80|>', 79), '', 'aggro >: not below it')
    eq(aggro('Taunts|180|<<', 100, 80), 'Taunts 10', 'aggro <<: the second one is close behind')
    eq(aggro('Taunts|180|<<', 100, 79), '', 'aggro <<: not when further behind')
    eq(aggro('Taunts|100|<<', 100, 0), '', 'aggro <<: nor without a second one')
    eq(aggro('Jolt|80', 90), '', 'aggro: an entry without a sign')
    eq(aggro('Other|80|>', 90), '', 'aggro: not ready')
    eq(aggro('Jolt|80|>|cond9', 90), '', 'aggro: false condition')
    eq(aggro('Jolt|80|>|Me', 90), 'Jolt 1', 'aggro: on me')
    eq(aggro('Jolt|80|>|MA', 90), 'Jolt 2', 'aggro: on the main assist')
    eq(aggro('Jolt|80|>|Pet', 90), '', 'aggro: on the pet, without one')
    eq(aggro('Taunts|100|<|INC', 90), '', 'aggro INC: not in melee range')
    eq(aggro('Taunts|100|<|INC', 90, 0, function() mobs[MOB].dist = 40 end), 'Taunts 10', 'aggro INC: on the way in')
    -- Feigning to drop aggro: stand up again after 2 seconds (mac Event_Timer)
    local function fade(how)
        return function()
            s.combat.aggroOn, s.combat.meleeOn, s.ready = true, false, { Fade = true }
            s.combat.aggroArray = { { name = 'Fade|80|>' } }
            MockMQ.set('TLO.Me.PctAggro', 100)
            s.onCast = function() s[how or 'feign'] = true; s.fadedAt = now; s.combat.aggroArray = {} end
        end
    end
    local realStand = MockMQ.cmd
    MockMQ.cmd = function(cmd) if cmd == '/stand' then s.stoodAt = now end; realStand(cmd) end
    fight('assist', fade(), 60)
    yes(called('/stand'), 'feign: stands up')
    eq(s.stoodAt - s.fadedAt >= 2 and s.stoodAt - s.fadedAt < 2.6, true, 'feign: after 2 seconds')
    eq(s.timers.aggroOff, 0, 'feign: the timer is cleared for the next one')
    eq(did('dps') > 2, true, 'feign: and fights on')
    fight('assist', fade('invis'), 60)
    yes(called('/makemevisible'), 'invisible: made visible')
    fight('assist', function() fade()(); onTick = function(t) if s.feign and t > 5 then s.session.paused = true end end end)
    no(called('/stand'), 'feign: paused by the user: stays down')
    fight('assist', function() s.timers.aggroOff, s.invis, s.combat.meleeOn = 50, true, false end)
    yes(called('/makemevisible'), 'an old timer does not keep a caster invisible')
    MockMQ.cmd = realStand
    eq(aggro({ 'Jolt|80|>', 'Fade|80|>' }, 90), 'Jolt 10', 'aggro: one cast at a time')
    eq(aggro({ 'Jolt|80|>', 'Fade|80|>' }, 90, 0, function() castResult = 'CAST_RESIST' end), 'Jolt 10,Fade 10',
        'aggro: a failed cast goes on to the next')
    eq(aggro('Jolt|80|>', 90, 0, function() mobs[MOB].type = 'Corpse' end), '', 'aggro: the mob is dead')

    rawset(os, 'clock', realClock)
    MockMQ.delay, MockMQ.doevents, MockMQ.cmd = realDelay, realEvents, realCmd
    for name, value in pairs(saved) do package.loaded[name] = value or nil end
end

return M
