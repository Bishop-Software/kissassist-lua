-- cast/memorize.lua — spell gems: CastMemSpell, CastMem, CastReMem and LoadSpellSet.

local mq     = require('mq')
local Config = require('modules.core.config')
local Avoid  = require('modules.movement.avoid')
local Rules  = require('modules.cast.rules')

local Memorize = {}
local state, utils, _bard
local Cast  -- modules/cast.lua facade

local mobNear = Rules.mobNear

function Memorize.init(s, u, cast)
    state = s
    utils = u
    Cast  = cast
end

function Memorize.setBard(bard)
    _bard = bard
end

-- Remember the spells in the misc gems, which castReMem puts back after a buff or
-- heal used the gem. Not part of loadSettings: during a swap it would record that spell.
-- oldGem, oldGemLW (a config reload): only a gem that changed is remembered again.
function Memorize.rememberMiscGems(oldGem, oldGemLW)
    local c = state.cast
    local miscGem, miscGemLW = c.miscGem or 0, c.miscGemLW or 0
    if miscGem ~= oldGem then
        c.reMemMiscSpell = miscGem > 0 and mq.TLO.Me.Gem(miscGem).Name() or ''
        c.reMemCast, c.reMemWaitShort = false, 'null'
    end
    if miscGemLW ~= oldGemLW then
        c.reMemMiscSpellLW = miscGemLW > 0 and mq.TLO.Me.Gem(miscGemLW).Name() or ''
        c.reMemCastLW, c.reMemWaitLong = false, 'null'
    end
end

-- ─── CastMemSpell ─────────────────────────────────────────────────────────────

-- Mirrors CastMemSpell (kissassist.mac:3177-3227).
-- Low-level /memspell gemNum "spell" with cursor cleanup and already-memed guard.
-- forceIt > 0: unmem from that slot first (used by CastReMem for LW spell restore).
local function castMemSpell(spellToMem, gemNum, forceIt)
    if not spellToMem or spellToMem == '' or spellToMem == 'null' or gemNum == 0 then
        return
    end

    local currentGem = mq.TLO.Me.Gem(spellToMem)() or 0
    -- Already in target gem and no force requested → skip
    if currentGem == gemNum and (not forceIt or forceIt == 0) then return end

    -- No-rent item on cursor → autoinventory
    if (mq.TLO.Cursor.ID() or 0) ~= 0 and mq.TLO.Cursor.NoRent() then
        mq.cmd('/autoinventory')
        mq.delay(1000)
    end

    -- ForceIt: spell is in a different slot — unmem it from forceIt slot first
    if forceIt and forceIt > 0 then
        if currentGem > 0 and gemNum ~= forceIt then
            mq.cmdf('/notify CastSpellWnd CSPW_Spell%d rightmouseup', forceIt - 1)
            local t = os.clock() + 2.0
            while os.clock() < t and (mq.TLO.Me.Gem(gemNum).ID() or 0) ~= 0 do
                mq.delay(100)
            end
        end
    end

    if not mq.TLO.Me.Book(spellToMem)() then
        printf('\aw Could Not find the spell %s in your spell book.', spellToMem)
        return
    end

    if (mq.TLO.Cursor.ID() or 0) ~= 0 then
        printf('\aw Cannot Mem a spell with Items on Cursor. Please drop item to Inventory.')
        return
    end

    -- Clear target gem slot if occupied
    if (mq.TLO.Me.Gem(gemNum).ID() or 0) ~= 0 then
        mq.cmdf('/notify CastSpellWnd CSPW_Spell%d rightmouseup', gemNum - 1)
        local t = os.clock() + 2.0
        while os.clock() < t and (mq.TLO.Me.Gem(gemNum).ID() or 0) ~= 0 do
            mq.delay(100)
        end
    end

    -- Mem the spell if slot name doesn't already match
    if (mq.TLO.Me.Gem(gemNum).Name() or '') ~= spellToMem then
        if state.session.iAmABard and _bard then _bard.pauseMedley() end
        while mq.TLO.Me.Moving() do mq.delay(100) end

        printf('\aw Memming %s in slot %d', spellToMem, gemNum)
        local stickActive = mq.TLO.Stick.Active()
        if stickActive then mq.cmd('/stick pause') end
        mq.cmdf('/memspell %d "%s"', gemNum, spellToMem)
        local timeout = os.clock() + 15.0
        while os.clock() < timeout do
            mq.delay(100)
            if (mq.TLO.Me.Gem(gemNum).Name() or '') == spellToMem then break end
        end
        if stickActive then mq.cmd('/stick unpause') end
    end

    if mq.TLO.Window('SpellBookWnd').Open() then
        mq.cmd('/windowstate spellbookwnd close')
    end
    utils.debug('cast', 'CastMemSpell %s gem=%d', spellToMem, gemNum)
