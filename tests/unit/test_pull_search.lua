-- tests/unit/test_pull_search.lua
-- Sub PullValidate (mac:9443-9567) and Sub FindMobToPull with its scans (mac:8945-9304):
-- which mob gets pulled, and when nothing is (#488).
local M = {}

function M.run(TH, MockMQ)
    TH.setSuite('test_pull_search')
    local eq = TH.assert_eq
    MockMQ.reset()
    MockMQ.set('parse:*default*', '0')
    local Pull = require('modules.pull')

    local ME, TANK = 1, 2
    local mobs
    local state = {
        session  = { role = 'puller', infoFileName = '', zoneName = '', mainAssist = 'Tank' },
        pull     = {}, timers = {}, heal = { medOn = false }, pet = {}, dps = {}, misc = {}, cast = {},
        combat   = { aggroTargetID = '', xTSlot = 1, xTSlot2 = 2, mobCount = 0, myTargetID = 0 },
        movement = { campX = 0, campY = 0, campRadius = 30 },
    }
    Pull.init(state, { debug = function() end, zoneIniGet = function() return nil end },
        nil, nil, { isSpawnNamed = function(id) return mobs[id].named or false end })
    Pull.rangeSet      = function() end
    local chainBusy    = false
    Pull.chainPullBusy = function() return chainBusy end

    local targetID, xt, pcsNear, buffs
    local p = state.pull

    -- A puller at camp. mobs: id -> { name, dist (from camp and you), and what differs from a
    -- healthy level 50 in line of sight with a path as long as its distance }
    local function setup(list)
        MockMQ.reset()
        mobs, targetID, xt, pcsNear, buffs, chainBusy = list or {}, 0, {}, {}, {}, false
        state.session.role = 'puller'
        state.combat = { aggroTargetID = '', xTSlot = 1, xTSlot2 = 2, mobCount = 0, myTargetID = 0, meleeDistance = 30 }
        state.movement = { campX = 0, campY = 0, campRadius = 30 }
        state.heal, state.dps, state.misc, state.cast = {}, {}, {}, { failCounter = 1 }
        state.timers = { spam = math.huge, pullAlert = math.huge }
        for k, v in pairs({
            mobsToPull = 'all', mobsToPullFirst = 'all', mobsToIgnore = 'null', mobsToIgnoreByID = 'null',
            ignore1 = 'null', pullLocsOn = false, moveUse = 'nav', maxRadius = 350, maxZRange = 50, maxCount = 500,
            min = 1, max = 200, pullArcWidth = 0, searchType = '', chainPull = 0, lastMobPullID = 0, mob = 0,
            pulling = false, pulled = false, hold = false, pauseHold = false, watchHold = false,
        }) do p[k] = v end

        local function spawn(id)
            local m = mobs[id]
            if id == TANK then m = { name = 'Tank', dist = state.tankDist or 0 } end
            local t = { ID = function() return m and id or 0 end }
            if m then
                t.CleanName, t.Level = function() return m.name end, function() return m.level or 50 end
                t.X, t.Y = function() return m.dist end, function() return 0 end
                t.Distance, t.PctHPs = function() return m.dist end, function() return m.hp or 100 end
                t.LineOfSight, t.Named = function() return not m.hidden end, function() return false end
                t.Type = function() return 'NPC' end
            else
                t.Distance, t.Type, t.CleanName = function() end, function() end, function() end
            end
            return setmetatable(t, { __call = function() return m and m.name or nil end })
        end
        -- Mobs that a search finds, nearest first
        local function search(q)
            local radius, out = tonumber(q:match('radius (%d+)')), {}
            local name = q:match('^(.-)%s*npc')
            for id, m in pairs(mobs) do
                if m.dist <= radius and (name == '' or m.name:lower():find(name:lower(), 1, true))
                        and not (q:find('npc los') and m.hidden) then out[#out + 1] = id end
            end
            table.sort(out, function(a, b) return mobs[a].dist < mobs[b].dist end)
            return out
        end
        MockMQ.set('TLO.Spawn', function(q)
            return spawn(q == '=Tank' and TANK or tonumber(q:match('^id (%d+)')) or 0)
        end)
        MockMQ.set('TLO.SpawnCount', function(q)
            return function()
                if q:find('^notid') then return pcsNear[tonumber(q:match('loc (%S+)'))] and 1 or 0 end
                if q:find('^pc name') then return q == 'pc name Bob' and 1 or 0 end
                return #search(q)
            end
        end)
        MockMQ.set('TLO.NearestSpawn', function(q)
            local n, rest = q:match('^(%d+), (.*)$')
            return spawn(search(rest)[tonumber(n)] or 0)
        end)
        MockMQ.set('TLO.Navigation.PathLength', function(q)
            local m = mobs[tonumber(q:match('%d+'))]
            return function() return m and (m.path or m.dist) end
        end)
        MockMQ.set('TLO.Me.ID', ME)
        MockMQ.set('TLO.Me.XTarget', function(n) return { ID = function() return xt[n] or 0 end } end)
        MockMQ.set('TLO.Me.Buff', function(n) return { ID = function() return buffs[n] end } end)
        MockMQ.set('TLO.Target.ID', function() return targetID end)
        MockMQ.set('TLO.Target.PctHPs', function() return mobs[targetID] and (mobs[targetID].realHP or mobs[targetID].hp or 100) end)
    end
    local realCmd = MockMQ.cmd
    MockMQ.cmd = function(s)
        realCmd(s)
        targetID = tonumber(s:match('^/target id (%d+)')) or targetID
    end

    -- ── PullValidate: one mob ────────────────────────────────────────────────
    local function valid(mob, change, flag)
        setup({ [10] = mob })
        if change then change() end
        return Pull.pullValidate(10, flag or 1)
    end
    local function gnoll(t) t = t or {}; t.name, t.dist = t.name or 'a gnoll', t.dist or 100; return t end

    eq(valid(gnoll()), true, 'an ordinary mob')
    setup({}); eq(Pull.pullValidate(10, 1), false, 'a mob that is gone')

    -- names
    eq(valid(gnoll(), function() p.mobsToPull = 'a gnoll,an orc' end), true, 'on MobsToPull')
    eq(valid(gnoll(), function() p.mobsToPull = 'an orc' end), false, 'not on MobsToPull')
    eq(valid(gnoll(), function() p.mobsToPull, p.mobsToPullFirst = 'an orc', 'a gnoll' end), true, 'on MobsToPullFirst only')
    eq(valid(gnoll(), function() p.mobsToIgnore = 'a gnoll' end), false, 'on MobsToIgnore')
    eq(valid(gnoll(), function() p.mobsToIgnoreByID = '|10|' end), false, 'ignored by ID')
    eq(valid(gnoll(), function() p.mobsToIgnoreByID = '|110|' end), true, 'another ID that ends the same')
    eq(valid(gnoll(), function() p.ignore1 = '|10|' end), false, 'on the pull ignore list')
    eq(valid(gnoll({ name = 'Eye of Bob' })), false, "a player's Eye of Zomm")
    eq(valid(gnoll({ name = 'Eye of Nobody' })), true, 'an eye without a player of that name')

    -- range, path, sight
    eq(valid(gnoll({ dist = 350 })), true, 'at MaxRadius')
    eq(valid(gnoll({ dist = 351 })), false, 'beyond MaxRadius')
    eq(valid(gnoll({ path = -1 })), false, 'nav: no path')
    eq(valid(gnoll({ hidden = true })), true, 'nav: out of sight is fine')
    eq(valid(gnoll({ hidden = true }), function() p.moveUse = 'los' end), false, 'los: out of sight')
    eq(valid(gnoll({ path = -1 }), function() p.moveUse = 'los' end), true, 'los: needs no path')

    -- level
    for _, c in ipairs({ { 44, false }, { 45, true }, { 55, true }, { 56, false } }) do
        eq(valid(gnoll({ level = c[1] }), function() p.min, p.max = 45, 55 end), c[2], 'PullLevel 45-55, level ' .. c[1])
    end

    -- other players next to it, only once a pull is under way (mac:9535)
    eq(valid(gnoll(), function() pcsNear[100] = true end), true, 'players nearby, not pulling yet')
    eq(valid(gnoll(), function() pcsNear[100], p.pulling = true, true end), false, 'players nearby while pulling')

    -- hurt mobs: someone else is fighting it, unless the server only reports it late (mac:9548)
    eq(valid(gnoll({ hp = 60, dist = 20 })), true, 'hurt, but already in melee range')
    eq(valid(gnoll({ hp = 60 })), false, 'hurt')
    eq(p.ignore1, '|10|', 'and not targeted again: it goes on the pull ignore list (mac:9554)')
    eq(valid(gnoll({ hp = 60, realHP = 100 })), true, 'at 100% once targeted')
    eq(p.ignore1, 'null', 'and not ignored')
    eq(valid(gnoll({ hp = 60, realHP = 100, dist = 361 }), function() p.maxRadius = 1000 end), false, 'too far to target')
    eq(#MockMQ.calls(), 0, 'and it is not targeted from there')
    eq(valid(gnoll({ hp = 60, realHP = 100 }), nil, 0), false, 'no check while only looking ahead')

    -- named mobs: not on top of a fight in camp (mac:9560). Combat.isSpawnNamed decides what is
    -- named, so UseSpawnMaster counts; Spawn.Named is always false here.
    eq(valid(gnoll({ named = true })), true, 'named, camp empty')
    eq(valid(gnoll({ named = true }), function() state.combat.mobCount, xt[1] = 1, 99 end), false, 'named, mobs in camp')
    eq(valid(gnoll({ named = true }), function() xt[1] = 99 end), true, 'named, a mob on XTarget but none in camp')
    eq(valid(gnoll({ named = true }), nil, 0), false, 'named, only looking ahead')

    -- ── FindMobToPull: which one ─────────────────────────────────────────────
    -- list, then what differs; returns the mob ID picked (0 = none)
    local function pick(list, change, flag, useCamp)
        setup(list)
        if change then change() end
        local found = Pull.findMobToPull(flag or 1, 1, useCamp or 0)
        eq(found, p.mob > 0 and 1 or 0, 'the result matches the mob set')
        return p.mob
    end
    local function near() return { [10] = gnoll({ dist = 60 }), [11] = gnoll({ dist = 90 }) } end
    local function los() p.moveUse = 'los' end

    eq(pick({}), 0, 'no mobs')
    eq(pick(near()), 10, 'nav: the nearest')
    eq(pick({ [10] = gnoll({ dist = 60, path = 300 }), [11] = gnoll({ dist = 90 }) }), 11, 'nav: the shortest path, not the nearest')
    eq(pick({ [10] = gnoll({ dist = 60, path = 80 }), [11] = gnoll({ dist = 90, path = 10 }) }), 10,
        "nav: a mob farther away than the best path isn't looked at (mac:9201)")
    eq(pick(near(), los), 10, 'los: the nearest')
    eq(pick({ [10] = gnoll({ dist = 60, hidden = true }), [11] = gnoll({ dist = 90 }) }, los), 11, 'los: the nearest in sight')
    eq(pick(near(), function() p.mobsToIgnoreByID = '|10|' end), 11, 'the next one when the nearest is not allowed')
    eq(pick(near(), function() p.moveUse = 'advpath' end), 0, 'advpath is not supported')
    eq(pick(near(), function() state.session.role = 'hunter' end), 10, 'hunter')

    -- MobsToPullFirst
    local function mixed() return { [10] = gnoll({ dist = 60 }), [20] = gnoll({ name = 'an orc', dist = 200 }) } end
    eq(pick(mixed(), function() p.mobsToPullFirst = 'an orc' end), 20, 'a priority mob before a nearer one')
    eq(pick(mixed(), function() p.mobsToPullFirst = 'a bear,an orc' end), 20, 'the next name when the first is not up')
    eq(pick(mixed(), function() p.mobsToPullFirst = 'a bear' end), 10, 'no priority mob up: the nearest')
    eq(pick({ [10] = gnoll({ dist = 60 }), [20] = gnoll({ name = 'an orc', dist = 200, level = 99 }) },
        function() p.mobsToPullFirst, p.max = 'an orc', 60 end), 10, 'a priority mob above PullLevel is not pulled')
    eq(pick({ [10] = gnoll({ dist = 60 }), [20] = gnoll({ name = 'an orc', dist = 200, level = 99 }),
              [21] = gnoll({ name = 'an orc', dist = 250 }) },
        function() p.mobsToPullFirst, p.max = 'an orc', 60 end), 21, 'but the next one of that name is')

    -- Crowded zone (more than PullMaxCount): searched from the camp outwards, same answer
    local crowd = {}
    for i = 1, 60 do crowd[100 + i] = gnoll({ dist = 50 + i * 4 }) end
    eq(pick(crowd, function() p.maxCount = 40 end), 101, 'crowded zone: still the nearest')
    eq(pick(crowd, function() p.maxCount, p.mobsToIgnoreByID = 40, '|101|102|' end), 103, 'crowded zone: the nearest allowed')

    -- Looking ahead during a chain pull (readyFlag 0)
    local function chain() p.chainPull = 1 end
    eq(pick({ [10] = gnoll({ dist = 10 }), [11] = gnoll({ dist = 90 }), [12] = gnoll({ dist = 120 }) }, chain, 0), 11, 'looking ahead: not the mob in camp')
    eq(pick({ [10] = gnoll({ dist = 10 }), [11] = gnoll({ dist = 90 }) }, chain, 0), 11, 'looking ahead: the only other mob')
    eq(pick({ [10] = gnoll({ dist = 10 }) }, chain, 0), 0, 'looking ahead: no other mob')
    eq(pick(near(), function() chain(); p.lastMobPullID = 10 end, 0), 0, 'looking ahead: wait while the last pull is still coming')

    -- ── FindMobToPull: when it doesn't look ──────────────────────────────────
    for label, change in pairs({
        ['not a puller']            = function() state.session.role = 'tank' end,
        ['a pull is under way']     = function() p.pulled = true end,
        ['aggro']                   = function() state.combat.aggroTargetID = '99' end,
        ['no-combat zone']          = function() state.misc.dmz = true end,
        ['invisible']               = function() MockMQ.set('TLO.Me.Invis', true) end,
        ['pull hold']               = function() p.hold = true end,
        ['PullPause']               = function() p.pauseHold = true end,
        ['GroupWatch']              = function() p.watchHold = true end,
        ['DPS paused']              = function() state.dps.paused = true end,
        ['medding']                 = function() state.heal.medding = true end,
        ['waiting for the pet']     = function() state.heal.petMedding = true end,
        ['Resurrection Sickness']   = function() buffs['Resurrection Sickness'] = 5 end,
        ['Revival Sickness']        = function() buffs['Revival Sickness'] = 5 end,
        ['hovering']                = function() MockMQ.set('TLO.Me.Hovering', true) end,
        ['chain: two mobs in camp'] = function() chain(); state.combat.mobCount = 2 end,
        ['chain: two on XTarget']   = function() chain(); xt[2] = 99 end,
        ['chain: mob not low yet']  = function() chain(); chainBusy = true end,
        ['chain: MA out of camp']   = function() chain(); mobs[TANK] = nil; state.tankDist = 76 end,
    }) do
        state.tankDist = 0
        eq(pick(near(), change), 0, label .. ': no search')
    end
    state.tankDist = 0
    eq(pick(near(), chain), 10, 'chain pulling with the MA in camp: searches')
    eq(pick(near(), function() chain(); state.combat.aggroTargetID = '99' end), 10, 'chain pulling: aggro is fine')
    eq(pick(near(), function() state.misc.dmz = true; MockMQ.set('TLO.Me.InInstance', true) end), 10, 'instance of a no-combat zone')
    pick(near(), function() state.movement.checkOnReturn = true end)
    eq(state.movement.checkOnReturn, false, 'ready to pull: CheckOnReturn is cleared')

    MockMQ.cmd = realCmd
end

return M
