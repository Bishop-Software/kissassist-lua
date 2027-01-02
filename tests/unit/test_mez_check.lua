-- tests/unit/test_mez_check.lua
-- Which mob gets mezzed, and when (#505): Mez.check with its radar (Sub DoMezStuff and
-- MezRadar, mac:7191-7437), the AE mez (mac:7441), Mez.aeCheck and Mez.breakMez, run against
-- a small world of mobs with a clock.
---@diagnostic disable: duplicate-set-field
local M = {}

function M.run(TH, MockMQ)
    TH.setSuite('test_mez_check')
    local eq, yes, no = TH.assert_eq, TH.assert_true, TH.assert_false
    package.loaded['modules.core.config'] = { get = function(_, _, default) return default end }
    package.loaded['modules.cc.mezlist']  = { share = function() end }
    local Mez = require('modules.cc.mez')

    local MEZ, AEMEZ = 'Mesmerize', 'Mass Mesmerize'
    local TANK, KILL, A, B, C = 60, 100, 101, 102, 103
    local s, me, mobs, casts, results, msgs, now, target
    local realCmdf, realDelay, realTime, realPrint = MockMQ.cmdf, MockMQ.delay, MockMQ.gettime, printf

    local function val(v) return function() return v end end
    local function mobByID(id) for _, m in ipairs(mobs) do if m.id == id then return m end end end
    local function mezLeft(m) return m and math.max(0, (m.mezUntil or 0) - now) / 1000 or 0 end
    -- The mobs a spawn search finds, closest first
    local function search(q)
        local radius = tonumber(q:match('radius (%d+)')) or 9999
        local x = tonumber(q:match('loc (%-?[%d.]+) ')) or 0  -- the mobs stand in a row, I am at 0
        local found = {}
        for _, m in ipairs(mobs) do
            if m.type == 'NPC' and math.abs(m.dist - x) <= radius and (m.hater or not q:find('xtarhater', 1, true))
               and (m.los or not q:find(' los', 1, true)) then found[#found + 1] = m end
        end
        table.sort(found, function(a, b) return a.dist < b.dist end)
        return found
    end
    local function spawn(m)
        m = m or {}
        return { ID = val(m.id or 0), Type = val(m.type), Level = val(m.level), CleanName = val(m.name), PctHPs = val(m.hp),
                 Distance = val(m.dist), X = val(m.dist), Y = val(0), LineOfSight = val(m.los), Body = { Name = val(m.body or 'Humanoid') } }
    end
    MockMQ.cmdf = function(...)
        realCmdf(...)
        local id = string.format(...):match('^/squelch /target id (%d+)')
        if id then target = tonumber(id) end
    end
    MockMQ.delay = function(ms, done)
        if not (done and done()) then now = now + ms end
        if now > 10000000 then error('it never ended', 0) end
    end
    MockMQ.gettime = function() return now end
    rawset(_G, 'printf', function(...) msgs[#msgs + 1] = string.format(...) end)

    local function mob(id, change)
        local m = { id = id, name = 'a mob', type = 'NPC', level = 60, hp = 100, dist = 20 + id % 100, los = true, hater = true }
        for k, v in pairs(change or {}) do m[k] = v end
        return m
    end
    -- An enchanter; the group kills KILL, and A and B are adds. list: other mobs instead.
    local function setup(list, change)
        MockMQ.reset()
        now, target, casts, results, msgs = 100000, KILL, {}, {}, {}
        me   = { class = 'ENC', mana = 1000, ready = { [MEZ] = true, [AEMEZ] = true }, gemTimer = 0 }
        mobs = list or { mob(KILL), mob(A), mob(B) }
        mobs[#mobs + 1] = { id = TANK, name = 'Tank', type = 'PC', hp = 100, dist = 10 }
        s = {
            session = { mainAssist = 'Tank', iAmABard = false, chaseAssist = false }, misc = { dmz = false },
            combat  = { myTargetID = KILL, aggroTargetID = tostring(KILL), xTSlot = 1, xSlotTotal = 20 }, timers = {}, arrays = { mezArray = {} },
            mez     = { on = 2, radius = 50, minLevel = 1, maxLevel = 70, stopHPs = 80, spell = MEZ, singleCount = 2,
                        aeSpell = AEMEZ, aeCount = 3, immuneIDs = '', immuneList = '', immuneNotified = {}, mezCount = {}, petBreakSpell = 'Pet Nuke' },
        }
        for i = 1, 50 do s.arrays.mezArray[i] = { 'NULL', 'NULL', 'NULL' } end
        local set = MockMQ.set
        set('TLO.Me.Class.ShortName', function() return me.class end)
        set('TLO.Me.Hovering', function() return me.hovering or false end)
        set('TLO.Me.InInstance', function() return me.instance or false end)
        set('TLO.Me.CurrentMana', function() return me.mana end)
        set('TLO.Me.Combat', false); set('TLO.Me.Invis', false); set('TLO.Me.Moving', false)
        set('TLO.Me.SpellReady', function(n) return val(me.ready[n] or false) end)
        set('TLO.Me.AltAbility', function() return val(nil) end); set('TLO.Me.AltAbilityReady', function() return val(false) end)
        set('TLO.Me.Gem', function() return val(3) end)
        set('TLO.Me.GemTimer', function() return setmetatable({ TotalSeconds = val(me.gemTimer / 1000) }, { __call = val(me.gemTimer) }) end)
        set('TLO.Me.XTarget', function(slot)
            local haters = { me.xtOther }
            for _, m in ipairs(mobs) do if m.hater then haters[#haters + 1] = m.id end end
            local id = haters[slot] or 0
            return { ID = val(id), TargetType = val(slot == 1 and me.xtOther and 'Specific PC' or 'Auto Hater'), Type = val('NPC') }
        end)
        set('TLO.SpawnCount', function(q) return val(#search(q)) end)
        set('TLO.NearestSpawn', function(i, q) return spawn(search(q)[i]) end)
        set('TLO.Spawn', function(q)
            local found = mobByID(tonumber(tostring(q):match('%d+')))
            for _, m in ipairs(mobs) do if q == '=' .. m.name and m.type ~= 'NPC' then found = m end end
            return spawn(found)
        end)
        set('TLO.Target.ID', function() return target end); set('TLO.Target.BuffsPopulated', true)
        set('TLO.Target.Type', function() return (mobByID(target) or {}).type end)
        set('TLO.Target.Tashed.ID', 0)
        set('TLO.Target.Mezzed.Name', function() return mezLeft(mobByID(target)) > 0 and mobByID(target).mezName or nil end)
        set('TLO.Target.BuffDuration', function() return { TotalSeconds = val(mezLeft(mobByID(target))) } end)
        set('TLO.Spell', function(n)
            return { Mana = val(100), MyDuration = { TotalSeconds = val(60) }, AERange = val(30),
                     Duration = setmetatable({ TotalSeconds = val(n == AEMEZ and 24 or 48) }, { __call = val(8) }) }
        end)
        Mez.loadSettings, Mez.loadZoneLists = function() end, function() end
        Mez.init(s, { debug = function() end, bookSlot = function(n) return n ~= 'No Such Mez' and 5 or nil end }, {
            castWhat = function(name, id, from)
                casts[#casts + 1] = name .. '@' .. tostring(id)
                s.lastFrom = from
                now = now + 3000
                local r = table.remove(results, 1) or 'CAST_SUCCESS'
                if r == 'CAST_SUCCESS' and name == MEZ then
                    local m = mobByID(id)
                    if m then m.mezUntil, m.mezName = now + 60000, MEZ end
                end
                return r
            end,
        }, nil, { announce = function(msg) msgs[#msgs + 1] = msg end })
        if change then change() end
    end
    -- What one check casts
    local function check()
        casts = {}
        Mez.check('Combat')
        return table.concat(casts, ' ')
    end
    local function mez(list, change) setup(list, change); return check() end
    local function told(text)
        local n = 0
        for _, m in ipairs(msgs) do if m:find(text, 1, true) then n = n + 1 end end
        return n
    end
    local function inList(id)
        for _, e in ipairs(s.arrays.mezArray) do if e[1] == tostring(id) then return true end end
        return false
    end
    local FIRST = MEZ .. '@' .. A

    local ok, err = pcall(function()
        -- ── When there is something to mez ───────────────────────────────────────────
        eq(mez(), FIRST, 'an add is mezzed, not the mob we are killing')
        yes(s.mez.mobDone, 'and the check is done')
        eq(check(), MEZ .. '@' .. B, 'then the other add')
        eq(check(), '', 'then nothing: both are mezzed')
        now = now + 40000
        eq(check(), '', 'and stay so')
        now = now + 12000
        eq(check(), FIRST, 'the first is mezzed again before it wakes')
        for what, change in pairs({
            ['mez off']                    = function() s.mez.on = 0 end,
            ['hovering']                   = function() me.hovering = true end,
            ['a zone not to fight in']     = function() s.misc.dmz = true end,
            ['nothing to kill yet']        = function() s.combat.myTargetID = 0 end,
            ['too few mobs for MezSpell|4'] = function() s.mez.singleCount = 4 end,
            ['no mez spell']               = function() s.mez.spell = '' end,
            ['the mez spell not ready']    = function() me.ready[MEZ] = false end,
            ['AE mez only']                = function() s.mez.on, s.mez.aeCount = 3, 5 end,
            ['too little mana']            = function() me.mana = 99 end,
        }) do eq(mez(nil, change), '', 'no mez: ' .. what) end
        eq(mez(nil, function() s.misc.dmz, me.instance = true, true end), FIRST, 'an instance of such a zone is fine')
        eq(mez(nil, function() me.class, s.session.iAmABard, me.ready[MEZ] = 'BRD', true, false end), FIRST, 'a bard sings without waiting for the gem')
        eq(mez(nil, function() s.mez.broke = true end), FIRST, 'after a mez broke'); no(s.mez.broke, 'the flag is cleared')
        eq(mez({ mob(KILL) }), '', 'one mob is no reason to mez')

        -- ── Which mobs are left alone ────────────────────────────────────────────────
        for what, change in pairs({
            ['a corpse']                    = { type = 'Corpse' },
            ['outside MezRadius']           = { dist = 50 },
            ['below MezStopHPs']            = { hp = 79 },
            ['above MezMaxLevel']           = { level = 71 },
            ['out of sight']                = { los = false },
            ['a giant']                     = { body = 'Giant' },
        }) do
            eq(mez({ mob(KILL), mob(A, change), mob(B) }), MEZ .. '@' .. B, what .. ': the next add is mezzed')
            eq(mez({ mob(KILL), mob(A, change) }), '', what .. ': not mezzed')
        end
        eq(mez({ mob(KILL), mob(A, { level = 20 }), mob(B) }, function() s.mez.minLevel = 21 end), MEZ .. '@' .. B, 'below MezMinLevel')
        eq(mez({ mob(KILL), mob(A, { level = 21, hp = 80, dist = 49 }) }, function() s.mez.minLevel = 21 end), FIRST, 'just within the limits')
        eq(mez({ mob(KILL), mob(A, { level = 70 }) }), FIRST, 'at MezMaxLevel')

        setup(); me.mana = 0; check(); check()
        local listed = 0
        for _, e in ipairs(s.arrays.mezArray) do if e[1] == tostring(A) then listed = listed + 1 end end
        eq(listed, 1, 'an add is listed once')

        -- A listed mob is checked again on the next pass
        setup(); me.mana = 0; check(); me.mana = 1000
        mobByID(A).type = 'Corpse'
        eq(check(), MEZ .. '@' .. B, 'an add that died since is skipped')
        no(inList(A), 'and off the list')
        setup(); me.mana = 0; check(); me.mana = 1000
        mobByID(A).dist = 60
        eq(check(), MEZ .. '@' .. B, 'and one that ran off')

        -- One that isn't fighting us any more
        for what, change in pairs({ ['charmed'] = { type = 'Pet' }, ['memory blurred'] = { hater = false } }) do
            setup(); me.mana = 0; check(); me.mana = 1000
            for k, v in pairs(change) do mobByID(A)[k] = v end
            eq(check(), MEZ .. '@' .. B, 'a listed add that was ' .. what .. ' is not mezzed')
            no(inList(A), 'and off the list: ' .. what)
        end
        -- A new add in the place of a mezzed one
        for what, change in pairs({
            ['died'] = function() mobByID(A).type = 'Corpse' end, ['is the kill target now'] = function() s.combat.myTargetID = A; mobByID(KILL).type = 'Corpse' end,
        }) do
            setup(); check(); check(); change()
            check(); mobs[#mobs + 1] = mob(C)
            eq(check(), MEZ .. '@' .. C, 'a new add is mezzed right away after a mezzed one ' .. what)
        end

        -- Immune mobs
        setup(nil, function() s.mez.immuneList = 'a rock' end); mobByID(A).name = 'a rock'
        eq(check(), MEZ .. '@' .. B, 'a mob on the MezImmune list')
        eq(told('MEZ Immune Detected -> a rock'), 1, 'is announced')
        check(); eq(told('MEZ Immune Detected'), 1, 'once')
        now = now + 60000; check(); eq(told('MEZ Immune Detected'), 2, 'a minute')
        setup(); results = { 'CAST_IMMUNE' }
        eq(check(), FIRST, 'a mob that turns out immune')
        eq(check(), MEZ .. '@' .. B, 'is not tried again')
        eq(check(), '', 'in this fight')

        -- ── The cast fails ───────────────────────────────────────────────────────────
        setup(); results = { 'CAST_FIZZLE' }
        check()
        eq(check(), FIRST, 'after a fizzle the same add is tried again')
        setup(); results = { 'CAST_RESISTED', 'CAST_RESISTED', 'CAST_RESISTED' }
        eq(check(), FIRST .. ' ' .. FIRST, 'a resist: once more right away')
        results = {}
        eq(check(), FIRST, 'and again on the next pass')
        setup(); mobByID(A).mezUntil, mobByID(A).mezName = now + 40000, MEZ .. ' Rk. II'
        eq(check(), '', 'an add with our mez on it is not mezzed again')
        eq(check(), MEZ .. '@' .. B, 'the next pass goes on to the other')
        setup(); mobByID(A).mezUntil, mobByID(A).mezName = now + 5000, MEZ
        eq(check(), FIRST, 'unless it is about to wake')

        -- ── The main assist ──────────────────────────────────────────────────────────
        local function dead() table.remove(mobs) end
        eq(mez({ mob(KILL, { dist = 5 }), mob(A) }, dead), MEZ .. '@' .. KILL, 'the main assist is dead: every mob is mezzed')
        eq(mez({ mob(A, { hp = 5 }) }, function() dead(); s.combat.myTargetID = 0 end), FIRST, 'even one that is nearly dead')
        eq(mez({ mob(A, { hp = 0 }) }, dead), '', 'but not at 0%')
        local function merc(id) return function() mobs[#mobs].type = 'Mercenary'; s.combat.myTargetID = id end end
        eq(mez(nil, merc(0)), '', 'a mercenary main assist gets its first target before anything is mezzed')
        eq(mez(nil, merc(KILL)), FIRST, 'then the adds are mezzed')
        eq(mez({ mob(A) }, function() merc(KILL)(); s.mez.singleCount = 1 end), '', 'the last mob is left awake for it')
        eq(mez({ mob(A) }, function() s.mez.singleCount = 1 end), FIRST, 'a player attacks a mezzed mob')

        -- An XTarget slot set to something else counts as one more mob (mac:7200)
        eq(mez({ mob(A) }, function() me.xtOther = 999 end), FIRST, 'a mob in an XTarget slot that is not Auto Hater counts')

        -- ── AE mez ───────────────────────────────────────────────────────────────────
        local FOUR = function() return { mob(KILL), mob(A), mob(B), mob(C) } end
        local AE   = AEMEZ .. '@' .. KILL
        local function ae(list, change) setup(list or FOUR(), function() s.mez.on = 3; if change then change() end end); return check() end
        eq(ae(), AE, 'enough mobs: the AE mez, on the closest one')
        eq(s.lastFrom, 'Mez', 'as a mez cast')
        eq(told('AE MEZ Complete'), 1, 'and it is announced')
        eq(check(), '', 'not again')
        now = now + 24001
        eq(check(), AE, 'until it has worn off')
        eq(ae({ mob(KILL), mob(A) }), '', 'too few mobs for the AE mez')
        eq(ae(nil, function() s.mez.aeCount = 0 end), '', 'no count: no AE mez')
        eq(ae(nil, function() me.class = 'NEC' end), '', 'a necromancer has none')
        eq(ae(nil, function() s.mez.immuneList = 'a mob' end), '', 'mobs a mez does not work on do not count')
        eq(ae({ mob(KILL), mob(A), mob(B, { level = 99 }) }), '', 'also when it is only one of them')
        eq(ae({ mob(KILL, { level = 99 }), mob(A), mob(B), mob(C) }), AEMEZ .. '@' .. A, 'and are not the target')
        eq(ae(nil, function() s.mez.aeSpell = 'No Such Mez' end), '', 'an AE spell I do not have')
        eq(told('Invalid AEMezSpell'), 1, 'is reported')
        local bystander = mob(150, { hater = false, dist = 45 })
        eq(ae({ mob(KILL), mob(A), mob(B), mob(C), bystander }), '', 'no AE mez with a mob in its range that is not fighting us')
        bystander.dist = 51
        eq(check(), AE, 'out of its range is fine')
        eq(ae({ mob(KILL), mob(A), mob(B), mob(C), mob(150, { hater = false, dist = 45 }) }, function() me.xtOther = 150 end), AE, 'one in my own XTarget slot is ours')
        setup({ mob(KILL), mob(A), mob(B), mob(C), bystander }); bystander.dist, s.mez.on, me.class, s.session.iAmABard = 45, 1, 'BRD', true
        eq(check(), FIRST, 'a bard mezzes one by one then')
        setup({ mob(KILL), mob(A), mob(B), mob(C), bystander, mob(151, { dist = 75 }) }); bystander.dist, s.mez.on, me.class, s.session.iAmABard, target = 51, 3, 'BRD', true, 151
        eq(check(), '', 'and it is the target the bard has that counts')
        for _, r in ipairs({ 'CAST_RESISTED', 'CAST_IMMUNE' }) do
            eq(ae(nil, function() results = { r } end), AE, r .. ' on one mob')
            now = now + 1
            eq(check(), '', r .. ': the others are mezzed, so it waits')
        end
        ae(nil, function() results = { 'CAST_FIZZLE' } end)
        eq(told('AE MEZ ' .. AEMEZ .. ' Failed -> CAST_FIZZLE'), 1, 'a fizzle is announced')
        now = now + 1
        eq(check(), AE, 'and the AE mez is tried again')
        ae(nil, function() results, me.gemTimer = { 'CAST_FIZZLE' }, 2250 end)
        now = now + 2249
        eq(check(), '', 'after a fizzle it waits for the gem'); now = now + 2
        eq(check(), AE, 'and no longer')
        eq(ae(nil, function() me.ready[AEMEZ] = false end), '', 'not ready within 5 seconds')
        me.ready[AEMEZ] = true
        eq(check(), '', 'waits a moment'); now = now + 2001
        eq(check(), AE, 'then tries again')
        ae(nil, function() s.session.chaseAssist = true end)
        yes(MockMQ.cmdCalled('/squelch /stick off'), 'chasing stops for the cast'); yes(s.session.chaseAssist, 'and goes on after it')

        setup(FOUR()); s.mez.on = 1
        eq(check(), AE .. ' ' .. FIRST, 'single and AE: the AE mez, then the adds one by one')
        setup(FOUR()); s.mez.on, s.timers.mezTimer2 = 3, now + 50000; check()
        eq(s.timers.mezTimer2, 0, 'after the AE mez every add is looked at again')
        setup(FOUR()); s.mez.on, me.class, s.session.iAmABard = 1, 'BRD', true
        eq(check(), AE, 'a bard sings only the AE mez in that pass')
        eq(check(), FIRST, 'and the single one in the next')
        setup(FOUR()); s.mez.on, me.class, s.session.iAmABard, target = 3, 'BRD', true, B
        eq(check(), AEMEZ .. '@' .. B, 'a bard sings it on the target it has')
        setup(FOUR()); s.mez.on = 2
        eq(check(), FIRST, 'single mez only: no AE mez')

        -- Mez.aeCheck: the same gate for the AE part of a fight, for mobs in sight
        local function aeCheck(list, change) setup(list or FOUR(), function() s.mez.on = 1; if change then change() end end); Mez.aeCheck(); return table.concat(casts, ' ') end
        eq(aeCheck(), AE, 'aeCheck: enough mobs')
        eq(aeCheck(nil, function() s.mez.on = 3 end), AE, 'aeCheck: also with AE mez only')
        eq(aeCheck({ mob(KILL), mob(A), mob(B, { los = false }) }), '', 'aeCheck: mobs out of sight do not count')
        eq(aeCheck({ mob(KILL, { level = 99 }), mob(A), mob(B), mob(C) }), AEMEZ .. '@' .. A, 'aeCheck: nor do mobs it does not work on')
        for what, change in pairs({
            ['mez off']         = function() s.mez.on = 0 end,
            ['single mez only'] = function() s.mez.on = 2 end,
            ['a bystander']     = function() mobs[#mobs + 1] = mob(150, { hater = false, dist = 45 }) end,
            ['no aggro']        = function() s.combat.aggroTargetID = '' end,
            ['a corpse target'] = function() mobByID(KILL).type = 'Corpse' end,
            ['no AE spell']     = function() s.mez.aeSpell = '' end,
            ['no AE count']     = function() s.mez.aeCount = 0 end,
            ['its timer']       = function() s.timers.mezAE = now + 1 end,
        }) do eq(aeCheck(nil, change), '', 'aeCheck: not with ' .. what) end

        -- ── Breaking a mez for the pet tank ──────────────────────────────────────────
        setup(); Mez.breakMez()
        eq(table.concat(casts), 'Pet Nuke@' .. KILL, 'breakMez: on the mob we fight'); eq(s.lastFrom, 'BreakMez', 'breakMez: as a mez break')
        setup(); s.combat.myTargetID, target = 0, B; Mez.breakMez()
        eq(table.concat(casts), 'Pet Nuke@' .. B, 'breakMez: or on my target')
        setup(); s.combat.myTargetID, target = 0, 0; Mez.breakMez()
        eq(#casts, 0, 'breakMez: not without one')
        setup(); s.mez.petBreakSpell = 'null'; Mez.breakMez()
        eq(#casts, 0, 'breakMez: not without a spell')
    end)
    MockMQ.cmdf, MockMQ.delay, MockMQ.gettime = realCmdf, realDelay, realTime
    rawset(_G, 'printf', realPrint)
    for _, name in ipairs({ 'modules.core.config', 'modules.cc.mezlist', 'modules.cc.mez' }) do package.loaded[name] = nil end
    yes(ok, 'mez check: no error (' .. tostring(err) .. ')')
end

return M
