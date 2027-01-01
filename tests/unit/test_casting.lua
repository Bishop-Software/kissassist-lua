-- tests/unit/test_casting.lua
-- The casting engine (#505): Cast.castWhat and what it calls for spells, AAs, discs, items,
-- skills and commands (mac:2467-2915), memorizing into the misc gems (mac:3082-3227) and the
-- buff stacking check (mac:2946), run against a small world with a clock, gems and a target.
local M = {}

function M.run(TH, MockMQ)
    TH.setSuite('test_casting')
    local eq, yes, no = TH.assert_eq, TH.assert_true, TH.assert_false
    local Events, Avoid = { doCastEvents = function() end }, { tick = function() return false end }
    local loaded, stubbed = {}, { 'modules.core.config', 'modules.control.events', 'modules.movement.avoid', 'modules.cast' }
    for _, name in ipairs(stubbed) do loaded[name], package.loaded[name] = package.loaded[name], nil end
    package.loaded['modules.core.config']    = { get = function(_, _, default) return default end }
    package.loaded['modules.control.events'] = Events
    package.loaded['modules.movement.avoid'] = Avoid
    local Cast = require('modules.cast')

    local ME, MOB, TANK, CLERIC, ADD = 1, 50, 60, 61, 70
    local s, w, me, things, gems, spawns, target, bard, said
    local realCmd, realCmdf, realDelay, realClock, realPrint = MockMQ.cmd, MockMQ.cmdf, MockMQ.delay, os.clock, printf

    local function val(v) return function() return v end end
    -- A TLO object: fields read as members, a value when called. A nested field must be a table,
    -- so a member the world doesn't have fails instead of reading nil two levels down.
    local function obj(fields, value)
        return setmetatable({}, {
            __call  = function() return value end,
            __index = function(_, k)
                local v = fields[k]
                if type(v) == 'table' or type(v) == 'function' then return v end
                return val(v)
            end,
        })
    end
    local function secs(n) return obj({ TotalSeconds = n }, n and n * 1000) end
    local function called(cmd) return MockMQ.cmdCalled(cmd) end
    local function count(pattern)
        local n = 0
        for _, c in ipairs(MockMQ.calls()) do if c:find(pattern) then n = n + 1 end end
        return n
    end
    local function gemOf(name) for i = 1, 13 do if gems[i] == name then return i end end end
    local function ready(name, kind)
        local t = things[name]
        return t ~= nil and t.kind == kind and w.now >= (t.readyAt or 0) and (kind ~= 'spell' or gemOf(name) ~= nil)
    end

    -- Start using something: it goes on its reuse timer when the cast ends, and the chat line
    -- with the outcome (w.outcomes, in order; none = it landed) is read after that.
    local function use(name)
        local t = things[name]
        if not t or w.casting or w.dead then return end
        w.used[#w.used + 1] = name
        local outcome = table.remove(w.outcomes, 1)
        w.casting = { id = t.id, name = name, ends = w.now + (t.cast or 0), outcome = outcome }
        if (t.cast or 0) == 0 then w.step() end
    end
    local function step()
        for i = #w.later, 1, -1 do
            if w.now >= w.later[i][1] then table.remove(w.later, i)[2]() end
        end
        local c = w.casting
        if c and w.now >= c.ends then
            local t = things[c.name]
            w.casting = nil
            w.line = c.outcome
            if c.outcome ~= 'CAST_FIZZLE' then t.readyAt = w.now + (t.recast or 0) + 0.5 end
            if t.oneUse then t.gone = true end
        end
    end
    local function after(seconds, fn) w.later[#w.later + 1] = { w.now + seconds, fn } end
    local function play(cmd)
        local id   = tonumber(cmd:match('^/squelch /target id (%d+)'))
        local gem  = tonumber(cmd:match('CSPW_Spell(%d+) rightmouseup'))
        local slot, mem = cmd:match('^/memspell (%d+) "(.-)"')
        local act  = tonumber(cmd:match('^/alt act (%d+)')) or tonumber(cmd:match('^/disc (%d+)'))
        if id then target = id
        elseif cmd == '/squelch /target clear' then target = 0
        elseif gem then gems[gem + 1] = nil
        elseif mem then
            w.book = true
            after(4, function() gems[tonumber(slot)] = mem; things[mem].readyAt = w.now + 2 end)
        elseif act then
            for name, t in pairs(things) do if t.id == act then use(name) return end end
        elseif cmd:find('^/cast ') or cmd:find('^/useitem ') or cmd:find('^/doability ') then use(cmd:match('"(.-)"'))
        elseif cmd == '/stopcast' then
            w.casting = nil
            if w.onStop then w.onStop() end
        elseif cmd == '/stand' then me.sitting = false
        elseif cmd == '/sit' then me.sitting = true
        elseif cmd == '/autoinventory' then w.cursor = nil
        elseif cmd == '/windowstate spellbookwnd close' then w.book = false
        elseif cmd == '/squelch /nav stop' then w.nav = false; after(0.3, function() me.moving = false end)
        end
    end
    MockMQ.cmd  = function(cmd) realCmd(cmd); play(cmd) end
    MockMQ.cmdf = function(...) realCmdf(...); play(string.format(...)) end
    MockMQ.delay = function(ms, done)
        local ends = w.now + ms / 1000
        repeat
            w.now = w.now + 0.01
            w.step()
        until w.now >= ends or done and done()
        if w.now > 600 then error('it never ended', 0) end
    end
    rawset(os, 'clock', function() return w.now end)
    rawset(_G, 'printf', function(...) said[#said + 1] = string.format(...) end)
    local function told(text)
        for _, line in ipairs(said) do if line:find(text, 1, true) then return true end end
        return false
    end
    Events.doCastEvents = function()
        if w.line then s.cast.castReturn, w.line = w.line, nil end
    end
    Avoid.tick = function() return w.running or false end

    local function setup()
        MockMQ.reset()
        said, target = {}, MOB
        w  = { now = 100, used = {}, outcomes = {}, later = {}, buffs = {}, group = {}, step = step, stacks = {} }
        me = { mana = 1000, endurance = 1000, class = 'WIZ', sub = 'GOLD', buffs = {} }
        things = {
            ['Fire Bolt']    = { kind = 'spell', id = 101, cast = 3, recast = 1, mana = 100, target = 'Single', type = 'Detrimental' },
            ['Slow Nuke']    = { kind = 'spell', id = 102, cast = 3, recast = 12, mana = 100, target = 'Single', type = 'Detrimental' },
            ['Shield']       = { kind = 'spell', id = 103, cast = 2, recast = 1, mana = 50, target = 'Single', type = 'Beneficial' },
            ['Self Shield']  = { kind = 'spell', id = 104, cast = 2, recast = 1, mana = 50, target = 'Self', type = 'Beneficial' },
            ['Long Buff']    = { kind = 'spell', id = 105, cast = 2, recast = 60, mana = 50, target = 'Self', type = 'Beneficial' },
            ['Rain']         = { kind = 'spell', id = 106, cast = 2, recast = 1, mana = 50, target = 'Free Target', type = 'Detrimental' },
            ['Quick AA']     = { kind = 'aa', id = 201, cast = 0, recast = 60 },
            ['Slow AA']      = { kind = 'aa', id = 202, cast = 4, recast = 60 },
            ['Big Disc']     = { kind = 'disc', id = 301, cast = 0, recast = 30, endurance = 200, target = 'Single' },
            ['Quick Clicky'] = { kind = 'item', id = 401, cast = 0, recast = 30 },
            ['Slow Clicky']  = { kind = 'item', id = 402, cast = 5, recast = 30 },
            ['Kick']         = { kind = 'skill', id = 501, cast = 0, recast = 6 },
        }
        gems   = { 'Fire Bolt', 'Slow Nuke', 'Shield', 'Self Shield', 'Rain', nil, nil, 'Old Spell' }
        things['Old Spell'] = { kind = 'spell', id = 107, cast = 2, recast = 1, mana = 50, target = 'Self' }
        things['Old Long']  = { kind = 'spell', id = 108, cast = 2, recast = 1, mana = 50, target = 'Self' }
        spawns = {
            [ME] = { type = 'PC', hp = 100, dist = 0 },
            [MOB] = { type = 'NPC', hp = 100, dist = 20 }, [ADD] = { type = 'NPC', hp = 100, dist = 30 },
            [TANK] = { type = 'PC', hp = 100, name = 'Tank' }, [CLERIC] = { type = 'PC', hp = 100, name = 'Cleric' },
        }
        s = {
            session  = { iAmABard = false, iAmMA = false, mainAssist = 'Tank', heals = false, hold = false },
            combat   = { combatStart = false, attacking = false, aggroTargetID = '', myTargetID = 0, xTSlot = 3 },
            heal     = { healsOn = 0, healsArray = {}, groupHealArray = {}, singleHealPointMA = 70, groupWatchPct = 20 },
            cast     = { reMemCast = false, reMemCastLW = false, reMemWaitLong = 'null', reMemWaitShort = 'null' },
            movement = { dontMoveMe = false }, mez = {}, buffs = {}, arrays = {}, pull = {},
        }
        local set = MockMQ.set
        set('TLO.Me.ID', ME); set('TLO.Me.Class.ShortName', function() return me.class end)
        set('TLO.Me.Invis', function() return me.invis or false end)
        set('TLO.Me.Sitting', function() return me.sitting or false end)
        set('TLO.Me.Stunned', function() return me.stunned or false end)
        set('TLO.Me.Moving', function() return me.moving or false end)
        set('TLO.Me.Mount.ID', function() return me.mount end)
        set('TLO.Me.CurrentMana', function() return me.mana end)
        set('TLO.Me.CurrentEndurance', function() return me.endurance end)
        set('TLO.Me.Subscription', function() return me.sub end)
        set('TLO.Me.Casting.ID', function() return w.casting and w.casting.id or w.stuck or nil end)
        set('TLO.Window', function(name) return obj({ Open = function()
            if name == 'CastingWindow' then return w.casting ~= nil end
            return name == 'SpellBookWnd' and w.book or false
        end }) end)
        set('TLO.Me.Gem', function(key)
            if type(key) == 'number' then
                return obj({ Name = gems[key], ID = gems[key] and things[gems[key]].id }, gems[key])
            end
            return obj({}, gemOf(key))
        end)
        set('TLO.Me.GemTimer', function(name)
            local t = things[name]
            return val(gemOf(name) and math.max(0, (t.readyAt or 0) - w.now) * 1000)
        end)
        set('TLO.Me.SpellReady', function(name) return val(ready(name, 'spell')) end)
        set('TLO.Me.Book', function(name) return val(things[name] and things[name].kind == 'spell' and not things[name].unknown and 5 or nil) end)
        set('TLO.Me.AltAbility', function(name)
            local t = things[name]
            local is = t and t.kind == 'aa'
            return obj({ ID = is and t.id, Spell = obj({ CastTime = is and (t.cast or 0) * 1000 }) }, is and t.id or nil)
        end)
        set('TLO.Me.AltAbilityReady', function(name) return val(ready(name, 'aa')) end)
        set('TLO.Me.CombatAbility', function(name)
            local t = things[name]
            local is = t and t.kind == 'disc'
            return obj({ ID = is and t.id }, is and name or nil)
        end)
        set('TLO.Me.CombatAbilityReady', function(name) return val(ready(name, 'disc')) end)
        set('TLO.Me.ActiveDisc.ID', function() return w.activeDisc end)
        set('TLO.Me.Skill', function(name) return val(things[name] and things[name].kind == 'skill' and 100 or 0) end)
        set('TLO.Me.AbilityReady', function(name) return val(ready(name, 'skill')) end)
        set('TLO.Me.ItemReady', function(q)
            local name = q:gsub('^=', '')
            return val(ready(name, 'item') and not things[name].gone)
        end)
        set('TLO.FindItem', function(q)
            local t = things[(q:gsub('^=', ''))]
            local is = t and t.kind == 'item' and not t.gone and not t.worn
            return obj({ ID = is and t.id, Prestige = is and t.prestige or false, Spell = obj({ TargetType = is and t.target }),
                         Clicky = obj({ CastTime = secs(is and t.cast or nil) }) })
        end)
        set('TLO.InvSlot', function(slot) return obj({ Item = obj({ Name = slot == 'charm' and w.charm or nil }) }) end)
        set('TLO.Me.XTarget', function(slot) return obj({ ID = slot == 3 and w.hater or 0 }) end)
        set('TLO.Me.Buff', function(name) return obj({ ID = me.buffs[name] }) end)
        set('TLO.Me.Song', function(name) return obj({ ID = w.song == name and 9 or nil }) end)
        set('TLO.Spell', function(name)
            local t = things[name]
            if not t or t.kind == 'item' or t.kind == 'aa' or t.kind == 'skill' then t = nil end
            local f = t and t.effects or {}
            return obj({
                TargetType = t and t.target, SpellType = t and t.type, Mana = t and t.mana, EnduranceCost = t and t.endurance,
                Range = t and t.range, AERange = t and t.aeRange, MyRange = t and t.range and t.range + (w.focusRange or 0),
                CastTime = t and (t.cast or 0) * 1000, MyCastTime = t and (t.cast or 0) * 1000, RecastTime = secs(t and t.recast),
                Duration = secs(t and t.duration), DurationWindow = t and t.durationWindow, Name = t and name, NumEffects = #f,
                HasSPA = function(n) for _, e in ipairs(f) do if e[1] == n then return val(true) end end return val(false) end,
                Attrib = function(k) return val(f[k] and f[k][1]) end, Base2 = function(k) return val(f[k] and f[k][2]) end,
                WillStack = function(other) return val(w.stacks[name] ~= other) end,
            }, t and name)
        end)
        set('TLO.AltAbility', function(name)
            local t = things[name]
            return obj({ Spell = obj({ Trigger = function() return obj({ ID = t and t.trigger and 900, Name = t and t.trigger }) end }) })
        end)
        set('TLO.Target.ID', function() return target end)
        set('TLO.Target.Type', function() return spawns[target] and spawns[target].type end)
        set('TLO.Target.PctHPs', function() return spawns[target] and spawns[target].hp end)
        set('TLO.Target.CanSplashLand', function() return not w.noSplash end)
        set('TLO.Target.BuffsPopulated', true)
        set('TLO.Target.Buff', function(key)
            local b = type(key) == 'number' and w.buffs[key]
            for _, one in ipairs(w.buffs) do if one.name == key then b = one end end
            return obj({ ID = b and 1, Name = b and b.name })
        end)
        set('TLO.Target.BuffDuration', function(key)
            local b = type(key) == 'number' and w.buffs[key]
            for _, one in ipairs(w.buffs) do if one.name == key then b = one end end
            return secs(b and b.left)
        end)
        set('TLO.Spawn', function(q)
            local sp = spawns[tonumber(tostring(q):match('%d+'))]
            for _, one in pairs(spawns) do if q == '=' .. (one.name or '?') then sp = one end end
            local id
            for k, one in pairs(spawns) do if one == sp then id = k end end
            return obj({ ID = id, PctHPs = sp and sp.hp, Dead = sp and sp.dead, Distance = sp and sp.dist, Type = sp and sp.type })
        end)
        set('TLO.Group.Members', function() return #w.group end)
        set('TLO.Group.Member', function(i) return obj({ PctHPs = i == 0 and 100 or w.group[i], Hovering = w.hovering == i }) end)
        set('TLO.Cursor.ID', function() return w.cursor and 5 end)
        set('TLO.Cursor.NoRent', function() return w.cursor == 'norent' end)
        set('TLO.Navigation.Active', function() return w.nav or false end)
        set('TLO.MoveTo.Moving', false); set('TLO.Stick.Active', function() return w.stick or false end)
        Cast.init(s, { debug = function() end, pullAggroID = function() return w.pullAggro or 0 end, resolveCastRank = function(n) return w.ranks and w.ranks[n] or n end })
        s.cast.reMemMiscSpell, s.cast.reMemMiscSpellLW = 'Old Spell', 'Old Long'
        Cast.setCond({ eval = function(n) return n ~= 9 end })
        bard = {}
        Cast.setBard({
            pauseMedley  = function() bard[#bard + 1] = 'pause' end,
            resumeMedley = function() bard[#bard + 1] = 'resume' end,
            queueCast    = function(name, now, wait, id)
                bard[#bard + 1] = string.format('queue %s %s %s %s', name, tostring(now), tostring(wait), tostring(id))
                return 'CAST_SUCCESS'
            end,
        })
    end
    local function used() return table.concat(w.used, ', ') end
    local function cast(name, id, from, ...) return Cast.castWhat(name, id or MOB, from or 'dps', ...) end

    local ok, err = pcall(function()
        -- ── Which kind of ability it is, and whether it's ready ──────────────────────
        for _, c in ipairs({
            { 'Fire Bolt', '/cast "Fire Bolt"' }, { 'Quick AA', '/alt act 201' }, { 'Big Disc', '/disc 301' },
            { 'Quick Clicky', '/useitem "Quick Clicky"' }, { 'Kick', '/doability "Kick"' }, { 'command:/say hi', '/docommand /say hi' },
        }) do
            setup()
            eq(cast(c[1]), 'CAST_SUCCESS', c[1] .. ' is cast')
            yes(called(c[2]), c[1] .. ' goes out as ' .. c[2])
            if not c[1]:find('command:', 1, true) then
                eq(used(), c[1], c[1] .. ' is used once')
                things[c[1]].readyAt = w.now + 60
                eq(cast(c[1]), 'CAST_RECOVER', c[1] .. ' on its reuse timer is not ready')
                eq(#w.used, 1, c[1] .. ' is not tried while it is on its timer')
            end
        end

        setup()
        eq(cast('No Such Thing'), 'CAST_NOT_FOUND', 'a name that is nothing I have')
        yes(told('not found'), 'and it says so')
        setup()
        w.ranks = { ['Fire Bolt'] = 'Fire Bolt Rk. II' }
        things['Fire Bolt Rk. II'], gems[1] = things['Fire Bolt'], 'Fire Bolt Rk. II'
        eq(cast('Fire Bolt'), 'CAST_SUCCESS', 'a name without its rank')
        yes(called('/cast "Fire Bolt Rk. II"'), 'is cast as the rank I have')

        setup()
        things['Fire Bolt'].cast = 10
        after(1, function() w.inner = cast('Shield', TANK, 'Buffs') end)
        cast('Fire Bolt')
        eq(w.inner, 'CAST_CASTING', 'nothing else starts while a cast is going')
        eq(used(), 'Fire Bolt', 'and the first cast is not disturbed')
        setup()
        w.running = true
        eq(cast('Fire Bolt'), 'CAST_CANCELLED', 'nothing is cast while running from an avoided mob')
        eq(#w.used, 0, 'nothing went out')

        setup()
        w.charm, things['Slow Clicky'].worn = 'Slow Clicky', true
        eq(cast('Slow Clicky', ME, 'Buffs'), 'CAST_SUCCESS', 'a worn clicky FindItem does not see')
        yes(w.now >= 105, 'is waited for until its cast ends')
        things['Slow Clicky'].readyAt = w.now + 30
        eq(cast('Slow Clicky', ME, 'Buffs'), 'CAST_RECOVER', 'and is still known while on its timer')

        setup()
        eq(cast('Fire Bolt', MOB, 'dps', 9), 'CAST_COND_FAILED', 'a false condition')
        eq(#w.used, 0, 'stops the cast')
        eq(cast('Fire Bolt', MOB, 'dps', 1), 'CAST_SUCCESS', 'a true one does not')

        -- Casting with no casting window: the client is stuck (Sub CheckStuckGems, mac:16017)
        local function stuckGem()
            setup(); things['Origin'] = { kind = 'aa', id = 203, cast = 0, recast = 60 }
            w.stuck, w.onStop = 101, function() w.stuck = nil end
        end
        stuckGem()
        eq(cast('Fire Bolt'), 'CAST_SUCCESS', 'a stuck gem is freed and the spell cast')
        yes(called('/alt act 203'), 'with the Origin AA')
        stuckGem(); s.cast.checkStuckGem = false
        eq(cast('Fire Bolt'), 'CAST_NO_RESULT', 'not with CheckStuckGem off')
        no(called('/alt act 203'), 'then Origin is not used')

        -- ── Mana and endurance ───────────────────────────────────────────────────────
        setup(); me.mana = 99
        eq(cast('Fire Bolt'), 'CAST_NEEDMANA', 'too little mana')
        eq(#w.used, 0, 'nothing is cast without the mana')
        setup(); me.mana, things['Fire Bolt'].mana = 0, 0
        eq(cast('Fire Bolt'), 'CAST_SUCCESS', 'a free spell needs no mana')
        setup(); me.endurance = 200
        eq(cast('Big Disc'), 'CAST_NO_RESULT', 'a disc needs more endurance than it costs')
        eq(#w.used, 0, 'nothing is used without the endurance')

        -- ── Target ───────────────────────────────────────────────────────────────────
        setup()
        cast('Shield', TANK, 'Buffs')
        eq(target, TANK, 'the target of the cast is targeted')
        yes(called('/squelch /target clear'), 'the old target is cleared first')
        setup()
        cast('Fire Bolt', MOB)
        eq(count('/target'), 0, 'no targeting when it is the target already')
        setup()
        cast('Self Shield', ME, 'Buffs')
        eq(target, MOB, 'a self spell leaves the target alone')
        setup(); things['Quick Clicky'].target = 'Self'
        cast('Quick Clicky', ME, 'Buffs')
        eq(target, MOB, 'and so does a self clicky')
        setup()
        cast('Fire Bolt', 999)
        eq(target, MOB, 'a mob that is gone is not targeted when I have a target')

        -- ── Invisible ────────────────────────────────────────────────────────────────
        for _, name in ipairs({ 'Fire Bolt', 'Quick AA', 'Big Disc', 'Quick Clicky', 'Kick' }) do
            setup(); me.invis = true
            eq(cast(name), 'CAST_CANCELLED', name .. ' is not used while invisible')
            eq(#w.used, 0, name .. ' does not break my invisibility')
            eq(cast(name, TANK, 'SingleHeal'), 'CAST_SUCCESS', name .. ' is used for a heal')
        end

        -- ── Standing, sitting and moving ─────────────────────────────────────────────
        for _, name in ipairs({ 'Fire Bolt', 'Quick AA', 'Quick Clicky' }) do
            setup(); me.sitting = true
            eq(cast(name), 'CAST_SUCCESS', name .. ' is used from sitting')
            yes(called('/stand'), 'after standing up for ' .. name)
            setup(); me.sitting, me.mount = true, 5
            cast(name)
            no(called('/stand'), 'not on a mount: ' .. name)
        end
        setup(); me.sitting = true
        cast('Fire Bolt')
        yes(called('/sit'), 'back to sitting after a spell')
        setup(); me.sitting, s.combat.combatStart = true, true
        cast('Fire Bolt')
        no(called('/sit'), 'not during a fight')
        setup()
        cast('Fire Bolt')
        no(called('/sit'), 'and not when I was standing')

        setup(); me.moving, w.nav = true, true
        eq(cast('Fire Bolt'), 'CAST_SUCCESS', 'a spell with a cast time while running')
        yes(called('/squelch /nav stop'), 'stops first')
        setup(); me.moving, w.nav, s.session.hold = true, true, true
        eq(cast('Fire Bolt'), 'CAST_NO_RESULT', 'on hold the spell waits')
        no(called('/squelch /nav stop'), 'and the movement is left alone')
        setup(); me.moving, w.nav = true, true
        cast('Quick AA')
        no(called('/squelch /nav stop'), 'an instant AA does not stop me')

        -- ── Spells: outcomes and trying again ────────────────────────────────────────
        setup()
        cast('Fire Bolt')
        yes(w.now >= 103, 'the cast is waited for')
        for _, outcome in ipairs({ 'CAST_FIZZLE', 'CAST_INTERRUPTED', 'CAST_RESISTED' }) do
            setup(); w.outcomes = { outcome }
            eq(cast('Fire Bolt'), 'CAST_SUCCESS', outcome .. ': cast again')
            eq(#w.used, 2, outcome .. ': a second try')
            setup(); w.outcomes = { outcome, outcome, outcome }
            eq(cast('Fire Bolt'), outcome, outcome .. ' twice is the result')
            eq(#w.used, 2, outcome .. ': no third try')
            setup(); w.outcomes = { outcome }
            eq(cast('Slow Nuke'), outcome, outcome .. ' of a spell with a long recast is the result')
            eq(#w.used, 1, outcome .. ': a long recast is not waited for')
        end
        for _, outcome in ipairs({ 'CAST_IMMUNE', 'CAST_TAKEHOLD', 'CAST_OUTOFRANGE', 'CAST_CANNOTSEE' }) do
            setup(); w.outcomes = { outcome }
            eq(cast('Fire Bolt'), outcome, outcome .. ' is the result')
            eq(#w.used, 1, outcome .. ' is not tried again')
        end
        setup(); w.outcomes = { 'CAST_STUNNED' }
        after(3, function() me.stunned = true end); after(5, function() me.stunned = false end)
        eq(cast('Fire Bolt'), 'CAST_SUCCESS', 'stunned during the cast: cast again')
        yes(w.now >= 108, 'once the stun is over')
        setup(); me.stunned = true
        after(2, function() me.stunned = false end)
        cast('Fire Bolt')
        yes(w.now >= 105, 'a stun is waited out before the cast')

        setup(); w.noSplash = true
        eq(cast('Rain'), 'CAST_NO_RESULT', 'a splash spell that cannot land here')
        eq(#w.used, 0, 'is not cast')
        w.noSplash = false
        eq(cast('Rain'), 'CAST_SUCCESS', 'and is where it can')
        setup(); gems[1] = nil
        eq(Cast.castSpell('Fire Bolt', 'dps'), 'CAST_NO_RESULT', 'castSpell needs the spell in a gem')
        yes(told('Not Memed'), 'and says so')

        -- ── Cutting a cast short ─────────────────────────────────────────────────────
        for _, from in ipairs({ 'dps', 'burn', 'GoM' }) do
            setup(); after(1, function() spawns[MOB].hp = 0 end)
            eq(cast('Fire Bolt', MOB, from), 'CAST_CANCELLED', from .. ': the mob died')
            yes(called('/stopcast') and w.now < 102, from .. ': the cast is stopped at once')
            setup(); after(1, function() spawns[MOB].type = 'Corpse'; target = 0 end)
            eq(cast('Fire Bolt', MOB, from), 'CAST_CANCELLED', from .. ': the target is gone')
        end
        local function hurtTank(change)
            setup()
            s.heal.healsOn, s.heal.healsArray, me.class = 1, { { name = 'Remedy|80|MA' } }, 'CLR'
            w.tankHp = 50
            after(1, function() if spawns[TANK] then spawns[TANK].hp = w.tankHp end end)
            if change then change() end
        end
        setup(); s.cast.castingInterruptOn = 0; after(1, function() spawns[TANK].hp = 0 end)
        eq(cast('Shield', TANK, 'GoM'), 'CAST_SUCCESS', 'a GoM cast on a player is not a cast on a mob')
        hurtTank()
        eq(cast('Fire Bolt'), 'CAST_CANCELLED', 'the main assist needs a heal: the nuke is stopped')
        eq(s.cast.castReturn, 'CAST_CANCELLED', 'and castReturn says so too')
        hurtTank(function() s.cast.castingInterruptOn = 8 end)
        eq(cast('Fire Bolt'), 'CAST_CANCELLED', 'also when Casting Interrupt is for DPS only')
        for what, change in pairs({
            ['the main assist is hurt but above the heal point'] = function() w.tankHp = 75 end,
            ['a lower heal point of my own'] = function() s.heal.singleHealPointMA = 40 end,
            ['a dead main assist'] = function() w.tankHp, spawns[TANK].dead = 0, true end,
            ['heals off']       = function() s.heal.healsOn = 0 end,
            ['only life taps']  = function() s.heal.healsArray = { { name = 'Lifetap|80|tap' } } end,
            ['a magician']      = function() me.class = 'MAG' end,
            ['no main assist']  = function() s.session.mainAssist = '' end,
        }) do
            hurtTank(change)
            eq(cast('Fire Bolt'), 'CAST_SUCCESS', what .. ': the nuke goes on')
        end
        for _, from in ipairs({ 'SingleHeal', 'GroupHeal', 'Heal', 'Cure', 'Mez', 'MezMobs', 'BreakMez', 'CharmMobs', 'CharmMezDebuff',
                                'MezDebuff', 'RezCheck', 'RezCheckA', 'RezCheckG', 'RezCheckX', 'GroupEscape', 'summoncorpse-nomem' }) do
            hurtTank()
            eq(cast('Fire Bolt', MOB, from), 'CAST_SUCCESS', from .. ' is never cut short for another heal')
        end
        hurtTank()
        eq(cast('Shield', CLERIC, 'Buffs'), 'CAST_CANCELLED', 'a buff is stopped for a heal')
        hurtTank(function() s.cast.castingInterruptOn = 0 end)
        eq(cast('Shield', CLERIC, 'Buffs'), 'CAST_SUCCESS', 'not with Casting Interrupt off')
        hurtTank(function() w.group = { 100, 10 }; spawns[TANK] = nil end)
        eq(cast('Shield', CLERIC, 'Buffs'), 'CAST_CANCELLED', 'or for a hurt group member')
        hurtTank(function() w.group, w.hovering = { 100, 0 }, 2; spawns[TANK] = nil end)
        eq(cast('Shield', CLERIC, 'Buffs'), 'CAST_SUCCESS', 'not for one who is dead and has not released')
        hurtTank()
        after(0.05, function() spawns[TANK].hp = 50 end)
        eq(cast('Quick AA', ME, 'Buffs'), 'CAST_SUCCESS', 'an instant AA has gone off already')
        no(called('/stopcast'), 'so there is nothing to stop')
        setup(); after(1, function() s.heal.needCuring = true end)
        eq(cast('Shield', CLERIC, 'Buffs'), 'CAST_CANCELLED', 'or for a cure')
        setup(); after(1, function() s.mez.broke = true end)
        eq(cast('Shield', CLERIC, 'Buffs'), 'CAST_CANCELLED', 'or when a mez broke')
        setup(); s.cast.castingInterruptOn = 2; after(1, function() s.mez.broke, s.heal.needCuring = true, true end)
        eq(cast('Shield', CLERIC, 'Buffs'), 'CAST_SUCCESS', 'only for the kinds in CastingInterruptOn')
        -- A heal that isn't needed any more (Sub CastInteruptHeals, mac:3231)
        local function heal(healAt, hp, change)
            setup(); s.heal.castHealPct, spawns[TANK].hp = healAt, 40
            after(1, function() spawns[TANK].hp = hp end)
            if change then change() end
            return cast('Shield', TANK, 'SingleHeal')
        end
        eq(heal(80, 81), 'CAST_CANCELLED', 'a heal stops when the target is above its HP%')
        yes(called('/stopcast') and w.now < 102, 'at once')
        yes(told('Shield interrupted: target is at 81% health'), 'and it says why')
        eq(heal(80, 80), 'CAST_SUCCESS', 'not at its HP%')
        eq(heal(50, 98), 'CAST_SUCCESS', 'an emergency heal goes on')
        eq(heal(50, 99), 'CAST_CANCELLED', 'until the target is full')
        eq(heal(100, 100), 'CAST_SUCCESS', 'an entry at 100% is always wanted')
        eq(heal(80, 100, function() s.cast.castingInterruptOn = 58 end), 'CAST_SUCCESS', 'not without heals in CastingInterruptOn')
        eq(heal(80, 100, function() spawns[TANK].type = 'NPC' end), 'CAST_SUCCESS', 'a life tap is cast on a healthy mob')
        eq(heal(80, 50, function() after(1, function() target = CLERIC end) end), 'CAST_SUCCESS', 'targeting someone healthy does not stop it')
        setup(); s.heal.castHealPct, things['Promised Heal'], gems[6] = 80, things['Shield'], 'Promised Heal'
        eq(cast('Promised Heal', TANK, 'SingleHeal'), 'CAST_SUCCESS', 'a promised heal goes on')
        setup()
        eq(cast('Shield', TANK, 'Cure'), 'CAST_SUCCESS', 'and so does a cure on a healthy target')

        -- A buff that can't land or isn't safe (Sub CastInteruptBuffs, mac:3286)
        local function buff(change, from, name)
            setup(); things['Shield'].range, things['Self Shield'].range = 100, 0
            after(1, change)
            return cast(name or 'Shield', TANK, from or 'Buffs')
        end
        for what, change in pairs({
            ['I am invisible']         = function() me.invis = true end,
            ['target is dead or gone'] = function() spawns[TANK].type = 'Corpse' end,
            ['target is out of range'] = function() spawns[TANK].dist = 101 end,
            ['a mob is attacking']     = function() w.hater = MOB end,
        }) do
            for _, from in ipairs({ 'Buffs', 'buffs-nomem', 'Regenother' }) do
                eq(buff(change, from), 'CAST_CANCELLED', from .. ' stops: ' .. what)
                yes(told('Shield interrupted: ' .. what), 'and says so: ' .. what)
            end
            eq(buff(change, 'KissCast'), 'CAST_SUCCESS', 'other casts go on: ' .. what)
            eq(buff(function() s.cast.castingInterruptOn = 60; change() end), 'CAST_SUCCESS', 'not without buffs in CastingInterruptOn: ' .. what)
            eq(buff(change, 'Buffs', 'Self Shield'), 'CAST_SUCCESS', 'a self buff goes on: ' .. what)
        end
        eq(buff(function() spawns[TANK] = nil end), 'CAST_CANCELLED', 'a target that zoned')
        eq(buff(function() spawns[TANK].dead = true end), 'CAST_CANCELLED', 'or died and has not released')
        eq(buff(function() spawns[TANK].dist = 100 end), 'CAST_SUCCESS', 'just in range')
        eq(buff(function() spawns[TANK].dist, w.focusRange = 110, 20 end), 'CAST_SUCCESS', 'a range focus counts')
        eq(buff(function() spawns[TANK].dist, things['Shield'].aeRange = 110, 150 end), 'CAST_SUCCESS', 'and the AE range of a group buff')
        eq(buff(function() w.hater, spawns[MOB].dist = MOB, 200 end), 'CAST_SUCCESS', 'a mob far away does not stop it')
        eq(buff(function() target = MOB end), 'CAST_SUCCESS', 'nor does a new target')
        setup(); things['Shield'].range, w.hater = 100, MOB
        eq(cast('Shield', TANK, 'Buffs'), 'CAST_SUCCESS', 'nor a mob that was there when it started')
        for _, name in ipairs({ 'Fire Bolt', 'Slow AA', 'Slow Clicky' }) do
            setup(); after(1, function() w.running = true end)
            eq(cast(name, MOB, 'Buffs'), 'CAST_CANCELLED', name .. ' ends when I run from an avoided mob')
            yes(w.now < 102, name .. ' is not waited for')
        end

        -- ── Pulling ──────────────────────────────────────────────────────────────────
        setup(); w.pullAggro = MOB
        eq(cast('Fire Bolt', MOB, 'Pull'), 'CAST_SUCCESS', 'the mob is coming already: nothing to cast')
        eq(#w.used, 0, 'the pull spell is saved')
        eq(cast('Fire Bolt', MOB, 'dps'), 'CAST_SUCCESS', 'aggro from a pull is only for pull casts')
        eq(used(), 'Fire Bolt', 'the nuke is cast')
        for _, name in ipairs({ 'Fire Bolt', 'Slow AA', 'Slow Clicky' }) do
            setup(); after(1, function() w.pullAggro = MOB end)
            eq(cast(name, MOB, 'Pull'), 'CAST_SUCCESS', name .. ': aggro during the pull cast is a pull')
            yes(w.now < 102, name .. ': the rest of the cast is not waited for')
        end
        setup(); w.outcomes = { 'CAST_RESISTED' }; after(3.05, function() w.pullAggro = MOB end)
        eq(cast('Fire Bolt', MOB, 'Pull'), 'CAST_SUCCESS', 'a resisted pull spell that got the mob is a pull')
        eq(#w.used, 1, 'and is not cast again')

        -- ── AAs and items: what the chat line changes ────────────────────────────────
        for _, name in ipairs({ 'Slow AA', 'Slow Clicky', 'Quick AA', 'Quick Clicky' }) do
            setup()
            eq(cast(name), 'CAST_SUCCESS', name .. ' worked')
            for _, outcome in ipairs({ 'CAST_IMMUNE', 'CAST_RESISTED', 'CAST_TAKEHOLD' }) do
                setup(); w.outcomes = { outcome }
                eq(cast(name), outcome, name .. ': ' .. outcome .. ' although it is on its timer')
            end
        end
        setup(); w.outcomes = { 'CAST_FIZZLE' }
        eq(cast('Slow Clicky'), 'CAST_FIZZLE', 'an item that did not go on its timer reports the chat line')
        setup(); things['Slow Clicky'].oneUse, things['Slow Clicky'].recast = true, -5
        eq(cast('Slow Clicky'), 'CAST_SUCCESS', 'a summoned item that was used up worked')
        setup(); w.stuck = 77
        eq(Cast.castAA('Slow AA', 'dps'), 'CAST_NO_RESULT', 'no AA during another cast')
        eq(#w.used, 0, 'nothing went out')
        hurtTank()
        eq(cast('Slow AA', MOB, 'Buffs'), 'CAST_CANCELLED', 'an AA is stopped for a heal')
        yes(called('/stopcast'), 'with /stopcast')
        setup(); things['Big Disc'].target, things['Big Disc'].duration, w.activeDisc = 'Self', 30, 333
        cast('Big Disc')
        eq(#w.used, 0, 'a self disc does not replace the one that is running')
        w.activeDisc = nil
        cast('Big Disc')
        eq(used(), 'Big Disc', 'and is used when none is')
        setup(); things['Quick Clicky'].prestige, me.sub = true, 'SILVER'
        eq(cast('Quick Clicky'), 'CAST_NO_RESULT', 'a prestige item on a silver account')
        eq(#w.used, 0, 'is not used')
        me.sub = 'GOLD'
        eq(cast('Quick Clicky'), 'CAST_SUCCESS', 'and is on a gold one')

        -- ── Memorizing: the misc gem ─────────────────────────────────────────────────
        setup(); gems[3] = nil
        eq(cast('Shield', TANK, 'Buffs'), 'CAST_SUCCESS', 'a spell that is not in a gem is memorized and cast')
        eq(gems[8], 'Shield', 'in the misc gem')
        eq(gems[1], 'Fire Bolt', 'the other gems are left alone')
        eq(target, TANK, 'on its target')
        no(w.book, 'the spellbook is closed again')
        no(s.movement.dontMoveMe, 'and I can move again')
        yes(s.cast.reMemCast, 'the old spell is to be put back')
        Cast.castReMem('Old Spell', true, 'mainloop')
        eq(gems[8], 'Old Spell', 'the old spell goes back in the misc gem')
        no(s.cast.reMemCast, 'once')
        eq(s.cast.reMemWaitShort, 'null', 'and nothing is waiting')

        for what, change in pairs({
            ['moving']                 = function() me.moving, things['Shield'].cast = true, 0 end,
            ['invisible']              = function() me.invis = true end,
            ['the main assist fighting'] = function() s.combat.attacking, s.session.iAmMA = true, true end,
            ['a healer with aggro']    = function() s.combat.aggroTargetID, s.session.heals = MOB, true end,
            ['a full cursor']          = function() w.cursor = 'sword' end,
            ['not in my book']         = function() things['Shield'].unknown, gems[3] = true, nil end,
            ['no misc gem']            = function() s.cast.miscGem = 0 end,
        }) do
            setup(); gems[3] = nil; change()
            cast('Shield', TANK, 'Pet')
            eq(gems[8], 'Old Spell', what .. ': nothing is memorized')
            eq(#w.used, 0, what .. ': nothing is cast')
            no(s.cast.reMemCast, what .. ': there is nothing to put back')
        end
        setup(); gems[3] = nil
        eq(cast('Shield', TANK, 'combat'), 'CAST_NO_RESULT', 'nothing is memorized for a combat cast')
        eq(gems[8], 'Old Spell', 'the misc gem is kept in combat')
        setup(); gems[3], me.mana = nil, 50
        eq(cast('Shield', TANK, 'Buffs'), 'CAST_NEEDMANA', 'nothing is memorized without the mana')
        eq(gems[8], 'Old Spell', 'the misc gem is kept')
        setup(); gems[3], w.cursor = nil, 'norent'
        eq(cast('Shield', TANK, 'Buffs'), 'CAST_SUCCESS', 'a summoned item on the cursor is put away first')
        setup(); gems[3], s.combat.aggroTargetID, s.session.heals, me.mount = nil, MOB, true, 5
        eq(cast('Shield', TANK, 'Cure'), 'CAST_SUCCESS', 'a healer on a mount may memorize with aggro')
        setup(); gems[3], w.stick = nil, true
        cast('Shield', TANK, 'Buffs')
        yes(called('/stick pause') and called('/stick unpause'), 'stick is paused while memorizing')
        setup(); gems[3] = nil; after(3, function() w.running = true end)
        eq(cast('Shield', TANK, 'Buffs') == 'CAST_SUCCESS', false, 'running from an avoided mob ends the wait')
        eq(#w.used, 0, 'and nothing is cast')
        for _, from in ipairs({ 'Buffs', 'buffs-nomem', 'BuffOnce', 'CheckAura', 'DoPetStuff', 'Pet', 'Pet-nomem' }) do
            setup(); gems[3] = nil; after(5, function() s.combat.aggroTargetID = MOB end)
            cast('Shield', TANK, from)
            eq(#w.used, 0, 'a mob on me ends the wait for a buff: ' .. from)
        end
        setup(); gems[3] = nil; after(5, function() w.hater = MOB end)
        cast('Shield', TANK, 'Buffs')
        eq(#w.used, 0, 'also when only the extended target window shows it')
        setup(); gems[3], w.hater = nil, MOB
        cast('Shield', TANK, 'Buffs')
        eq(used(), 'Shield', 'not when it was there before')
        setup(); gems[3] = nil; after(7, function() s.heal.needCuring = true end)
        eq(cast('Shield', TANK, 'Buffs'), 'CAST_CANCELLED', 'memorized, but the cast is stopped')
        no(s.cast.reMemCast, 'the gem is kept for the next try')
        setup(); gems[3] = nil; after(5, function() s.combat.aggroTargetID = MOB; spawns[MOB].dist = 300 end)
        cast('Shield', TANK, 'buffs-nomem')
        eq(used(), 'Shield', 'a mob far away does not')

        -- Putting the old spell back
        local function swapped()
            setup(); gems[8], s.cast.reMemCast, s.cast.reMemWaitShort = 'Long Buff', true, 'Long Buff'
        end
        for what, change in pairs({
            ['in a fight']          = function() s.combat.combatStart = true end,
            ['with rez sickness']   = function() me.buffs['Resurrection Sickness'] = 13 end,
            ['before it was cast']  = function() s.cast.reMemCast = false end,
            ['already in a gem']    = function() gems[6] = 'Old Spell' end,
            ['restoring only LW']   = function() s.cast.miscGemRemem = 3 end,
        }) do
            swapped(); change()
            Cast.castReMem('Old Spell', true, 'mainloop')
            eq(gems[8], 'Long Buff', 'the old spell is not put back ' .. what)
        end
        swapped()
        Cast.castReMem('Old Spell', true, 'Pet-nomem')
        eq(gems[8], 'Long Buff', 'or from a -nomem cast')
        swapped(); s.combat.aggroTargetID = MOB
        Cast.castReMem('Old Spell', true, 'buffs')
        eq(gems[8], 'Long Buff', 'or with a mob on me')
        swapped()
        Cast.castReMem('Old Spell', false, 'mainloop')
        eq(gems[8], 'Long Buff', 'or when only the flag is asked for')

        -- ── Memorizing: the long wait gem ────────────────────────────────────────────
        setup(); s.cast.miscGemLW, gems[7] = 7, 'Old Long'
        eq(cast('Long Buff', ME, 'Buffs'), 'CAST_NO_RESULT', 'a long recast spell is memorized but not waited for')
        eq(gems[7], 'Long Buff', 'in the long wait gem')
        eq(gems[8], 'Old Spell', 'the misc gem is kept')
        eq(s.cast.reMemWaitLong, 'Long Buff', 'it is remembered as waiting')
        things['Other Long'] = { kind = 'spell', id = 109, cast = 2, recast = 60, mana = 50, target = 'Self' }
        cast('Other Long', ME, 'Buffs')
        eq(gems[7], 'Long Buff', 'a second long one waits for its turn')
        yes(told('Still Waiting on Long Wait Spell'), 'and it says so')
        w.now = w.now + 60
        eq(cast('Long Buff', ME, 'Buffs'), 'CAST_SUCCESS', 'it is cast when it is ready')
        yes(s.cast.reMemCastLW, 'then the old one is to be put back')
        Cast.castReMem('Old Spell', true, 'mainloop')
        eq(gems[7], 'Old Long', 'the old spell goes back in the long wait gem')
        eq(s.cast.reMemWaitLong, 'null', 'and the gem is free')
        setup(); s.cast.miscGemLW, gems[7], w.cursor = 7, 'Old Long', 'sword'
        cast('Long Buff', ME, 'Buffs')
        eq(gems[7], 'Old Long', 'with an item on the cursor nothing is memorized')
        eq(s.cast.reMemWaitLong, 'null', 'and the long wait gem is not kept waiting')
        w.cursor = nil
        cast('Long Buff', ME, 'Buffs')
        eq(gems[7], 'Long Buff', 'the next try works')
        setup()
        eq(cast('Long Buff', ME, 'Buffs'), 'CAST_SUCCESS', 'without a long wait gem the misc gem is used')
        eq(gems[8], 'Long Buff', 'for the long one too')
        setup(); s.cast.miscGemRemem = 0
        gems[3] = nil
        cast('Shield', TANK, 'Buffs')
        no(s.cast.reMemCast, 'with MiscGemRemem off the old spell is not put back')

        -- ── Is the buff there already? ───────────────────────────────────────────────
        setup(); me.buffs['Self Shield'] = 3
        eq(cast('Self Shield', ME, 'Buffs'), 'CAST_HASBUFF', 'a buff I have')
        eq(cast('Self Shield', ME, 'Buffs', nil, true), 'CAST_SUCCESS', 'is cast when it is forced')
        setup(); w.song = 'Self Shield'
        eq(cast('Self Shield', ME, 'buffs-nomem'), 'CAST_HASBUFF', 'or have as a song')
        setup(); me.buffs['Self Shield'] = 3
        eq(cast('Self Shield', ME, 'KissCast'), 'CAST_SUCCESS', 'only a buff pass checks it')

        local function onTank(name, from) return cast(name or 'Shield', TANK, from or 'Buffs') end
        setup(); w.buffs = { { name = 'Other' }, { name = 'Shield', left = 90 } }
        eq(onTank(), 'CAST_HASBUFF', 'a buff the target has')
        eq(s.buffs.hasBuffDuration, 90, 'with the time left on it')
        eq(#w.used, 0, 'is not cast')
        setup(); w.buffs = { { name = 'Shield' } }
        onTank()
        eq(s.buffs.hasBuffDuration, 1, 'one without a duration counts as there')
        setup(); w.buffs = { { name = 'Other' }, { name = 'Better Shield', left = 300 } }; w.stacks['Shield'] = 'Better Shield'
        eq(onTank(), 'CAST_HASBUFF', 'one that does not stack with a buff on the target')
        eq(s.buffs.hasBuffDuration, 300, 'waits until that one ends')
        eq(onTank(nil, 'Cure'), 'CAST_SUCCESS', 'only a buff pass checks the target')
        setup(); w.buffs = { { name = 'Other', left = 50 } }
        eq(onTank(), 'CAST_SUCCESS', 'one that stacks is cast')
        eq(s.buffs.hasBuffDuration, 0, 'with no wait')

        local function unity()
            setup()
            things['Unity'] = { kind = 'spell', id = 110, cast = 2, recast = 1, mana = 50, target = 'Single', type = 'Beneficial',
                                effects = { { 15, 0 }, { 374, 'Child A' }, { 340, 'Child B' } } }
            things['Child A'], things['Child B'] = { kind = 'spell', id = 111, unknown = true }, { kind = 'spell', id = 112, unknown = true }
            gems[6] = 'Unity'
        end
        unity()
        eq(onTank('Unity'), 'CAST_SUCCESS', 'a buff made of other buffs')
        unity(); w.buffs = { { name = 'Child B', left = 40 } }
        eq(onTank('Unity'), 'CAST_HASBUFF', 'is there when one of them is')
        eq(s.buffs.hasBuffDuration, 40, 'with its time left')
        unity(); w.buffs = { { name = 'Blocker', left = 70 } }; w.stacks['Child B'] = 'Blocker'
        eq(onTank('Unity'), 'CAST_HASBUFF', 'or when one of them does not stack')
        eq(s.buffs.hasBuffDuration, 70, 'until the other ends')
        unity(); w.buffs = { { name = 'Blocker', left = 70 } }; w.stacks['Unity'] = 'Blocker'
        eq(onTank('Unity'), 'CAST_SUCCESS', 'stacking of the parent does not matter')

        local function auraAA()
            setup(); things['Group AA'] = { kind = 'aa', id = 204, cast = 0, recast = 60, trigger = 'AA Buff' }
            -- Spell[] finds an AA's spell by name too
            MockMQ.set('TLO.Spell', function(n)
                return obj({ SpellType = 'Beneficial', TargetType = 'Group v2', HasSPA = val(val(false)) }, n)
            end)
        end
        auraAA()
        eq(onTank('Group AA'), 'CAST_SUCCESS', 'an AA that gives another buff')
        auraAA(); w.buffs = { { name = 'AA Buff', left = 25 } }
        eq(onTank('Group AA'), 'CAST_HASBUFF', 'is there when that buff is')
        eq(s.buffs.hasBuffDuration, 25, 'with its time left')

        -- ── Bards ────────────────────────────────────────────────────────────────────
        local function bardSetup() setup(); s.session.iAmABard, me.class = true, 'BRD' end
        for _, c in ipairs({ { 'Fire Bolt', 'nil' }, { 'Quick AA', 'nil' }, { 'Quick Clicky', tostring(MOB) } }) do
            bardSetup()
            eq(cast(c[1]), 'CAST_SUCCESS', 'bard: ' .. c[1] .. ' in a fight')
            eq(bard[1], 'queue ' .. c[1] .. ' false false ' .. c[2], 'bard: ' .. c[1] .. ' goes in the medley queue')
            eq(#w.used, 0, 'bard: and is not cast directly')
            bardSetup()
            cast(c[1], MOB, 'Cure')
            eq(bard[1], 'queue ' .. c[1] .. ' true true ' .. c[2], 'bard: a cure goes first and is waited for')
            eq(s.cast.castReturn, 'CAST_SUCCESS', 'bard: and castReturn says it was cast')
            bardSetup()
            eq(cast(c[1], MOB, 'Buffs'), 'CAST_SUCCESS', 'bard: ' .. c[1] .. ' as a buff')
            eq(table.concat(bard, ' '), 'pause resume', 'bard: the medley makes room for ' .. c[1])
            eq(used(), c[1], 'bard: ' .. c[1] .. ' is cast directly')
        end
        for _, name in ipairs({ 'Quick AA', 'Quick Clicky' }) do
            bardSetup(); things[name].readyAt = w.now + 60
            eq(cast(name, MOB, 'Buffs'), 'CAST_RECOVER', 'bard: ' .. name .. ' on its timer')
            no(bard[1] == 'pause', 'bard: does not stop the medley for ' .. name)
        end
        bardSetup(); gems[1] = nil
        cast('Fire Bolt', MOB, 'Cure')
        yes(s.cast.reMemCast, 'bard: the old song is to be put back after a cast that was waited for')
        bardSetup(); gems[1] = nil
        cast('Fire Bolt', MOB, 'KissCast')
        no(s.cast.reMemCast, 'bard: not while the song is still in the queue')
        bardSetup(); gems[1] = nil
        Cast.castMemSpell('Fire Bolt', 1, 0)
        yes(called('/memspell 1 "Fire Bolt"'), 'bard: memorizes a song')
        eq(bard[1], 'pause', 'bard: and pauses the medley for it')
        bardSetup()
        eq(cast('Kick'), 'CAST_SUCCESS', 'bard: a skill')
        eq(bard[1] .. ' ' .. bard[2], 'pause resume', 'bard: pauses the medley')
        bardSetup(); me.moving, w.nav = true, true
        cast('Fire Bolt', MOB, 'Buffs')
        no(called('/squelch /nav stop'), 'bard: sings on the move')
        bardSetup(); w.outcomes = { 'CAST_RESISTED' }
        after(2, function() s.cast.lastResisted = 'Some Song' end)
        eq(cast('Slow Nuke', MOB, 'Mez'), 'CAST_SUCCESS', 'bard: a resist of another song is not this one')
        bardSetup(); w.outcomes = { 'CAST_RESISTED' }
        after(2, function() s.cast.lastResisted = 'Slow Nuke Rk. II' end)
        eq(cast('Slow Nuke', MOB, 'Mez'), 'CAST_RESISTED', 'bard: a resist of this song is')
        bardSetup(); target, s.combat.myTargetID = ADD, MOB
        cast('Slow Nuke', ADD, 'MezMobs')
        eq(target, MOB, 'bard: back to the mob I fight after a mez')
        bardSetup(); target = ADD
        cast('Slow Nuke', ADD, 'MezMobs')
        eq(target, 0, 'bard: or to no target')
    end)
    MockMQ.cmd, MockMQ.cmdf, MockMQ.delay = realCmd, realCmdf, realDelay
    rawset(os, 'clock', realClock)
    rawset(_G, 'printf', realPrint)
    for _, name in ipairs(stubbed) do package.loaded[name] = loaded[name] end
    yes(ok, 'casting: no error (' .. tostring(err) .. ')')
end

return M
