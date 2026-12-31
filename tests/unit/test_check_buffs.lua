-- tests/unit/test_check_buffs.lua
-- Buffs.checkBuffs (mac:4170 CheckBuffs): when a pass runs, what each kind of [Buffs] entry
-- casts and on whom, and how long it then waits, run against a group with its own clock (#488).
-- Entry parsing, group pets, worn-off buffs and deaths have their own suites.
local M = {}

function M.run(TH, MockMQ)
    TH.setSuite('test_check_buffs')
    local eq, yes, no = TH.assert_eq, TH.assert_true, TH.assert_false
    package.loaded['modules.core.config'] = { get = function(_, _, default) return default end }
    local Buffs = require('modules.buffs')
    Buffs.writeBuffs, Buffs.loadSettings = function() end, function() end

    local realClock, realDelay, realCmd, realEvents = os.clock, MockMQ.delay, MockMQ.cmd, MockMQ.doevents
    local s, now, group, on, songs, spells, items, casts, result, me, onEvents
    rawset(os, 'clock', function() return now end)
    MockMQ.delay = function(ms) now = now + (tonumber(ms) or 0) / 1000 end
    MockMQ.doevents = function() if onEvents then onEvents() end end
    MockMQ.cmd = function(cmd)
        realCmd(cmd)
        if cmd == '/autoinventory' then me.cursor = 0 end
    end
    local called = function(cmd) return MockMQ.cmdCalled(cmd) end

    local function val(v) return function() return v end end
    local function member(j)
        local m = group[j] or (j == 0 and #group > 0 and { id = 1, class = me.class, name = 'Me' }) or {}
        return {
            ID = val(m.id), CleanName = val(m.name), Class = { ShortName = val(m.class) }, Pet = { ID = val(0) },
            CurrentMana = val(m.mana), CurrentEndurance = val(m.endurance),
            Buff = function() return { ID = val(0) } end,  -- never targeted: unknown
        }
    end

    -- A caster (ID 1) with these [Buffs] entries. group: { class, dist } for members 1, 2, ...
    local function setup(entries, members, change)
        MockMQ.reset()
        now, group, on, songs, items, casts, result, onEvents = 1000, {}, {}, {}, {}, {}, nil, nil
        me = { mana = 5000, pctMana = 100, pctHPs = 100, pctEnd = 100, class = 'SHM', cursor = 0, ready = true }
        for j, m in ipairs(members or {}) do
            group[j] = { id = 100 + j, class = m[1], dist = m[2] or 10, name = m[3] or ('Member' .. j), mana = 50, endurance = 50 }
        end
        spells = {
            Focus  = { tt = 'Single', mana = 100, range = 100, dur = 600 }, Haste = { tt = 'Single', dur = 300 },
            Unity  = { tt = 'Group v2', dur = 900 }, Shield = { tt = 'Self', dur = 900 }, Aura = { tt = 'Self' },
            Pact   = { tt = 'Pet' }, Food = { tt = 'Self' }, Regen = { tt = 'Self', dur = 60 },
        }
        local list = {}
        for i, e in ipairs(entries) do list[i] = { name = e:gsub('|cond%d+', ''), condNo = tonumber(e:match('|cond(%d+)')) } end
        s = {
            session  = { mainAssist = 'Tank', role = 'assist' }, misc = {}, movement = {}, pet = {}, cast = {},
            combat   = { aggroTargetID = '', calledTargetID = 0 },
            heal     = { curesOn = 0, healsOn = 0, autoRezOn = 0, healInterval = 0 },
            timers   = { readBuffs = 0, lastHealCheck = 0, writeBuffs = 0 }, arrays = {},
            buffs    = { buffsOn = true, buffsArray = list, slotTimers = {}, memberBuffs = {}, memberBuffsExpiry = {},
                         checkBuffsTimer = 15, powerSource = '' },
        }
        local function buffed(t) return function(name) return { ID = val(t[name] and 7 or 0), Duration = { TotalSeconds = val(0) } } end end
        local function pc(id)
            for _, m in ipairs(group) do if m.id == id then return m end end
            if id == 1 then return { id = 1, dist = 0 } end
            if s.outsider and id == s.outsider.id then return s.outsider end
        end
        MockMQ.set('TLO.Me.ID', 1); MockMQ.set('TLO.Me.Name', 'Me'); MockMQ.set('TLO.Me.CleanName', 'Me')
        for tlo, field in pairs({ CurrentMana = 'mana', PctMana = 'pctMana', PctHPs = 'pctHPs', PctEndurance = 'pctEnd',
                                  Invis = 'invis', Moving = 'moving', Hovering = 'hovering' }) do
            MockMQ.set('TLO.Me.' .. tlo, function() return me[field] end)
        end
        MockMQ.set('TLO.Me.Casting.ID', function() return me.casting end)
        MockMQ.set('TLO.Me.FreeInventory', function() return me.space or 5 end)
        MockMQ.set('TLO.Me.Class.Name', function() return me.className or 'Shaman' end)
        MockMQ.set('TLO.Me.Class.ShortName', function() return me.class end)
        MockMQ.set('TLO.Me.Pet.ID', function() return me.pet or 0 end)
        MockMQ.set('TLO.Me.Aura', function(n) return { Name = val(n == 1 and me.aura or '') } end)
        MockMQ.set('TLO.Me.Buff', buffed(on)); MockMQ.set('TLO.Me.Song', buffed(songs))
        MockMQ.set('TLO.Me.Gem', function() return val(me.gem) end)
        MockMQ.set('TLO.Me.GemTimer', function() return { TotalSeconds = val(me.gemTimer or 0) } end)
        MockMQ.set('TLO.Me.SpellReady', function() return function() return me.ready end end)
        MockMQ.set('TLO.Me.Book', function(n)
            return setmetatable({ ID = val(n) }, { __call = val(spells[n] and spells[n].book) })
        end)
        for _, f in ipairs({ 'CombatAbilityReady', 'ItemReady' }) do MockMQ.set('TLO.Me.' .. f, function() return val(true) end) end
        MockMQ.set('TLO.Me.AltAbilityReady', function(n) return val(n == 'Tranquil Blessings') end)
        MockMQ.set('TLO.Me.AltAbility', function(n) return { ID = val(n == 'Tranquil Blessings' and 5 or 0) } end)
        MockMQ.set('TLO.Window', function() return { Open = val(false) } end)
        MockMQ.set('TLO.Spell', function(n)
            local sp = spells[n] or {}
            return { TargetType = val(sp.tt), Range = val(sp.range), AERange = val(sp.ae), Mana = val(sp.mana),
                     WillLand = function() return sp.lands end,
                     Duration = { TotalSeconds = val(sp.dur) }, MyDuration = { TotalSeconds = val(sp.dur) } }
        end)
        MockMQ.set('TLO.FindItem', function(q)
            local it = items[q:gsub('^=', '')]
            return { ID = val(it and 9 or 0), Timer = val(0), Clicky = { Spell = { TargetType = val(it and it.tt) } },
                     Spell = { WillLand = val(it and true) } }
        end)
        MockMQ.set('TLO.FindItemCount', function(q) local it = items[q:gsub('^=', '')]; return val(it and (it.count or 1) or 0) end)
        MockMQ.set('TLO.Cursor.ID', function() return me.cursor end)
        MockMQ.set('TLO.Group.Members', function() return #group end)
        MockMQ.set('TLO.Group.Member', member)
        MockMQ.set('TLO.Spawn', function(q)
            local id = tonumber(q)
            if not id then
                local name = tostring(q):match('^=(.*)') or tostring(q):match('^PC (.*)')
                for _, m in ipairs(group) do if m.name == name then id = m.id end end
                if s.outsider and s.outsider.name == name then id = s.outsider.id end
            end
            local m = pc(id)
            if id == 50 then m = { id = 50, dist = me.mobDist } end
            return { ID = val(m and m.id or 0), Distance = val(m and m.dist), CleanName = val(m and m.name), Type = val('PC') }
        end)
        local log = function(name) return function() casts[#casts + 1] = name end end
        Buffs.init(s, { debug = function() end, resolveSpellRank = function(n) return spells[n .. ' Rk. II'] and n .. ' Rk. II' or n end }, {
            castWhat = function(name, id)
                casts[#casts + 1] = name .. '@' .. tostring(id)
                if s.onCast then s.onCast(name, id) end
                local r = result or 'CAST_SUCCESS'
                if r == 'CAST_SUCCESS' and id == 1 then on[name] = true end
                return r
            end,
            castReMem = function(name) casts[#casts + 1] = 'remem ' .. name end,
        }, { checkCures = log('cures'), checkHealth = log('heals'), rezCheck = log('rez') },
           { broadcast = function(kind, data) casts[#casts + 1] = kind .. ' ' .. data.what end },
           { eval = function(n) return n ~= 9 end })
        if change then change() end
    end
    -- What one pass casts, as 'spell@id' in order
    local function pass(force)
        casts = {}
        s.timers.readBuffs = 0
        Buffs.checkBuffs(force)
        return table.concat(casts, ' ')
    end
    local function buffs(entries, members, change)
        setup(type(entries) == 'table' and entries or { entries }, members, change)
        return pass()
    end
    local GROUP = { { 'WAR' }, { 'CLR' } }

    -- ── When a pass runs ─────────────────────────────────────────────────────
    eq(buffs('Shield'), 'Shield@1', 'a self buff')
    for label, change in pairs({
        ['buffs off']        = function() s.buffs.buffsOn = false end,
        ['dead']             = function() s.session.iAmDead = true end,
        ['hovering']         = function() me.hovering = true end,
        ['casting']          = function() me.casting = 5 end,
        ['invisible']        = function() me.invis = true end,
        ['chasing']          = function() s.session.chaseAssist, me.moving = true, true end,
        ['leading a chase']  = function() s.movement.whoToChase, me.moving = 'Me', true end,
        ['in a fight']       = function() s.combat.combatStart = true end,
        ['a mob close by']   = function() s.combat.aggroTargetID, me.mobDist = '50', 100 end,
        ['a mob far away']   = function() s.combat.aggroTargetID, me.mobDist = '50', 300 end,
        ['paused']           = function() onEvents = function() s.session.paused = true end end,
        ['an entry with |0'] = function() s.buffs.buffsArray[1].name = 'Shield|0' end,
        ['an empty slot']    = function() s.buffs.buffsArray[1].name = 'NULL' end,
        ['an alias entry']   = function() s.buffs.buffsArray[1].name = 'Shield|alias|x' end,
        ['a false condition'] = function() s.buffs.buffsArray[1].condNo = 9 end,
    }) do
        eq(buffs('Shield', nil, change), '', 'no buffs: ' .. label)
    end
    eq(buffs('Shield', nil, function() me.casting, s.session.iAmABard = 5, true end), 'Shield@1', 'a bard buffs while singing')
    eq(buffs('Shield', nil, function() me.moving = true end), 'Shield@1', 'moving without a chase')
    setup({ 'Shield' }); pass(); on = {}; casts = {}
    eq(s.timers.readBuffs - now, 15, 'CheckBuffsTimer until the next pass')
    -- Heals between buffs
    for field, what in pairs({ curesOn = 'cures', healsOn = 'heals', autoRezOn = 'rez' }) do
        eq(buffs({ 'Shield', 'Regen' }, nil, function() s.heal[field] = 1 end),
            what .. ' Shield@1 ' .. what .. ' Regen@1', 'before each buff: ' .. what)
    end
    eq(buffs({ 'Shield', 'Regen' }, nil, function() s.heal.healsOn, s.heal.healInterval = 1, 5 end), 'heals Shield@1 Regen@1', 'HealInterval')

    -- ── Self buffs ───────────────────────────────────────────────────────────
    for _, tag in ipairs({ '', '|Me' }) do
        eq(buffs('Shield' .. tag, GROUP), 'Shield@1', 'Shield' .. tag .. ': only me in a group')
        eq(pass(), '', 'Shield' .. tag .. ': not again while it is on')
        on.Shield = nil; eq(pass(), 'Shield@1', 'Shield' .. tag .. ': again once it is gone')
        setup({ 'Shield' .. tag }); songs.Shield = true; eq(pass(), '', 'Shield' .. tag .. ': in the song window')
        setup({ 'Shield' .. tag }); result = 'CAST_COMPONENTS'; pass()
        eq(pass(), '', 'Shield' .. tag .. ': turned off without components')
        setup({ 'Shield' .. tag }); result = 'CAST_TAKEHOLD'; pass()
        eq(pass(), '', 'Shield' .. tag .. ': blocked: wait'); now = now + 61
        eq(pass(), 'Shield@1', 'Shield' .. tag .. ': a minute')
    end
    eq(buffs('Shield', nil, function() spells.Shield.lands = false end), '', "a self buff that won't stack")
    eq(buffs('Focus|Me', GROUP), 'Focus@1', '|Me: only me')
    eq(buffs('Shield', nil, function() spells['Shield Rk. II'] = { tt = 'Self' } end), 'Shield Rk. II@1', 'the rank I own')
    eq(buffs('${Worn}|Me', nil, function() MockMQ.set('parse:${Worn}', 'Charm') end), 'Charm@1', 'a MacroQuest variable')
    eq(buffs('${Worn}|Me', nil, function() MockMQ.set('parse:${Worn}', 'NULL') end), '', 'a variable without a value')

    -- ── Group buffs ──────────────────────────────────────────────────────────
    eq(buffs('Unity', GROUP), 'Unity@1', 'a group buff: cast once, on me')
    eq(pass(), '', 'a group buff: not while it is on')
    eq(pass(true), 'Unity@1', 'a group buff: again when forced')
    setup({ 'Unity' }, GROUP); result = 'CAST_TAKEHOLD'; pass(); eq(pass(), '', 'a group buff that is blocked: wait')
    now = now + 901; eq(pass(), 'Unity@1', 'a group buff: for its duration')

    -- ── Single target buffs ──────────────────────────────────────────────────
    eq(buffs('Focus', GROUP), 'Focus@102 Focus@101 Focus@1', 'a single buff: everyone, last member first')
    eq(pass(), '', 'a single buff: not again...')
    now = now + 601; on = {}; MockMQ.set('TLO.Me.Buff', function() return { ID = val(0) } end)
    eq(pass(), 'Focus@102 Focus@101 Focus@1', '...until it has run out')
    eq(buffs('Focus'), 'Focus@1', 'without a group: on me')
    eq(buffs('Focus', { { 'WAR', 150 }, { 'CLR', 90 } }), 'Focus@102 Focus@1', 'a single buff: in range')
    eq(buffs('Focus', { { 'WAR', 150 } }, function() spells.Focus.ae = 200 end), 'Focus@101 Focus@1', 'a single buff: its AE range if larger')
    eq(buffs('Focus', GROUP, function() me.mana = 99 end), '', 'a single buff: not enough mana')
    eq(buffs('Focus', GROUP, function() s.onCast = function() me.mana = me.mana - 100 end; me.mana = 250 end), 'Focus@102 Focus@101',
        'a single buff: until the mana runs out')
    eq(buffs('Focus', GROUP, function() s.buffs.memberBuffs[101], s.buffs.memberBuffsExpiry[101] = { Focus = now + 50 }, now + 50 end),
        'Focus@102 Focus@1', 'a member who told us they have it')
    eq(buffs('Focus', GROUP, function() spells.Focus.tt, spells.Focus.book = 'Unknown', 'Focus' end), 'Focus@102 Focus@101 Focus@1',
        'a book spell of unknown type counts as single') -- mac:4297
    eq(buffs('Focus', GROUP, function() s.onCast = function() s.combat.aggroTargetID, me.mobDist = '50', 100 end end), 'Focus@102', 'a mob comes: stop')
    eq(buffs('Focus', GROUP, function() me.gem, me.gemTimer = 1, 7 end), '', 'a gem on a long cooldown: later')
    eq(buffs('Focus', GROUP, function() s.onCast = function(_, id) result = id == 102 and 'CAST_RECOVER' or nil end end), 'Focus@102 Focus@101 Focus@1', 'on cooldown')
    s.onCast = nil; eq(pass(), '', 'on cooldown: waits'); now = now + 6; eq(pass(), 'Focus@102', 'on cooldown: 5 seconds')
    setup({ 'Focus' }, GROUP); result, s.buffs.hasBuffDuration = 'CAST_HASBUFF', 40; pass()
    now = now + 39; eq(pass(), '', 'already has it: wait...'); now = now + 2
    eq(pass(), 'Focus@102 Focus@101 Focus@1', '...the time it has left')
    -- Who gets it
    local ALL = { { 'WAR', 10, 'Tank' }, { 'CLR' }, { 'BRD' } }
    for entry, want in pairs({
        ['Haste|Melee']         = 'Haste@103 Haste@101',
        ['Haste|Caster']        = 'Haste@102 Haste@1',
        ['Haste|Class|WAR,CLR'] = 'Haste@102 Haste@101',
        ['Haste|!Class|WAR,CLR'] = 'Haste@103 Haste@1',
        ['Haste|MA']            = 'Haste@101',
        ['Haste|!MA']           = 'Haste@103 Haste@102 Haste@1',
        ['Haste|Dual|Speed|Melee'] = 'Haste@103 Haste@101',
        ['Haste|Dual|Speed|Caster'] = 'Haste@102 Haste@1',
        ['Haste|Dual|Speed|Class|BRD'] = 'Haste@103',
        ['Haste|Dual|Speed|!Class|BRD'] = 'Haste@102 Haste@101 Haste@1',
        ['Haste|Dual|Speed|MA'] = 'Haste@101',
        ['Haste|Dual|Speed|Me'] = 'Haste@1',
        ['Haste|Dual|Speed']    = 'Haste@103 Haste@102 Haste@101 Haste@1',
    }) do
        eq(buffs(entry, ALL), want, entry)
    end
    eq(buffs('Haste|Melee'), '', 'a class filter without a group')
    eq(buffs('Haste|Dual|Speed|Me', nil, function() on.Speed = true end), '', 'Dual: checks the buff it gives')
    eq(buffs('Band|Dual|Speed', ALL, function() items.Band = { tt = 'Group v2' } end), 'Band@103', 'Dual group click: once for everyone')
    eq(pass(), '', 'Dual group click: then all wait')

    -- ── The other tags ───────────────────────────────────────────────────────
    eq(buffs('Regen|Mana|80', nil, function() me.pctMana = 80 end), 'Regen@1', '|Mana: at the level')
    eq(buffs('Regen|Mana|80', nil, function() me.pctMana = 81 end), '', '|Mana: not above it')
    eq(buffs('Regen|Mana|80|50', nil, function() me.pctMana, me.pctHPs = 80, 49 end), '', '|Mana: not when hurt')
    eq(buffs('Regen|End|20', nil, function() me.pctEnd = 20 end), 'Regen@1', '|End: at the level')
    eq(buffs('Regen|End|20', nil, function() me.pctEnd = 21 end), '', '|End: not above it')
    eq(buffs('Band|Dual|Speed|Mana|80', nil, function() me.pctMana = 50 end), 'Band@1', 'Dual Mana: cast')
    eq(buffs('Band|Dual|Speed|Mana|80', nil, function() me.pctMana, on.Speed = 50, true end), '', 'Dual Mana: not while the buff is on')
    eq(buffs('Regen|Managroup|50', GROUP), 'Regen@102', '|Managroup: a member who uses mana')
    eq(buffs('Regen|Endgroup|50', GROUP), 'Regen@101', '|Endgroup: a member who uses endurance')
    eq(buffs('Regen|Managroup|40', GROUP), '', '|Managroup: nobody low enough')
    eq(buffs('Rallying Call|Endgroup|50', ALL), '', 'Rallying Call: not on the main assist')
    eq(buffs('Speed|Remove', nil, function() on.Speed = true end), '', '|Remove'); yes(called('/removebuff "Speed"'), '|Remove: removes it')
    buffs('Speed|Remove'); no(called('/removebuff "Speed"'), '|Remove: only when it is on')
    eq(buffs('Aura|Aura'), 'Aura@1', '|Aura'); me.aura = 'Aura of Something'; eq(pass(), '', '|Aura: it is up')
    eq(buffs('Shield|Once'), 'Shield@1', '|Once'); on = {}; eq(pass(), '', '|Once: once')
    local function summon() items.Bread = { count = 0 }; s.onCast = function() me.cursor = 9; items.Bread.count = items.Bread.count + 1 end end
    eq(buffs('Food|Summon|Bread|2', nil, summon), 'Food@1 Food@1', '|Summon: up to the number')
    yes(called('/autoinventory'), '|Summon: put away'); eq(pass(), '', '|Summon: enough of them')
    eq(buffs('Food|Summon|Bread|2', nil, function() summon(); me.space = 0 end), '', '|Summon: full bags')
    eq(buffs('Bread|begfor|5|alias|BEGFORITEMS'), 'BEG BEGFORITEMS', '|begfor: items'); eq(pass(), '', '|begfor: asked once')
    now = now + 901; eq(pass(), 'BEG BEGFORITEMS', '|begfor: again after 15 minutes')
    eq(buffs('Speed|begfor|1|alias|BEGFORBUFFS'), 'BEG BEGFORBUFFS', '|begfor: buffs')
    eq(buffs('Speed|begfor|1|alias|BEGFORBUFFS', nil, function() on.Speed = true end), '', '|begfor: has the buff')
    eq(buffs('Horse|Mount'), '', '|Mount is cast before the list')
    for tag, id in pairs({ ['|me'] = 1, ['|pet'] = 7, ['|ma'] = 101, [''] = 30 }) do
        eq(buffs('command:/dance' .. tag, ALL, function() me.pet = 7; MockMQ.set('TLO.Target.ID', 30) end),
            'command:/dance@' .. id, 'command:' .. tag)
    end

    -- ── Putting the spare gem back ───────────────────────────────────────────
    local function gem() s.cast.miscGemRemem, s.cast.miscGem, s.cast.reMemMiscSpell = 1, 8, 'Slow' end
    MockMQ.set('TLO.Me.Gem', nil)
    eq(buffs({}, nil, function() gem(); MockMQ.set('TLO.Me.Gem', function() return { Name = val('Focus') } end) end), 'remem Slow', 'the spare gem gets its spell back')
    eq(buffs({}, nil, function() gem(); MockMQ.set('TLO.Me.Gem', function() return { Name = val('Slow') } end) end), '', 'the spare gem still has it')

    rawset(os, 'clock', realClock)
    MockMQ.delay, MockMQ.cmd, MockMQ.doevents = realDelay, realCmd, realEvents
end

return M
