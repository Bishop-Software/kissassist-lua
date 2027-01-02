-- tests/unit/test_targeting.lua
-- Who the main assist fights and who everyone else assists: Sub Assist (mac:748),
-- GetCombatTarget (mac:818), CombatTargetCheck (mac:1337), ValidateTarget (mac:948) and
-- the XTarget part of MobRadar (mac:7143), run together against a set of mobs (#488).
-- Forced targets are in test_forced_target.
local M = {}

function M.run(TH, MockMQ)
    TH.setSuite('test_targeting')
    local eq = TH.assert_eq
    local losCheck = '0'
    package.loaded['modules.core.config'] = { get = function(_, key, default)
        return key == 'LOSBeforeCombat' and losCheck or default
    end }
    local Util      = require('modules.combat.util')
    local Radar     = require('modules.combat.radar')
    local Targeting = require('modules.combat.targeting')

    local ME, TANK, PET = 1, 2, 3
    local state, s, target, mobs, groupMA, assistID, alerts
    local utils = { debug = function() end }

    local realCmd = MockMQ.cmd
    MockMQ.cmd = function(cmd)
        realCmd(cmd)
        local id = tonumber(cmd:match('/target id (%d+)'))
        if id and mobs[id] then target = id end
        if cmd:find('/target clear', 1, true) then target = 0 end
        if cmd == '/assist Tank' then target = assistID end
    end

    -- mobs: id -> { x = distance from camp, dist = from me (default x), slot = XTarget slot, ... }
    local function setup(role, list)
        MockMQ.reset()
        losCheck, target, groupMA, assistID, alerts = '0', 0, TANK, 0, 0
        mobs = list or {}
        mobs[ME], mobs[TANK] = { name = 'Me', type = 'PC', x = 0 }, { name = 'Tank', type = 'PC', x = 10 }
        local tank = role == 'tank'
        if tank then mobs[TANK] = nil end
        state = {
            session  = { role = role, iAmMA = tank, mainAssist = tank and 'Me' or 'Tank', mainAssistType = 'PC' },
            misc     = {}, mez = { on = 0 }, dps = {}, movement = { campX = 0, campY = 0, returnToCamp = false },
            pull     = { mobsToIgnore = 'null', mobsToIgnoreByID = 'null', ignore1 = 'null', min = 0, max = 0 },
            combat   = { meleeOn = true, dpsOn = false, meleeDistance = 50, mobCount = 0, aggroTargetID = '',
                         aggroTargetID2 = '0', myTargetID = 0, myTargetName = '', lastTargetID = 0, calledTargetID = 0,
                         lastCalledTargetID = 0, xSlotTotal = 5, xTSlot = 1, xTSlot2 = 0 },
        }
        s = state
        Util.init(state); Radar.init(state, utils); Targeting.init(state, utils, { mobRadar = Radar.mobRadar })

        local function spawn(id)
            local m = mobs[id]
            local function get(v) return function() if m then return v(m) end end end
            return setmetatable({
                ID = function() return m and id or 0 end, CleanName = get(function(t) return t.name or 'a mob' end),
                Type = get(function(t) return t.type or 'NPC' end), Distance = get(function(t) return t.dist or t.x end),
                X = get(function(t) return t.x end), Y = get(function() return 0 end), Z = get(function(t) return t.z or 0 end),
                Level = get(function(t) return t.level or 50 end), PctHPs = get(function(t) return t.hp or 100 end),
                Animation = get(function(t) return t.anim or 0 end), MaxRangeTo = get(function(t) return t.reach or 0 end),
                LineOfSight = get(function(t) return not t.hidden end),
                Master = { Type = get(function(t) return t.master end) },
                TargetType = function() return m and (m.slotType or 'Auto Hater') or '' end,
            }, { __call = function() return m and 'spawn' or nil end })
        end
        -- IDs that a spawn search finds, nearest first
        local function search(q)
            local out = {}
            for id, m in pairs(mobs) do
                local npc = (m.type or 'NPC') == 'NPC'
                local ok = npc
                if q:find('xtarhater', 1, true) then ok = m.slot ~= nil end
                if q:find(' named', 1, true) then ok = ok and m.named end
                if q:find('alert 4', 1, true) and not q:find('noalert', 1, true) then ok = ok and m.immune end
                local r = tonumber(q:match('radius (%d+)'))
                if r then ok = ok and (m.dist or m.x) <= r end
                if ok then out[#out + 1] = id end
            end
            table.sort(out, function(a, b) return (mobs[a].dist or mobs[a].x) < (mobs[b].dist or mobs[b].x) end)
            return out
        end
        MockMQ.set('TLO.Spawn', function(q)
            local id = tonumber(q:match('^id (%d+)'))
            if id then
                if q:find(' npc$') and mobs[id] and (mobs[id].type or 'NPC') ~= 'NPC' then id = 0 end
                if q:find(' group$') and not (mobs[id] and mobs[id].grouped) then id = 0 end
                return spawn(id)
            end
            local name = q:match('^=(.*)') or (s.grouped and q:match('^(%S+) PC group$'))
            if name then
                for i, m in pairs(mobs) do if m.name == name then return spawn(i) end end
                return spawn(0)
            end
            if q:find('group$') then return spawn(0) end
            return spawn(search(q)[1] or 0)
        end)
        MockMQ.set('TLO.NearestSpawn', function(n, q) return spawn(search(q)[n] or 0) end)
        MockMQ.set('TLO.SpawnCount', function(q)
            return function()
                local id = tonumber(q:match('^id (%d+) xtarhater'))
                if id then return mobs[id] and mobs[id].slot and 1 or 0 end
                if q:find('^pc name') then return q == 'pc name Tank' and 1 or 0 end
                if q:find('^notid') then return s.playersNear or 0 end
                return #search(q)
            end
        end)
        MockMQ.set('TLO.Alert', function() return { Size = function() return alerts end } end)
        MockMQ.set('TLO.Me.XTarget', function(n)
            for id, m in pairs(mobs) do if m.slot == n then return spawn(id) end end
            return setmetatable({ TargetType = function() return 'Auto Hater' end, ID = function() return 0 end,
                                  Type = function() return '' end }, {})
        end)
        for _, f in ipairs({ 'ID', 'CleanName', 'Type', 'Distance' }) do
            MockMQ.set('TLO.Target.' .. f, function() return spawn(target)[f]() end)
        end
        MockMQ.set('TLO.Target.Master.Type', function() return spawn(target).Master.Type() end)
        MockMQ.set('TLO.Target.Charmed', function() return mobs[target] and mobs[target].charmed end)
        MockMQ.set('TLO.Target.Mezzed.ID', function() return mobs[target] and mobs[target].mezzed end)
        MockMQ.set('TLO.Me.ID', ME)
        MockMQ.set('TLO.Me.CleanName', 'Me')
        MockMQ.set('TLO.Group.MainAssist.ID', function() return groupMA end)
        MockMQ.set('TLO.Group.Member', function(n) return { Index = function() return n == 'Tank' and s.grouped or nil end } end)
        MockMQ.set('TLO.Me.GroupAssistTarget.ID', function() return assistID end)
    end

    -- ── MobRadar: what counts as a mob in the fight ──────────────────────────
    local function radar(list, change)
        setup('tank', list)
        if change then change() end
        Radar.mobRadar('los', 50)
        return s.combat.mobCount .. ' ' .. s.combat.aggroTargetID
    end
    eq(radar({}), '0 ', 'radar: nothing')
    eq(radar({ [10] = { x = 40, slot = 2 }, [11] = { x = 20, slot = 3 } }), '2 11', 'radar: two haters, the closest has aggro')
    eq(radar({ [10] = { x = 60, slot = 2 } }), '0 ', 'radar: a hater out of range')
    eq(radar({ [10] = { x = 60, slot = 1 } }), '1 10', 'radar: but the one in our own slot counts from anywhere')
    eq(radar({ [10] = { x = 20, z = 60, slot = 2 } }), '0 ', 'radar: too far above')
    eq(radar({ [10] = { x = 20, type = 'Corpse', slot = 2 } }), '0 ', 'radar: a corpse')
    eq(radar({ [10] = { x = 20, slot = 2, slotType = 'Specific PC' } }), '0 ', 'radar: other XTarget slot types')
    eq(radar({ [10] = { x = 20, hidden = true, slot = 2 } }), '1 10', 'radar: out of sight counts')
    eq(radar({ [10] = { x = 20, hidden = true, slot = 2 } }, function() losCheck = '1' end), '0 ', 'radar: unless LOSBeforeCombat is on')
    eq(radar({ [10] = { x = 20 } }), '0 ', 'radar: a mob that is not on XTarget')
    eq(radar({ [10] = { x = 20 } }, function() MockMQ.set('TLO.Me.Combat', true) end), '1 10', 'radar: unless we are attacking')
    eq(radar({ [10] = { x = 20 }, [11] = { x = 30 } }, function() MockMQ.set('TLO.Me.Combat', true); target = 11 end), '1 11',
        'radar: then our target first')
    local function diedToMob(inInstance)
        return function()
            s.misc.dmz, s.combat.mobCount, s.combat.aggroTargetID = true, 3, '99'
            MockMQ.set('TLO.Me.InInstance', inInstance)
        end
    end
    eq(radar({}, diedToMob(false)), '0 ', 'radar: a no-fight zone forgets the mob that killed me')
    eq(radar({ [10] = { x = 20, slot = 2 } }, diedToMob(true)), '1 10', 'radar: an instance of one is scanned')
    MockMQ.set('TLO.Me.InInstance', false)

    -- ── ValidateTarget ───────────────────────────────────────────────────────
    local function valid(mob, change, role)
        mob.x = mob.x or 20
        setup(role or 'assist', { [10] = mob })
        target = 10
        if change then change() end
        local ok = Radar.validateTarget()
        eq(s.combat.validTarget, ok, 'validTarget matches the result')
        eq(Radar.validateTarget(10), ok, 'the same when asked by ID')
        return ok
    end
    eq(valid({}), true, 'valid: an NPC')
    setup('assist'); eq(Radar.validateTarget(), false, 'valid: no target')
    for _, t in ipairs({ 'Corpse', 'Mercenary', 'Mount', 'Chest', 'Campfire', 'PC' }) do
        eq(valid({ type = t }), false, 'valid: not a ' .. t)
    end
    eq(valid({ type = 'Pet', master = 'PC' }), false, "valid: not a player's pet")
    eq(valid({ type = 'Pet', master = 'NPC' }), true, "valid: a mob's pet")
    eq(valid({ charmed = true }), false, 'valid: not a charmed mob')
    eq(valid({ name = 'Eye of Tank' }), false, "valid: not a player's Eye of Zomm")
    local function ignored() s.pull.mobsToIgnore = 'a rat,A Mob' end
    eq(valid({}, ignored), false, 'valid: not one on MobsToIgnore')
    eq(valid({ slot = 3 }, ignored), true, 'valid: unless it is on XTarget')
    eq(valid({ slot = 3, slotType = 'Group Assist Target' }, ignored), true, 'valid: in any kind of slot')
    eq(valid({ name = 'a mob guard' }, ignored), true, 'valid: only the full name counts')
    eq(valid({}, function() s.pull.mobsToIgnoreByID = '|10|' end), false, 'valid: not one ignored by ID')
    eq(valid({}, function() s.pull.ignore1 = '|10|' end), true, 'valid: the pull ignore list only counts...')
    eq(valid({}, function() s.pull.ignore1, s.pull.pulling = '|10|', true end), false, '...while pulling (mac:994)')
    eq(valid({}, function() s.pull.pulling, s.playersNear = true, 1 end), false, 'pulling: players next to it')
    eq(valid({ level = 61 }, function() s.pull.pulling, s.pull.max = true, 60 end), false, 'pulling: above PullLevel')
    eq(valid({ level = 61 }, function() s.pull.max = 60 end), true, 'not pulling: any level')
    eq(valid({}, nil, 'tank'), true, 'tank without a group')
    local function grouped() s.grouped = true end
    eq(valid({}, grouped, 'tank'), false, 'tank in a group: only mobs on XTarget')
    eq(valid({ slot = 1 }, grouped, 'tank'), true, 'tank in a group: a mob on XTarget')
    eq(valid({}, function() grouped(); s.combat.xSlotTotal = -1 end, 'tank'), true, 'tank in a group: more mobs than XTarget slots')
    -- Tank roles with a camp: only mobs within MeleeDistance of it, or the mob's own reach
    local function camp() s.movement.returnToCamp = true end
    eq(valid({ x = 51, slot = 1 }, camp, 'pullertank'), false, 'camp: too far from it')
    eq(valid({ x = 51, slot = 1, reach = 60 }, camp, 'pullertank'), true, 'camp: a big mob that reaches us')
    eq(valid({ x = 51, slot = 1 }, camp), true, 'camp: only tank roles care')
    eq(valid({ x = 51, slot = 1 }, function() camp(); s.pull.pulling = true end, 'pullertank'), true, 'camp: not while pulling')

    -- ── GetCombatTarget: the main assist's pick ──────────────────────────────
    local function pick(list, change, role)
        setup(role or 'tank', list)
        if change then change() end
        Targeting.getCombatTarget()
        return s.combat.myTargetID
    end
    eq(pick({}), 0, 'pick: nothing to fight')
    eq(pick({ [10] = { x = 20, slot = 1 } }), 10, 'pick: a single mob')
    eq(s.combat.myTargetName .. s.combat.lastTargetID, 'a mob10', 'pick: remembered with its name')
    eq(pick({ [10] = { x = 20, slot = 1 }, [11] = { x = 10, slot = 2 } }), 11, 'pick: the closest of two')
    eq(pick({ [10] = { x = 20, slot = 1, named = true }, [11] = { x = 10, slot = 2 } }), 10, 'pick: a named first')
    eq(pick({ [10] = { x = 20, slot = 1, immune = true }, [11] = { x = 10, slot = 2 } }, function() alerts = 1 end), 10,
        'pick: then a mez-immune one')
    eq(pick({ [10] = { x = 20, slot = 1 }, [11] = { x = 10, slot = 2 }, [12] = { x = 90, immune = true } },
        function() alerts = 3 end), 11, 'pick: a mez-immune mob elsewhere in the zone changes nothing')
    eq(pick({ [10] = { x = 20, slot = 1 }, [11] = { x = 30, slot = 2, immune = true, type = 'Corpse' }, [12] = { x = 25, slot = 3 } },
        function() alerts = 1 end), 10, 'pick: nor does a mez-immune corpse')
    eq(pick({ [10] = { x = 20, slot = 1, hp = 40 }, [11] = { x = 10, slot = 2 } }), 10, 'pick: the most hurt before the closest')
    eq(pick({ [10] = { x = 60, slot = 1, hp = 40 }, [11] = { x = 10, slot = 2 }, [12] = { x = 15, slot = 3 } }), 11,
        'pick: unless it is out of melee range')
    eq(pick({ [10] = { x = 60, dist = 20, slot = 1, hp = 40 }, [11] = { x = 10, slot = 2 } }, camp), 11,
        'pick: with a camp, range is measured from the camp')
    local function levels(anim) return { [10] = { x = 20, slot = 1, level = 60 }, [11] = { x = 10, slot = 2, anim = anim } } end
    eq(pick(levels(26)), 10, 'pick: a higher level when the closest is mezzed (animation 26)')
    eq(pick(levels(0)), 11, 'pick: not when it is up and fighting')
    eq(pick({ [10] = { x = 60, slot = 1 }, [11] = { x = 70, slot = 2 } }, function() s.combat.xTSlot2 = 2 end), 0,
        'pick: two mobs on the way in, none close: wait')
    eq(pick({ [10] = { x = 20, slot = 1 } }, function() target = ME end), 10, 'pick: lets go of itself first')
    TH.assert_true(MockMQ.cmdCalled('/squelch /target clear'), 'pick: by clearing the target')
    eq(pick({ [10] = { x = 20, slot = 1, type = 'Pet', master = 'PC' } }, function() s.combat.myTargetID = 99 end), 0,
        'pick: an invalid mob clears the old pick')
    -- Who may pick
    eq(pick({ [10] = { x = 20, slot = 1 } }, nil, 'assist'), 0, 'pick: not an assist')
    eq(pick({ [10] = { x = 20, slot = 1 } }, nil, 'offtank'), 0, 'pick: not an offtank with the MA here')
    eq(pick({ [10] = { x = 20, slot = 1 } }, function() mobs[TANK] = nil end, 'offtank'), 10, 'pick: an offtank whose MA is gone')
    -- A mob that lost its aggro to a mez (mac:910)
    local function blurred(mezzed)
        return pick({ [10] = { x = 20, mezzed = mezzed } }, function() s.mez.mobFlag = true end)
    end
    eq(blurred(5), 10, 'pick: a mezzed mob in camp that is off XTarget')
    eq(s.combat.aggroTargetID2, '10', 'pick: and it is remembered')
    eq(blurred(nil), 0, 'pick: not one that is just standing there')
    TH.assert_true(MockMQ.cmdCalled('/squelch /alert add 3 id 10'), 'pick: which is skipped from then on')

    -- When neither the MA's pick nor an assist happens
    for label, change in pairs({
        ['no melee, DPS or mez'] = function() s.combat.meleeOn = false end,
        ['DPS paused']           = function() s.dps.paused = true end,
        ['hovering']             = function() MockMQ.set('TLO.Me.Hovering', true) end,
        ['no-combat zone']       = function() s.misc.dmz = true end,
    }) do
        eq(pick({ [10] = { x = 20, slot = 1 } }, change), 0, label .. ': no pick')
        setup('assist', { [10] = { x = 20, slot = 1 } }); assistID = 10; change(); Targeting.assist()
        eq(s.combat.myTargetID, 0, label .. ': no assist')
    end
    local function manual() s.combat.manualTargetMode, s.combat.myTargetID = true, 11 end
    eq(pick({ [10] = { x = 10, slot = 1 }, [11] = { x = 30, slot = 2 } }, manual), 11, 'manual target: kept while it lives')
    eq(pick({ [10] = { x = 10, slot = 1 } }, manual), 10, 'manual target: gone, so pick again')
    eq(pick({ [10] = { x = 10, slot = 1 } }, function() s.pull.pulled, s.combat.myTargetID = true, 11 end), 11,
        "pick: a pulled mob isn't swapped")

    -- ── Assist: everyone else ────────────────────────────────────────────────
    local function assist(list, change, role)
        setup(role or 'assist', list)
        if change then change() end
        local result = Targeting.assist()
        return s.combat.myTargetID, result
    end
    local function two() return { [10] = { x = 20, slot = 1 }, [11] = { x = 10, slot = 2 } } end
    eq(assist(two(), function() assistID = 10 end), 10, "assist: the group MA's target, not the closest")
    eq(assist(two(), function() target, s.combat.myTargetID = 11, 11 end), 0, 'assist: the group MA has no target: drop ours')
    eq(assist(two(), function() groupMA, assistID = 0, 10 end), 10, 'assist: an MA outside the group, with /assist')
    TH.assert_true(MockMQ.cmdCalled('/assist Tank'), 'assist: by name')
    eq(assist({}, function() assistID = 10 end), 0, 'assist: nothing to fight')
    eq(assist({ [10] = { x = 20, slot = 1 } }, function() assistID = TANK end), 0, "assist: not onto a player")
    -- XTarAutoSet: keep the outside MA's mob on our slot
    eq(assist({ [10] = { x = 20, slot = 2 } }, function() groupMA, assistID, s.combat.xTarAutoSet = 0, 10, true end), 10,
        'assist: XTarAutoSet')
    TH.assert_true(MockMQ.cmdCalled('/xtarget set 1 currenttarget'), 'assist: puts the mob on our slot')
    -- MA far away (mac:779)
    local function far() mobs[TANK].x, assistID = 250, 10 end
    eq(select(2, assist(two(), far, 'offtank')), 'switch', 'MA over 200 away: an offtank takes over')
    eq(assist(two(), far), 11, 'MA over 200 away: others fight what is on them')

    -- ── CombatTargetCheck: during a fight ────────────────────────────────────
    -- MA is the group's; we fight 10
    local function check(role, change, flag)
        setup(role, two())
        s.combat.myTargetID, target = 10, 10
        if role == 'tank' then groupMA = ME end
        change()
        Targeting.combatTargetCheck(flag)
        return s.combat.myTargetID
    end
    eq(check('assist', function() assistID = 10 end), 10, 'check: same target as the MA')
    eq(check('assist', function() assistID = 11 end, 1), 11, 'check: the MA switched')
    eq(target, 11, 'check: and so do we')
    eq(check('assist', function() assistID = 11 end, 0), 11, 'check: switched without targeting it')
    eq(target, 10, 'check: when only asked to look')
    eq(check('assist', function() assistID = TANK end, 1), 10, 'check: the MA targets a player: stay')
    eq(check('assist', function() assistID = 0 end, 1), 10, 'check: the MA has no target: stay')
    eq(check('assist', function() assistID, s.combat.targetSwitchingOn = 11, true end, 1), 10, 'check: TargetSwitchingOn on an assist: stay')
    eq(check('assist', function() assistID, s.dps.paused = 11, true end, 1), 10, 'check: DPS paused')
    eq(check('assist', function() assistID, s.dps.paused = 11, true end, 2), 11, 'check: unless forced')
    eq(check('assist', function() assistID, s.combat.manualTargetMode = 11, true end, 1), 10, 'check: manual target')
    eq(check('assist', function() mobs[10].type = 'Corpse' end, 1), 0, 'check: our mob died')
    eq(s.combat.lastTargetID, 10, 'check: which is remembered')
    eq(check('assist', function() groupMA, s.combat.calledTargetID = 0, 11 end, 1), 11, 'check: a called target from an MA outside the group')
    eq(s.combat.calledTargetID, 0, 'check: called once')
    -- The pet follows with PetTargetSwitch
    local function pet() assistID, s.combat.petTargetSwitch = 11, true; MockMQ.set('TLO.Me.Pet.ID', PET); MockMQ.set('TLO.Pet.Combat', true) end
    check('assist', pet, 1)
    TH.assert_true(MockMQ.cmdCalled('/pet attack'), 'check: the pet switches too')
    -- The MA itself
    eq(check('tank', function() target = 11 end, 1), 10, 'MA: TargetSwitchingOn off: back to its mob')
    eq(target, 10, 'MA: targeted again')
    local function switching() target, s.combat.targetSwitchingOn = 11, true end
    eq(check('tank', switching, 1), 11, 'MA: TargetSwitchingOn: the mob it clicked')
    TH.assert_true(MockMQ.cmdMatched('TANKING%-> a mob <%- ID:11'), 'MA: announced')
    eq(check('tank', function() switching(); mobs[11].type = 'PC' end, 1), 10, 'MA: clicking a player changes nothing')
    eq(check('tank', function() switching(); mobs[11].type, mobs[11].master = 'Pet', 'PC' end, 1), 10, "MA: nor a player's pet")

    MockMQ.cmd = realCmd
end

return M
