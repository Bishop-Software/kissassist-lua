-- tests/unit/test_dps_rotation.lua
-- modules/cast/dps.lua against a small fake fight with its own clock: my DoT already on
-- the mob, Manual Target Swapping, mash, attack off for a self buff, Feign Death entries,
-- timers of items and AAs, what a resist or an interrupt does, target changes, weaves
-- and tribute. What keeps an entry from being cast at all is in test_dps_gates.
---@diagnostic disable: duplicate-set-field
local M = {}

function M.run(TH, MockMQ)
    TH.setSuite('test_dps_rotation')
    local Cast = require('modules.cast')
    local MOB, ADD, ME, TANK, PET, FRIEND = 555, 556, 7, 50, 60, 70
    local eq, yes, no, near = TH.assert_eq, TH.assert_true, TH.assert_false, TH.assert_near

    local real = {
        castWhat = Cast.castWhat, cmd = MockMQ.cmd, cmdf = MockMQ.cmdf, delay = MockMQ.delay,
        doevents = MockMQ.doevents, clock = os.clock, printf = printf,
        combat = package.loaded['modules.combat'], comms = package.loaded['modules.control.comms'],
    }

    local w, s, cast, sent, said   -- the fake fight; state; castWhat calls; commands; messages

    local function val(v) return function() return v end end
    -- A TLO member table whose fields are plain values: obj({ ID = 5 }).ID() == 5
    local function obj(t)
        return setmetatable({}, { __index = function(_, k)
            local v = t[k]
            return type(v) == 'table' and v or val(v)
        end, __call = function() return t.ID end })
    end
    local function secs(n) return { TotalSeconds = val(n) } end
    local function called(text)
        for _, c in ipairs(sent) do if c:find(text, 1, true) then return true end end
        return false
    end
    local function told(text)
        for _, c in ipairs(said) do if c:find(text, 1, true) then return true end end
        return false
    end
    local function names()
        local t = {}
        for i, c in ipairs(cast) do t[i] = c.name end
        return table.concat(t, ',')
    end
    local function wait(slot) return (s.combat.slotTimers[slot] or 0) - w.now end

    -- What the game does with a command.
    local function run(cmd)
        sent[#sent + 1] = cmd
        if cmd:find('/attack off', 1, true) then w.fighting = false end
        if cmd:find('/attack on', 1, true) then w.fighting = true end
        if cmd == '/stand' then w.feigning = false end
        local id = cmd:match('/target id (%d+)')
        if id then w.target = tonumber(id) end
        for name in pairs(w.instant) do
            if cmd:find(name, 1, true) or cmd:find('act ' .. tostring(w.aa[name]) .. '$') then w.ready[name] = false end
        end
    end

    local function setup(entries)
        MockMQ.reset()
        cast, sent, said = {}, {}, {}
        w = {
            now = 1000, target = MOB, fighting = true, results = {},
            ready = setmetatable({}, { __index = function() return true end }),  -- false = not ready
            types = { [MOB] = 'NPC', [ADD] = 'NPC', [TANK] = 'PC', [FRIEND] = 'PC', [PET] = 'Pet' },
            hp = 50, buffs = {}, mine = {}, spells = {}, items = {}, aa = {}, skills = {}, group = {},
            instant = {},  -- mash entries that go off when used
            state = 'STAND', class = 'WAR',
        }
        s = {
            session  = { iAmDead = false, iAmABard = false, iAmMA = false, role = 'assist', mainAssist = 'Tank' },
            combat   = {
                dpsArray = {}, myTargetID = MOB, myTargetName = 'a mob', slotTimers = {}, dpsImmune = {}, dpsSkip = 0,
                dpsInterval = 2, dpsOn = true, dpsOnOoc = false, assistAt = 95, meleeOn = false,
                targetSwitchingOn = false, manualTargetMode = false, burnOn = true, burnActive = true, burnArray = {},
            },
            dps      = { paused = false },
            cast     = {},
            movement = { returnToCamp = false, campZone = 0 },
            timers   = {},
            avoid    = { on = false, running = false, evadeID = 0 },
            arrays   = { mashArray = { 'null' }, weaveArray = { 'null' } },
        }
        for i, e in ipairs(entries or {}) do s.combat.dpsArray[i] = { name = e, condNo = 0 } end

        local set = MockMQ.set
        set('TLO.Target.ID', function() return w.target end)
        set('TLO.Target.Type', function() return w.types[w.target] end)
        set('TLO.Target.CleanName', function() return 'mob ' .. tostring(w.target) end)
        set('TLO.Target.Mezzed.ID', function() return w.mezzed end)
        set('TLO.Target.Buff', function(name) return obj({ ID = w.buffs[name] and 1, Caster = w.buffs[name] }) end)
        set('TLO.Spawn', function(search)
            local id = search == '=Tank' and TANK or tonumber(search:match('id (%d+)')) or 0
            return obj({ ID = w.types[id] and id or 0, Type = w.types[id], PctHPs = w.hp, CleanName = 'mob ' .. id })
        end)
        set('TLO.Spell', function(name)
            local sp = w.spells[name] or {}
            return {
                RankName = val(name), Category = val(sp.category or ''), TargetType = val(sp.target or 'Single'),
                HasSPA = function(n) return val(sp.trigger ~= nil and n == 470) end, NumEffects = val(3),
                Attrib = function(k) return val(k == 2 and sp.trigger and 470 or 0) end,
                Trigger = function(k) return obj({ Name = k == 2 and sp.trigger or 'wrong slot' }) end,
                MyDuration = secs(sp.duration or 0), EnduranceCost = val(10),
            }
        end)
        set('TLO.FindItem', function(search)
            local item = w.items[search:sub(2)]
            return { ID = val(item and 9 or 0), TimerReady = val(0), Spell = { Duration = secs(item or 0) } }
        end)
        set('TLO.Window', function() return { Open = function() return w.castEnds ~= nil and w.now < w.castEnds end } end)
        set('TLO.Zone.ID', 100)
        set('TLO.Group.Member', function(i) return w.group[i] and obj({ ID = w.group[i] }) end)
        set('TLO.Me.ID', ME); set('TLO.Me.CleanName', 'Myself'); set('TLO.Me.Pet.ID', PET)
        set('TLO.Me.State', function() return w.state end)
        set('TLO.Me.Class.ShortName', function() return w.class end)
        set('TLO.Me.Hovering', function() return w.hovering or false end)
        set('TLO.Me.Combat', function() return w.fighting end)
        set('TLO.Me.Casting.ID', function() return w.castEnds and w.now < w.castEnds and 3 or nil end)
        set('TLO.Me.Feigning', function() return w.feigning or false end)
        set('TLO.Me.Dead', function() return w.dead or false end)
        set('TLO.Me.Sitting', false)
        set('TLO.Me.CurrentEndurance', 1000)
        set('TLO.Me.TributeActive', function() return w.tribute or false end)
        set('TLO.Me.GroupAssistTarget.ID', function() return w.assistTarget end)
        set('TLO.Me.SpellInCooldown', function() return w.now < (w.cooldownEnds or 0) end)
        set('TLO.Me.Buff', function(name) return obj({ ID = w.mine[name] == 'buff' and 1 }) end)
        set('TLO.Me.Song', function(name) return obj({ ID = w.mine[name] == 'song' and 1 }) end)
        set('TLO.Me.GemTimer', function() return val(w.recast or 0) end)
        set('TLO.Me.Gem', function(name) return val(w.spells[name] and 1) end)
        -- A gem reads not ready during the global cooldown, as in MacroQuest.
        set('TLO.Me.SpellReady', function(name)
            return val(w.ready[name] and w.spells[name] ~= nil and w.now >= (w.cooldownEnds or 0))
        end)
        set('TLO.Me.AltAbility', function(name)
            local aa = w.aa[name]
            return {
                ID = val(aa or 0), Type = val(name == 'Passive AA' and 5 or 1),
                Spell = { MyDuration = secs(w.aaLasts or 0), Trigger = function() return { MyDuration = secs(w.aaTriggerLasts or 0) } end },
            }
        end)
        set('TLO.Me.AltAbilityReady', function(name) return val(w.aa[name] ~= nil and w.ready[name]) end)
        set('TLO.Me.CombatAbility', function() return val(nil) end)
        set('TLO.Me.CombatAbilityReady', val(val(false)))
        set('TLO.Me.Skill', function(name) return val(w.skills[name] or 0) end)
        set('TLO.Me.AbilityReady', function(name) return val(w.skills[name] ~= nil and w.ready[name]) end)
        set('TLO.Me.ItemReady', function(name) return val(w.items[name] ~= nil and w.ready[name]) end)

        Cast.init(s, { debug = function() end, resolveCastRank = function(name) return name end })
        Cast.setCond({ eval = function(n) return n ~= 9 end })   -- Cond9 is false
        Cast.setBard(nil)
    end
    -- One pass where every entry is a memorized spell.
    local function spells(entries)
        setup(entries)
        for _, e in ipairs(entries) do w.spells[e:match('^[^|]+')] = {} end
    end

    local ok, err = pcall(function()
        rawset(os, 'clock', function() return w and w.now or 1000 end)
        rawset(_G, 'printf', function(fmt, ...) said[#said + 1] = string.format(fmt, ...) end)
        MockMQ.cmd  = run
        MockMQ.cmdf = function(fmt, ...) run(string.format(fmt, ...)) end
        MockMQ.doevents = function() if w.onEvents then w.onEvents() end end
        MockMQ.delay = function(ms, done)
            local ends = w.now + ms / 1000
            while w.now < ends do
                if done then
                    local r = done()
                    if type(r) ~= 'boolean' then error('mq.delay condition returned ' .. type(r)) end  -- crashes in MQ
                    if r then return end
                end
                w.now = w.now + 0.01
                if w.onTick then w.onTick() end
            end
        end
        Cast.castWhat = function(name, id, from)
            cast[#cast + 1] = { name = name, id = id, from = from, at = w.now, fighting = w.fighting }
            if w.onCast then w.onCast(name) end
            return w.results[name] or 'CAST_SUCCESS'
        end
        package.loaded['modules.control.comms'] = { announce = function(text) said[#said + 1] = text end }

        -- ── My DoT is already on the mob ──────────────────────────────────────────────
        spells({ 'Dot|95', 'Nuke|95' }); w.buffs.Dot = 'Myself'
        Cast.combatCast()
        eq(names(), 'Nuke', 'my DoT is on the mob: not cast again')
        spells({ 'Dot|95' }); w.buffs.Dot = 'Someone'
        Cast.combatCast()
        eq(names(), 'Dot', "someone else's copy of the DoT doesn't count")
        spells({ 'Chain|95', 'Nuke|95' }); w.spells.Chain.trigger, w.buffs['Chain Dot'] = 'Chain Dot', 'Myself'
        Cast.combatCast()
        eq(names(), 'Nuke', 'the DoT that a spell triggers is on the mob: not cast again')
        spells({ 'Chain|95' }); w.spells.Chain.trigger, w.buffs['Chain Dot'] = 'Chain Dot', 'Someone'
        Cast.combatCast()
        eq(names(), 'Chain', "someone else's triggered DoT doesn't count")

        -- ── Manual Target Swapping ────────────────────────────────────────────────────
        spells({ 'Nuke|95' }); s.combat.manualTargetMode, w.target = true, ADD
        Cast.combatCast()
        eq(cast[1].id, ADD, 'manual: casts on the mob I picked')
        eq(s.combat.myTargetID, ADD, 'manual: and fights it from now on')
        eq(s.combat.myTargetName, 'mob 556', 'manual: under its own name')
        for _, c in ipairs({ { 'PC', 'a player' }, { 'Mercenary', 'a mercenary' }, { 'Corpse', 'a corpse' } }) do
            spells({ 'Nuke|95' }); s.combat.manualTargetMode, w.target, w.types[FRIEND] = true, FRIEND, c[1]
            Cast.combatCast()
            eq(s.combat.myTargetID, MOB, 'manual: ' .. c[2] .. ' is not fought')
        end
        spells({ 'Nuke|95' }); s.combat.manualTargetMode, w.target = true, nil
        Cast.combatCast()
        eq(cast[1].id, MOB, 'manual: with no target, the mob I was on')
        setup(); s.combat.manualTargetMode, w.target, s.arrays.mashArray = true, ADD, { 'Bash' }
        w.skills.Bash = 200
        Cast.combatCast()
        no(called('/target id'), 'manual: mash leaves my target alone')
        yes(called('/doability "Bash"'), 'manual: and is used on it')

        -- ── Mash ──────────────────────────────────────────────────────────────────────
        local function mash(entries, prepare)
            setup(); s.arrays.mashArray = entries
            w.items.Clicky, w.skills.Bash, w.aa['Fast AA'], w.aa['Passive AA'], w.aa.Twincast = 0, 200, 11, 12, 13
            w.instant = { Clicky = true, Bash = true, ['Fast AA'] = true }
            if prepare then prepare() end
            Cast.combatCast()
        end
        for _, c in ipairs({ { 'Clicky', '/useitem "Clicky"' }, { 'Bash', '/squelch /doability "Bash"' },
                             { 'Fast AA', '/squelch /alt act 11' }, { 'command:/say hi', '/docommand /say hi' } }) do
            mash({ c[1] })
            yes(called(c[2]), 'mash: ' .. c[1] .. ' goes out as ' .. c[2])
            yes(called('## Mashing >> ' .. c[1]), 'mash: and says so')
        end
        mash({ 'Clicky', 'Bash' }, function() w.ready.Clicky, w.ready.Bash = false, false end)
        eq(#sent, 0, 'mash: nothing that is not ready')
        mash({ 'Bash' }, function() w.instant = {} end)
        no(called('Mashing'), "mash: a skill that didn't go off isn't announced")
        mash({ 'Passive AA', 'Twincast', 'Bash' })
        no(called('/alt act'), 'mash: no passive AA and no Twincast')
        yes(called('"Bash"'), 'mash: the next entry still runs')
        mash({ 'Clicky|cond9', 'Bash|cond1' })
        no(called('/useitem'), 'mash: false condition, not used')
        yes(called('"Bash"'), 'mash: true condition, used')
        mash({ 'Bash', 'null', 'Clicky' })
        no(called('/useitem'), 'mash: stops at the end of the list')

        for what, prepare in pairs({
            ['DPS is off']       = function() s.combat.dpsOn = false end,
            ['sitting']          = function() w.state = 'SIT' end,
            ['no target']        = function() s.combat.targetSwitchingOn, w.target = true, nil end,
            ['a corpse']         = function() w.types[MOB] = 'Corpse' end,
        }) do
            mash({ 'Bash' }, prepare)
            no(called('/doability'), 'mash: nothing with ' .. what)
        end
        mash({ 'Bash' }, function() w.state = 'MOUNT' end)
        yes(called('/doability'), 'mash: works on a mount')

        mash({ 'Bash' }, function() w.target = ADD end)
        eq(sent[1], '/squelch /target id ' .. MOB, 'mash: back to my mob first')
        yes(called('/doability'), 'mash: then used')

        local checks = 0
        package.loaded['modules.combat'] = { combatTargetCheck = function(n) checks = checks + n end }
        local function switching(ma, target)
            checks = 0
            mash({ 'Bash' }, function() s.combat.targetSwitchingOn, s.session.iAmMA, w.target = true, ma, target end)
            return checks
        end
        eq(switching(true, ADD), 1, 'mash: a main assist on another mob has its target checked')
        no(called('/target id'), 'mash: and is not sent back to the old one')
        eq(switching(true, MOB), 0, 'mash: not when it is on its mob')
        eq(switching(false, ADD), 0, 'mash: not for anyone else')

        mash({ 'Clicky', 'Bash' }, function() s.session.iAmABard = true; Cast.setBard({}) end)
        eq(names(), 'Clicky,Bash', 'mash: a bard goes through castWhat')
        eq(cast[1].from .. ' ' .. cast[1].id, 'mash ' .. MOB, 'mash: on its target')
        no(called('/useitem'), 'mash: and never uses it directly in a song')

        -- ── Who an entry is cast on ───────────────────────────────────────────────────
        spells({ 'Pet Heal|95|MA' }); s.session.role = 'pettank'
        Cast.combatCast()
        eq(cast[1].id, PET, "pettank: 'MA' is the pet")
        spells({ 'Help|95|Group2' }); w.group[2] = FRIEND
        Cast.combatCast()
        eq(cast[1].id, FRIEND, "'Group2' is the second group member")
        for _, c in ipairs({ { 'Group4', 'group member' }, { 'MA', 'main assist in the zone' } }) do
            spells({ 'Help|95|' .. c[1], 'Nuke|95' }); w.types[TANK] = nil
            s.combat.meleeOn = true
            Cast.combatCast()
            eq(names(), 'Nuke', 'no such ' .. c[2] .. ': not cast on someone else')
            no(called('/attack off'), 'no such ' .. c[2] .. ': attack stays on')
        end
        for _, kind in ipairs({ 'buff', 'song' }) do
            spells({ 'Rage|95|Me', 'Nuke|95' }); w.mine.Rage = kind
            Cast.combatCast()
            eq(names(), 'Nuke', "'Me': not while it is on me as a " .. kind)
        end

        -- ── Names from ${...} ─────────────────────────────────────────────────────────
        spells({ '${Best}|95', '${None}|95', '${Empty}|95', 'Nuke|95' })
        MockMQ.set('parse:${Best}', 'Nuke Two'); w.spells['Nuke Two'] = {}
        MockMQ.set('parse:${None}', 'NULL'); MockMQ.set('parse:${Empty}', '')
        Cast.combatCast()
        eq(names(), 'Nuke Two,Nuke', '${...} is looked up; NULL and empty are skipped')

        -- ── A mezzed mob ──────────────────────────────────────────────────────────────
        spells({ 'Nuke|95', 'Slow|95' }); w.mezzed, w.spells.Slow.category = 1, 'Utility Detrimental'
        Cast.combatCast()
        eq(names(), 'Slow', "mezzed: only what doesn't wake it")
        spells({ 'Nuke|95' }); w.mezzed, s.session.iAmMA = 1, true
        Cast.combatCast()
        eq(names(), 'Nuke', 'mezzed: the main assist breaks it')

        -- ── Attack off for a self or main assist spell ────────────────────────────────
        for _, who in ipairs({ 'Me', 'MA' }) do
            spells({ 'Rage|95|' .. who }); s.combat.meleeOn = true
            Cast.combatCast()
            no(cast[1].fighting, who .. ': attack is off during the cast')
            yes(w.fighting, who .. ': and back on after it')
        end
        spells({ 'Rage|95|Me' }); s.combat.meleeOn, s.session.iAmMA = true, true
        Cast.combatCast()
        no(called('/attack'), 'the main assist keeps attacking')
        spells({ 'Nuke|95' }); s.combat.meleeOn = true
        Cast.combatCast()
        no(called('/attack'), 'a spell on the mob leaves attack alone')
        spells({ 'Rage|95|Me' })
        Cast.combatCast()
        no(w.fighting, 'melee off: attack stays off')
        spells({ 'Rage|95|MA' }); s.combat.meleeOn, w.onCast = true, function() w.target = TANK end
        Cast.combatCast()
        no(called('/attack on'), 'attack is not turned on with the main assist targeted')

        -- ── How long an entry waits ───────────────────────────────────────────────────
        setup({ 'Clicky|95' }); w.items.Clicky = 45
        Cast.combatCast()
        near(wait(1), 45, 0.5, 'item: as long as its buff lasts')
        setup({ 'Clicky|95|DAMod=-5' }); w.items.Clicky = 45
        Cast.combatCast()
        near(wait(1), 40, 0.5, 'item: DAMod counts')
        setup({ 'Some AA|95' }); w.aa['Some AA'], w.aaLasts, w.aaTriggerLasts = 11, 30, 99
        Cast.combatCast()
        near(wait(1), 30, 0.5, 'AA: as long as its spell lasts')
        setup({ 'Some AA|95' }); w.aa['Some AA'], w.aaTriggerLasts = 11, 20
        Cast.combatCast()
        near(wait(1), 20, 0.5, 'AA: or the spell it triggers')
        setup({ 'Some AA|95' }); w.aa['Some AA'] = 11
        Cast.combatCast()
        near(wait(1), 2, 0.5, 'AA: or DPSInterval when neither lasts')
        for _, r in ipairs({ 'CAST_INTERRUPTED', 'CAST_CANCELLED', 'CAST_FIZZLE' }) do
            spells({ 'Nuke|95', 'Next|95' }); w.results.Nuke, w.spells.Nuke.duration = r, 60
            Cast.combatCast()
            near(wait(1), 2, 0.5, r .. ': DPSInterval, not the full duration')
            eq(names(), 'Nuke,Next', r .. ': on to the next entry')
        end
        spells({ 'Nuke|95' }); w.results.Nuke = 'CAST_RESISTED'
        Cast.combatCast()
        eq(s.combat.slotTimers[1], nil, 'resisted: can be tried again at once')
        yes(told('RESISTED'), 'resisted: and it says so')
        for _, kind in ipairs({ 'once', 'maonce' }) do
            spells({ 'Nuke|95|' .. kind }); w.results.Nuke = 'CAST_RESISTED'
            Cast.combatCast()
            near(wait(1), 300, 0.5, 'resisted: a ' .. kind .. ' entry waits 5 minutes')
        end
        for _, c in ipairs({ { '', 60, 60, 'its duration' }, { '|DAMod=-10', 60, 50, 'DAMod counts' },
                             { '', 0, 2, 'DPSInterval without a duration' }, { '|once', 0, 300, '5 minutes for once' } }) do
            spells({ 'Snare|95' .. c[1] }); w.results.Snare, w.spells.Snare.duration = 'CAST_TAKEHOLD', c[2]
            Cast.combatCast()
            near(wait(1), c[3], 0.5, 'did not take hold: waits ' .. c[4])
            yes(told('DID NOT TAKE HOLD'), 'did not take hold: and it says so')
            Cast.combatCast()
            eq(#cast, 1, 'did not take hold: not cast again at once')
        end
        setup({ 'command:/say hi|95' })
        Cast.combatCast()
        eq(s.combat.slotTimers[1], nil, 'a command: entry has no timer')
        eq(names(), 'command:/say hi', 'and needs nothing to be ready')
        spells({ 'Nuke|95', 'Next|95' }); w.results.Nuke = 'CAST_COND_FAILED'
        Cast.combatCast()
        eq(s.combat.slotTimers[1], nil, 'condition false in castWhat: no timer')
        eq(s.dps.lastCast, 'Next', 'and it is not the last spell cast')
        spells({ 'Group Nuke|95' }); w.spells['Group Nuke'].target = 'Group v2'
        Cast.combatCast()
        yes(told('Group Nuke on >> Myself'), 'a group spell is announced on me')

        -- ── Feign Death entries ───────────────────────────────────────────────────────
        local function feign(class, lasts)
            setup({ 'Feign|95|Feign' }); w.skills.Feign, w.class = 100, class
            local down
            w.onCast = function() w.feigning, down = true, w.now end
            w.onTick = function()
                if lasts and w.now - down >= lasts then w.feigning = false end
                if w.diesAt and w.now >= w.diesAt then w.dead = true end
            end
        end
        for _, class in ipairs({ 'BST', 'MNK', 'NEC', 'SHD' }) do
            feign(class)
            Cast.combatCast()
            eq(cast[1].id, ME, class .. ' feign: cast on me')
            yes(called('/stand'), class .. ' feign: stands up again')
            near(w.now - cast[1].at, 10, 0.5, class .. ' feign: after 10 seconds')
            near((s.combat.slotTimers[1] or 0) - cast[1].at, 60, 0.5, class .. ' feign: again after a minute')
        end
        feign('MNK', 3)
        Cast.combatCast()
        no(called('/stand'), 'feign: already up, no /stand')
        near(w.now - cast[1].at, 3, 0.5, 'feign: and no waiting')
        feign('MNK'); w.diesAt = w.now + 2
        Cast.combatCast()
        no(w.now - cast[1].at > 3, 'feign: stops waiting when I die')
        feign('WAR')
        Cast.combatCast()
        no(called('/stand'), "feign: not for a class that can't")

        -- ── The fight changes during the list ─────────────────────────────────────────
        spells({ 'Nuke|95', 'Next|95' }); w.onCast = function() w.types[MOB] = 'Corpse' end
        Cast.combatCast()
        eq(names(), 'Nuke', 'the mob died: the list stops')
        spells({ 'Nuke|95', 'Next|95' }); w.onCast = function() w.types[MOB] = nil end
        Cast.combatCast()
        eq(names(), 'Nuke', 'the mob is gone: the list stops')
        spells({ 'Nuke|95', 'Next|95' }); w.onCast = function() s.dps.paused = true end
        Cast.combatCast()
        eq(names(), 'Nuke', 'DPS paused: the list stops')
        spells({ 'Nuke|95', 'Next|95' }); w.results.Nuke = 'tcnc'
        eq(Cast.combatCast(), 'tcnc', 'castWhat asks for a restart: passed on')
        eq(names(), 'Nuke', 'and the list stops')
        spells({ 'Nuke|95', 'Next|95' })
        s.combat.targetSwitchingOn, s.session.iAmMA, w.assistTarget = true, true, ADD
        eq(Cast.combatCast(), nil, 'main assist on a new mob: the list starts over')
        eq(names(), 'Nuke', 'and stops here')
        eq(s.combat.myTargetID .. ' ' .. s.combat.myTargetName, ADD .. ' mob 556', 'the new mob is mine')
        spells({ 'Nuke|95', 'Next|95' }); s.combat.targetSwitchingOn, s.session.iAmMA, w.assistTarget = true, true, MOB
        Cast.combatCast()
        eq(names(), 'Nuke,Next', 'same mob: the list goes on')
        for _, c in ipairs({ { 'session', 'iAmDead' }, { 'w', 'hovering' } }) do
            spells({ 'Nuke|95' }); (c[1] == 'w' and w or s[c[1]])[c[2]] = true
            Cast.combatCast()
            eq(names(), '', 'dead: nothing is cast (' .. c[2] .. ')')
        end
        spells({ 'Nuke|95' }); s.combat.myTargetID = 0
        Cast.combatCast()
        eq(names(), '', 'a target that is not my mob, and no mob: nothing')
        spells({ 'Nuke|95' })
        local events = 0
        w.onEvents = function() events = events + 1; s.combat.eventFlag = events < 3 end
        Cast.combatCast()
        yes(events >= 3, 'waiting events are handled before the cast')

        -- ── Weaves in the global cooldown ─────────────────────────────────────────────
        spells({ 'Nuke|95', 'Some AA|95' }); w.spells['Some AA'] = nil
        w.aa['Some AA'], w.aa['Weave AA'], w.cooldownEnds = 11, 12, 1005
        s.arrays.weaveArray = { 'Weave AA|95|weave' }
        w.onCast = function(name) if name == 'Weave AA' then w.ready['Weave AA'] = false end end
        Cast.combatCast()
        eq(names(), 'Weave AA,Some AA', 'cooldown: the weave goes first, the spell waits, the AA is cast')
        eq(cast[1].from, 'weave', 'cooldown: as a weave')

        -- DPSOn 2 waits the cooldown out, so the list keeps its order
        local function strict(prepare)
            spells({ 'First|95', 'Second|95' })
            s.combat.dpsOnOoc, w.cooldownEnds = true, 1001.5
            w.onCast = function() w.cooldownEnds = w.now + 1.5 end
            if prepare then prepare() end
            Cast.combatCast()
        end
        strict()
        eq(names(), 'First,Second', 'DPSOn 2: both spells, in order')
        near(cast[1].at, 1001.5, 0.05, 'DPSOn 2: the first when the cooldown ends')
        near(cast[2].at, 1003, 0.05, 'DPSOn 2: the second after the next one')
        strict(function() s.combat.dpsOnOoc = false end)
        eq(names(), '', 'DPSOn 1: skipped during the cooldown')
        eq(w.now, 1000, 'DPSOn 1: without waiting')
        strict(function() w.recast = 20000 end)
        eq(names(), '', "DPSOn 2: a gem on its own long recast isn't waited for")
        eq(w.now, 1000, 'DPSOn 2: no time lost on it')
        strict(function() w.buffs.First, w.buffs.Second = 'Myself', 'Myself' end)
        eq(w.now, 1000, "DPSOn 2: no wait for DoTs that are already on")
        strict(function() w.cooldownEnds = 1010 end)
        eq(names(), '', 'DPSOn 2: gives up after 3 seconds')
        strict(function() w.onTick = function() if w.now > 1001 then w.types[MOB] = 'Corpse' end end end)
        eq(names(), '', 'DPSOn 2: the mob died during the wait')
        strict(function()
            s.combat.dpsArray = { { name = 'First|95|Me', condNo = 0 } }
            s.combat.meleeOn, w.cooldownEnds = true, 1010
        end)
        no(called('/attack off'), 'DPSOn 2: attack only drops once the spell can be cast')

        local function weave(entries, prepare)
            setup(); s.arrays.weaveArray = entries
            w.aa.One, w.aa.Two = 11, 12
            if prepare then prepare() end
            return Cast.castWeave(MOB)
        end
        yes(weave({ 'One|95', 'Two|95' }), 'weave: one was cast')
        eq(names(), 'One', 'weave: only the first that is ready')
        near(w.now - cast[1].at, 0.2, 0.05, 'weave: then a short wait')
        yes(told('Weaving: One'), 'weave: and it says so')
        yes(weave({ 'One|95', 'Two|95' }, function() w.results.One = 'CAST_CANCELLED' end), 'weave: the first one failed')
        eq(names(), 'One,Two', 'weave: so the next is tried')
        no(weave({ 'One|95' }, function() w.ready.One = false end), 'weave: none is ready')
        yes(weave({ '${None}|95', '${Best}|95' }, function()
            MockMQ.set('parse:${None}', 'NULL'); MockMQ.set('parse:${Best}', 'Two')
        end), 'weave: ${...} is looked up')
        eq(names(), 'Two', 'weave: and NULL is skipped')

        -- ── Burn and tribute ──────────────────────────────────────────────────────────
        setup(); s.combat.useTribute, s.combat.burnArray = true, { 'Big Hit|Mob', 'Next Hit|Mob' }
        w.onCast = function() w.castEnds = w.now + 3 end
        Cast.doBurn()
        yes(called('/tribute personal on') and called('/trophy personal on'), 'burn: tribute and trophy on')
        near(s.timers.tribute - 1000, 590, 1, 'burn: tribute is due off just before 10 minutes')
        near(cast[2].at - cast[1].at, 3, 0.1, 'burn: waits for the first cast to end')
        setup(); s.combat.useTribute, w.tribute = true, true
        Cast.doBurn()
        no(called('/tribute'), 'burn: tribute is already on')
        eq(s.timers.tribute, nil, "burn: and isn't turned off later")
        setup()
        Cast.doBurn()
        no(called('/tribute'), 'burn: no tribute unless UseTribute is on')
        setup(); s.combat.burnActive = false
        Cast.doBurn()
        yes(told('BURN ACTIVATED'), 'burn: announced')
        yes(s.combat.burnActive, 'burn: under way')
        said = {}
        Cast.doBurn()
        no(told('BURN ACTIVATED'), 'burn: announced once')
        setup(); s.combat.burnArray, w.hovering = { 'Big Hit|Mob' }, true
        Cast.doBurn()
        eq(names(), '', 'burn: not while dead')
        setup(); s.combat.burnArray, s.movement.returnToCamp, s.movement.campZone = { 'Big Hit|Mob' }, true, 200
        Cast.doBurn()
        eq(names(), '', 'burn: not in another zone than the camp')
        s.movement.campZone = 100
        Cast.doBurn()
        eq(names(), 'Big Hit', 'burn: in the camp zone it is')

        setup(); w.tribute = true
        Cast.checkTribute()
        no(called('/tribute'), "tribute: one I turned on myself is left alone")
        s.timers.tribute = w.now + 1
        Cast.checkTribute()
        no(called('/tribute'), 'tribute: not off before its time')
        w.now = w.now + 1
        Cast.checkTribute()
        yes(called('/tribute personal off') and called('/trophy personal off'), 'tribute: then tribute and trophy off')
        eq(s.timers.tribute, 0, 'tribute: done')
        setup(); s.timers.tribute = w.now
        Cast.checkTribute()
        w.tribute = true
        Cast.checkTribute()
        no(called('/tribute'), 'tribute: ended by itself, then turned on by hand: left alone')
        setup(); s.timers.tribute = w.now + 300
        Cast.checkTribute()
        w.tribute, w.now = true, w.now + 300
        Cast.checkTribute()
        no(called('/tribute'), 'tribute: the same when it ended early')
        setup(); s.timers.tribute = w.now + 589
        Cast.checkTribute()
        eq(s.timers.tribute, w.now + 589, 'tribute: just turned on, still starting')

        -- UseTribute is loaded at startup
        local Config = require('modules.core.config')
        local get = Config.get
        for _, v in ipairs({ '1', '0' }) do
            MockMQ.reset()
            local State = require('modules.core.state')
            MockMQ.set('TLO.Plugin', function() return { IsLoaded = function() return false end } end)
            State.combat.useTribute = nil
            Config.get = function(_, key, default) return key == 'UseTribute' and v or default end
            local loaded, why = pcall(require('modules.combat.settings').load, State, require('modules.core.utils'))
            Config.get = get
            yes(loaded, 'settings load (' .. tostring(why) .. ')')
            eq(State.combat.useTribute, v == '1', 'UseTribute = ' .. v .. ' is loaded')
        end
    end)

    Cast.castWhat = real.castWhat
    MockMQ.cmd, MockMQ.cmdf, MockMQ.delay, MockMQ.doevents = real.cmd, real.cmdf, real.delay, real.doevents
    rawset(os, 'clock', real.clock)
    rawset(_G, 'printf', real.printf)
    package.loaded['modules.combat'], package.loaded['modules.control.comms'] = real.combat, real.comms
    yes(ok, 'rotation: no error (' .. tostring(err) .. ')')
end

return M
