-- tests/unit/test_spell_ranks.lua
-- Me.Book needs the exact ranked name. An entry written without its rank ('Spirit of
-- Siver' for 'Spirit of Siver Rk. III') must still be found: pet buffs, the pet summon
-- and the mez debuff spell used to skip it without a word.
local M = {}

function M.run(TH, MockMQ)
    TH.setSuite('test_spell_ranks')
    MockMQ.reset()
    local eq, yes, no = TH.assert_eq, TH.assert_true, TH.assert_false
    local Utils = require('modules.core.utils')

    local BOOK = { ['Spirit of Siver Rk. III'] = 437, ['Aegis of Orfur Rk. II'] = 12, ['Spiritual Vigor'] = 120,
                   ['Test Warder Rk. III'] = 50 }
    MockMQ.set('TLO.Me.Book', function(n) return function() return BOOK[n] end end)
    MockMQ.set('TLO.Me.CombatAbility', function() return function() return nil end end)

    -- ── Utils.bookSlot ──────────────────────────────────────────────────────
    eq(Utils.bookSlot('Spirit of Siver'), 437, 'no rank: finds Rk. III')
    eq(Utils.bookSlot('Spirit of Siver Rk. III'), 437, 'full name: found')
    eq(Utils.bookSlot('Aegis of Orfur'), 12, 'no rank: finds Rk. II')
    eq(Utils.bookSlot('Spiritual Vigor'), 120, 'unranked spell: found')
    TH.assert_nil(Utils.bookSlot('Not A Spell'), 'not in the book: nil')

    -- ── Buffs.checkPetBuffs ─────────────────────────────────────────────────
    local Buffs = require('modules.buffs')
    MockMQ.set('TLO.Plugin', function() return { IsLoaded = function() return false end } end)
    MockMQ.set('TLO.Me.AltAbility', function() return { ID = function() return 0 end, Rank = function() return 0 end } end)
    MockMQ.set('TLO.FindItem', function() return { ID = function() return 0 end } end)
    local onPet = {}
    MockMQ.set('TLO.Me.PetBuff', function(i) return { Name = function() return onPet[i] end } end)
    MockMQ.set('TLO.Me.Pet.ID', 99)
    local casts
    local cast = { castWhat = function(name) casts[#casts + 1] = name return 'CAST_SUCCESS' end }
    local function petBuffs(...)
        local st = { session = {}, misc = {}, combat = {}, pull = {}, timers = {}, pet = { toysArray = {} },
                     buffs = { buffsArray = {}, petBuffsArray = {} } }
        Buffs.init(st, Utils, cast, {}, nil, {})
        st.pet.on, st.buffs.petBuffsOn, st.combat.combatStart = true, true, false
        st.buffs.petBuffsArray = {}
        for i, n in ipairs({ ... }) do st.buffs.petBuffsArray[i] = { name = n, condNo = 0 } end
        casts = {}
        Buffs.checkPetBuffs()
        return table.concat(casts, ',')
    end
    eq(petBuffs('Spirit of Siver', 'Not A Spell', 'Spiritual Vigor'), 'Spirit of Siver,Spiritual Vigor',
        'pet buffs: cast without a rank in the entry')
    onPet = { 'Spirit of Siver Rk. III' }
    eq(petBuffs('Spirit of Siver'), '', 'pet buffs: not recast while the ranked buff is on the pet')

    -- ── Pet.doPetStuff: the summon ──────────────────────────────────────────
    local Pet = require('modules.pet')
    MockMQ.set('TLO.Me.Pet.ID', 0)
    MockMQ.set('TLO.Me.CurrentMana', 5000)
    MockMQ.set('TLO.Spell', function() return { Mana = function() return 100 end } end)
    local pst = { session = {}, combat = {}, movement = {}, charm = {}, misc = {}, timers = {}, buffs = {}, pull = {}, pet = {}, cast = {} }
    casts = {}
    Pet.init(pst, Utils, { castWhat = function(name)
        casts[#casts + 1] = name
        MockMQ.set('TLO.Me.Pet.ID', 99)
        return 'CAST_SUCCESS'
    end }, { checkPetBuffs = function() end }, {})
    pst.pet.on, pst.pet.spell = true, 'Test Warder'
    Pet.doPetStuff()
    eq(casts[1], 'Test Warder', 'pet summon: cast without a rank in PetSpell')

    -- ── Roles.spellAvailable (mez debuff spell) ─────────────────────────────
    MockMQ.set('TLO.Me.AltAbility', function() return function() return nil end end)
    local Roles = require('modules.roles')
    Roles.init({ session = {}, combat = {}, movement = {}, pet = {}, mez = {} }, Utils, {}, {}, {}, {})
    yes(Roles.spellAvailable('Aegis of Orfur'), 'spellAvailable: no rank in the name')
    no(Roles.spellAvailable('Not A Spell'), 'spellAvailable: not in the book')
end

return M
