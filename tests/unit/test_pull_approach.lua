-- tests/unit/test_pull_approach.lua
-- #505: carrying out a pull (modules/pull/execute.lua, mac Sub Pull 9590 and the PullWith subs):
-- when the puller stops, gives up or tries again, each way of pulling, and what happens
-- afterwards. The walking itself is a small simulation on a line: x is the distance from camp.
local M = {}

local CLEAR = { 'modules.pull.util', 'modules.pull.execute', 'modules.movement.avoid', 'modules.movement.gothit', 'modules.merc' }
local MOB, ADD, OTHER = 100, 101, 102
local CAMP = 1000  -- X of the camp
local XT1, XT2 = 3, 4  -- the Auto Hater slots

function M.run(TH, MockMQ)
    TH.setSuite('test_pull_approach')
    local eq, yes, no = TH.assert_eq, TH.assert_true, TH.assert_false
    local realClock, realPrintf = os.clock, printf
    local realMock = { delay = MockMQ.delay, doevents = MockMQ.doevents, cmd = MockMQ.cmd, cmdf = MockMQ.cmdf }
    local noop = function() end
    local function val(v) return function() return v end end

    local s, w, now, said, log
    local function note(what) log[#log + 1] = what end

    for _, m in ipairs(CLEAR) do package.loaded[m] = nil end
    package.loaded['modules.movement.avoid']  = { noMove = function() return w.noMove or false end }
    package.loaded['modules.movement.gothit'] = { respond = function() if w.gothit then w.gothit() end end }
    package.loaded['modules.merc'] = { check = function() note('merc') end }
    local Util    = require('modules.pull.util')
    local Execute = require('modules.pull.execute')

    local function mobDist() return math.abs(w.mob.x - w.x) end

    -- What the commands do to the world
    local function act(c)
        if c:find('/nav id', 1, true) then w.nav, w.stop = true, 0
        elseif c:find('/moveto id', 1, true) then w.walk, w.stop = true, tonumber(c:match('mdist (%d+)'))
        elseif c:find('/nav stop', 1, true) then w.nav = false
        elseif c:find('/moveto off', 1, true) then w.walk = false
        elseif c:find('/target id', 1, true) then w.target = w.cantTarget and 0 or tonumber(c:match('%d+'))
        elseif c:find('/target clear', 1, true) then w.target = 0
        elseif c == '/attack off' then w.attacking = false
        elseif c:find('/attack on', 1, true) then w.attacking = true
        end
        if w.on then w.on(c) end
    end
    local steps
    local function step(dt)
        steps = steps + 1
        if steps > 60000 then error('the pull never ends', 0) end
        now = now + dt
        local from = w.x
        if (w.nav or w.walk) and not w.held then
            local gap = w.mob.x - w.x
            local go  = math.min(w.speed * dt, math.abs(gap))  -- stops once it is within the distance
            if math.abs(gap) > w.stop then w.x = w.x + (gap > 0 and go or -go) else w.nav, w.walk = false, false end
        end
        w.moving = w.x ~= from
        if w.tick then w.tick(now - 1000) end
    end

    local function setup(change)
        MockMQ.reset()
        now, said, log, steps = 1000, {}, {}, 0
        w = { x = 0, speed = 50, mob = { x = 200, los = true, type = 'NPC', hp = 100, speed = 0 }, target = 0, xt = 0, xt2 = 0,
              pet = 0, valid = true, count = 1, inCamp = 1, nearMA = 0, slots = { ranged = 'Old Bow', ammo = 'Old Arrow' } }
        s = {
            session  = { role = 'puller', mainAssist = 'Tank' },
            pull     = { moveUse = 'nav', withAlt = 'Snare', range = 80, maxRadius = 400, maxZRange = 50, chainPull = 0,
                         pulling = true, item = 'Pull Bow', ammo = 'Pull Arrow' },
            combat   = { xTSlot = XT1, xTSlot2 = XT2, myTargetID = MOB, aggroTargetID = '', meleeDistance = 75, useMQ2Melee = false },
            movement = { campX = CAMP, campY = 0, campZ = 0, campRadius = 30, returnToCamp = true, faceMobOn = 1 },
            misc = { origRanged = 'Old Bow', tempAmmo = 'Old Arrow' }, heal = {}, timers = {}, dps = {}, merc = {}, pet = { attackRange = 60 },
        }
        if change then change() end

        local function there() return w.mob.type ~= nil end
        local mob = setmetatable({
            ID = val(MOB), Type = function() return w.mob.type end, CleanName = val('a rat'),
            X = function() return CAMP + w.mob.x end, Y = val(0), Z = val(0),
            Distance = mobDist, Distance3D = mobDist, LineOfSight = function() return w.mob.los end,
            Speed = function() return w.mob.speed end, FeetWet = val(false),
        }, { __call = there })
        local nobody = setmetatable({ ID = val(0), CleanName = val(nil), Type = val(nil) }, { __call = val(false) })
        MockMQ.set('TLO.Spawn', function(q)
            if q == 'id ' .. MOB then return there() and mob or nobody end
            if q == 'id ' .. ADD then return setmetatable({ CleanName = val('an add'), ID = val(ADD), X = val(CAMP), Y = val(0) }, { __call = val(true) }) end
            if q == '=Tank' then
                return setmetatable({ X = val(CAMP), Y = val(0) }, { __call = function() return not w.noMA end })
            end
            return nobody
        end)
        MockMQ.set('TLO.SpawnCount', function(q)
            return val(q:find('pccorpse', 1, true) and (w.corpse or 0)
                or q:find('radius 20 ', 1, true) and w.nearMA or w.inCamp)
        end)
        MockMQ.set('TLO.NearestSpawn', val({ ID = val(ADD) }))
        MockMQ.set('TLO.Me.X', function() return CAMP + w.x end)
        MockMQ.set('TLO.Me.Y', 0); MockMQ.set('TLO.Me.Z', 0); MockMQ.set('TLO.Me.ID', 1)
        MockMQ.set('TLO.Me.FeetWet', false); MockMQ.set('TLO.Me.CleanName', 'Me'); MockMQ.set('TLO.Me.Standing', true)
        MockMQ.set('TLO.Me.Moving', function() return w.moving end)
        MockMQ.set('TLO.Me.Sitting', function() return w.sitting end)
        MockMQ.set('TLO.Me.Feigning', function() return w.feigned end)
        MockMQ.set('TLO.Me.Mount.ID', function() return w.mount end)
        MockMQ.set('TLO.Me.Hovering', function() return w.hovering end)
        MockMQ.set('TLO.Me.Combat', function() return w.attacking end)
        MockMQ.set('TLO.Me.XTarget', function(n) return { ID = val(n == XT1 and w.xt or n == XT2 and w.xt2 or 0) } end)
        MockMQ.set('TLO.Me.Inventory', function(slot) return { Name = function() return w.slots[slot] end } end)
        MockMQ.set('TLO.Me.TargetOfTarget.ID', function() return w.tot or 1 end)
        MockMQ.set('TLO.Cursor.ID', function() return w.cursor end)
        MockMQ.set('TLO.Pet.ID', function() return w.pet end); MockMQ.set('TLO.Me.Pet.ID', function() return w.pet end)
        MockMQ.set('TLO.Me.Pet.X', function() return CAMP + (w.petX or 0) end); MockMQ.set('TLO.Me.Pet.Y', 0)
        MockMQ.set('TLO.Me.Pet.Stance', function() return w.stance or 'FOLLOW' end)
        MockMQ.set('TLO.Me.Pet.Moving', function() return w.petMoving end)
        MockMQ.set('TLO.Pet.Combat', function() return w.petFights end)
        MockMQ.set('TLO.Mercenary.State', function() return w.merc end)
        MockMQ.set('TLO.Navigation.Active', function() return w.nav end)
        MockMQ.set('TLO.Navigation.PathExists', function() return val(not w.noPath) end)
        MockMQ.set('TLO.MoveTo.Moving', function() return w.walk end)
        MockMQ.set('TLO.MoveTo.ArrivalDist', function() return w.stop end)
        MockMQ.set('TLO.Stick.Active', function() return w.stick end)
        MockMQ.set('TLO.Target.ID', function() return w.target ~= 0 and w.target or nil end)
        MockMQ.set('TLO.Target.PctHPs', function() return w.target == MOB and w.mob.hp or nil end)
        MockMQ.set('TLO.Target.Distance3D', function() return w.target == MOB and mobDist() or nil end)
        MockMQ.set('TLO.Target.LineOfSight', function() return w.mob.los end)
        MockMQ.set('TLO.Target.MaxRangeTo', 14)
        MockMQ.set('TLO.Target.AggroHolder.ID', function() return w.holder end)

        local utils = { debug = noop, pullAggroID = function()
            -- Chain pulling: the mob from before doesn't count
            if s.pull.chainPull ~= 0 and tostring(w.xt) == s.pull.beginMobID and w.xt2 == 0 then return 0 end
            return w.xt
        end }
        local Pull = {
            ignoreAdd = function(id, from) note('ignore:' .. id .. ':' .. from) end,
            roleToggle = function(on, id) note('role:' .. (on and 'on:' .. id or 'off')) end,
            mercPullerRole = function(on) note('mercRole:' .. (on and 'on' or 'off')) end,
        }
        Util.init(s, utils, { grabCorpse = function(flag) note('corpse:' .. flag); s.misc.dragCorpse = not w.corpseStays end })
        Execute.init(s, utils, {
            castWhat = function(what, id)
                note(('cast:%s:%s@%d'):format(what, id, mobDist()))
                if w.cast then return w.cast() end
                w.xt = MOB
                return 'CAST_SUCCESS'
            end,
        }, {
            validateTarget = function() return w.valid end,
            combatPet = function() note('pet:' .. s.combat.myTargetID); w.petFights = not w.petWont end,
            combatTargetCheck = function() if w.pick then s.combat.myTargetID = w.pick end end,
            mobRadar = function() s.combat.mobCount = w.count end,
        }, {
            doWeMove = function(force, from) note('home:' .. force .. ':' .. from); w.x = 0 end,
            stuck = function() note('stuck') end,
        }, Pull)
    end

    rawset(os, 'clock', function() return now end)
    rawset(_G, 'printf', function(f, ...) said[#said + 1] = f:format(...) end)
    MockMQ.doevents = function() step(0.01); if w.event then w.event() end end
    MockMQ.delay = function(ms, cond)
        local t = 0
        repeat
            if cond and cond() then return end
            step(0.05); t = t + 50
        until t >= ms
    end
    MockMQ.cmd  = function(c) realMock.cmd(c); act(c) end
    MockMQ.cmdf = function(f, ...) MockMQ.cmd(f:format(...)) end

    local ret
    -- One pull, as what it did besides commands
    local function pull(change)
        setup(change)
        ret = Execute.executePull(MOB)
        return table.concat(log, ' ')
    end
    local function wait(change)
        setup(function() s.pull.pulled, w.xt, w.target = true, MOB, MOB; if change then change() end end)
        Execute._waitForMob()
        return table.concat(log, ' ')
    end
    local function took() return now - 1000 end
    local function cmds() return table.concat(MockMQ.calls(), '; ') end
    local function sent(p) local n = 0; for _, c in ipairs(MockMQ.calls()) do if c:find(p, 1, true) then n = n + 1 end end; return n end
    local function near(a, b, slack, msg) yes(math.abs(a - b) <= slack, msg .. ' (got ' .. tostring(a) .. ')') end
    local function saying(p) return table.concat(said, '|'):find(p, 1, true) ~= nil end

    local START  = 'role:on:100 mercRole:on'
    local LANDED = ' home:1:pull role:off mercRole:off'
    local GAVEUP = START .. ' ignore:100:pull2 home:1:pullcheck'

    local ok, err = pcall(function()
        -- ── The way there ──────────────────────────────────────────────────────
        for _, how in ipairs({ 'nav', 'los' }) do
            local r = pull(function() s.pull.moveUse = how end)
            local at = tonumber(r:match('@(%d+)'))
            eq((r:gsub('@%d+', '')), START .. ' cast:Snare:100' .. LANDED, how .. ': walks up, casts, goes home and waits there')
            yes(at <= 80 and at > 60, how .. ': from inside the pull range, no closer (' .. at .. ')')
            no(s.pull.pulling or s.pull.pulled, how .. ': and the pull is over')
            no(w.nav or w.walk, how .. ': standing still')
            eq(ret, nil, how .. ': nothing for the caller to do')
        end
        eq(s.combat.myTargetID, MOB, 'the mob stays the target')
        yes(sent('/target id 100') == 1, 'it is targeted once, when close')
        yes(sent('/moveto dist 10') == 1, 'and the arrival distance of /moveto is put back')
        pull(function() w.mob.x = 60 end)
        eq(sent('/nav id'), 0, 'a mob already in range needs no walk')

        pull(function() w.sitting = true end);             eq(sent('/stand'), 1, 'stands up first')
        pull(function() w.feigned = true end);             eq(sent('/stand'), 1, 'also from feign death')
        pull(function() w.sitting, w.mount = true, 9 end); eq(sent('/stand'), 0, 'not on a mount')
        pull();                                            eq(sent('/stand'), 0, 'nor when standing')

        -- ── Aggro on the way ───────────────────────────────────────────────────
        eq(pull(function() w.tick = function(t) if t > 1 then w.xt = ADD end end end), START .. LANDED,
            'aggro on the way: straight home')
        eq(pull(function() w.xt = ADD end), START .. LANDED, 'aggro before the first step: the same')
        eq(s.combat.myTargetID, ADD, 'the mob that came is the target now')
        eq(s.combat.myTargetName, 'an add', 'with its name')
        eq(pull(function() w.xt = ADD; s.combat.xTSlot, s.combat.aggroTargetID = 9, '101' end), START .. LANDED, 'not in the slot any more')
        eq(s.combat.myTargetID, MOB, 'then the target stays')

        eq(pull(function() w.tick = function(t) if t > 1 then w.xt = ADD end end end), START .. LANDED, 'aggro while walking')
        eq(s.combat.myTargetID, ADD, 'the mob that came is the target, not the one we were going for')
        no(w.nav, 'and we stand still')
        -- Chain pulling: the first slot still holds the last mob
        pull(function() s.pull.chainPull, w.xt, s.movement.returnToCamp = 1, OTHER, false; w.tick = function(t) if t > 1 then w.xt2 = ADD end end end)
        eq(s.combat.myTargetID, ADD, 'chain pulling: the new one in the second slot, not the one from before')
        pull(function() s.pull.chainPull = 1; w.tick = function(t) if t > 1 then w.xt = ADD end end end)
        eq(s.combat.myTargetID, ADD, 'chain pulling: nothing from before: the first slot')

        -- ── At the edge of the radius ──────────────────────────────────────────
        eq(pull(function() w.x, w.mob.x = 370, 475 end), GAVEUP, 'in sight but out of range at the edge: given up')
        yes(took() < 1, 'at once, no step beyond it')
        eq(pull(function() w.x, w.mob.x = 385, 440 end), START .. ' cast:Snare:100@55' .. LANDED, 'pulled from the edge: a pull like any other')
        eq(s.combat.myTargetID, MOB, 'the mob stays the target')
        eq(pull(function() w.x, w.mob.x, s.pull.pullOnReturn = 385, 440, true end), START .. ' cast:Snare:100@55' .. LANDED, 'also with PullOnReturn')
        eq(ret, nil, 'no other mob on the way back')
        pull(function() w.x, w.mob.x, s.pull.pullOnReturn = 370, 475, true end)
        eq(ret, 'oor', 'PullOnReturn at the edge: looks for another')
        no(w.nav, 'and does not walk on to this one')

        -- ── Mobs in camp ───────────────────────────────────────────────────────
        local function busy() s.combat.aggroTargetID = '101' end
        eq(pull(busy), START .. ' home:1:pull', 'mobs in camp: no pull')
        yes(saying('mobs in camp'), 'and it says so')
        eq(s.combat.myTargetID, 0, 'the target is dropped')
        yes(took() < 1, 'right away')
        yes(pull(function() busy(); w.x = 31 end):find('cast', 1, true), 'away from the camp that does not count')
        yes(pull(function() busy(); s.pull.chainPull = 1 end):find('cast', 1, true), 'chain pulling: one mob in camp is fine')
        no(pull(function() w.xt2, s.pull.chainPull = ADD, 1 end):find('cast', 1, true), 'chain pulling: two are not')
        yes(pull(function() w.xt2 = ADD end):find('cast', 1, true), 'the second slot only matters when chain pulling')

        -- ── Paused, holding, running away ──────────────────────────────────────
        for what, stop in pairs({
            pause = function() s.session.paused = true end, hold = function() s.session.hold = true end,
            ['running from a mob'] = function() w.noMove = true end,
        }) do
            eq(pull(function() w.tick = function(t) if t > 1 then stop() end end end), START, what .. ' on the way: no walk home, no ignore list')
            no(w.nav or s.pull.pulling, what .. ': stops there')
            eq(s.combat.myTargetID, 0, what .. ': and lets the mob go')
            yes(took() < 1.5, what .. ': at once')
        end

        -- ── Giving up ──────────────────────────────────────────────────────────
        eq(pull(function() w.tick = function(t) if t > 1 then w.mob.type = nil end end end), GAVEUP, 'the mob is gone')
        yes(took() < 1.5, 'noticed at once')
        eq(s.combat.myTargetID, 0, 'no target left')
        eq(pull(function() w.mob.x = 481 end), GAVEUP, 'too far from camp: beyond the radius plus the pull range')
        yes(took() < 1, 'without walking there')
        eq(pull(function() w.x, w.mob.x, w.mob.los = 385, 440, false end), GAVEUP, 'at the edge of the radius, mob out of sight')
        yes(took() < 1, 'at once')
        yes(pull(function() w.x, w.mob.x, w.mob.los, w.held = 375, 440, false, true; w.tick = function(t) if t > 1 then w.mob.los = true end end end)
            :find('cast', 1, true), 'inside the edge it goes on')
        eq(pull(function() s.combat.myTargetID, w.target = 0, OTHER; w.mob.type = nil end),
            START .. ' ignore:102:pull3 home:1:pullcheck', 'without a target of its own the game target is ignored')
        eq(w.target, 0, 'and cleared')
        eq(pull(function() s.combat.myTargetID = 0; w.mob.type = nil end), START .. ' home:1:pullcheck', 'no target at all: just home')

        eq(pull(function() w.mob.type, s.pull.pullOnReturn = nil, true end), START .. ' ignore:100:pull2', 'pulling on the way back: no walk home')
        eq(ret, 'oor', 'the caller looks for the next mob')
        eq(pull(function() w.mob.type, s.movement.returnToCamp = nil, false end), START .. ' ignore:100:pull2', 'no camp: stays there')
        eq(ret, nil, 'and is done')

        -- No way there: seven tries when it is out of sight, 25 seconds when it is in sight
        eq(pull(function() w.noPath, w.mob.los = true, false end), START .. ' stuck stuck stuck stuck stuck stuck ignore:100:pull2 home:1:pullcheck',
            'no path and out of sight')
        near(took(), 7, 1, 'given up after 7 seconds')
        eq(sent('/nav id'), 0, 'nav is not started without a path')
        -- Walking on the spot
        eq(pull(function() w.held = true end):gsub('stuck ', ''), GAVEUP, 'stuck: given up')
        near(took(), 7, 1, 'after 7 seconds')
        yes(saying('stuck'), 'and it says so')
        no(w.nav, 'nav stopped')
        eq(select(2, table.concat(log, ' '):gsub('stuck', '')), 6, 'trying to get loose from the second second on')
        no(pull(function() w.held, w.hovering = true, true end):find('stuck', 1, true), 'not while dead')
        yes(pull(function() w.held = true; w.tick = function(t) if t > 5 then w.held = false end end end):find('cast', 1, true),
            'loose again: the pull goes on')
        no(pull(function() w.tick = function(t) w.held = t % 7 < 5 end; w.speed = 10 end):find('ignore', 1, true), 'moving in between starts the count again')

        -- Time: walking makes it longer, standing doesn't
        yes(pull(function() w.mob.x, w.speed = 380, 8 end):find('cast', 1, true), 'a walk of more than 25 seconds is fine')
        yes(took() > 30, 'as long as it moves')
        eq(pull(function() w.mob.x = 60; w.cast = val('CAST_NOTREADY') end):gsub(' cast:Snare:100@60', ''), GAVEUP, 'the spell never lands: given up')
        near(took(), 25, 1.5, 'after 25 seconds')

        -- Out of sight and near: closer and closer until it sees the mob
        local r = pull(function() w.mob.los = false; w.tick = function() w.mob.los = mobDist() < 30 end end)
        yes(tonumber(r:match('@(%d+)')) < 30, 'nav goes on inside the range until the mob is in sight')
        r = pull(function() s.pull.moveUse = 'los'; w.tick = function() w.mob.los = mobDist() < 40 or mobDist() > 90 end end)
        yes((tonumber(r:match('@(%d+)')) or 99) < 40, 'los: out of sight on the way, it closes in')
        eq(pull(function() s.pull.moveUse, w.mob.los = 'los', false end):gsub('stuck ', ''), GAVEUP, 'los: never in sight')
        eq(sent('/moveto id'), 0, 'los: and no step towards it')
        eq(pull(function()
            s.pull.moveUse, w.mob.x, s.pull.maxRadius = 'los', 600, 800
            w.tick = function(t) if t > 0.5 then w.mob.los = false end end
        end), GAVEUP, 'los: out of sight for a long way')
        yes(took() < 6, 'los: given up after 200')

        MockMQ.reset()
        setup(function() s.pull.moveUse = 'los' end)
        MockMQ.set('TLO.Me.FeetWet', true)
        Execute.executePull(MOB)
        yes(cmds():find('/moveto id 100 mdist 80 uw', 1, true), 'los: in water it swims')

        eq(pull(function() s.pull.moveUse, w.mob.x, w.speed = 'los', 380, 8 end):sub(1, #START + 5), START .. ' cast', 'los: a long walk is fine too')
        yes(took() > 30, 'los: as long as it moves')
        -- Sight lost on the way and the walk ended: it goes on to where it can see again
        r = pull(function()
            s.pull.moveUse = 'los'
            w.tick = function() w.mob.los = mobDist() > 150 or mobDist() < 50; if mobDist() < 140 and not w.halted then w.halted, w.walk = true, false end end
        end)
        yes((tonumber(r:match('@(%d+)')) or 99) < 50, 'los: stopped out of sight, it walks on')
        yes(sent('/moveto id') >= 2, 'los: with a new /moveto')

        -- In range for a moment, but on the move and out of sight: stops much closer to it
        pull(function()
            s.pull.moveUse, w.mob.speed, w.held, w.mob.los, w.mob.x = 'los', 30, true, false, 79
            w.tick = function(t) if t > 1.5 then w.mob.x = 90 end; w.mob.los = t > 3.4 end
        end)
        eq(cmds():match('/moveto id 100 mdist (%d+)'), '30', 'a mob that walked off: 80 * .8 * .8 * .6')
        pull(function()
            s.pull.moveUse, w.held, w.mob.los, w.mob.x = 'los', true, false, 79
            w.tick = function(t) if t > 1.5 then w.mob.x = 90 end; w.mob.los = t > 3.4 end
        end)
        eq(cmds():match('/moveto id 100 mdist (%d+)'), '40', 'one that stands still: a little each second')
        -- Seven tries are only counted while nav isn't walking
        yes(pull(function() w.mob.x, w.speed, w.mob.los = 200, 12, false; w.tick = function() w.mob.los = mobDist() < 70 end end):find('cast', 1, true),
            'nav walks for ten seconds out of sight: it goes on')
        eq(pull(function() w.noPath, w.mob.los = true, false; w.tick = function(t) w.x = math.floor(t * 4) % 2 * 3 end end):gsub('stuck ', ''), GAVEUP,
            'no path, not stuck: given up as well')
        near(took(), 7, 1, 'after seven tries')
        -- In water, another height: not counted as in range
        yes(pull(function() s.pull.withAlt, w.pet, w.mob.x = 'Pet', 7, 79; w.on = function(c) if c == '/pet attack' then w.xt = MOB end end end)
            :find('home:1:pull ', 1, true), 'a pet pull from the same distance')

        -- The pet at the edge of the radius: in sight or not, only the distance counts
        local function petEdge(x) return function()
            s.pull.withAlt, w.pet, w.x, w.mob.x, w.mob.los = 'Pet', 7, 385, x, false
        end end
        eq(pull(petEdge(470)), GAVEUP, 'pet pull at the edge, out of reach: given up')
        yes(took() < 1, 'at once')
        pull(petEdge(440)); eq(sent('/pet attack') > 0, true, 'within reach it is sent, sight or not')

        -- Own corpse
        eq(pull(function() s.heal.corpsRecoveryOn, w.corpse = 1, 1 end), START .. ' corpse:1 ignore:100:pull2 home:1:pullcheck', 'own corpse near: brings it home')
        yes(pull(function() s.heal.corpsRecoveryOn, w.corpse, w.corpseStays = 1, 1, true end):find('cast', 1, true), 'could not drag it: pulls')
        eq(pull(function() s.heal.corpsRecoveryOn, w.noPath = 1, false; w.tick = function(t) if t > 1 then w.corpse = 1 end end end):gsub('corpse:%d', 'corpse'),
            START .. ' corpse ignore:100:pull2 home:1:pullcheck', 'own corpse on the way: the same')
        yes(pull(function() w.corpse = 1 end):find(START .. ' cast', 1, true), 'corpse recovery off: pulls')

        -- ── In range ───────────────────────────────────────────────────────────
        eq(pull(function() w.valid = false end), GAVEUP, 'not a mob to pull after all')
        yes(saying('no longer valid'), 'and it says so')

        -- ── Pulling with a spell ───────────────────────────────────────────────
        local tries = 0
        pull(function() w.mob.x = 60; w.cast = function() tries = tries + 1; if tries == 3 then w.xt = MOB; return 'CAST_SUCCESS' end; return 'CAST_NOTREADY' end end)
        eq(tries, 3, 'a cast that fails is tried again')
        near(took(), 2, 0.7, 'about once a second')
        yes(pull(function() w.cast = val('CAST_RESISTED') end):find('home:1:pull ', 1, true), 'a resist counts as a pull')
        eq(select(2, table.concat(log, ' '):gsub('cast', '')), 1, 'and is not repeated')
        pull(function() w.mob.x, w.nav, w.stop = 60, true, 0 end)
        no(w.nav, 'stops walking before the cast')
        yes(cmds():find('/face fast nolook; /look 0', 1, true), 'faces the mob, looking straight ahead')
        tries = 0
        pull(function() w.mob.x = 60; w.cast = function() tries = tries + 1; if tries == 4 then w.xt = MOB end; return 'CAST_FIZZLE' end end)
        eq(tries, 4, 'fizzles are cast again at once')
        yes(took() < 1, 'without waiting')
        eq(s.combat.myTargetID, MOB, 'and aggro ends it')
        r = pull(function() w.mob.x = 70; w.valid = true; w.event = function() if w.target == MOB and not w.hid then w.hid, w.mob.los = true, false end end; w.tick = function() if w.hid and mobDist() < 57 then w.mob.los = true end end end)
        yes((tonumber(r:match('@(%d+)')) or 99) < 57, 'out of sight at the last moment: walks closer first')

        eq(pull(function() w.mob.x = 60; w.tick = function() if w.target == MOB then w.moving = true end end end), GAVEUP, 'never stands still: given up')
        yes(took() < 32, 'in time')

        -- ── Pulling with melee ─────────────────────────────────────────────────
        local function melee(f)
            return function()
                s.pull.withAlt = 'Melee'
                w.tick = function() if w.attacking and mobDist() <= 16 then w.xt = MOB end end
                if f then f() end
            end
        end
        eq(pull(melee()), START .. LANDED, 'melee: hits it and goes home')
        yes(cmds():find('/attack on.*/attack off.*/target clear'), 'melee: attack on, then off and the target dropped')
        no(cmds():find('/melee', 1, true), 'melee: nothing for MQ2Melee without the plugin')
        yes(took() < 8, 'melee: no waiting about')
        for _, role in ipairs({ 'puller', 'pullertank' }) do
            pull(melee(function() s.combat.useMQ2Melee, s.session.role = true, role end))
            yes(cmds():find('/melee melee=0.*/attack on.*/melee melee=1'), role .. ': MQ2Melee is kept out of it')
        end
        pull(melee(function() s.combat.useMQ2Melee, s.session.role = true, 'pullerpettank' end))
        no(cmds():find('/melee', 1, true), 'pullerpettank: MQ2Melee is left alone')
        pull(melee(function() s.session.role = 'hunter'; s.movement.returnToCamp = false end))
        no(cmds():find('/attack off', 1, true) or cmds():find('/target clear', 1, true), 'a hunter goes on fighting')
        yes(s.pull.pulled, 'with the mob it pulled')
        pull(melee(function() w.tick = function() if w.attacking and mobDist() <= 16 then w.mob.hp = 99 end end end))
        eq(log[3], 'home:1:pull', 'melee: damage counts too')
        eq(pull(melee(function() w.tick = noop end)), GAVEUP, 'melee: never lands')
        yes(saying('timed out'), 'melee: and says so')
        near(took(), 25, 14, 'melee: in about 25 seconds')
        eq(w.attacking, false, 'melee: attack off again')
        eq(pull(melee(function() s.session.role = 'hunter'; w.tick = noop end)), GAVEUP, 'a hunter gives up too')
        eq(w.attacking, false, 'and stops swinging')
        eq(pull(melee(function() w.tick = function() if w.attacking then w.mob.type, w.valid = 'Corpse', false end end end)), GAVEUP, 'melee: the mob died')
        yes(took() < 8, 'melee: noticed at once')
        no(w.attacking, 'melee: no swinging at a corpse')
        pull(melee(function() w.tick = function() if w.attacking then s.session.paused = true end end end))
        yes(took() < 6 and not w.attacking, 'melee: paused, it stops at once')
        pull(melee()); eq(sent('/stick'), sent('/stick off'), 'melee: no stick unless asked for')
        pull(melee(function() s.pull.meleeStick = true; w.tick = function() if w.attacking and now > 1006 then w.xt = MOB end end end))
        yes(cmds():find('/stick %d+ front') and cmds():find('/stick %d+ id 100 front'), 'melee: PullMeleeStick sticks to the front')
        yes(cmds():find('/attack off; /squelch /stick off; /squelch /target clear', 1, true), 'melee: and lets go of the stick')
        no(s.movement.toClose, 'melee: "too close" is forgotten')
        pull(melee()); yes(cmds():find('/moveto id 100 mdist 15; /face fast nolook; /look 0', 1, true), 'melee: runs in facing it')
        -- The mob moves off: goes after it, a little closer each time
        pull(melee(function()
            w.mob.x = 60
            w.tick = function() if mobDist() <= 16 and not w.fled then w.fled, w.mob.x = true, w.mob.x + 40 end; if w.fled and w.attacking and mobDist() <= 13 then w.xt = MOB end end
        end))
        yes(cmds():find('/moveto id 100 mdist 10', 1, true), 'melee: closer after a miss')
        yes(took() < 15 and log[3] == 'home:1:pull', 'melee: and gets it')
        pull(melee(function() w.x, w.mob.x, w.speed = 0, 12, 0; w.on = function(c) if c:find('/moveto id') then w.moving = true end end; w.tick = function() w.moving = true; if now > 1003 then w.xt = MOB end end end))
        yes(sent('/moveto mdist') > 0, 'melee: still moving: only the distance is changed')
        pull(melee(function() s.movement.faceMobOn = 2 end))
        no(cmds():find('/face fast', 1, true), 'melee: FaceMobOn 2 turns slowly')

        -- ── Pulling with a bow ─────────────────────────────────────────────────
        local function bow(f)
            return function()
                s.pull.withAlt = 'Ranged'
                w.on = function(c)
                    if c == '/range' then w.shots = (w.shots or 0) + 1; if w.shots >= (w.need or 1) then w.xt = MOB end end
                    local item, slot = c:match('/exchange "(.-)" (%w+)')
                    if item then w.slots[slot] = item; note(slot .. '=' .. item) end
                end
                if f then f() end
            end
        end
        local BOW, BACK = 'role:on:100 ranged=Pull Bow ammo=Pull Arrow mercRole:on', ' ranged=Old Bow ammo=Old Arrow'
        eq(pull(bow()), BOW .. BACK .. LANDED, 'bow: swaps, shoots, swaps back')
        eq(w.shots, 1, 'bow: one arrow is enough')
        eq(pull(bow(function() w.need = 5 end)), BOW .. BACK .. LANDED, 'bow: goes on until it lands')
        eq(w.shots, 5, 'bow: five arrows')
        eq(pull(bow(function() w.need = 999 end)), BOW .. BACK .. ' ignore:100:pull2 home:1:pullcheck', 'bow: never lands')
        yes(took() < 40, 'bow: given up in time')
        eq(pull(bow(function() w.event = function() if w.shots then s.session.paused = true end end; w.need = 9 end)), BOW .. BACK,
            'bow: paused, it still gets its own bow back')
        pull(bow(function() w.attacking = true end))
        yes(cmds():find('/attack off.*/range'), 'bow: attack off before shooting')
        pull(bow(function() w.need = 2; w.event = function() if w.shots == 1 and not w.blind then w.blind, s.movement.cantSee = true, true end end end))
        yes(cmds():find('/range.*/squelch /face fast nolook.*/range'), 'bow: "cannot see": faces it and shoots again')
        yes(took() > 3, 'bow: after a moment')
        no(s.movement.cantSee, 'bow: and the note is gone')

        pull(bow()); yes(cmds():find('/stick off; /face fast nolook; /look 0; /range', 1, true), 'bow: lets go of the stick and faces it')
        eq(pull(bow(function() s.pull.item, s.pull.ammo = 'NULL', '' end)), 'role:on:100 mercRole:on' .. LANDED, 'bow: none given, nothing swapped')
        eq(pull(bow(function() s.misc.origRanged, s.misc.tempAmmo = nil, 'null' end)), BOW .. LANDED, 'bow: nothing worn at the start, nothing put back')
        eq(pull(bow(function() w.slots = {} end)), BOW .. BACK .. LANDED, 'bow: empty slots are filled')
        eq(pull(bow(function() w.slots = { ranged = 'Pull Bow', ammo = 'Pull Arrow' }; s.misc = { origRanged = 'Pull Bow', tempAmmo = 'Pull Arrow' } end)),
            START .. LANDED, 'bow: worn already, no swap')
        pull(bow(function() w.cursor = 5 end)); yes(MockMQ.cmdCalled('/autoinventory'), 'bow: an item on the cursor goes in the bags')
        pull(bow()); no(MockMQ.cmdCalled('/autoinventory'), 'bow: only then')
        pull(bow(function() w.tick = function() if w.target == MOB then w.xt = MOB end end; w.on = function(c) if c == '/range' then w.shots = 1 end end end))
        eq(w.shots, nil, 'bow: aggro before the first arrow: no shot')
        pull(bow(function() s.movement.cantSee = true end)); yes(took() < 4, 'bow: an old "cannot see" is forgotten')

        local function hit() if w.attacking and mobDist() <= 16 then w.xt = MOB end end
        eq(pull(bow(function() w.mob.x, w.tick = 29, hit end)), BOW .. BACK .. LANDED, 'bow: mob too close: melee')
        eq(w.shots, nil, 'bow: no arrow')
        yes(saying('Switching to Melee'), 'bow: and it says so')
        pull(bow(function() w.mob.x = 30 end)); eq(w.shots, 1, 'bow: at 30 it shoots')
        eq(pull(bow(function()
            w.mob.x, w.need, w.tick = 35, 99, hit
            w.event = function() if w.shots == 1 and not w.near then w.near, s.movement.toClose = true, true end end
        end)), BOW .. BACK .. LANDED, 'bow: "too close": melee')
        eq(w.shots, 1, 'bow: after one arrow')
        no(s.movement.toClose, 'bow: and that is over')
        pull(bow(function() s.movement.toClose = true end)); eq(w.shots, 1, 'bow: an old "too close" is forgotten')
        for _, why in ipairs({ 'tooFar', 'cantHit' }) do
            local at
            local got = pull(bow(function()
                w.need = 99
                w.on = function(c) if c == '/range' then if mobDist() <= 55 then w.xt, at = MOB, mobDist() else w.miss = true end end end
                w.event = function() if w.miss then w.miss = false; (why == 'tooFar' and s.pull or s.movement)[why] = true end end
            end))
            yes(got:find(LANDED, 1, true), 'bow: ' .. why .. ': moves closer and gets it')
            yes((at or 0) > 40, 'bow: ' .. why .. ': a step at a time')
            pull(bow(function()
                s.pull.tooFar, s.movement.cantHit, w.need = true, true, 2
                w.tick = function() if w.shots and not w.at then w.at = mobDist() end end
            end))
            yes(w.at > 70, 'bow: an old one is forgotten: shoots from where it can')
            no(s.pull.tooFar or s.movement.cantHit, 'bow: both')
        end
        pull(bow(function() s.session.role, w.pet, w.mob.x, s.movement.returnToCamp = 'hunterpettank', 7, 20, false end))
        no(saying('Melee'), 'bow: the pet went, so no word about melee')

        -- ── Pulling with the pet ───────────────────────────────────────────────
        local function pet(f)
            return function()
                s.pull.withAlt, w.pet, w.petMoving = 'Pet', 7, true
                w.on = function(c) if c == '/pet attack' then w.sent = (w.sent or 0) + 1; w.sentAt = w.sentAt or now end end
                w.tick = function() if w.sentAt and now > w.sentAt + 5 then w.xt = MOB end end
                if f then f() end
            end
        end
        eq(pull(pet()), START .. LANDED, 'pet: sends it and goes home with the mob')
        eq(w.sent, 1, 'pet: told once while it is running')
        yes(cmds():find('/face fast nolook; /pet attack.*/pet back off'), 'pet: faces the mob, sends it and calls it back')
        near(took(), 7.5, 1, 'pet: home as soon as it has the mob')
        eq(sent('/pet follow'), 0, 'pet: already following')
        pull(pet(function() w.stance = 'GUARD' end)); eq(sent('/pet follow'), 1, 'pet: guarding, so follow first')
        pull(pet(function() w.petMoving = false end)); yes(w.sent > 1, 'pet: not moving, so it is told again')
        -- Walks, stands, walks: never six times idle in a row, so it is one long pull
        pull(pet(function() w.tick = function() if w.sentAt then w.petMoving = (now - w.sentAt) % 4 < 2.1; if now > w.sentAt + 25 then w.xt = MOB end end end end))
        eq(sent('/pet back off'), 1, 'pet: one that stops now and then is not called back')
        yes(w.sent > 4, 'pet: but sent on each time')
        eq(pull(pet(function() w.petMoving, w.tick = false, noop end)), GAVEUP, 'pet: never goes')
        eq(pull(pet(function() w.tick = noop end)), GAVEUP, 'pet: runs and runs without aggro')
        yes(took() < 40 and took() > 30, 'pet: called back after 30 seconds')
        pull(pet(function() w.petMoving, w.tick = false, noop end))
        yes(took() < 50, 'pet: given up (' .. took() .. ')')
        pull(pet(function() w.tick = function() if w.sentAt and now > w.sentAt + 3 then w.mob.type = 'Corpse' end end; w.petMoving = true end))
        yes(sent('/pet back off') >= 1, 'pet: the mob died')
        pull(pet(function() w.tick = function() if w.sentAt and now > w.sentAt + 0.5 then s.session.hold = true end end end))
        yes(took() < 5, 'pet: hold, at once')
        yes(sent('/pet back off') == 1, 'pet: and the pet is called back')

        -- hunterpettank: the pet goes first when the mob is close, whatever PullWith says
        local function hpt(f)
            return function()
                s.session.role, w.pet, w.mob.x, s.movement.returnToCamp = 'hunterpettank', 7, 60, false
                if f then f() end
            end
        end
        eq(pull(hpt()), START .. ' pet:100 role:off', 'hunterpettank: sends the pet')
        yes(s.pull.pulled, 'and that is the pull')
        eq(pull(hpt(function() w.petWont = true end)), START .. ' pet:100 cast:Snare:100@60 role:off', 'the pet will not go: PullWith')
        yes(saying('Sending in Pet Failed'), 'and it says so')
        eq(pull(hpt(function() w.mob.x = 78 end)), START .. ' cast:Snare:100@78 role:off', 'too far for the pet: PullWith')
        eq(pull(hpt(function() w.pet = 0 end)), START .. ' cast:Snare:100@60 role:off', 'no pet: PullWith')
        yes(pull(function() w.pet, w.mob.x = 7, 60 end):find('cast', 1, true), 'other roles do not send it')

        -- ── Waiting for the mob in camp ────────────────────────────────────────
        eq(wait(), 'mercRole:off', 'the mob is there: done')
        eq(s.combat.myTargetID, MOB, 'and it is the target')
        eq(wait(function() w.inCamp = 0; w.tick = function(t) if t > 5 then w.inCamp = 1 end end end), 'mercRole:off', 'waits for it')
        near(took(), 5, 0.8, 'as long as it takes')
        eq(wait(function() w.inCamp, w.nearMA = 0, 1 end), 'mercRole:off', 'next to the main assist is good enough')
        wait(function() w.inCamp, w.nearMA, s.session.role = 0, 1, 'pullertank'; w.tick = function(t) if t > 5 then w.inCamp = 1 end end end)
        near(took(), 5, 0.8, 'not for a tank, who waits for it in camp')
        eq(wait(function() w.inCamp = 0 end), 'ignore:100:waitformob', 'it never comes: ignored')
        near(took(), 45, 1, 'after 45 seconds')
        eq(s.combat.myTargetID, 0, 'and let go')
        eq(wait(function() w.xt = 0 end), 'ignore:100:waitformob', 'aggro lost: ignored')
        yes(took() < 1, 'at once')
        for _, role in ipairs({ 'hunter', 'hunterpettank' }) do eq(wait(function() s.session.role = role; w.count = 5 end), '', role .. ' does not wait'); eq(took(), 0, role .. ': no time spent') end
        eq(wait(function() s.pull.pulled = false end), '', 'nothing pulled: no wait')
        wait(function() w.gothit = function() yes(s.pull.waitingForMob, 'the hit event knows we are waiting') end end)
        wait(function() s.pull.gotHitEndWait = true end); yes(s.combat.myTargetID == MOB, 'an old hit does not count')
        wait(function() w.inCamp = 0; w.event = function() if now > 1002 then w.inCamp = 1 end end end); yes(took() < 4, 'events are read while waiting')
        eq(wait(function() w.count = 2 end), '', 'two mobs: leaves the rest to the fight')
        eq(s.combat.myTargetID, 0, 'with no target of its own')
        eq(wait(function() w.inCamp = 0; w.gothit = function() if now > 1003 then s.pull.gotHitEndWait = true end end end), 'ignore:100:waitformob', 'hit while waiting: stops')
        near(took(), 3, 0.8, 'at once')
        no(s.pull.gotHitEndWait or s.pull.waitingForMob, 'and the notes are gone')
        eq(wait(function() w.inCamp = 0; w.tick = function(t) if t > 3 then s.session.paused = true end end end), '', 'paused: leaves')
        near(took(), 3, 0.8, 'at once')
        eq(wait(function() s.combat.myTargetID, w.pick = 0, ADD end), 'mercRole:off', 'no target: picks one')
        eq(s.combat.myTargetID, ADD, 'the one the target check finds')
        wait(function() s.combat.myTargetID, s.combat.aggroTargetID = 0, '102' end)
        eq(s.combat.myTargetID, OTHER, 'or the one with aggro')
        wait(function() w.xt = ADD end);               eq(w.target, ADD, 'another mob came along: targets that one')
        wait(function() w.xt, w.holder = ADD, 1 end);  eq(w.target, MOB, 'not when the target is after somebody too')
        wait();                                        eq(sent('/target'), 0, 'the right one is left alone')
        wait(function() s.movement.faceMobOn = 2 end); eq(sent('/face nolook'), 1, 'faces the mob, slowly')
        wait(function() s.movement.faceMobOn = 0 end); eq(sent('/face'), 0, 'or not at all')
        pull(function() s.movement.faceMobOn = 3 end); yes(cmds():match('/face fast nolook$'), 'or once, when it is there')
        eq(wait(function() s.merc.on, w.merc = 1, 'ACTIVE' end), 'merc mercRole:off', 'the mercenary is sent in')
        eq(wait(function() s.merc.on, w.merc = 1, 'DEAD' end), 'mercRole:off', 'not a dead one')
        eq(wait(function() s.merc.on, w.merc, s.merc.assisting = 1, 'ACTIVE', MOB end), 'mercRole:off', 'nor one already on it')
        wait(function() w.tick = function() w.xt = 0 end; s.combat.aggroTargetID = '100' end)
        eq(s.combat.myTargetID, 0, 'nothing on us at the end: let go')

        -- Chain pulling: leave when it reaches the main assist, or when more come
        local function chain(f) return function() s.pull.chainPull, w.mob.x = 1, 100; if f then f() end end end
        eq(wait(chain(function() w.tick = function(t) w.mob.x = 100 - 20 * t end end)), 'mercRole:off', 'chain: waits for it')
        near(took(), 4, 0.8, 'chain: until it is 20 from the main assist')
        eq(s.pull.lastMobPullID, MOB, 'chain: and remembers it')
        wait(chain(function() w.tot = 2 end)); yes(took() < 1, 'chain: somebody else has it: done')
        wait(chain(function() w.xt2 = ADD end)); eq(s.combat.myTargetID, 0, 'chain: a second one: lets go')
        wait(chain(function() w.inCamp = 2 end)); eq(s.combat.myTargetID, 0, 'chain: two in camp: lets go')
        wait(chain(function() w.count = 3; w.tot = 2 end)); eq(s.combat.myTargetID, MOB, 'chain: mobs around the camp do not matter')
        wait(chain(function() w.noMA = true end)); yes(took() < 1, 'chain: no main assist, no wait')

        -- pullerpettank: the pet comes home with us and is sent at the first mob near
        local function ppt(f) return function() s.session.role, w.pet = 'pullerpettank', 7; if f then f() end end end
        eq(wait(ppt()), 'pet:101 mercRole:off', 'pet tank: sent at the mob')
        eq(s.combat.myTargetID, ADD, 'pet tank: the nearest one')
        eq(wait(ppt(function() w.petFights = true end)), 'mercRole:off', 'pet tank: already fighting')
        wait(ppt(function() w.inCamp, w.petX = 0, 200; w.tick = function(t) if t > 3 then w.inCamp = 1 end end end))
        yes(cmds():find('/pet back off; /pet follow', 1, true), 'pet tank: left behind, so it is called')
        yes(took() > 3, 'pet tank: waits for the mob')
        wait(ppt()); eq(sent('/pet'), 0, 'pet tank: a pet in camp is left alone')
        eq(wait(ppt(function() w.pet, w.petX = 0, 200 end)), 'pet:101 mercRole:off', 'pet tank: no pet to call')
        eq(sent('/pet'), 0, 'pet tank: so nothing is said')
        wait(ppt(function() w.x, w.petX = 200, 190 end)); eq(sent('/pet'), 0, 'pet tank: and one beside us')
    end)

    for k, v in pairs(realMock) do MockMQ[k] = v end
    rawset(os, 'clock', realClock); rawset(_G, 'printf', realPrintf)
    for _, m in ipairs(CLEAR) do package.loaded[m] = nil end
    if not ok then error(err, 0) end
end

return M