end

-- ─── CastMem ──────────────────────────────────────────────────────────────────

-- Mirrors CastMem (kissassist.mac:3082-3132).
-- Routes to MiscGem (short recast) or MiscGemLW (>30s recast) slot.
-- Polls up to 35s for the spell to become ready. Returns true on success.
local BUFF_SENTFROM = {
    buffs=true, ['buffs-nomem']=true, buffonce=true, checkaura=true,
    ['summonstuff-nomem']=true, dopetstuff=true, pet=true, ['pet-nomem']=true,
}

local function castMem(whatMemSpell, sentFrom)
    -- Bards use twist system instead; non-bards: bail if casting or moving
    if not state.session.iAmABard then
        if (mq.TLO.Me.Casting.ID() or 0) ~= 0 or mq.TLO.Me.Moving() then
            return false
        end
    end

    if mq.TLO.Me.Invis() and sentFrom ~= 'SingleHeal' and sentFrom ~= 'GroupHeal'
            and sentFrom ~= 'Buffs' and sentFrom ~= 'buffs-nomem' then
        state.cast.castResult = 'CAST_CANCELLED'
        return false
    end

    -- Block tanks and healers from memming mid-combat with aggro
    local hasCombatAggro = state.combat.aggroTargetID ~= ''
                        and state.session.heals
                        and sentFrom ~= 'Heal'
                        and not mq.TLO.Me.Mount.ID()
    if (state.combat.attacking and state.session.iAmMA) or hasCombatAggro then
        printf('\aw Cannot mem a spell during combat or while you have aggro. %s', whatMemSpell)
        return false
    end

    -- No-rent cursor cleanup
    if (mq.TLO.Cursor.ID() or 0) ~= 0 and mq.TLO.Cursor.NoRent() then
        mq.cmd('/autoinventory')
        mq.delay(1000)
    end

    local miscGemRemem = state.cast.miscGemRemem or 0
    local miscGemLW    = state.cast.miscGemLW or 0
    ---@diagnostic disable-next-line: undefined-field
    local recast       = mq.TLO.Spell(whatMemSpell).RecastTime.TotalSeconds() or 0

    -- Long-recast path (>30s): use dedicated LW slot
    if miscGemRemem ~= 0 and miscGemLW ~= 0 and recast > 30 then
        if state.cast.reMemWaitLong == 'null' then
            state.cast.reMemWaitLong = whatMemSpell
            state.movement.dontMoveMe = true
            castMemSpell(whatMemSpell, miscGemLW, 0)
            state.movement.dontMoveMe = false
            -- Not memorized (item on the cursor, not in the book): don't keep the gem waiting.
            if not mq.TLO.Me.Gem(whatMemSpell)() then state.cast.reMemWaitLong = 'null' end
        else
            printf('\aw Still Waiting on Long Wait Spell %s', state.cast.reMemWaitLong)
        end
        return false
    end

    -- Short path: mana check
    if (mq.TLO.Spell(whatMemSpell).Mana() or 0) > (mq.TLO.Me.CurrentMana() or 0) then
        return false
    end

    local mobBefore = mobNear()
    state.cast.reMemWaitShort = whatMemSpell
    state.movement.dontMoveMe = true
    castMemSpell(whatMemSpell, state.cast.miscGem or 0, 0)
    state.movement.dontMoveMe = false

    -- Poll up to 35s for spell to become ready in the gem
    if mq.TLO.Me.Gem(whatMemSpell)() then
        local timeout = os.clock() + 35.0
        while os.clock() < timeout and not mq.TLO.Me.SpellReady(whatMemSpell)() do
            mq.delay(500)
            if Avoid.tick() then
                state.cast.castResult = 'CAST_CANCELLED'
                return false
            end
            -- Cancel if aggro closes in while memming during buff context
            if BUFF_SENTFROM[(sentFrom or ''):lower()] then
                local mob = mobNear()
                if mob and (mob ~= mobBefore or state.combat.aggroTargetID ~= '') then
                    state.cast.castResult = 'CAST_CANCELLED'
                    return false
                end
            end
        end
    end

    if not mq.TLO.Me.Gem(whatMemSpell)() then return false end

    utils.debug('cast', 'CastMem success: %s', whatMemSpell)
    return true
end

-- ─── CastReMem ────────────────────────────────────────────────────────────────

