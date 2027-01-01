-- tests/unit/test_buff_requests.lua
-- #505: buffs other characters ask for (Buffs.checkBegforBuffs, mac:13200), pet toys they ask
-- for (checkBegforPetBuffs, mac:13308), buffs on my own pet, mounts, casting for mana (castMana, mac:13893) and telling the
-- others which buffs are up (writeBuffs, writeBuffsPet and writeBuffsMerc).
local M = {}

local ANN, BOB, PET, REX = 11, 12, 21, 22
local FILE = 'KissAssist_Buffs.ini'

function M.run(TH, MockMQ)
    TH.setSuite('test_buff_requests')
    local eq, yes, no = TH.assert_eq, TH.assert_true, TH.assert_false
    local realClock, realDate, realPrintf = os.clock, os.date, printf
    local function val(v) return function() return v end end
    local noop = function() end

    package.loaded['modules.core.config'] = { get = function(_, _, default) return default end, parseCondArray = function() return {} end }
    package.loaded['modules.buffs'] = nil
    local Buffs = require('modules.buffs')

    local s, w, now, casts, sent  -- State, the world, the clock (seconds), casts and actor messages

    local function setup(change)
        MockMQ.reset()
        now, casts, sent = 1000, {}, {}
        w = {
            book = { Haste = 'Single', ['Group Haste'] = 'Group v1' }, aa = {}, results = {},
            spawns = { ['PC Ann'] = ANN, ['PC Bob'] = BOB, ['pet Rex'] = REX, ['pet Max'] = 23 }, group = {},
            mana = 40, hp = 90, endurance = 0, class = 'SHM', buffs = {}, shorts = {}, blocked = {}, petBuffs = {}, petBlocked = {},
            mercBuffs = {}, ini = {}, game = 'INGAME', petID = PET, far = {}, gives = true, zone = 77, mercState = 'Active',
        }
        MockMQ.set('TLO.Plugin', function() return { IsLoaded = val(false) } end)
        MockMQ.set('TLO.Me.Invis', function() return w.invis == true end)
        MockMQ.set('TLO.Me.ID', val(1))
        MockMQ.set('TLO.Me.CleanName', val('Me'))
        MockMQ.set('TLO.Me.PctMana', function() return w.mana end)
        MockMQ.set('TLO.Me.PctHPs', function() return w.hp end)
        MockMQ.set('TLO.Me.CurrentEndurance', function() return w.endurance end)
        MockMQ.set('TLO.Me.Class.ShortName', function() return w.class end)
        MockMQ.set('TLO.Me.MaxBuffSlots', val(5))
        MockMQ.set('TLO.Me.Buff', function(n)
            return { ID = val(n == 'Revival Sickness' and w.sick and 9 or nil), Name = val(w.buffs[n]) }
        end)
        MockMQ.set('TLO.Me.ShortBuff', function(n) return { Name = val(w.shorts[n]) } end)
        MockMQ.set('TLO.Me.BlockedBuff', function(n) return { Name = val(w.blocked[n]) } end)
        MockMQ.set('TLO.Me.PetBuff', function(n) return { Name = val(w.petBuffs[n]) } end)
        MockMQ.set('TLO.Me.BlockedPetBuff', function(n) return { Name = val(w.petBlocked[n]) } end)
        MockMQ.set('TLO.Me.Pet.ID', function() return w.petID end)
        MockMQ.set('TLO.Me.AltAbility', function(n)
            return { ID = val(w.aa[n] and 5 or nil), Spell = { TargetType = val(w.aa[n]) } }
        end)
        MockMQ.set('TLO.Spell', function(n)
            return { TargetType = val(w.book[n]), Skill = val(w.skill or 'Conjuration'), Duration = { TotalSeconds = val(60) } }
        end)
        MockMQ.set('TLO.Spawn', function(q)
            for name, id in pairs(w.spawns) do if q == 'id ' .. id then return { CleanName = val(name:match('%a+$')) } end end
            return { ID = val(w.spawns[q] or 0), CleanName = val(q:match('%a+$')), Distance = val(w.far[q] or 10), Type = val(w.spawns[q] and (q:find('^pet') and 'Pet' or 'PC')) }
        end)
        MockMQ.set('TLO.Group.Member', function(i)
            local m = w.group[i] or {}
            return { ID = val(m.id or 0), Class = { ShortName = val(m.class) }, Pet = { ID = val(m.pet or 0), Name = val(m.petName) } }
        end)
        MockMQ.set('TLO.Mercenary.State', function() return w.mercState end)
        MockMQ.set('TLO.Mercenary.ID', val(31))
        MockMQ.set('TLO.Mercenary.Buff', function(n) return { Name = val(w.mercBuffs[n]) } end)
        MockMQ.set('TLO.EverQuest.GameState', function() return w.game end)
        MockMQ.set('TLO.Zone.ID', function() return w.zone end)
        MockMQ.set('TLO.Ini', function(_, section, key)
            if section then return val((w.ini[section] or {})[key]) end
            local names = {}
            for name in pairs(w.ini) do names[#names + 1] = name end
            table.sort(names)
            return val(table.concat(names, '|'))
        end)
        s = {
            session = { role = 'assist', mainAssist = 'Tank' }, combat = { aggroTargetID = '' }, pull = {}, pet = {}, misc = {},
            timers = { justZoned = 0, writeBuffs = 0, writeBuffsPet = 0, writeBuffsMerc = 0, cleanBuffs = 0 },
            buffs = { kaBegForList = '', kaBegForPetList = '', memberBuffs = {}, memberBuffsExpiry = {}, slotTimers = {}, blockedBuffsCount = 3 },
            movement = { campRadius = 30 },
        }
        Buffs.init(s, { debug = noop, resolveSpellRank = function(n) return n end, bookSlot = function(n) return w.book[n] ~= nil and 1 or nil end },
            { castWhat = function(spell, id, from, condNo)
                casts[#casts + 1] = spell .. '@' .. tostring(id)
                w.from, w.condNo = from, condNo
                local r = w.results[#casts] or w.results[spell] or 'CAST_SUCCESS'
                return type(r) == 'function' and r() or r
            end }, {},
            { broadcast = function(kind, data) sent[#sent + 1] = kind; w.data = data end, broadcastBuffState = function() sent[#sent + 1] = 'STATE' end },
            { eval = function(n) return n ~= 9 end })   -- Cond9 is false
        s.misc.redguides, s.pet.toysOn = true, true
        if change then change() end
    end
    rawset(os, 'clock', function() return now end)
    rawset(os, 'date', function() return { day = 5, hour = 13 } end)
    rawset(_G, 'printf', noop)
    local function cast() return table.concat(casts, ' ') end
    local function cmds() return table.concat(MockMQ.calls(), '; ') end

    -- What gets cast for a request list; the entries are numbers in the [Buffs] list
    local function beg(list, change)
        setup(function()
            s.buffs.buffsArray = { { name = 'Haste|alias|BEGFORBUFFS' }, { name = 'Group Haste|alias|BEGFORITEMS' }, { name = 'Growing|alias|BEGFORBUFFS' } }
            s.buffs.kaBegForList, s.buffs.kaBegActive = list, true
            if change then change() end
        end)
        Buffs.checkBegforBuffs()
        return cast()
    end
    local function left() return s.buffs.kaBegForList end

    local ok, err = pcall(function()
        -- ── Requested buffs ────────────────────────────────────────────────────
        local ANN1, BOB1, ANN2 = 'BEGFORBUFFS:Ann:1', 'BEGFORBUFFS:Bob:1', 'BEGFORITEMS:Ann:2'
        eq(beg(ANN1), 'Haste@11', 'a requested buff is cast on whoever asked')
        eq(w.from, 'Buffs', 'as a buff, so one already up is not cast again')
        eq(left() .. tostring(s.buffs.kaBegActive), 'false', 'and the list is empty again')
        eq(beg(ANN1 .. '|' .. BOB1 .. '|' .. ANN2), 'Haste@11 Haste@12 Group Haste@11', 'every request in turn')
        eq(left(), '', 'all of them done')
        eq(beg('BEGFORBUFFS:Ann:3', function() w.aa.Growing = 'Single' end), 'Growing@11', 'an AA can be asked for too')
        eq(beg('BEGFORBUFFS:Ann:3'), '', 'something I can no longer cast is not')
        eq(left() .. tostring(s.buffs.kaBegActive), 'false', 'and goes off the list')
        eq(beg('BEGFORBUFFS:Ann:9|' .. BOB1), 'Haste@12', 'an entry that is no longer in the list does not hold up the next')
        eq(beg('', function() s.buffs.kaBegActive = true end), '', 'an empty list')
        eq(beg('BEGFORAEITEMS:Ann:2|BEGFORAEITEMS:Bob:2|BEGFORAEITEMS:Bob:1|BEGFORITEMS:Bob:2'), 'Group Haste@11 Haste@12 Group Haste@12',
            'an item for everybody is made once, whoever asked')

        eq(beg(ANN1, function() w.invis = true end), '', 'not while invisible'); eq(left(), ANN1, 'it stays on the list')
        eq(beg(ANN1 .. '|' .. BOB1, function() w.results[1] = function() w.invis = true; return 'CAST_SUCCESS' end end), 'Haste@11', 'becoming invisible stops it')
        eq(left(), BOB1, 'the rest stays'); yes(s.buffs.kaBegActive, 'and is tried again')
        eq(beg(ANN1 .. '|' .. BOB1, function() w.results[1] = 'CAST_FIZZLE' end), 'Haste@11 Haste@12', 'a failed cast goes on to the next')
        eq(left(), ANN1, 'and stays on the list')
        eq(beg(ANN1 .. '|' .. BOB1, function() w.results[1] = 'CAST_CANCELLED' end), 'Haste@11', 'a cancelled one stops')
        eq(left(), ANN1 .. '|' .. BOB1, 'with nothing done')

        eq(beg(ANN1 .. '|' .. BOB1, function() w.results[2] = 'CAST_RECOVER' end), 'Haste@11 Haste@12', 'the spell is not ready again for the second one')
        eq(left(), BOB1, 'who stays on the list'); Buffs.checkBegforBuffs()
        eq(cast() .. left(), 'Haste@11 Haste@12 Haste@12', 'and gets it on the next pass')
        eq(beg(ANN1 .. '|' .. BOB1, function() w.results[1] = 'CAST_HASBUFF' end), 'Haste@11 Haste@12', 'somebody who has it already')
        eq(left() .. tostring(s.buffs.kaBegActive), 'false', 'is not tried again')
        eq(beg(ANN1 .. '|' .. BOB1, function() w.spawns['PC Ann'] = nil end), 'Haste@12', 'nothing is cast for somebody who left')
        eq(left(), '', 'and they are off the list')
        eq(beg(ANN1 .. '|' .. BOB1 .. '|' .. ANN2, function() w.book.Haste = 'Self' end), 'Group Haste@11', 'a buff that only works on me is not cast for others')
        eq(left(), '', 'and is off the list')
        eq(beg('BEGFORBUFFS:Ann:3', function() w.aa.Growing = 'Self' end), '', 'nor such an AA')

        -- Lua characters tell us which buffs they have
        local function has(ends, fresh) return function()
            s.buffs.memberBuffs[ANN], s.buffs.memberBuffsExpiry[ANN] = { Haste = ends }, fresh
        end end
        eq(beg(ANN1 .. '|' .. BOB1, has(1100, 1050)), 'Haste@12', 'not on somebody who has it already'); eq(left(), '', 'which counts as done')
        eq(beg(ANN1, has(1000, 1050)), 'Haste@11', 'it ran out')
        eq(beg(ANN1, has(1100, 1000)), 'Haste@11', 'what we know is too old')

        -- ── Requested pet toys ─────────────────────────────────────────────────
        -- Handing them over is a stand-in (test_pet has the real one)
        local gave
        package.loaded['modules.pet'] = { petToys = function(name)
            gave[#gave + 1] = name
            if w.during then w.during() end
            return w.gives
        end }
        local fresh = 0
        local function ask(list) s.buffs.kaBegForPetList, s.buffs.kaPetBegActive = list, true; gave = {}; Buffs.checkBegforPetBuffs(); return table.concat(gave, ' ') end
        -- A pet that already got toys is remembered, so every check gets new pets
        local function toys(list, change)
            fresh = fresh + 100
            setup(function()
                w.spawns['pet Rex'], w.spawns['pet Max'] = REX + fresh, 23 + fresh
                if change then change() end
            end)
            return ask(list)
        end
        local function petsLeft() return s.buffs.kaBegForPetList .. ' ' .. tostring(s.buffs.kaPetBegActive) end
        eq(toys('Rex'), 'Rex', 'a pet gets the toys asked for')
        eq(petsLeft(), ' false', 'and is off the list')
        eq(toys('Rex|Max'), 'Rex Max', 'one after the other')
        eq(toys(''), '', 'nobody asked'); eq(petsLeft(), ' false', 'nothing left to do')
        eq(toys('Gone|Rex'), 'Rex', 'a pet that is not here does not hold up the next'); eq(petsLeft(), ' false', 'and is off the list')
        eq(toys('Rex', function() w.petID = REX + fresh end), '', 'my own pet gets its toys by itself'); eq(petsLeft(), ' false', 'and is off the list too')
        for what, f in pairs({
            ['toys off']       = function() s.pet.toysOn = false end,
            ['invisible']      = function() w.invis = true end,
            ['no pet of mine'] = function() w.petID = 0 end,
            ['pulling']        = function() s.pull.pulling = true end,
            ['in a fight']     = function() s.combat.combatStart = true end,
            ['under attack']   = function() s.combat.aggroTargetID = '100' end,
            ['too far away']   = function() w.far['pet Rex'] = 31 end,
        }) do eq(toys('Rex', f), '', 'no toys: ' .. what); eq(petsLeft(), 'Rex true', 'still asked for: ' .. what) end
        eq(toys('Rex', function() w.far['pet Rex'] = 30 end), 'Rex', 'just close enough')
        eq(toys('Rex|Max', function() w.far['pet Rex'] = 31 end), 'Max', 'one far away does not hold up the next'); eq(petsLeft(), 'Rex true', 'and waits')
        eq(toys('Rex|Max', function() w.during = function() s.combat.aggroTargetID = '100' end end), 'Rex', 'attacked in between'); eq(petsLeft(), 'Max true', 'the next one waits')
        eq(toys('Rex', function() w.during = function() if #gave == 1 then s.buffs.kaBegForPetList = 'Max' end end end), 'Rex Max', 'somebody asks while I am giving')

        -- The whole group
        local function group() for i, n in ipairs({ 'Kim', 'Tom', 'Zed' }) do w.spawns['pet ' .. n] = fresh + 30 + i end; w.group = {
            { id = ANN, pet = 5, petName = 'Rex', class = 'MAG' }, { id = BOB, pet = 6, petName = 'Max', class = 'BST' },
            { id = 13, petName = 'Kim', class = 'NEC' }, { id = 14, pet = 7, petName = 'Tom', class = 'WAR' }, { pet = 8, petName = 'Zed', class = 'MAG' },
        } end
        eq(toys('group', group), 'Rex Max', 'every pet in the group'); eq(petsLeft(), ' false', 'done')
        eq(toys('GROUP', group), 'Rex Max', 'however it is written')
        eq(toys('group|Rex', group), 'Rex Max', 'each only once')
        eq(toys('group'), '', 'a group without pets'); eq(petsLeft(), ' false', 'is done as well')
        eq(table.concat(MockMQ.calls(), '; '), '/echo I am giving pet toys to every Pet in Group except mine.', 'and said once')

        toys('Rex', function() w.gives = false end); eq(petsLeft(), ' false', 'nothing could be given: off the list')
        w.gives = true; eq(ask('Rex'), 'Rex', 'and it gets them when it asks again')
        -- A pet keeps asking for as long as it is out
        toys('Rex'); eq(ask('Rex'), '', 'a pet that has its toys does not get them again'); eq(petsLeft(), ' false', 'and is off the list')
        w.zone, w.spawns['pet Rex'] = 78, 9001; eq(ask('Rex'), '', 'nor after zoning, which gives it a new ID'); eq(ask('Rex'), '', 'nor after that')
        w.spawns['pet Rex'] = 9002; eq(ask('Rex'), 'Rex', 'a new pet with the same name does'); eq(ask('Rex'), '', 'once')

        -- ── Casting for mana ───────────────────────────────────────────────────
        local function mana(entry, change)
            setup(function()
                s.buffs.buffsArray = type(entry) == 'table' and entry or { { name = entry } }
                if change then change() end
            end)
            Buffs.castMana()
            return cast()
        end
        local CANNI = 'Canni|Mana|50|30'
        eq(mana(CANNI), 'Canni@1', 'low on mana: cast it on me')
        eq(mana(CANNI, function() w.mana = 50 end), 'Canni@1', 'at the mana limit too')
        eq(mana(CANNI, function() w.mana = 51 end), '', 'not above it')
        eq(mana(CANNI, function() w.hp = 31 end), 'Canni@1', 'enough health left')
        eq(mana(CANNI, function() w.hp = 30 end), '', 'not when health is at its limit')
        eq(mana('Canni|mana|50'), 'Canni@1', 'without a health limit')
        for what, f in pairs({
            ['invisible']        = function() w.invis = true end,
            ['just zoned']       = function() s.timers.justZoned = 1001 end,
            ['just resurrected'] = function() w.sick = true end,
        }) do eq(mana(CANNI, f), '', 'no mana cast: ' .. what) end
        eq(mana('Canni'), '', 'a plain buff is not cast for mana')
        eq(mana('Canni|End|50'), '', 'nor one for endurance')
        eq(mana('Canni|0'), '', 'nor one that is turned off')
        eq(mana('|Mana|50'), '', 'nor an empty name')
        eq(mana('Canni|Mana|50|0'), 'Canni@1', 'a health limit of 0 is no limit')
        mana({ { name = CANNI, condNo = 3 } }); eq(w.condNo, 3, 'the condition of the entry goes along')
        local PSALM = 'Dichotomic Psalm|Mana|50'
        eq(mana(PSALM, function() w.endurance = 6600 end), 'Dichotomic Psalm@1', 'Dichotomic Psalm with enough endurance')
        eq(mana(PSALM, function() w.endurance = 6599 end), '', 'not with less')
        eq(mana(PSALM, function() w.endurance, s.session.iAmABard = 9000, true end), '', 'and never as a bard')
        eq(mana({ false, { name = CANNI } }), 'Canni@1', 'an empty row is skipped')
        local TWO = { { name = CANNI }, { name = 'Harvest|Mana|50' } }
        eq(mana(TWO), 'Canni@1 Harvest@1', 'every entry in turn')
        eq(mana(TWO, function() w.results.Canni = function() s.combat.aggroTargetID = '100'; return 'CAST_SUCCESS' end end), 'Canni@1', 'a mob attacks: no more')
        eq(mana(TWO, function() w.results.Canni = function() s.combat.aggroTargetID = '100'; return 'CAST_FIZZLE' end end), 'Canni@1 Harvest@1', 'unless nothing was cast yet')
        mana(TWO, function() w.results.Canni = 'CAST_COMPONENTS' end)
        eq(s.buffs.buffsArray[1].name, 'NULL', 'out of components: turned off')
        eq(s.buffs.buffsArray[2].name, 'Harvest|Mana|50', 'the others stay on')

        -- A druid's Growth lasts a while
        local GROWTH = 'Mask Growth|Mana|50'
        local function growth(change) mana(GROWTH, function() w.class = 'DRU'; if change then change() end end); casts = {} end
        growth(); Buffs.castMana(); eq(cast(), '', 'a druid does not cast Growth again right away')
        now = 1064.9; Buffs.castMana(); eq(cast(), '', 'not while it lasts')
        now = 1065;   Buffs.castMana(); eq(cast(), 'Mask Growth@1', 'but after that')
        growth(function() w.class = 'SHM' end); Buffs.castMana(); eq(cast(), 'Mask Growth@1', 'only for a druid')
        growth(function() w.skill = 'Alteration' end); Buffs.castMana(); eq(cast(), 'Mask Growth@1', 'only for that kind of spell')
        growth(function() w.results['Mask Growth'] = 'CAST_FIZZLE' end); Buffs.castMana(); eq(cast(), 'Mask Growth@1', 'only once it was cast')
        growth(function() s.buffs.slotTimers[1] = { [0] = 0, [3] = 5000 } end)
        eq(s.buffs.slotTimers[1][3], 5000, 'the timers of the group members stay')

        -- ── Telling the others which buffs are up ──────────────────────────────
        local function ini(id, key, value) return ('/ini "%s" %s %s %s'):format(FILE, id, key, value) end
        local function write(change)
            setup(function() w.buffs, w.shorts, w.blocked = { 'Haste', [3] = 'Aura:Permanent', [5] = 'Regen' }, { [29] = 'Song' }, { [2] = 'Levitate' }; if change then change() end end)
            Buffs.writeBuffs()
            return table.concat(sent, ' ')
        end
        eq(write(), 'BUFFS STATE', 'my buffs go to the others')
        eq(w.data.buffList, 'Haste|Aura|Regen|Song|', 'every buff and song, without ":Permanent"')
        eq(w.data.blockedList, 'Levitate|', 'and the blocked ones')
        eq(w.data.charName .. ' ' .. w.data.role .. ' ' .. w.data.zone, 'Me assist 77', 'with who, what and where')
        eq(cmds(), '', 'no file without DanNet')
        eq(s.timers.writeBuffs, 1030, 'again in 30 seconds')
        for what, f in pairs({
            ['too soon']        = function() s.timers.writeBuffs = 1001 end,
            ['under attack']    = function() s.combat.aggroTargetID = '100' end,
            ['not in the game'] = function() w.game = 'CHARSELECT' end,
            ['not on Redguides'] = function() s.misc.redguides = false end,
        }) do eq(write(f), '', 'nothing sent: ' .. what) end

        local function dannet() s.session.danNetOn = true end
        write(dannet)
        eq(cmds(), table.concat({ ini(1, 'Day', 5), ini(1, 'Hour', 13), ini(1, 'Zone', 77), ini(1, 'Buffs', '""'), ini(1, 'Blockedbuffs', '""'),
            ini(1, 'AmILooting', 0), ini(1, 'MyRole', 'assist'), ini(1, 'Buffs', '"Haste|Aura|Regen|Song|"'), ini(1, 'Blockedbuffs', '"Levitate|"') }, '; '),
            'with DanNet also to the file, for characters on the .mac')
        write(function() dannet(); w.blocked = {}; w.ini['1'] = { Day = '5', Hour = '13', Zone = '77', Buffs = 'x', Blockedbuffs = 'y' } end)
        eq(cmds(), table.concat({ ini(1, 'AmILooting', 0), ini(1, 'MyRole', 'assist'), ini(1, 'Buffs', '"Haste|Aura|Regen|Song|"') }, '; '), 'only what changes when I am in it already')

        -- Old entries in the file
        write(function() dannet(); s.buffs.blockedBuffsCount = 0
            w.ini = { ['1'] = { Day = '5', Hour = '13', Zone = '77', Buffs = 'x', Blockedbuffs = 'y' }, ['2'] = { Day = '4', Hour = '13' }, ['3'] = { Day = '5', Hour = '12' }, ['4'] = {} }
        end)
        yes(MockMQ.cmdCalled('/ini "' .. FILE .. '" 2 NULL NULL'), 'an entry of another day is removed')
        yes(MockMQ.cmdCalled('/ini "' .. FILE .. '" 3 NULL NULL'), 'and one of another hour')
        no(MockMQ.cmdCalled('/ini "' .. FILE .. '" 1 NULL NULL'), 'not one of this hour')
        no(MockMQ.cmdCalled('/ini "' .. FILE .. '" 4 NULL NULL'), 'nor one without a day')
        eq(s.timers.cleanBuffs, 1600, 'the next look is in 10 minutes')
        write(function() dannet(); s.timers.cleanBuffs = 1001; w.ini = { ['2'] = { Day = '4' } } end)
        no(MockMQ.cmdCalled('/ini "' .. FILE .. '" 2 NULL NULL'), 'and not before')

        -- My pet, for a pet that tanks
        local function writePet(change)
            setup(function() s.session.role = 'pettank'; w.petBuffs = { 'Haste', [50] = 'Regen' }; w.petBlocked = { [0] = 'Shrink', [39] = 'Grow' }; if change then change() end end)
            Buffs.writeBuffsPet()
            return cmds()
        end
        local PETFILE = table.concat({ ini(21, 'Day', 5), ini(21, 'Hour', 13), ini(21, 'Zone', 77), ini(21, 'Buffs', '""'),
            ini(21, 'Buffs', '"Haste|Regen|"'), ini(21, 'Blockedbuffs', '"Shrink|Grow|"') }, '; ')
        for _, role in ipairs({ 'pettank', 'pullerpettank', 'hunterpettank' }) do
            eq(writePet(function() s.session.role = role end), PETFILE, 'the pet of a ' .. role)
        end
        eq(s.timers.writeBuffsPet, 1030, 'the pet again in 30 seconds')
        eq(writePet(function() w.petBlocked = {}; w.ini['21'] = { Day = '5', Hour = '13', Zone = '77', Buffs = 'x' } end), ini(21, 'Buffs', '"Haste|Regen|"'), 'only its buffs when it is in the file already')

        -- ── Buffs on my own pet, and mounts ────────────────────────────────────
        local function pet(entries)
            setup(function()
                s.pet.on, s.buffs.petBuffsOn, s.buffs.petBuffsArray = true, true, entries
                MockMQ.set('TLO.FindItem', function() return { ID = val(0) } end)
            end)
            Buffs.checkPetBuffs()
            return cast()
        end
        eq(pet({ { name = 'Haste', condNo = 9 }, { name = 'Group Haste', condNo = 1 } }), 'Group Haste@21', 'a pet buff whose condition is false is skipped')
        eq(pet({ { name = 'pettoys|begfor' } }), '', 'asking for pet toys casts nothing')
        eq(table.concat(sent, ' '), 'PETTOYS', 'it goes to the other characters')
        yes(s.buffs.kaPetBegActive, 'and is remembered')
        Buffs.checkPetBuffs()
        now = now + 61; Buffs.checkPetBuffs()
        eq(#sent, 1, 'not asked again a minute later')
        now = now + 61; Buffs.checkPetBuffs()
        eq(#sent, 2, 'but after 90 seconds it is')

        local function mount(change)
            setup(function()
                s.misc.mountOn, s.buffs.buffsArray = true, { { name = 'Horse|Mount', condNo = 9 }, { name = 'Cat|Mount', condNo = 1 } }
                MockMQ.set('TLO.Zone.Outdoor', val(true))
                if change then change() end
            end)
            Buffs.castMount()
            return cast()
        end
        eq(mount(), 'Cat@1', 'a mount whose condition is false is skipped')
        eq(mount(function() s.misc.mountOn = false end), '', 'no mount with MountOn off')

        -- My mercenary
        local function writeMerc(change)
            setup(function() w.mercBuffs = { 'Haste', [15] = 'Regen' }; if change then change() end end)
            Buffs.writeBuffsMerc()
            return cmds()
        end
        eq(writeMerc(), table.concat({ ini(31, 'Day', 5), ini(31, 'Hour', 13), ini(31, 'Zone', 77), ini(31, 'Buffs', '""'), ini(31, 'Buffs', '"Haste|Regen|"') }, '; '), 'my mercenary')
        eq(s.timers.writeBuffsMerc, 1030, 'the mercenary again in 30 seconds')

        for what, f in pairs({
            ['too soon']         = function() s.timers.writeBuffsPet, s.timers.writeBuffsMerc = 1001, 1001 end,
            ['under attack']     = function() s.combat.aggroTargetID = '100' end,
            ['DanNet on']        = dannet,
            ['not on Redguides'] = function() s.misc.redguides = false end,
        }) do eq(writePet(f), '', 'the pet is not written: ' .. what); eq(writeMerc(f), '', 'nor the mercenary: ' .. what) end
        eq(writePet(function() w.petID = 0 end), '', 'no pet')
        eq(writePet(function() s.session.role = 'assist' end), '', 'a pet that does not tank')
        eq(writeMerc(function() w.mercState = 'Suspended' end), '', 'no mercenary out')
        eq(writeMerc(function() w.game = 'CHARSELECT' end), '', 'no mercenary outside the game')
    end)

    rawset(os, 'clock', realClock); rawset(os, 'date', realDate); rawset(_G, 'printf', realPrintf)
    package.loaded['modules.core.config'], package.loaded['modules.buffs'], package.loaded['modules.pet'] = nil, nil, nil
    if not ok then error(err, 0) end
end

return M
