-- tests/unit/test_pet.lua
-- The pet module (#488): summoning and looking after the pet (Sub DoPetStuff, mac:5211), and
-- handing it toys (PetToys, GiveTo, DestroyBag, mac:5587-6031), run against a small world
-- with bags, a cursor and a trade window.
---@diagnostic disable: duplicate-set-field, need-check-nil
local M = {}

function M.run(TH, MockMQ)
    TH.setSuite('test_pet')
    local eq, yes, no = TH.assert_eq, TH.assert_true, TH.assert_false
    package.loaded['modules.core.config'] = { get = function(_, _, default) return default end }
    package.loaded['modules.core.cond']   = { eval = function(n) return n ~= 9 end }
    local Pet = require('modules.pet')
    Pet.loadSettings = function() end

    local ME, PET = 1, 7
    local s, me, pet, packs, cursor, trade, given, destroyed, casts, makes, results, book, rejects, target, now, ids
    local moves = {}  -- who asked to walk back to camp
    local realCmd, realCmdf, realDelay, realTime = MockMQ.cmd, MockMQ.cmdf, MockMQ.delay, MockMQ.gettime

    local function val(v) return function() return v end end
    local function called(cmd) return MockMQ.cmdCalled(cmd) end
    local function idOf(name) ids[name] = ids[name] or (#name * 100 + name:byte(1)); return ids[name] end
    local function item(name, extra)
        local it = { name = name, norent = true }
        for k, v in pairs(extra or {}) do it[k] = v end
        return it
    end
    -- Where an item is: pack slot and, inside a bag, the slot in it
    local function find(name)
        for i = 1, 10 do
            local p = packs[i]
            if p and p.name == name then return i end
            for j = 1, p and p.size or 0 do if p.items[j] and p.items[j].name == name then return i, j end end
        end
    end
    local function stash()  -- /autoinventory
        for i = 1, 10 do if not packs[i] then packs[i], cursor = cursor, nil return end end
        for i = 1, 10 do for j = 1, packs[i].size or 0 do
            if not packs[i].items[j] then packs[i].items[j], cursor = cursor, nil return end
        end end
    end
    local function play(cmd)
        local pack, button = cmd:match('itemnotify pack(%d+) (%a+)mouseup')
        local bag, slot    = cmd:match('itemnotify in pack(%d+) (%d+) left')
        if pack and button == 'left' then
            packs[tonumber(pack)], cursor = cursor, packs[tonumber(pack)]
        elseif pack and packs[tonumber(pack)] and packs[tonumber(pack)].opens then
            packs[tonumber(pack)], cursor = nil, packs[tonumber(pack)].opens
        elseif bag then
            local items = packs[tonumber(bag)].items
            items[tonumber(slot)], cursor = cursor, items[tonumber(slot)]
        elseif cmd == '/nomodkey /click left target' then
            trade[#trade + 1], cursor = cursor, nil
        elseif cmd:find('GVW_Give_Button', 1, true) then
            for _, it in ipairs(trade) do
                if rejects[it.name] then cursor = it else given[#given + 1] = it.name end
            end
            trade = {}
        elseif cmd == '/autoinventory' then stash()
        elseif cmd == '/destroy' then destroyed[#destroyed + 1], cursor = cursor.name, nil
        elseif cmd:find('^/target id') then target = tonumber(cmd:match('%d+'))
        elseif cmd == '/pet get lost' then pet = nil
        elseif cmd:find('^/pet guard') then pet.stance = 'GUARD'
        elseif cmd:find('^/pet follow') then pet.stance = 'FOLLOW'
        elseif cmd:find('^/pet taunt') then pet.taunt = cmd:find(' on') ~= nil
        elseif cmd == '/alt act 90' then
            if s.onSuspend then s.onSuspend() end
        end
    end
    MockMQ.cmd  = function(cmd) realCmd(cmd); play(cmd) end
    MockMQ.cmdf = function(...) realCmdf(...); play(string.format(...)) end
    MockMQ.gettime = function() return now end
    MockMQ.delay = function(ms)
        now = now + (tonumber(ms) or 0)
        if now > 3600000 then error('it never ended', 0) end
    end

    local function setup(role, change)
        MockMQ.reset()
        me, pet = { mana = 1000 }, { name = 'Gobaner', dist = 10, x = 0, level = 70 }
        packs, cursor, trade, given, destroyed, casts, makes, results = {}, nil, {}, {}, {}, {}, {}, {}
        book, rejects, target, now, ids = { ['Summon Pet'] = true }, {}, 0, 0, {}
        s = {
            session  = { role = role or 'assist', chaseAssist = false }, combat = { aggroTargetID = '' }, cast = {}, charm = { petId = 0 },
            movement = { returnToCamp = false, campZone = 5, campRadius = 30, campX = 0, campY = 0 },
            pet      = { on = true, spell = 'Summon Pet', focus = '', focusOn = 0, holdOn = 0, toysOn = false, toysArray = {},
                         toysGave = '', totCount = 0, suspendState = false, activeState = false },
        }
        MockMQ.set('TLO.Zone.ID', 5); MockMQ.set('TLO.Me.ID', ME); MockMQ.set('TLO.Me.Name', 'Me')
        MockMQ.set('TLO.Me.X', function() return me.x or 0 end); MockMQ.set('TLO.Me.Y', 0)
        MockMQ.set('TLO.Me.Invis', function() return me.invis or false end)
        MockMQ.set('TLO.Me.Hovering', function() return me.hovering or false end)
        MockMQ.set('TLO.Me.CurrentMana', function() return me.mana end)
        MockMQ.set('TLO.Me.Mount.ID', function() return 0 end); MockMQ.set('TLO.Me.Levitating', val(false))
        MockMQ.set('TLO.Me.NumBagSlots', 10); MockMQ.set('TLO.Me.FreeInventory', function() return me.free or 5 end)
        MockMQ.set('TLO.Me.AltAbility', function() return setmetatable({ ID = val(90) }, { __call = val(me.noAA and 0 or 90) }) end)
        MockMQ.set('TLO.Me.AltAbilityReady', function(n) return val(n == "Companion's Suspension" or n == me.readyAA) end)
        MockMQ.set('TLO.Me.ItemReady', function(q) return val(me.ready ~= nil and q == '=' .. me.ready) end)
        MockMQ.set('TLO.Me.Buff', function(n) return { ID = val(me.buff == n and 5 or 0) } end)
        MockMQ.set('TLO.Me.Song', function() return { ID = val(0) } end)
        MockMQ.set('TLO.Me.GemTimer', function() return val(nil) end); MockMQ.set('TLO.Me.SpellReady', function() return val(true) end)
        MockMQ.set('TLO.Me.Gem', function() return { Name = val(me.gem) } end)
        MockMQ.set('TLO.Me.Pet.ID', function() return pet and PET or 0 end)
        MockMQ.set('TLO.Me.Pet.CleanName', function() return pet and pet.name end)
        MockMQ.set('TLO.Me.Pet.Distance', function() return pet and pet.dist end)
        MockMQ.set('TLO.Me.Pet.X', function() return pet and pet.x end); MockMQ.set('TLO.Me.Pet.Y', 0)
        MockMQ.set('TLO.Pet.Stance', function() return pet and pet.stance end)
        MockMQ.set('TLO.Pet.Taunt', function() return pet and pet.taunt or false end)
        MockMQ.set('TLO.Spell', function(n) return { Mana = val(book[n] and 100 or nil) } end)
        MockMQ.set('TLO.Spawn', function(q)
            local is = pet and (q == 'pet ' .. pet.name or q == 'id ' .. PET) and { PET, pet.level }
                or (q == 'pet Other' or q == 'id 8') and { 8, 80 } or { 0 }
            return { ID = val(is[1]), Level = val(is[2]) }
        end)
        MockMQ.set('TLO.Target.ID', function() return target end); MockMQ.set('TLO.Target.Distance', 3); MockMQ.set('TLO.Target.CleanName', 'pet')
        MockMQ.set('TLO.Window', function(n) return { Open = function() return n == 'GiveWnd' and #trade > 0 or n == me.window end } end)
        MockMQ.set('TLO.Cursor.ID', function() return cursor and idOf(cursor.name) end)
        MockMQ.set('TLO.Cursor.Name', function() return cursor and cursor.name end)
        MockMQ.set('TLO.Cursor.NoRent', function() return cursor and cursor.norent or false end)
        MockMQ.set('TLO.Cursor.Container', function() return cursor and cursor.size end)
        MockMQ.set('TLO.Me.Inventory', function(slot)
            local p = packs[tonumber(tostring(slot):match('^pack(%d+)'))] or slot == me.wornSlot and { name = me.worn } or nil
            local count = 0
            for j = 1, p and p.size or 0 do if p.items[j] then count = count + 1 end end
            return { ID = val(p and idOf(p.name)), Name = val(p and p.name), Container = val(p and p.size), Items = val(count),
                     Item = function(j) local it = p and p.items[j]
                         return { ID = val(it and idOf(it.name)), Name = val(it and it.name), NoRent = val(it and it.norent or false) } end }
        end)
        MockMQ.set('TLO.FindItemCount', function(q)
            local name = q:gsub('^=', '')
            return val((find(name) or cursor and cursor.name == name or me.has == name) and 1 or 0)
        end)
        MockMQ.set('TLO.FindItem', function(q)
            local name = q:gsub('^=', '')
            local i, j = find(name)
            return { ID = val(idOf(name)), ItemSlot = val(i and i + 22), ItemSlot2 = val(j and j - 1 or -1) }
        end)
        Pet.init(s, { debug = function() end, bookSlot = function(n) return book[n] and 1 or nil end,
                      petHoldCommand = val('/pet hold on'), isFamiliarName = function(p) return p == 'Me`s familiar' end }, {
            castWhat = function(name, id)
                casts[#casts + 1] = name
                now = now + 1000
                local r = table.remove(results, 1) or 'CAST_SUCCESS'
                if r == 'CAST_SUCCESS' then
                    if name == s.pet.spell then pet = { name = 'Gobaner', dist = 10, x = 0, level = 70 } end
                    if makes[name] then cursor = makes[name]() end
                end
                s.castOn = id
                return r
            end,
            castMemSpell = function(name) casts[#casts + 1] = 'mem ' .. name end,
        }, { checkPetBuffs = function() casts[#casts + 1] = 'petbuffs' end }, { doWeMove = function(_, from) moves[#moves + 1] = from end })
        if change then change() end
    end
    local function care(role, change)
        setup(role, change)
        local ok, err = pcall(Pet.doPetStuff)
        eq(ok and 'ended' or err, 'ended', 'the pet pass ends')
        return table.concat(casts, ' ')
    end
    local function gone() pet = nil end

    -- ── When the pet pass runs ───────────────────────────────────────────────
    eq(care('assist', gone), 'Summon Pet petbuffs', 'no pet: summoned, then buffed')
    yes(s.pet.activeState, 'no pet: now it has one')
    for label, change in pairs({
        ['PetOn off'] = function() s.pet.on = false end, ['no PetSpell'] = function() s.pet.spell = '' end,
        ['a mob on XTarget'] = function() s.combat.aggroTargetID = '50' end, ['invisible'] = function() me.invis = true end,
        ['hovering'] = function() me.hovering = true end, ['away from the camp zone'] = function() s.movement.returnToCamp, s.movement.campZone = true, 6 end,
    }) do
        eq(care('assist', function() gone(); change() end), '', 'no pet pass: ' .. label)
    end
    eq(care('assist'), 'petbuffs', 'a pet: only buffs')
    eq(care('assist', function() gone(); me.mana = 99 end), 'petbuffs', 'no pet and too little mana: not summoned')
    eq(care('assist', function() gone(); results = { 'CAST_FIZZLE', 'CAST_INTERRUPTED' } end), 'Summon Pet Summon Pet Summon Pet petbuffs', 'summoning: tried again')
    eq(care('assist', function() gone(); results = { 'CAST_COMPONENTS' } end), 'Summon Pet', 'summoning: missing components')
    eq(care('assist', function() gone(); book, me.mana = {}, 1000000 end), 'petbuffs', 'PetSpell is not in my book: not summoned')
    eq(care('assist', function() gone(); s.movement.campZone = 6 end), 'Summon Pet petbuffs', 'another zone than the old camp, ReturnToCamp off: summoned')
    care('assist', function() pet.name = 'Me`s familiar' end); yes(called('/pet get lost'), 'a familiar is sent away')
    -- PetSpell as an item (the mage epic): clicked when ready, once a pass
    local function epic() gone(); s.pet.spell, me.ready, me.mana = 'Epic Staff', 'Epic Staff', 0 end
    eq(care('assist', epic), 'Epic Staff petbuffs', 'PetSpell is an item: clicked'); eq(pet and pet.name, 'Gobaner', 'PetSpell is an item: a pet')
    eq(care('assist', function() epic(); results = { 'CAST_INTERRUPTED' } end), 'Epic Staff petbuffs', 'PetSpell is an item: one try a pass')
    eq(care('assist', function() epic(); me.ready = nil end), 'petbuffs', 'PetSpell is an item: not while it recharges')
    eq(care('assist', function() epic(); me.ready, me.readyAA = nil, 'Epic Staff' end), 'Epic Staff petbuffs', 'PetSpell is an AA: used')
    -- Focus item
    local function focus(text) return function() gone(); s.pet.focus, me.has, me.wornSlot, me.worn = text, 'Staff', 'mainhand', 'Sword' end end
    care('assist', focus('Staff|mainhand'))
    yes(called('/exchange "Staff" mainhand') and called('/exchange "Sword" mainhand'), 'PetFocus: put on, and back after')
    care('assist', function() focus('Staff|mainhand')(); me.worn = 'Staff' end); no(MockMQ.cmdMatched('/exchange'), 'PetFocus: worn already')
    eq(care('assist', focus('Staff|buff|Power')), 'Staff Summon Pet petbuffs', 'PetFocus: a buff first')
    no(MockMQ.cmdMatched('/exchange'), 'PetFocus: a buff swaps nothing')
    care('assist', focus('Staff|null')); no(MockMQ.cmdMatched('/exchange'), 'PetFocus: no slot, no swap')
    eq(care('assist', function() focus('Staff|buff|Power')(); me.buff = 'Power' end), 'Summon Pet petbuffs', 'PetFocus: has the buff')
    -- Suspended pets
    local function suspend(count, held) return function() gone(); s.pet.suspend, s.pet.totCount, s.pet.suspendState = true, count, held end end
    care('assist', function() suspend(1, true)(); s.onSuspend = function() pet = { name = 'Gobaner', dist = 1, x = 0, level = 70 }; s.pet.suspendState = false end end)
    yes(called('/alt act 90'), 'PetSuspend: gets the suspended pet back'); eq(casts[1], 'petbuffs', 'PetSuspend: without summoning')
    local function twice()
        suspend(0, false)()
        s.onSuspend = function() s.pet.totCount = s.pet.totCount + 1; if s.pet.totCount == 1 then gone(); s.pet.suspendState = true end end
    end
    eq(care('assist', twice), 'Summon Pet petbuffs Summon Pet petbuffs petbuffs', 'PetSuspend: one to keep, one to use')
    local blind = false
    local function watched() twice(); local real = s.onSuspend; s.onSuspend = function() blind = blind or not pet; real() end end
    eq(care('assist', function() watched(); results = { 'CAST_INTERRUPTED' } end), 'Summon Pet Summon Pet petbuffs Summon Pet petbuffs petbuffs', 'PetSuspend: a failed summon is tried again')
    no(blind, 'PetSuspend: never suspends without a pet')
    eq(care('assist', function() watched(); s.pet.spell, me.ready, results = 'Epic Staff', 'Epic Staff', { 'CAST_INTERRUPTED' } end), 'Epic Staff petbuffs', 'PetSuspend: an item is tried once a pass')
    care('assist', function() suspend(0, false)(); me.noAA = true end); no(s.pet.suspend, 'PetSuspend: off without the AA')
    eq(care('assist', function() suspend(0, false)(); results = { 'CAST_COMPONENTS' } end), 'Summon Pet', 'PetSuspend: missing components')
    eq(care('assist', suspend(2, false)), 'petbuffs', 'PetSuspend: has both already')
    -- The focus item comes off again in every case
    care('assist', function() focus('Staff|mainhand')(); suspend(0, false)(); me.noAA = true end)
    yes(called('/exchange "Staff" mainhand') and called('/exchange "Sword" mainhand'), 'PetFocus with PetSuspend: put on, and back after')
    care('assist', function() focus('Staff|mainhand')(); results = { 'CAST_COMPONENTS' } end)
    yes(called('/exchange "Sword" mainhand'), 'PetFocus: back after missing components')
    eq(care('assist', suspend(0, true)), 'petbuffs', 'PetSuspend: one is suspended, none summoned')

    -- ── Stance, hold, focus and taunt ────────────────────────────────────────
    for _, role in ipairs({ 'puller', 'pullertank', 'pettank', 'pullerpettank' }) do
        care(role); eq(pet.stance, 'GUARD', role .. ': guards in camp')
        care(role, function() pet.dist = 40 end); eq(pet.stance, 'FOLLOW', role .. ': follows when away')
        care(role, function() s.session.chaseAssist = true end); eq(pet.stance, 'FOLLOW', role .. ': follows in a chase')
        care(role, gone); eq(pet.stance, 'GUARD', role .. ': also a new pet')
    end
    care('assist'); eq(pet.stance, nil, 'other roles: left alone')
    care('pettank', function() pet.stance, pet.dist, me.x = 'GUARD', 20, 50 end); eq(pet.stance, 'FOLLOW', 'a pet tank away from camp calls the pet')
    for role, on in pairs({ pettank = true, pullerpettank = true, hunterpettank = true, assist = false, tank = false }) do
        care(role, function() pet.taunt = not on end); eq(pet.taunt, on, role .. ': pet taunt')
        care(role, function() pet.taunt = not on; s.pet.tauntOverride = true end); eq(pet.taunt, not on, role .. ': PetTauntOverride')
    end
    care('assist', function() s.pet.holdOn, s.pet.focusOn = 1, 1 end)
    yes(called('/pet hold on') and called('/pet focus on'), 'hold and focus: turned on'); eq(s.pet.holdOn + s.pet.focusOn, 4, 'hold and focus: once')
    care('assist', function() s.pet.holdOn, s.pet.focusOn = 2, 2 end); no(called('/pet hold on'), 'hold: not again')
    care('assist', function() gone(); s.pet.holdOn = 2 end); yes(called('/pet hold on'), 'hold: again for a new pet')
    care('assist', function() gone(); s.pet.focusOn = 2 end); yes(called('/pet focus on'), 'focus: again for a new pet')
    local function gem() s.cast.miscGem, s.cast.miscGemRemem, s.cast.reMemMiscSpell, me.gem = 8, 1, 'Slow', 'Summon Pet' end
    eq(care('assist', gem), 'petbuffs mem Slow', 'the spare gem gets its spell back')
    eq(care('assist', function() gem(); me.gem = 'Slow' end), 'petbuffs', 'the spare gem still has it')

    -- ── Toys ─────────────────────────────────────────────────────────────────
    local function bag(name, ...)
        local items = {}
        for i, n in ipairs({ ... }) do items[i] = item(n) end
        return function() local copy = {}; for i, it in pairs(items) do copy[i] = it end; return item(name, { size = 8, items = copy }) end
    end
    local function toys(list, change)
        return function()
            s.pet.toysOn, s.pet.toysArray = true, list
            for _, n in ipairs({ 'Weapons', 'Heirlooms', 'Sword', 'Belt', 'Folded' }) do book[n] = true end
            packs[1] = item('Backpack', { size = 8, items = {}, norent = false })
            makes.Weapons   = bag('Phantom Weapon Pack', 'Summoned: Axe', 'Summoned: Axe', 'Summoned: Bow')
            makes.Heirlooms = bag('Phantom Heirloom Pack', 'Belt A', 'Eye B', 'Neck C', 'Ring D', 'Ring E')
            makes.Sword     = function() return item('Summoned: Sword') end
            makes.Belt      = function() return item('Summoned: Muzzle') end
            if change then change() end
        end
    end
    local did  -- what petToys returned: whether it gave something
    local function got(list, change, name)
        setup('assist', toys(list, change))
        local ok, err = pcall(Pet.petToys, name or 'Gobaner')
        eq(ok and 'ended' or err, 'ended', 'pet toys end')
        did = err
        return table.concat(given, ', ')
    end
    eq(got({ 'Weapons|Summoned: Axe|Summoned: Axe' }), 'Summoned: Axe, Summoned: Axe', 'toys from a bag: the ones listed, two of the same')
    eq(table.concat(destroyed), 'Phantom Weapon Pack', 'toys from a bag: the bag is destroyed'); eq(cursor, nil, 'and the cursor is empty')
    eq(packs[2], nil, 'and the bag slot is free'); eq(packs[1].name, 'Backpack', 'and my own bag is still there')
    eq(got({ 'Weapons|Summoned: Axe|Summoned: Bow' }), 'Summoned: Axe, Summoned: Bow', 'toys from a bag: two different ones')
    eq(got({ 'Weapons' }), 'Summoned: Axe, Summoned: Axe, Summoned: Bow', 'toys from a bag: all of it when none are listed')
    eq(got({ 'Sword|Summoned: Sword|Summoned: Sword' }), 'Summoned: Sword, Summoned: Sword', 'a toy on the cursor: cast once for each')
    eq(#casts, 2, 'a toy on the cursor: two casts')
    eq(got({ 'Belt|Club|Club' }, function() makes.Belt = function() return item('Club') end end), 'Club', 'a toy not named Summoned: no second cast')
    eq(#casts, 1, 'a toy not named Summoned: one cast')
    eq(got({ 'Weapons|' }), '', 'an empty item field: nothing from the bag')
    got({ 'Weapons' }); eq(s.pet.toysGave, 'Gobaner|Weapons:AllContents', 'a whole bag is remembered')
    yes(called('/nomodkey /itemnotify pack2 rightmouseup'), 'the bag is opened')
    got({ 'Sword|Summoned: Sword' }, function() me.window = 'InventoryWindow' end); no(called('/keypress inventory'), 'my inventory was open: left open')
    got({ 'Sword|Summoned: Sword' }, function() makes.Sword = function() me.window = 'InventoryWindow'; return item('Summoned: Sword') end end)
    yes(called('/keypress inventory'), 'my inventory opened for the toys: closed again')
    eq(got({ 'Weapons|Summoned: Axe', 'Sword|Summoned: Sword' }), 'Summoned: Axe, Summoned: Sword', 'two entries')
    eq(got({ 'Sword|Summoned: Sword|cond1' }), 'Summoned: Sword', 'a true condition'); eq(got({ 'Sword|Summoned: Sword|cond9' }), '', 'a false condition')
    eq(got({ 'Other|Summoned: Sword', 'NULL', '' }), '', 'a spell I do not have')
    eq(got({ 'inventory|Club' }, function() packs[1].items[3] = item('Club') end), 'Club', 'from my bags')
    eq(got({ 'inventory|Club' }, function() packs[1].items[3] = item('Club', { norent = false }) end), '', 'never something that was not summoned')
    yes(find('Club'), 'and it goes back in my bags')
    eq(got({ 'inventory|Club' }, function() packs[1].items[3] = item('Club'); rejects.Club = true end), '', 'the pet gives it back')
    eq(select(2, find('Club')), 3, 'and it goes back where it was')
    eq(got({ 'Sword|Summoned: Sword' }, function() rejects['Summoned: Sword'] = true end), '', 'the pet gives a summoned toy back')
    eq(table.concat(destroyed), 'Summoned: Sword', 'and that is destroyed')
    got({ 'Weapons|Summoned: Axe' }, function() makes.Weapons = function()
        local b = bag('Phantom Weapon Pack', 'Summoned: Axe')(); b.items[5] = item('Heirloom Ring', { norent = false }); return b end end)
    eq(#destroyed, 0, 'a bag with something of mine in it is never destroyed'); no(s.pet.toysOn, 'and toys are turned off')
    eq(got({ 'Folded|Summoned: Axe' }, function()
        makes.Folded = function() return item('Folded Pack', { opens = bag('Phantom Satchel', 'Summoned: Axe')() }) end
    end), 'Summoned: Axe', 'a folded pack: opened first')
    eq(got({ 'Heirlooms' }), 'Ring D, Ring E', 'heirlooms: the first three are not for my own pet')
    eq(got({ 'Heirlooms' }, nil, 'Other'), 'Belt A, Eye B, Neck C, Ring D, Ring E', "heirlooms: all of them for someone else's")
    eq(got({ 'Inventory|Club' }, function() packs[1].items[3] = item('Club') end), 'Club', 'from my bags, written with a capital')
    eq(got({ 'Sword|Summoned: Sword' }, function() cursor = item('Bread', { norent = false }) end), 'Summoned: Sword', 'something on the cursor: put away first')
    yes(find('Bread') and s.pet.toysOn, 'something on the cursor: kept, and toys stay on')
    eq(got({ 'Sword|Summoned: Sword' }, function() cursor, me.free = item('Bread', { norent = false }), 0 end), '', 'something on the cursor and no room')
    no(s.pet.toysOn, 'something on the cursor and no room: toys are turned off')
    -- What it says about it, for pets that ask
    got({ 'Weapons|Summoned: Axe' }, nil, 'Other'); eq(did, true, 'it gave something')
    got({ 'Weapons' }, nil, 'Other'); eq(did, true, 'also when it gave a whole bag')
    got({ 'Sword|Summoned: Sword' }, function() results = { 'CAST_INTERRUPTED' } end, 'Other'); eq(did, false, 'nothing: the spell failed')
    got({ 'Weapons|Summoned: Axe', 'Sword|Summoned: Sword' }, function() makes.Sword = function() end end, 'Other'); eq(did, true, 'something, though the second spell made nothing')
    got({ 'Sword|Summoned: Sword' }, function() makes.Sword = function() end end, 'Other'); eq(did, false, 'nothing: the spell made nothing')
    -- Auto-equipped toys from level 76
    book = {}; local function old() pet.level, book['Grant Muzzle'], makes['Grant Muzzle'] = 76, true, makes.Belt end
    eq(got({ 'Grant Muzzle|Summoned: Muzzle' }, old), '', 'level 76: muzzles come by themselves')
    eq(got({ 'Grant Muzzle|Summoned: Muzzle' }, function() old(); pet.level = 75 end), 'Summoned: Muzzle', 'level 75: given')
    eq(got({ 'Grant Muzzle|Summoned: Muzzle' }, old, 'Other'), 'Summoned: Muzzle', "someone else's pet: given")
    -- Casting problems
    eq(got({ 'Sword|Summoned: Sword' }, function() results = { 'CAST_FIZZLE', 'CAST_RECOVER' } end), 'Summoned: Sword', 'a fizzle: tried again')
    eq(got({ 'Sword|Summoned: Sword', 'Weapons|Summoned: Axe' }, function() results = { 'CAST_INTERRUPTED' } end), 'Summoned: Axe', 'interrupted: on to the next entry')
    -- Bag space
    eq(got({ 'Sword|Summoned: Sword' }, function() for i = 1, 10 do packs[i] = item('Backpack', { size = 1, items = {} }) end end), '', 'no free top slot')
    no(s.pet.toysOn, 'no free top slot: toys are turned off')
    eq(got({ 'Weapons|Summoned: Axe' }, function()
        for i = 1, 9 do packs[i] = item('Backpack', { size = 8, items = {}, norent = false }) end; packs[10] = item('Bread', { norent = false })
    end), 'Summoned: Axe', 'something in the only slot: swapped with the bag'); yes(find('Bread'), 'and kept')
    -- Once per pet
    setup('assist', toys({ 'Sword|Summoned: Sword' })); Pet.doPetStuff(); Pet.doPetStuff()
    eq(#given, 1, 'toys: given once'); pet.name = 'Kabaner'; Pet.doPetStuff(); eq(#given, 2, 'toys: again for another pet')
    gone(); Pet.doPetStuff(); gone(); Pet.doPetStuff(); eq(#given, 4, 'toys: and for each new one, also with the same name')
    -- Toys that are still to do
    local real, on9 = package.loaded['modules.core.cond'].eval, false
    package.loaded['modules.core.cond'].eval = function(n) return n ~= 9 or on9 end
    local function pass(seconds) now = now + seconds * 1000; Pet.doPetStuff(); return table.concat(given, ', ') end
    setup('assist', toys({ 'Sword|Summoned: Sword', 'Weapons|Summoned: Axe' }, function() results = { 'CAST_INTERRUPTED' } end))
    eq(pass(0), 'Summoned: Axe', 'a toy that failed: the others are given'); eq(pass(5), 'Summoned: Axe', 'a toy that failed: not right away')
    eq(pass(60), 'Summoned: Axe, Summoned: Sword', 'a toy that failed: tried again after a minute')
    eq(pass(60), 'Summoned: Axe, Summoned: Sword', 'and then no more')
    setup('assist', toys({ 'Sword|Summoned: Sword|Summoned: Sword' }, function() results = { 'CAST_SUCCESS', 'CAST_INTERRUPTED' } end)); pass(0)
    eq(pass(60), 'Summoned: Sword, Summoned: Sword', 'the second of two failed: tried again'); eq(pass(60), 'Summoned: Sword, Summoned: Sword', 'and only that one')
    -- A spell that made nothing: the rest of the list is still given, and it is tried again
    local function nothing() end
    setup('assist', toys({ 'Sword|Summoned: Sword', 'Weapons|Summoned: Axe' }, function() makes.Sword = nothing end))
    eq(pass(0), 'Summoned: Axe', 'a spell that made nothing: the others are given')
    makes.Sword = function() return item('Summoned: Sword') end
    eq(pass(60), 'Summoned: Axe, Summoned: Sword', 'a spell that made nothing: tried again after a minute')
    local function swords() local n = 0; for _, c in ipairs(casts) do if c == 'Sword' then n = n + 1 end end return n end
    setup('assist', toys({ 'Sword|Summoned: Sword' }, function() makes.Sword = nothing end))
    for _ = 1, 6 do pass(61) end; eq(swords(), 3, 'a spell that never makes anything: three times')
    gone(); pass(61); eq(swords(), 4, 'and again for a new pet')
    setup('assist', toys({ 'Sword|Summoned: Sword|Summoned: Sword' }, function()
        local n, make = 0, makes.Sword; makes.Sword = function() n = n + 1; if n ~= 2 then return make() end end
    end)); pass(0)
    eq(pass(60), 'Summoned: Sword, Summoned: Sword', 'the second of two made nothing: tried again')
    setup('assist', toys({ 'Sword|Summoned: Sword' }, function() makes.Sword = function() packs[1].items[2] = item('Summoned: Sword') end end))
    eq(pass(0), 'Summoned: Sword', 'a toy that went straight into my bags: given')
    setup('assist', toys({ 'Weapons|Summoned: Axe', 'Sword|Summoned: Sword|cond9' })); pass(0)
    cursor, me.free = item('Bread', { norent = false }), 0
    eq(pass(60), 'Summoned: Axe', 'a condition that stays false'); yes(s.pet.toysOn, 'a condition that stays false: nothing is started')
    cursor, me.free, on9 = nil, 5, true
    eq(pass(60), 'Summoned: Axe, Summoned: Sword', 'a condition that comes true later')
    setup('assist', toys({ 'Belt|Summoned: Muzzle' })); pass(0); Pet.petToys('Other')
    eq(pass(60), 'Summoned: Muzzle, Summoned: Muzzle', "toys for someone else's pet: mine doesn't get them again")
    package.loaded['modules.core.cond'].eval = real
    care('assist', function() toys({ 'Sword|Summoned: Sword' })(); s.pet.toysOn = false end); eq(#given, 0, 'PetToysOn off')
    care('assist', function() toys({ 'Sword|Summoned: Sword' })(); suspend(0, false)(); me.noAA = true end); eq(#given, 1, 'PetSuspend: a new pet gets its toys')
    moves = {}
    got({ 'Sword|Summoned: Sword' }); eq(#moves, 0, 'ReturnToCamp off: no walk after the toys')
    got({ 'Sword|Summoned: Sword' }, function() s.movement.returnToCamp = true end)
    eq(moves[1], 'PetToys', 'ReturnToCamp on: back to camp after the toys')

    MockMQ.cmd, MockMQ.cmdf, MockMQ.delay, MockMQ.gettime = realCmd, realCmdf, realDelay, realTime
end

return M