-- Mirrors CastReMem (kissassist.mac:3136-3173).
-- Sets the remem flag when a misc-gem spell is cast successfully. When
-- forceReMem is true and out of combat, restores the displaced spell.
local function castReMem(whatMemSpell, forceReMem, sentFrom)
    -- Flag which slot needs restoring
    if state.cast.castResult == 'CAST_SUCCESS' then
        if whatMemSpell == state.cast.reMemWaitShort then
            state.cast.reMemCast   = true
        elseif whatMemSpell == state.cast.reMemWaitLong then
            state.cast.reMemCastLW = true
        end
    end

    if not forceReMem then return end

    if sentFrom == 'buffs' and state.combat.aggroTargetID ~= '' then
        local dist = mq.TLO.Spawn(tonumber(state.combat.aggroTargetID) or 0).Distance() or 999
        if dist < 200 then return end
    end

    local miscGemRemem = state.cast.miscGemRemem or 0
    local rezSick      = (mq.TLO.Me.Buff('Resurrection Sickness').ID() or 0) ~= 0

    -- Restore short-recast MiscGem slot
    if miscGemRemem == 1 or miscGemRemem == 2 then
        local spell = state.cast.reMemMiscSpell
        if not mq.TLO.Me.Gem(spell)()
                and state.cast.reMemCast
                and not state.combat.combatStart
                and not rezSick
                and not sentFrom:find('-nomem', 1, true) then
            if (mq.TLO.Cursor.ID() or 0) ~= 0 and mq.TLO.Cursor.NoRent() then
                mq.cmd('/autoinventory') ; mq.delay(1000)
            end
            state.movement.dontMoveMe = true
            castMemSpell(spell, state.cast.miscGem or 0, 0)
            state.movement.dontMoveMe = false
            state.cast.reMemCast      = false
            state.cast.reMemWaitShort = 'null'
        end
    end

    -- Restore long-wait MiscGemLW slot
    local miscGemLW = state.cast.miscGemLW or 0
    if (miscGemRemem == 1 or miscGemRemem == 3)
            and miscGemLW ~= 0
            and state.cast.reMemWaitLong ~= 'null' then
        if state.cast.reMemCastLW and not rezSick then
            local spell = state.cast.reMemMiscSpellLW
            if (mq.TLO.Cursor.ID() or 0) ~= 0 and mq.TLO.Cursor.NoRent() then
                mq.cmd('/autoinventory') ; mq.delay(1000)
            end
            local currentSlot      = mq.TLO.Me.Gem(spell)() or 0
            state.movement.dontMoveMe = true
            castMemSpell(spell, miscGemLW, currentSlot)
            state.movement.dontMoveMe = false
            state.cast.reMemCastLW   = false
            state.cast.reMemWaitLong = 'null'
        end
    end

    utils.debug('cast', 'CastReMem done: %s', whatMemSpell)
end

-- ─── LoadSpellSet ─────────────────────────────────────────────────────────────

-- Mirrors LoadSpellSet (kissassist.mac:15219) and Bind_MemMySpells (kissassist.mac:14131).
-- Mode 1: /memspellset <name>, wait gemSlots*500ms, refresh misc gem state.
-- Mode 2: iterate Gem1..GemN from config, resolve rank, mem each slot, refresh misc gem state.
function Memorize.loadSpellSet()
    local mode = state.cast.loadSpellSet or 0
    if mode == 0 then return end
    local gemSlots = state.cast.gemSlots or 8

    if mode == 1 then
        local setName = state.cast.spellSetName or ''
        if setName == '' then
            printf('\aw LoadSpellSet: no SpellSetName configured.')
            return
        end
        printf('\aw Memming spellset (%s).', setName)
        mq.cmdf('/memspellset %s', setName)
        mq.delay(gemSlots * 500)
    else
        local gems = Config.get('Spells', 'Gems', {})
        local hasSpell = false
        for i = 1, gemSlots do
            local s = gems[i]
            if s and s ~= '' and s ~= 'null' then hasSpell = true; break end
        end
        if not hasSpell then
            printf('\aw LoadSpellSet: no spells in [Spells] config. Use Write Current Gems first.')
            return
        end
        for i = 1, gemSlots do
            local spellName = gems[i]
            if spellName and spellName ~= '' and spellName ~= 'null' then
                local baseName = spellName:match('^(.-)%s+Rk%.') or spellName
                local rankName = mq.TLO.Spell(baseName).RankName() or baseName
                local currentGem = mq.TLO.Me.Gem(rankName)() or 0
                if currentGem ~= i then
                    if currentGem > 0 then
                        mq.cmdf('/notify CastSpellWnd CSPW_Spell%d rightmouseup', currentGem - 1)
                        local t = os.clock() + 2.0
                        while os.clock() < t and (mq.TLO.Me.Gem(rankName)() or 0) ~= 0 do
                            mq.delay(100)
                        end
                    end
                    castMemSpell(rankName, i, 0)
                end
            end
        end
    end

    Cast.rememberMiscGems()
    utils.debug('cast', 'LoadSpellSet mode=%d done', mode)
end

Memorize.castMemSpell = castMemSpell
Memorize.castMem      = castMem
Memorize.castReMem    = castReMem

return Memorize
