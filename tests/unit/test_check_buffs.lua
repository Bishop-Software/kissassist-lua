-- tests/unit/test_check_buffs.lua
-- Buffs.checkBuffs (mac:4170 CheckBuffs): when a pass runs, what each kind of [Buffs] entry
-- casts and on whom, and how long it then waits, run against a group with its own clock (#488).
-- Entry parsing, group pets, worn-off buffs and deaths have their own suites.
---@diagnostic disable: duplicate-set-field
local M = {}

function M.run(TH, MockMQ)
    TH.setSuite('test_check_buffs')
    local eq, yes, no = TH.assert_eq, TH.assert_true, TH.assert_false
    package.loaded['modules.core.config'] = { get = function(_, _, default) return default end }
    local Buffs = require('modules.buffs')
    local told = 0  -- how often the other characters were told which buffs are up
    Buffs.writeBuffs, Buffs.loadSettings = function() told = told + 1 end, function() end
    local realPetTarget = Buffs._groupPetTarget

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
            ID = val(m.id), Name = val(m.name), CleanName = val(m.name), Class = { ShortName = val(m.class) },
            Pet = { ID = val(m.pet or 0), CleanName = val('Pet' .. j) },
            CurrentMana = val(m.mana), CurrentEndurance = val(m.endurance),
            Buff = function() return { ID = val(0) } end,  -- never targeted: unknown
        }
    end

    -- A caster (ID 1) with these [Buffs] entries. group: { class, dist } for members 1, 2, ...
    local function setup(entries, members, change)
        MockMQ.reset()
        told = 0
        now, group, on, songs, items, casts, result, onEvents = 1000, {}, {}, {}, {}, {}, nil, nil
        me = { mana = 5000, pctMana = 100, pctHPs = 100, pctEnd = 100, class = 'SHM', cursor = 0 }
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
        MockMQ.set('TLO.Me.SpellReady', function() return function() return now >= (me.readyAt or 0) end end)
        MockMQ.set('TLO.Me.SpellInCooldown', function() return now < (me.readyAt or 0) end)
        MockMQ.set('TLO.Me.Book', function(n)
            return setmetatable({ ID = val(n) }, { __call = val(spells[n] and spells[n].book) })
        end)
        MockMQ.set('TLO.Me.CombatAbilityReady', function() return val(true) end)
        MockMQ.set('TLO.Me.ItemReady', function(q) return val(items[q:gsub('^=', '')] ~= nil) end)
        MockMQ.set('TLO.Me.Pet.Buff', function(n) return val(me.petBuffs and me.petBuffs[n]) end)  -- by name: the slot number
        MockMQ.set('TLO.Me.CombatState', function() return me.state or 'ACTIVE' end)
        MockMQ.set('TLO.Me.AltAbilityReady', function(n) return val(n == 'Tranquil Blessings' and not me.aaUsed) end)
        MockMQ.set('TLO.Me.AltAbility', function(n) return { ID = val(n == 'Tranquil Blessings' and not me.noAA and 5 or 0) } end)
        MockMQ.set('TLO.Window', function() return { Open = val(false) } end)
        MockMQ.set('TLO.Spell', function(n)
            local sp = spells[n] or {}
            return { TargetType = val(sp.tt), Range = val(sp.range), AERange = val(sp.ae), Mana = val(sp.mana),
                     WillLand = function() return sp.lands end,
                     Duration = { TotalSeconds = val(sp.dur) }, MyDuration = { TotalSeconds = val(sp.dur) } }
        end)
        MockMQ.set('TLO.FindItem', function(q)
            local it = items[q:gsub('^=', '')]
            return { ID = val(it and 9 or 0), Timer = val(it and it.timer or 0), Attuneable = val(it and it.attunes or false),
                     Clicky = { Spell = { TargetType = val(it and it.tt), Name = val(it and it.gives), WillLand = val(it and it.lands or 1) } } }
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
            return { ID = val(m and m.id or 0), Distance = val(m and m.dist), CleanName = val(m and m.name), Type = val('PC'),
                     Dead = val(m and m.dead), Hovering = val(m and m.hovering) }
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
    eq(buffs('Shield', nil, function() spells.Shield.lands = 0 end), '', "a self buff that won't stack")
    eq(buffs('Shield', nil, function() spells.Shield.lands = 3 end), 'Shield@1', 'a self buff that lands in slot 3')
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

    -- Clicky items without a tag (mac:4661)
    local function drum(change) return function() items.Drum = { tt = 'Self', gives = 'Drumbeat' }; if change then change() end end end
    eq(buffs('Drum', GROUP, drum()), 'Drum@1', 'an item without a tag: clicked on me')
    eq(pass(), '', 'an item: then waits for its buff to end')
    eq(buffs('Drum', nil, drum(function() on.Drumbeat = true end)), '', 'an item: its buff is on')
    eq(buffs('Drum', nil, drum(function() items.Drum.lands = 0 end)), '', "an item: its buff won't stack")
    eq(buffs('Drum|Melee', nil, drum()), '', 'an item: a class filter without a group')
    eq(buffs('Drum'), '', 'an item I do not have, or on cooldown')
    -- Cast on my pet (mac:4656)
    local function pet(change) return function() me.pet = 7; if change then change() end end end
    eq(buffs('Pact', nil, pet()), 'Pact@7', 'cast on my pet'); eq(pass(), '', 'cast on my pet: not again right away')
    eq(buffs('Pact'), '', 'cast on my pet: without one')
    eq(buffs('Pact', nil, pet(function() me.petBuffs = { Pact = 5 } end)), '', 'cast on my pet: it has it')
    local function symbiosis() spells['Hazy Symbiosis'] = { tt = 'Pet', book = 'Hazy Symbiosis', dur = 600 } end
    eq(buffs('Hazy Symbiosis', nil, pet(symbiosis)), 'Hazy Symbiosis@7', 'Symbiosis: cast on the pet')
    eq(buffs('Hazy Symbiosis', nil, pet(function() symbiosis(); on['Hazy Symbiosis'] = true end)), '', 'Symbiosis: I have the buff')
    eq(buffs('Pact', nil, pet(function() spells.Pact.book = 'Pact' end)), '', 'other pet spells from the book belong in PetBuffs')
    -- A dead group member who hasn't released
    for _, how in ipairs({ 'dead', 'hovering' }) do
        eq(buffs('Haste', GROUP, function() group[1][how] = true; spells.Haste.range = 100 end):find('@101', 1, true), nil, 'no buff for a member who is ' .. how)
        yes(buffs('Haste', GROUP, function() group[1][how] = true; spells.Haste.range = 100 end):find('@102', 1, true), 'the others get it: ' .. how)
    end
    -- |MA with the main assist outside the group (mac:4408)
    local function away(dist) return function() s.outsider = { id = 200, name = 'Tank', dist = dist or 10 }; spells.Haste.range = 100 end end
    for _, entry in ipairs({ 'Haste|MA', 'Haste|Dual|Speed|MA', 'Unity|MA' }) do
        local want = entry:match('^%a+') .. '@200'
        eq(buffs(entry, GROUP, away()), want, entry .. ': outside the group')
        eq(pass(), '', entry .. ': outside the group, then waits')
        eq(buffs(entry, nil, away()), want, entry .. ': I have no group')
        eq(buffs(entry, GROUP, function() away()(); s.outsider.dead = true end), '', entry .. ': not when they are dead')
    end
    eq(buffs('Haste|MA', GROUP, away(150)), '', '|MA outside the group: too far away')
    eq(buffs('Haste|!MA', GROUP, away()), 'Haste@102 Haste@101 Haste@1', '|!MA: only my group')
    eq(buffs('Haste|MA', GROUP), '', '|MA: not in the zone')
    eq(buffs('Unity|MA', ALL), 'Unity@1', '|MA with a group buff: one in my group gets it from mine')
    eq(buffs('Haste|MA', GROUP, function() away()(); s.buffs.memberBuffs[200], s.buffs.memberBuffsExpiry[200] = { Haste = now + 50 }, now + 50 end), '',
        '|MA outside the group: told us they have it')
    setup({ 'Haste|MA' }, GROUP, away()); s.buffs.rebuffOn = true; pass()
    yes(Buffs.woreOff('Haste', 'Tank'), '|MA outside the group: it wore off'); eq(pass(), 'Haste@200', '...so cast it again')
    -- Mass group buffs (mac:7089)
    local MGB = 'Tranquil Blessings@1 Unity@1'
    eq(buffs('Unity|mgb', GROUP), MGB, '|mgb: the AA, then the buff'); eq(pass(), '', '|mgb: not while I have it')
    eq(buffs('Unity|Dual|Speed|mgb', GROUP), MGB, 'Dual mgb'); on.Speed = true; eq(pass(), '', 'Dual mgb: checks the other buff')
    for label, change in pairs({
        ['AA on cooldown']  = function() me.aaUsed = true end,
        ['too little mana'] = function() spells.Unity.mana = 3000 end,
        ['in combat']       = function() me.state = 'COMBAT' end,
        ['no AA']           = function() me.noAA = true end,
        ['not a group buff'] = function() spells.Unity.tt = 'Single' end,
    }) do
        eq(buffs('Unity|mgb', GROUP, change), '', '|mgb waits: ' .. label)
    end
    eq(s.buffs.buffsArray[1].name == 'Unity|mgb' or s.buffs.buffsArray[1].name == 'NULL', true, '|mgb: kept or turned off')
    buffs('Unity|mgb', GROUP, function() me.noAA = true end); eq(s.buffs.buffsArray[1].name, 'NULL', '|mgb without the AA: turned off')
    buffs('Unity|mgb', GROUP, function() me.aaUsed = true end); eq(s.buffs.buffsArray[1].name, 'Unity|mgb', '|mgb on cooldown: kept')
    -- Power source (mac:4192, 4690)
    local function orb(worn, power, count)
        return function()
            s.buffs.powerSource, items.Orb = 'Orb', { count = count, attunes = true }
            MockMQ.set('TLO.Me.Inventory', function() return { Name = val(worn), Power = val(power) } end)
            MockMQ.set('TLO.Cursor.Name', 'Orb')
            MockMQ.set('TLO.Window', function(n) return { Open = val(n == 'ConfirmationDialogBox') } end)
        end
    end
    buffs({}, nil, orb('Orb', 0, 0)); yes(called('/destroy'), 'power source: an empty one is destroyed')
    buffs({}, nil, orb('Orb', 50, 1)); no(called('/destroy') or called('/exchange "Orb" powersource'), 'power source: left alone')
    buffs({}, nil, orb(nil, nil, 1)); yes(called('/exchange "Orb" powersource'), 'power source: the next one is put on')
    yes(called('/notify ConfirmationDialogBox CD_Yes_Button leftmouseup'), 'power source: attuned')
    buffs({}, nil, orb(nil, nil, 0)); no(called('/exchange "Orb" powersource'), 'power source: none left')

    -- ── What a cast that didn't work does to the entry (#528) ────────────────
    local function entry(i) return s.buffs.buffsArray[i or 1].name end
    local function wait(i, j) return ((s.buffs.slotTimers[i] or {})[j] or 0) - now end
    -- Cast this entry with this result
    local function with(r, entries, members, change)
        return buffs(entries, members, function() result = r; if change then change() end end)
    end
    local function lowMana() me.pctMana = 50 end
    for _, c in ipairs({
        { 'Shield' }, { 'Shield|Me' }, { 'Regen|Mana|80', nil, lowMana }, { 'Unity', GROUP }, { 'Focus' }, { 'Focus', GROUP },
        { 'Haste|MA', GROUP, away() }, { 'Drum', nil, drum() },
        { 'Food|Summon|Bread|2', nil, function() items.Bread = { count = 0 } end },
    }) do
        local name = c[1] .. (c[2] and ' in a group' or '')
        local got = buffs({ c[1], 'Mark' }, c[2], function()
            if c[3] then c[3]() end
            spells.Mark = { tt = 'Self' }
            s.onCast = function(spell) result = spell ~= 'Mark' and 'CAST_COMPONENTS' or nil end
        end)
        yes(got:find('Mark@1$'), name .. ': no components, on to the next entry')
        eq(entry(), 'NULL', name .. ': turned off')
        yes(called('/echo You are missing components. Turning off ' .. c[1]:match('^%a+') .. '.'), name .. ': and it says so')
        eq(entry(2), 'Mark', name .. ': only that one')
    end
    for _, r in ipairs({ 'CAST_FIZZLE', 'CAST_INTERRUPTED' }) do
        with(r, 'Shield|Me'); eq(wait(1, 0), 3, '|Me ' .. r .. ': a short wait'); eq(entry(), 'Shield|Me', '|Me ' .. r .. ': kept')
        with(r, 'Focus', GROUP); eq(pass(), 'Focus@102 Focus@101 Focus@1', r .. ' on a member: tried again next pass')
    end
    with('CAST_SUCCESS', 'Shield|Me'); eq(wait(1, 0), -1000, '|Me: no timer, the buff itself is checked')
    for _, r in ipairs({ 'CAST_INTERRUPTED', 'CAST_NO_RESULT' }) do
        local function tired() me.pctEnd = 10 end
        eq(with(r, { 'Regen|End|20', 'Shield' }, nil, tired), 'Regen@1 Shield@1', '|End ' .. r .. ': on to the next')
        eq(wait(1, 0), 10, '|End ' .. r .. ': 10 seconds'); eq(pass(), 'Shield@1', '|End ' .. r .. ': waits')
    end
    eq(with('CAST_FIZZLE', 'Shield|Once'), 'Shield@1', '|Once failed'); eq(entry(), 'Shield|Once', '|Once failed: kept for the next pass')
    with('CAST_TAKEHOLD', 'Focus', GROUP)
    for j = 0, 2 do eq(wait(1, j), 600, 'blocked on member ' .. j .. ': waits its duration') end
    eq(with('CAST_TAKEHOLD', 'Band|Dual|Speed', ALL, function() items.Band, spells.Speed = { tt = 'Group v2' }, { dur = 90 } end), 'Band@103',
        'Dual group click that is blocked: clicked once')
    for j = 0, 3 do eq(wait(1, j), 90, 'Dual group click that is blocked: member ' .. j .. ' waits') end
    eq(buffs('Band|Dual|Speed', { { 'WAR', 500 }, { 'CLR' } }, function() items.Band, spells.Speed = { tt = 'Group v2' }, { dur = 90 } end), 'Band@102',
        'Dual group click: a member out of range')
    eq(wait(1, 1), -1000, 'Dual group click: who was out of range has no timer')
    for r, want in pairs({ CAST_SUCCESS = 300, CAST_TAKEHOLD = 300, CAST_HASBUFF = 40, CAST_FIZZLE = -1000 }) do
        with(r, 'Haste|MA', GROUP, function() away()(); s.buffs.hasBuffDuration = 40 end)
        eq(wait(1, 7), want, '|MA outside the group: wait after ' .. r)
    end
    with('CAST_HASBUFF', 'Haste|MA', GROUP, away()); eq(wait(1, 7), 300, '|MA outside the group: already on, time left unknown')
    with('CAST_HASBUFF', 'Focus', GROUP); eq(wait(1, 2), 600, 'a member has it, time left unknown')
    for _, r in ipairs({ 'CAST_HASBUFF', 'CAST_TAKEHOLD' }) do
        with(r, 'Focus'); eq(pass(), '', 'without a group, ' .. r .. ': waits'); now = now + 59; eq(pass(), '', r .. ': still waits')
        now = now + 1; eq(pass(), 'Focus@1', 'without a group, ' .. r .. ': a minute')
    end
    buffs('Focus'); eq(pass(), '', 'without a group: not while it is on'); on.Focus = nil; eq(pass(), 'Focus@1', 'without a group: again once it is gone')
    eq(with('CAST_COMPONENTS', 'Focus', GROUP), 'Focus@102', 'no components: the other members are not tried')
    for _, name in ipairs({ 'Pact', 'Drum' }) do
        local function both() me.pet = 7; drum()(); spells.Pact.dur, spells.Drumbeat = 120, { dur = 120 } end
        with('CAST_HASBUFF', name, nil, both); eq(wait(1, 0), 120, name .. ': has it already, waits')
        with('CAST_FIZZLE', name, nil, both); eq(wait(1, 0), -1000, name .. ': failed, tried again next pass')
    end
    -- A buff on me is passed on to the others at once, one on a member isn't
    for e, want in pairs({ Unity = 1, Focus = 1, ['Focus|MA'] = 0 }) do
        buffs(e, ALL, function() s.timers.writeBuffs = now + 30 end)
        eq(told, want, e .. ': the others are told'); eq(s.timers.writeBuffs, want == 1 and 0 or now + 30, e .. ': without waiting')
    end
    buffs('Focus'); eq(told, 1, 'without a group: the others are told')

    -- ── Skipping one entry or stopping the pass (#528) ───────────────────────
    for label, c in pairs({
        ['|0']               = { 'Shield|0' },
        ['alias']            = { 'Shield|alias|x' },
        ['a false condition'] = { 'Shield|cond9' },
        ['no value']         = { '${None}|Me', function() MockMQ.set('parse:${None}', 'NULL') end },
        ['too little mana']  = { 'Shield', function() spells.Shield.mana = 9000 end },
        ['already on']       = { 'Shield', function() on.Shield = true end },
        ['group buff on']    = { 'Unity', function() songs.Unity = true end },
        ['Dual Mana on']     = { 'Band|Dual|Speed|Mana|80', function() on.Speed = true end },
        ['single buff on']   = { 'Focus', function() on.Focus = true end },
        ['|MA not here']     = { 'Haste|MA' },
        ['no pet']           = { 'Pact' },
        ['wrong |begfor']    = { 'Bread|begfor|5|alias|NONSENSE' },
    }) do
        eq(buffs({ c[1], 'Regen' }, nil, c[2]), 'Regen@1', label .. ': the next entry still goes out')
    end
    -- After every kind of entry the list goes on, both when it is cast and when it is waiting
    local function mark() spells.Mark = { tt = 'Self' }; me.pctMana, me.pctEnd, me.pet = 50, 10, 7; drum()() end
    for e, members in pairs({
        ['Shield'] = false, ['Shield|Me'] = false, ['Unity'] = GROUP, ['Focus'] = GROUP, ['Regen|Mana|80'] = false,
        ['Regen|End|20'] = false, ['Regen|Managroup|50'] = GROUP, ['Regen|Endgroup|50'] = GROUP, ['Speed|Remove'] = false,
        ['Aura|Aura'] = false, ['Shield|Once'] = false, ['Unity|mgb'] = GROUP, ['command:/dance'] = false, ['Horse|Mount'] = false,
        ['Bread|begfor|5|alias|BEGFORITEMS'] = false, ['Pact'] = false, ['Drum'] = false, ['NULL'] = false,
    }) do
        yes(buffs({ e, 'Mark' }, members or nil, mark):find('Mark@1$'), e .. ': then the next entry')
        on.Mark = nil; yes(pass():find('Mark@1$'), e .. ': and the next entry while this one is on')
        setup({ e, 'Mark' }, members or nil, function() mark(); s.buffs.slotTimers[1] = { [0] = now + 99, now + 99, now + 99, [7] = now + 99 } end)
        yes(pass():find('Mark@1$'), e .. ': and while this one waits')
    end
    eq(buffs({ 'Haste|MA', 'Mark' }, GROUP, function() away()(); mark() end), 'Haste@200 Mark@1', '|MA outside the group: then the next entry')
    on.Mark = nil; eq(pass(), 'Mark@1', '|MA outside the group: and while it waits')
    eq(buffs({ 'Focus', 'Mark' }, ALL, function() mark(); s.buffs.slotTimers[1] = { [0] = 0, 0, now + 99, 0 } end), 'Focus@103 Focus@101 Focus@1 Mark@1',
        'one member waits: the others are buffed')
    eq(buffs({ 'Focus', 'Mark' }, ALL, function() mark(); group[2].id = nil end), 'Focus@103 Focus@101 Focus@1 Mark@1', 'a member in another zone: the others are buffed')

    for label, happen in pairs({
        ['invisible']  = function() me.invis = true end,
        ['paused']     = function() s.session.paused = true end,
        ['dead']       = function() s.session.iAmDead = true end,
        ['in a fight'] = function() s.combat.combatStart = true end,
        ['a mob']      = function() s.combat.aggroTargetID, me.mobDist = '50', 300 end,
        ['a new pass asked for later'] = function() s.timers.readBuffs = now + 5 end,
    }) do
        eq(buffs({ 'Shield', 'Regen' }, nil, function() s.onCast = happen end), 'Shield@1', label .. ' during the pass: it stops')
        no(s.timers.readBuffs == now + 15, label .. ': without starting the wait for the next one')
    end
    eq(buffs({ 'Focus', 'Regen' }, GROUP, function() s.onCast = function() me.invis = true end end), 'Focus@102', 'invisible between members: it stops')
    buffs('Bread|begfor|5|alias|NONSENSE'); eq(entry(), 'NULL', '|begfor: an unknown request is turned off')
    eq(buffs('Bread|begfor|5|alias|BEGFORITEMS', nil, function() items.Bread = { count = 5 } end), '', '|begfor: enough of them')

    -- A target called with /switchnow is checked before buffing (mac:4212)
    local realCombat, checked = package.loaded['modules.combat'], nil
    package.loaded['modules.combat'] = { combatTargetCheck = function(n) checked = n; s.combat.aggroTargetID, me.mobDist = '50', 100 end }
    eq(buffs('Shield', nil, function() s.combat.calledTargetID = 50 end), '', 'a called target: it is fought, not buffed for')
    eq(checked, 0, 'a called target: checked')
    checked = nil; buffs('Shield', nil, function() s.combat.calledTargetID, s.combat.aggroTargetID, me.mobDist = 50, '50', 300 end)
    eq(checked, nil, 'a called target: not when a mob is on us already')
    package.loaded['modules.combat'] = realCombat

    -- My target comes back after an entry that changed it
    local target
    local function targets(new) return function()
        target = 30; MockMQ.set('TLO.Target.ID', function() return target end)
        s.onCast = function() target = new end
    end end
    buffs('Focus', nil, targets(1)); yes(called('/squelch /target id 30'), 'my target is put back')
    buffs('Focus', nil, targets(30)); no(called('/squelch /target id 30'), 'my target is left alone when it did not change')

    -- ── Waiting for a gem ────────────────────────────────────────────────────
    local function recovering(seconds, change) return function()
        me.gem, me.readyAt = 1, now + seconds
        if change then change() end
    end end
    eq(buffs('Focus', { { 'WAR' } }, recovering(3)), 'Focus@101 Focus@1', 'a gem that is almost ready: waits for it')
    eq(now, 1003, 'a gem that is almost ready: no longer than needed')
    buffs('Focus|Dual|Speed|Me', nil, recovering(60)); eq(now, 1006, 'a gem that does not get ready: 6 seconds at most')
    local function ambush() MockMQ.delay = function(ms) now = now + ms / 1000; s.combat.aggroTargetID = '50' end end
    local clockDelay = MockMQ.delay
    eq(buffs('Focus', GROUP, recovering(5, function() me.mobDist = 100; ambush() end)), '', 'a mob comes while waiting for a gem: stop')
    eq(now, 1000.25, 'a mob comes while waiting for a gem: at once')
    eq(buffs('Focus', { { 'WAR' } }, recovering(1, function() me.mobDist = 300; ambush() end)), 'Focus@101 Focus@1', 'a mob far away: goes on')
    MockMQ.delay = clockDelay
    eq(buffs('Unity', GROUP, function() on.Unity, me.readyAt = true, now + 1 end), '', 'a group buff that is on')
    eq(pass(true), 'Unity@1', 'forced: recast'); eq(now, 1006, 'forced: then waits for the cooldown')

    -- ── Group members' pets, BuffsOn 2 (mac:4579) ────────────────────────────
    local asked
    local function pets(change) return function()
        asked = {}
        s.buffs.buffGroupPets = true
        group[1].pet, group[2].pet = 301, 302
        Buffs._groupPetTarget = function(name, id, buff) asked[#asked + 1] = name .. ' ' .. id .. ' ' .. buff; return 300 + id - 100 end
        if change then change() end
    end end
    local MAGS = { { 'MAG' }, { 'WAR' }, { 'NEC' } }
    eq(buffs('Focus', MAGS, pets()), 'Focus@103 Focus@102 Focus@101 Focus@301 Focus@1', "a member's pet right after its owner, not a warrior's")
    eq(table.concat(asked, ','), 'Member1 101 Focus', 'only asked for a pet that is out')
    buffs('Focus|Dual|Speed', MAGS, pets()); eq(asked[1], 'Member1 101 Speed', 'Dual: asked about the buff it gives')
    eq(buffs('Focus', MAGS, pets(function() s.buffs.buffGroupPets = false end)), 'Focus@103 Focus@102 Focus@101 Focus@1', 'BuffsOn 1: no pets')
    eq(buffs('Focus', MAGS, pets(function() Buffs._groupPetTarget = function() end end)), 'Focus@103 Focus@102 Focus@101 Focus@1', 'a pet that has it')
    eq(buffs('Focus', { { 'MAG' }, { 'WAR' } }, pets(function() s.onCast = function(_, id) result = id == 101 and 'CAST_HASBUFF' or nil end end)),
        'Focus@102 Focus@101 Focus@301 Focus@1', 'the pet gets it when its owner has it already')
    buffs('Focus', { { 'MAG' }, { 'WAR' } }, pets(function() s.onCast = function(_, id) result = id == 301 and 'CAST_COMPONENTS' or nil end end))
    eq(entry(), 'NULL', 'no components left for a pet: turned off'); eq(table.concat(casts, ' '), 'Focus@102 Focus@101 Focus@301', 'and nobody after it is tried')
    buffs('Focus', { { 'MAG' }, { 'WAR' } }, pets(function() me.gem = 1; s.onCast = function(_, id) if id == 101 then me.readyAt = now + 2 end end end))
    eq(now, 1002, 'waits for the gem before the pet')
    buffs('Focus|Dual|Speed', { { 'MAG' }, { 'WAR' } }, pets(function() me.gem = 1; s.onCast = function(_, id) me.readyAt = id == 101 and now + 60 or 0 end end))
    eq(now, 1006, 'but 6 seconds at most')
    Buffs._groupPetTarget = realPetTarget

    -- ── Summoning ────────────────────────────────────────────────────────────
    local function bread(change) return function() items.Bread = { count = 0 }; change() end end
    eq(buffs('Oven|Summon|Bread|2', nil, bread(function() items.Oven = { timer = 5 } end)), '', '|Summon from an item that is not ready')
    eq(buffs('Food|Summon|Bread|2', nil, bread(function() me.invis = nil; result = 'CAST_FIZZLE' end)), 'Food@1', '|Summon: a failed cast ends it for now')
    eq(entry(), 'Food|Summon|Bread|2', '|Summon: and is tried again next pass')
    local n = 0
    eq(buffs('Food|Summon|Bread|3', nil, bread(function() n = 0; s.onCast = function() n = n + 1; if n == 1 then me.cursor = 9; items.Bread.count = 1 end end end)),
        'Food@1 Food@1', '|Summon: nothing came the second time')
    eq(entry(), 'NULL', '|Summon: turned off')
    eq(buffs({ 'Food|Summon|Bread|3', 'Shield' }, nil, bread(function() n = 0; s.onCast = function() n = n + 1; if n > 20 then result = 'CAST_FIZZLE' end end end)), 'Food@1 Shield@1',
        '|Summon: nothing came at all: stop')
    eq(entry(), 'Food|Summon|Bread|3', '|Summon: nothing came at all: kept for the next pass')
    eq(buffs('Food|Summon|Bread|3', nil, bread(function() s.onCast = function() items.Bread.count = items.Bread.count + 1 end end)), 'Food@1 Food@1 Food@1',
        '|Summon: straight into the bags')
    eq(entry(), 'Food|Summon|Bread|3', '|Summon: straight into the bags: kept')
    eq(buffs('Food|Summon|Bread|3', nil, bread(function()
        s.onCast = function() if items.Bread.count == 0 then me.cursor = 9 end; items.Bread.count = items.Bread.count + 1 end
    end)), 'Food@1 Food@1 Food@1', '|Summon: one on the cursor, the rest straight into the bags')
    eq(entry(), 'Food|Summon|Bread|3', '|Summon: one on the cursor, the rest straight into the bags: kept')
    eq(buffs('Food|Summon|Bread|9', nil, bread(function() s.onCast = function() me.cursor = 9 end end)), string.rep('Food@1 ', 5) .. 'Food@1',
        '|Summon: another item than the entry says, 6 at most')

    -- Ranks without a Redguides login, and with one (mac:4273)
    for _, gold in ipairs({ false, true }) do
        for e, want in pairs({ ['Shield'] = 'Shield Rk. II@1', ['Band|Dual|Shield|Me'] = 'Band@1' }) do
            local function ranked() s.misc.redguides = gold; spells['Shield Rk. II'] = { tt = 'Self' } end
            eq(buffs(e, nil, ranked), want, e .. ': cast')
            eq(buffs(e, nil, function() ranked(); on[gold and 'Shield Rk. II' or 'Shield'] = true end), '', e .. ': the rank in the buff name')
        end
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
