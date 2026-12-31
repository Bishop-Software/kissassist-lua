-- tests/unit/test_pull_wait_for_mob.lua
-- Sub WaitForMob (mac:10469): back in camp, how long the puller waits for the mob it
-- pulled, for each role (#488). The mob walks 50 closer at every wait of the loop.
local M = {}

function M.run(TH, MockMQ)
    TH.setSuite('test_pull_wait_for_mob')
    local eq = TH.assert_eq
    MockMQ.reset()
    MockMQ.set('parse:*default*', '0')
    local realGotHit, realMerc = package.loaded['modules.movement.gothit'], package.loaded['modules.merc']
    package.loaded['modules.movement.gothit'] = { respond = function() end }
    local mercSent
    package.loaded['modules.merc'] = { check = function() mercSent = mercSent + 1 end }

    local Pull    = require('modules.pull')
    local Execute = require('modules.pull.execute')
    local MOB, TANK, ME, PET = 50, 2, 1, 3
    local state = {
        session  = { role = 'puller', infoFileName = '', zoneName = '', mainAssist = 'Tank' },
        pull     = {}, timers = {}, heal = {}, pet = { attackRange = 60 }, dps = {}, misc = {}, merc = {},
        combat   = { aggroTargetID = '', xTSlot = 1, xTSlot2 = 2, mobCount = 1, myTargetID = 0 },
        movement = { campX = 0, campY = 0, campRadius = 30 },
    }
    local petAttacks, mobDist, tankDist, xt, targetID, waits, petDist, targetOfMob, onWait
    local combat = {
        combatTargetCheck = function() state.combat.myTargetID = targetID end,
        mobRadar = function() end, isSpawnNamed = function() return false end,
        combatPet = function() petAttacks = petAttacks + 1 end,
    }
    local utils = { debug = function() end, zoneIniGet = function() return nil end,
                    pullAggroID = function() return xt[1] or 0 end }
    Pull.init(state, utils, nil, nil, combat)
    local pullerRoleOff
    Pull.mercPullerRole = function(on) if not on then pullerRoleOff = true end end

    -- A mob 200 away that is after us and heading for camp
    local function setup(role)
        MockMQ.reset()
        mobDist, tankDist, targetID, waits, petDist, targetOfMob, onWait = 200, 0, MOB, 0, 0, ME, nil
        petAttacks, mercSent, pullerRoleOff, xt = 0, 0, false, { MOB }
        state.session = { role = role, mainAssist = 'Tank', paused = false, hold = false }
        state.combat  = { aggroTargetID = '', xTSlot = 1, xTSlot2 = 2, mobCount = 1, myTargetID = 0, meleeDistance = 30 }
        state.merc    = { on = 0, assisting = 0 }
        state.movement = { campX = 0, campY = 0, campRadius = 30, faceMobOn = 0 }
        local p = state.pull
        p.pulled, p.pulling, p.chainPull, p.maxZRange, p.ignore1 = true, true, 0, 50, 'null'
        MockMQ.set('TLO.Target.ID', function() return targetID end)
        MockMQ.set('TLO.Me.ID', ME)
        MockMQ.set('TLO.Me.X', 0); MockMQ.set('TLO.Me.Y', 0)
        MockMQ.set('TLO.Me.TargetOfTarget.ID', function() return targetOfMob end)
        MockMQ.set('TLO.Me.XTarget', function(n) return { ID = function() return xt[n] or 0 end } end)
        MockMQ.set('TLO.Me.Pet.ID', PET)
        MockMQ.set('TLO.Me.Pet.X', function() return petDist end)
        MockMQ.set('TLO.Me.Pet.Y', 0)
        MockMQ.set('TLO.Spawn', function(q)
            local x = q == '=Tank' and tankDist or q == 'id ' .. MOB and mobDist or nil
            return setmetatable({ X = function() return x end, Y = function() return 0 end },
                { __call = function() return x and 'spawn' or nil end })
        end)
        MockMQ.set('TLO.SpawnCount', function(q)
            local x, r = tonumber(q:match('loc (%S+)')), tonumber(q:match('radius (%d+)'))
            return function() return x and xt[1] and math.abs(mobDist - x) <= r and 1 or 0 end
        end)
        MockMQ.set('TLO.NearestSpawn', function() return { ID = function() return MOB end } end)
    end
    local realDelay = MockMQ.delay
    MockMQ.delay = function(ms)
        if ms ~= 500 then return end
        waits, mobDist = waits + 1, mobDist - 50
        if onWait then onWait(waits) end
        assert(waits < 100, 'the wait never ends')
    end
    local function run() Execute._waitForMob(); return waits end

    -- 1. Nothing to wait for
    for _, role in ipairs({ 'hunter', 'hunterpettank' }) do
        setup(role); eq(run(), 0, role .. ': fights where the mob is')
    end
    setup('puller'); state.pull.pulled = false
    eq(run(), 0, 'nothing pulled')
    setup('puller'); state.dps.paused = true
    eq(run(), 0, 'DPS paused'); state.dps.paused = false
    setup('puller'); state.session.hold = true
    eq(run(), 0, 'holding')
    eq(state.pull.pulled, true, 'holding: the pull is not reset')

    -- 2. pullertank: until the mob is within MeleeDistance of camp (200, 150, 100, 50, 0)
    setup('pullertank')
    eq(run(), 4, 'pullertank: waits for the mob to reach camp')
    eq(state.combat.myTargetID, MOB, 'and keeps it as the target')
    eq(state.pull.pulled, true, 'the pull is kept for the fight')
    eq(state.pull.waitingForMob, false, 'no longer waiting')

    -- 3. puller: camp, or within 20 of the MA
    setup('puller')
    eq(run(), 4, 'puller: the mob reached camp')
    setup('puller'); tankDist = 100
    eq(run(), 2, 'puller: the mob reached the MA, away from camp')
    setup('puller'); state.merc.on = 1; MockMQ.set('TLO.Mercenary.State', 'ACTIVE')
    run()
    eq(mercSent, 1, 'the merc is sent in once, when the mob arrives (mac:10525)')
    TH.assert_true(pullerRoleOff, 'and the group Puller role is handed back')

    -- 4. Aggro lost, or no arrival: ignore the mob and start over (mac:10508)
    setup('puller'); onWait = function(n) if n == 2 then xt = {} end end
    eq(run(), 2, 'aggro lost on the way')
    eq(state.pull.ignore1, '|50|', 'the mob goes on the pull ignore list')
    eq(state.pull.pulled, false, 'and the pull is reset')
    TH.assert_true(MockMQ.cmdCalled('/squelch /target clear'), 'target cleared')
    local realClock, now = os.clock, 0
    setup('puller'); onWait = function() mobDist, now = 200, now + 10 end
    os.clock = function() return now end  -- luacheck: ignore 122
    local n = run()
    os.clock = realClock                  -- luacheck: ignore 122
    eq(n, 5, 'a mob that never arrives: gives up after 45 s')
    eq(state.pull.ignore1, '|50|', 'and ignores it')
    setup('pullertank'); onWait = function() state.pull.gotHitEndWait = true end
    eq(run(), 1, 'hit while waiting: the wait ends (mac:11075)')

    -- 5. Several mobs: stop waiting, unless chain pulling
    setup('puller'); state.combat.mobCount = 2
    eq(run(), 0, 'two mobs in camp')
    eq(state.pull.pulled, false, 'two mobs: the pull is reset')

    -- 6. Chain pulling: until the mob is within 20 of the MA, or stops chasing us
    setup('puller'); state.pull.chainPull = 1
    eq(run(), 4, 'chain: waits until the mob is at the MA')
    eq(state.pull.lastMobPullID, MOB, 'chain: remembers the mob')
    setup('puller'); state.pull.chainPull = 1; onWait = function(i) if i == 2 then targetOfMob = TANK end end
    eq(run(), 2, 'chain: the tank has it')
    setup('puller'); state.pull.chainPull = 1; onWait = function() xt[2] = 60 end
    eq(run(), 1, 'chain: a second mob came along')
    eq(state.pull.pulled, false, 'chain: the pull is reset')

    -- 7. pullerpettank: the pet comes back, then attacks within PetAttackRange of camp
    setup('pullerpettank')
    eq(run(), 3, 'pullerpettank: until the mob is within PetAttackRange (60)')
    eq(petAttacks, 1, 'the pet is sent in')
    TH.assert_false(MockMQ.cmdCalled('/pet back off'), 'a pet in camp is left alone')
    setup('pullerpettank'); petDist = 90
    run()
    TH.assert_true(MockMQ.cmdCalled('/pet back off') and MockMQ.cmdCalled('/pet follow'), 'a pet away from camp is called back')
    setup('pullerpettank'); MockMQ.set('TLO.Pet.Combat', true)
    run()
    eq(petAttacks, 0, 'a pet that is already fighting is not sent again')

    -- 8. Another mob than the target came: target that one (mac:10481)
    setup('pullertank'); xt[1] = 77
    run()
    TH.assert_true(MockMQ.cmdCalled('/squelch /target id 77'), 'the mob with aggro is targeted')

    -- 9. FaceMobOn
    for mode, cmd in pairs({ '/face fast nolook', '/face nolook' }) do
        setup('pullertank'); state.movement.faceMobOn = mode; MockMQ.set('TLO.Me.Standing', true)
        run()
        TH.assert_true(MockMQ.cmdCalled(cmd), 'FaceMobOn=' .. mode)
    end

    MockMQ.delay = realDelay
    package.loaded['modules.movement.gothit'], package.loaded['modules.merc'] = realGotHit, realMerc
end

return M
