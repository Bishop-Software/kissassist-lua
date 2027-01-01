-- Casting engine (facade). This file keeps the wiring, the castWhat dispatcher and the
-- checks around it; the rest lives in modules/cast/:
--   rules.lua    when a cast should stop or isn't needed
--   methods.lua  casting a spell, AA, disc, item, skill or command
--   memorize.lua spell gems and spell sets
--   dps.lua      DPS rotation, mash, weave, burn
-- They call each other's public functions through the Cast table at call time.
local mq       = require('mq')
local Config   = require('modules.core.config')
local Avoid    = require('modules.movement.avoid')
local Rules    = require('modules.cast.rules')
local Methods  = require('modules.cast.methods')
local Memorize = require('modules.cast.memorize')
local Dps      = require('modules.cast.dps')

local Cast = {}

local state, utils, _bard, _cond

local BARD_URGENT      = Rules.BARD_URGENT
local BARD_DIRECT_CAST = Rules.BARD_DIRECT_CAST

-- Bard mez casts. These go direct (BARD_DIRECT_CAST), not through the queue: a
-- queued song reports CAST_SUCCESS once it starts, so a resist or immune never
-- came back to mezMobs, and the melee medley resumed on the add just mezzed
-- (mac:7501-7502 CastBardCheck 0, "Mob to mez was getting DOTed"). castWhat
-- then targets the kill target again before the medley resumes (mac:7569).
local BARD_MEZ = { Mez=true, MezMobs=true }

function Cast.init(s, u)
    state = s
    utils = u
    Rules.init(s, u)
    Methods.init(s, u, Cast)
    Memorize.init(s, u, Cast)
    Dps.init(s, u, Cast)
    Cast.loadSettings()
end

-- [Spells] from the config into State; with LoadSpellSet on, also mems the gems.
function Cast.loadSettings()
    state.cast.checkStuckGem       = Config.get('Spells', 'CheckStuckGem', '1') == '1'
    state.cast.castingInterruptOn  = tonumber(Config.get('Spells', 'CastingInterruptOn', '62')) or 62
    -- Misc gem: where spells that aren't memorized get memmed (mac:14637-14654).
    -- These were never loaded, so the gem was 0 until changed on the Spells tab.
    -- Melee-only classes have no spell gems, as in the mac.
    local cls = mq.TLO.Me.Class.ShortName() or ''
    local noGems = cls == 'BER' or cls == 'MNK' or cls == 'ROG' or cls == 'WAR'
    state.cast.miscGem      = noGems and 0 or (tonumber(Config.get('Spells', 'MiscGem',      '8')) or 8)
    state.cast.miscGemLW    = noGems and 0 or (tonumber(Config.get('Spells', 'MiscGemLW',    '0')) or 0)
    state.cast.miscGemRemem = noGems and 0 or (tonumber(Config.get('Spells', 'MiscGemRemem', '1')) or 1)
    local lss = tonumber(Config.get('Spells', 'LoadSpellSet', '0')) or 0
    state.cast.loadSpellSet = lss
    state.cast.spellSetName = Config.get('Spells', 'SpellSetName', 'KissAssist') or 'KissAssist'
    if lss > 0 then Cast.loadSpellSet() end
end

-- Wire Bard module after Bard.init; called from init.lua (Step 8.7).
function Cast.setBard(bard)
    _bard = bard
    Methods.setBard(bard)
    Memorize.setBard(bard)
    Dps.setBard(bard)
end

-- Wire Cond module after Cond.init; called from init.lua (Step 11.3).
function Cast.setCond(cond)
    _cond = cond
    Dps.setCond(cond)
end

-- ─── Public API from modules/cast/ ────────────────────────────────────────────

local castTarget   = Methods.castTarget
local castCommand  = Methods.castCommand
local castSkill    = Methods.castSkill
local castSpell    = Methods.castSpell
local castAA       = Methods.castAA
local castDisc     = Methods.castDisc
local castItem     = Methods.castItem
local castMem      = Memorize.castMem
local castReMem    = Memorize.castReMem
local pullHasAggro = Rules.pullHasAggro

Cast.maNeedsHeal = Rules.maNeedsHeal
Cast.sameSpell   = Rules.sameSpell

Cast.castTarget  = castTarget
Cast.castCommand = castCommand
Cast.castSkill   = castSkill
Cast.castSpell   = castSpell
Cast.castAA      = castAA
Cast.castDisc    = castDisc
Cast.castItem    = castItem

Cast.castMemSpell     = Memorize.castMemSpell
Cast.castMem          = castMem
Cast.castReMem        = castReMem
Cast.loadSpellSet     = Memorize.loadSpellSet
Cast.rememberMiscGems = Memorize.rememberMiscGems

Cast.castWeave    = Dps.castWeave
Cast.combatCast   = Dps.combatCast
Cast.doBurn       = Dps.doBurn
Cast.checkTribute = Dps.checkTribute

-- ─── Buff Stacking Check ──────────────────────────────────────────────────────

-- Self-cast check: the spell is already active on us (Me.Buff or Me.Song).
local function selfHasBuff(spellName)
    if (mq.TLO.Me.Buff(spellName).ID() or 0) ~= 0 then return true end
    if (mq.TLO.Me.Song(spellName).ID() or 0) ~= 0 then return true end
    return false
end

-- Mirrors CastBuffsSpellCheck (kissassist.mac:2946-3000) for a buff on another
-- target (the current Target). Returns the remaining seconds of the blocking buff
-- when the spell is already on the target or won't stack, else nil. A blocking
-- buff with no duration returns 1 so the caller still treats it as present.
local function castBuffsSpellCheck(spellName)
    local tgt = mq.TLO.Target
    mq.delay(5000, function() return tgt.BuffsPopulated() == true end)

    local function remaining(nameOrSlot)
        local secs = tonumber(tgt.BuffDuration(nameOrSlot).TotalSeconds()) or 0
        return secs > 0 and secs or 1
    end
    local function blockedByStacking(spell)
        for i = 1, 85 do
            local buffName = tgt.Buff(i).Name()
            if buffName and buffName ~= '' and not spell.WillStack(buffName)() then
                return remaining(i)
            end
        end
        return nil
    end

    -- Already on the target
    if (tgt.Buff(spellName).ID() or 0) ~= 0 then return remaining(spellName) end

    local spell = mq.TLO.Spell(spellName)
    if spell.HasSPA(374)() or spell.HasSPA(340)() then
        -- Buff that applies child spells (e.g. unity/talisman lines): check each child
        local numEffects = spell.NumEffects() or 0
        local children = {}
        for k = 1, numEffects do
            local attrib = spell.Attrib(k)()
            if attrib == 374 or attrib == 340 then
                local child = mq.TLO.Spell(spell.Base2(k)())
                if child() then children[#children + 1] = child end
            end
        end
        for _, child in ipairs(children) do
            local childName = child.Name() or ''
            if childName ~= '' and (tgt.Buff(childName).ID() or 0) ~= 0 then
                return remaining(childName)
            end
        end
        for _, child in ipairs(children) do
            local blocked = blockedByStacking(child)
            if blocked then return blocked end
        end
        return nil
    end

    -- AA whose spell triggers another spell: check the triggered buff
    local trigger = mq.TLO.AltAbility(spellName).Spell.Trigger(1)
    if (trigger.ID() or 0) ~= 0 then
        local triggerName = trigger.Name() or ''
        if triggerName ~= '' and (tgt.Buff(triggerName).ID() or 0) ~= 0 then
            return remaining(triggerName)
        end
        return nil
    end

    return blockedByStacking(spell)
end

-- CastWhat dispatcher — mirrors CastWhat (kissassist.mac:2467-2614).
-- Determines what type of ability castWhat is, checks readiness, acquires target,
-- then routes to the appropriate cast sub.

-- FindItem searches bags only, not worn equipment slots (charm, neck, rings, etc.).
-- This scan detects an item's presence in any wear slot, independent of its reuse timer,
-- so hasItem stays true while an equipped clicky is on cooldown.
local WEAR_SLOTS = {
    'charm','leftear','head','face','rightear','neck','shoulders',
    'arms','back','bracer1','bracer2','range','hands',
    'primary','secondary','ring1','ring2','chest','legs','feet',
    'waist','powersource','ammo',
}
local function findItemWorn(name)
    for _, slot in ipairs(WEAR_SLOTS) do
        if (mq.TLO.InvSlot(slot).Item.Name() or '') == name then return true end
    end
    return false
end

-- Mirrors StopMoving (mac:10025): turn off whatever is moving us, then wait up to
-- 3 s to come to a stop. AdvPath (/play off) isn't used by the port.
function Cast.stopMoving()
    if mq.TLO.MoveTo.Moving() then mq.cmd('/squelch /moveto off') end
    if mq.TLO.Stick.Active() then mq.cmd('/squelch /stick off') end
    if mq.TLO.Navigation.Active() then mq.cmd('/squelch /nav stop') end
    mq.delay(3000, function() return not mq.TLO.Me.Moving() end)
end

-- Mirrors CheckStuckGems (mac:16017). A "stuck gem" is the client thinking it is
-- still casting (Me.Casting.ID set) with no casting window, so every gem looks busy.
-- Casting the Origin AA and stopping it clears that state. The guards here are the
-- ones both mac callers apply (main loop mac:367, CastWhat mac:2488): CheckStuckGem
-- on, not a bard, Casting.ID set; plus the sub's own window/invis check.
-- Not in the mac: skipped while dead. Hovering keeps the last Casting.ID with no
-- window and Origin reads ready but can't fire, so it would echo every pass.
-- Returns true if Origin was used.
function Cast.checkStuckGems()
    if not state.cast.checkStuckGem or state.session.iAmABard then return false end
    if mq.TLO.Me.Hovering() or mq.TLO.Me.Dead() then return false end
    if (mq.TLO.Me.Casting.ID() or 0) == 0 then return false end
    if mq.TLO.Window('CastingWindow').Open() or mq.TLO.Me.Invis() then return false end
    if mq.TLO.Me.AltAbilityReady('Origin')() then
        printf('\ay***** Stuck Gem Detected *****\aw %s', tostring(mq.TLO.Me.SpellInCooldown()))
        mq.cmdf('/alt act %d', mq.TLO.Me.AltAbility('Origin').ID() or 0)
        mq.delay(5000, function() return mq.TLO.Window('CastingWindow').Open() == true end)
        mq.cmd('/stopcast')
        mq.delay(1000)
        return true
    end
    printf('\ayStuck gem: Origin AA not ready.')
    mq.delay(2000)
    return false
end

-- After a bard mez on an add, before the medley resumes: target the kill target
-- again, or clear the target (mac:7569), so melee songs don't land on the add.
function Cast.bardOffMezTarget(mezID)
    mezID = tonumber(mezID) or 0
    if mezID == 0 or (mq.TLO.Target.ID() or 0) ~= mezID then return end
    local killID = state.combat.myTargetID or 0
    if killID ~= 0 and killID ~= mezID and (mq.TLO.Spawn('id ' .. killID).ID() or 0) ~= 0 then
        mq.cmdf('/squelch /target id %d', killID)
    else
        mq.cmd('/squelch /target clear')
    end
    mq.delay(1000, function() return (mq.TLO.Target.ID() or 0) ~= mezID end)
end

-- ignoreSelfBuff: skip the "already on me" check below (a forced group-buff
-- recast, /buffgroup and Buff Now: mac:4466 ForceGroup, mac:2525 checks only others).
local function castWhatInner(castWhat, whatID, sentFrom, condNumber, ignoreSelfBuff)
    -- Non-bard: bail immediately if already casting with the window open
    if not state.session.iAmABard then
        if (mq.TLO.Me.Casting.ID() or 0) ~= 0
                and mq.TLO.Window('CastingWindow').Open() then
            return 'CAST_CASTING'
        end
    end

    if Avoid.tick() then return 'CAST_CANCELLED' end  -- running from a mob (#420)

    state.cast.castReturn = 'CAST_NO_RESULT'
    state.cast.castResult = 'CAST_NO_RESULT'
    local memReturn     = 'null'
    local strTargetType = mq.TLO.Spell(castWhat).TargetType() or 'null'

    -- Existence check — must be recognisable as one of: command, AA, disc, item, skill, spell
    local isCommand = castWhat:find('command:', 1, true)
    -- MQ TLOs need exact names: resolve "Name" to "Name Rk. II/III" (book, gem or disc).
    if not isCommand then castWhat = utils.resolveCastRank(castWhat) end
    local hasAA     = (mq.TLO.Me.AltAbility(castWhat).ID() or 0) ~= 0
    local hasDisc   = mq.TLO.Me.CombatAbility(castWhat)() ~= nil
    -- FindItem searches bags only. ItemReady covers ready worn items. findItemWorn
    -- detects worn items even when they're on a reuse cooldown (ItemReady = false).
    local hasItem   = (mq.TLO.FindItem('=' .. castWhat).ID() or 0) ~= 0
                   or mq.TLO.Me.ItemReady('=' .. castWhat)() == true
                   or findItemWorn(castWhat)
    local hasSkill  = (mq.TLO.Me.Skill(castWhat)() or 0) > 0
    local inBook    = (mq.TLO.Me.Book(castWhat)() or 0) ~= 0
    -- Me.Gem does prefix matching, so "Brilliant Acquittal" finds "Brilliant Acquittal Rk. II".
    -- Catches ranked spells whose config entries omit the rank suffix.
    local inGem     = mq.TLO.Me.Gem(castWhat)() ~= nil

    if not (isCommand or hasAA or hasDisc or hasItem or hasSkill or inBook or inGem) then
        printf('\ayKissAssist \arcastWhat: \aw%s\ar not found (AA=%s disc=%s item=%s skill=%s book=%s gem=%s)',
            castWhat, tostring(hasAA), tostring(hasDisc), tostring(hasItem), tostring(hasSkill), tostring(inBook), tostring(inGem))
        return 'CAST_NOT_FOUND'
    end

    -- ReadyToCast: position of first ready check (mirrors .mac Select[TRUE,...])
    local isBard = state.session.iAmABard
    local rtc    = 0
    if mq.TLO.Me.ItemReady('=' .. castWhat)() then
        rtc = 1
    elseif mq.TLO.Me.AltAbilityReady(castWhat)() then
        rtc = 2
    elseif mq.TLO.Me.CombatAbilityReady(castWhat)() then
        rtc = 3
    elseif mq.TLO.Me.AbilityReady(castWhat)() and hasSkill then
        rtc = 4
    elseif isBard then
        if mq.TLO.Me.Gem(castWhat)() and (mq.TLO.Me.GemTimer(castWhat)() or 0) == 0 then
            rtc = 5
        end
    elseif mq.TLO.Me.SpellReady(castWhat)() then
        rtc = 5
    end
    if rtc == 0 and isCommand then rtc = 6 end

    -- Stuck-gem / not-memed override
    if (rtc == 0 or (mq.TLO.Me.Casting.ID() or 0) ~= 0) and (inBook or inGem) then
        if not isBard
                and (mq.TLO.Me.Casting.ID() or 0) ~= 0
                and not mq.TLO.Window('CastingWindow').Open() then
            -- Casting but no cast window: the client is stuck "casting" (mac:2488)
            Cast.checkStuckGems()
            rtc = mq.TLO.Me.Gem(castWhat)() and 5 or 7
        elseif not hasItem and not mq.TLO.Me.Gem(castWhat)() and not hasAA then
            rtc = 7     -- in book but not memed → needs CastMem
        end
    end

    -- Bards: force dispatch to castAA/castItem even when ability is on cooldown.
    -- The bard paths check readiness internally; returning CAST_SUCCESS always ensures
    -- the slot timer is set so combatCast doesn't retry on every tick.
    if isBard and rtc == 0 then
        if hasAA and not hasItem then rtc = 2
        elseif hasItem then rtc = 1
        end
    end

    if rtc == 0 then
        utils.debug('cast', 'CastWhat: %s CAST_RECOVER', castWhat)
        return 'CAST_RECOVER'
    end

    -- Item spells use the clicky spell's TargetType
    if strTargetType == 'null' and rtc == 1 then
        strTargetType = mq.TLO.FindItem('=' .. castWhat).Spell.TargetType() or 'null'
    end

    if condNumber and condNumber > 0 and _cond then
        if not _cond.eval(condNumber) then return 'CAST_COND_FAILED' end
    end

    -- Target acquisition for non-self spells
    if strTargetType ~= 'Self' then
        local tID = mq.TLO.Target.ID() or 0
        if tID == 0 or (tID ~= whatID and (mq.TLO.Spawn(whatID).ID() or 0) ~= 0) then
            castTarget(whatID)
        end
    end

    -- The mac's DPS stacking check (mac:2515 CastDPSSpellCheck) runs in combatCast,
    -- before castWhat is called.

    -- Buff stacking check (mac:2524-2532). On another target, check that target's
    -- buffs (already there, or won't stack) and report the remaining duration;
    -- on ourselves, just check our own buffs/songs.
    state.buffs.hasBuffDuration = 0
    if sentFrom == 'Buffs' or sentFrom == 'buffs-nomem' then
        local myID  = mq.TLO.Me.ID() or 0
        local tgtID = tonumber(whatID) or 0
        if tgtID == myID or tgtID == 0 then
            if not ignoreSelfBuff and selfHasBuff(castWhat) then
                utils.debug('cast', 'CastWhat: %s CAST_HASBUFF (already active on self)', castWhat)
                return 'CAST_HASBUFF'
            end
        elseif (mq.TLO.Target.ID() or 0) == tgtID
           and (mq.TLO.Spell(castWhat).SpellType() or ''):find('Beneficial', 1, true) then
            local blockedFor = castBuffsSpellCheck(castWhat)
            if blockedFor then
                state.buffs.hasBuffDuration = blockedFor
                utils.debug('cast', 'CastWhat: %s CAST_HASBUFF (on target or won\'t stack, %ds left)', castWhat, blockedFor)
                return 'CAST_HASBUFF'
            end
        end
    end

    -- Pull short-circuit pre-cast
    if pullHasAggro(sentFrom) then
        return 'CAST_SUCCESS'
    end

    -- Stop moving before spells with a cast time (non-bard) (mac:2538 StopMoving).
    -- Holding (/kactl hold, #364): the movement may be a script's nav, so don't
    -- stop it; the spell isn't cast now and is tried again on a later pass.
    if (mq.TLO.Spell(castWhat).CastTime() or 0) > 0
            and mq.TLO.Me.Moving()
            and not isBard then
        if state.session.hold then
            utils.debug('cast', 'CastWhat: %s not cast: moving while holding', castWhat)
            return 'CAST_NO_RESULT'
        end
        Cast.stopMoving()
    end

    utils.debug('cast', 'CastWhat: %s rtc=%d from=%s', castWhat, rtc, sentFrom)

    local castResult = 'CAST_NO_RESULT'

    if rtc == 1 and (isBard or mq.TLO.Me.ItemReady('=' .. castWhat)()) and hasItem then
        castResult = castItem(castWhat, sentFrom)

    elseif rtc == 2 and (isBard or mq.TLO.Me.AltAbilityReady(castWhat)()) and not hasItem then
        castResult = castAA(castWhat, sentFrom)

    elseif rtc == 3 and mq.TLO.Me.CombatAbilityReady(castWhat)() then
        local endCost = mq.TLO.Spell(castWhat).EnduranceCost() or 0
        if endCost < (mq.TLO.Me.CurrentEndurance() or 0) then
            castResult = castDisc(castWhat, sentFrom)
        end

    elseif rtc == 4 and mq.TLO.Me.AbilityReady(castWhat)() then
        castResult = castSkill(castWhat, sentFrom)

    elseif rtc == 5 then
        local spellMana = mq.TLO.Spell(castWhat).Mana() or 0
        -- mac:2545 uses <= so 0-cost spells cast even when currentMana == 0 (e.g. Bard auras)
        if spellMana <= (mq.TLO.Me.CurrentMana() or 0) then
            local canCast = isBard
                and (mq.TLO.Me.Gem(castWhat)() and (mq.TLO.Me.GemTimer(castWhat)() or 0) == 0)
                or  (mq.TLO.Me.SpellReady(castWhat)() and inBook)
            if canCast then
                castResult = castSpell(castWhat, sentFrom, whatID)
            end
            memReturn = castResult
        else
            castResult = 'CAST_NEEDMANA'
            memReturn  = 'CAST_NO_RESULT'
        end

    elseif rtc == 6 and isCommand then
        castResult = castCommand(castWhat)

    elseif rtc == 7 then
        if not sentFrom:find('combat', 1, true) then
            local spellMana = mq.TLO.Spell(castWhat).Mana() or 0
            if spellMana < (mq.TLO.Me.CurrentMana() or 0) then
                local memOk = castMem(castWhat, sentFrom)
                memReturn = memOk and '1' or 'notready'
                if memOk and (mq.TLO.Me.Gem(castWhat)() or 0) ~= 0 then
                    castResult = castSpell(castWhat, sentFrom, whatID)
                end
            else
                castResult = 'CAST_NEEDMANA'
                memReturn  = 'notready'
            end
        else
            castResult = 'CAST_NO_RESULT'
            memReturn  = 'notready'
        end
    end

    state.cast.castResult = castResult

    -- Pull short-circuit post-cast
    if pullHasAggro(sentFrom) then
        return 'CAST_SUCCESS'
    end

    -- CastReMem: restore displaced spell out of combat after misc-gem cast
    -- Not after a song that is only queued: it still needs the gem. The next buff pass
    -- puts the old spell back then.
    local onlyQueued = isBard and not BARD_DIRECT_CAST[sentFrom] and not BARD_URGENT[sentFrom]
    if (state.cast.miscGemRemem or 0) ~= 0 and not onlyQueued then
        if rtc == 7 and memReturn ~= 'notready' then
            castReMem(castWhat, false, sentFrom)
        elseif rtc == 5 and memReturn ~= 'CAST_NO_RESULT' then
            if castWhat == state.cast.reMemWaitLong
                    or castWhat == state.cast.reMemWaitShort then
                castReMem(castWhat, false, sentFrom)
            end
        end
    end

    if state.session.iAmABard and _bard then
        if BARD_MEZ[sentFrom] then Cast.bardOffMezTarget(whatID) end
        _bard.resumeMedley()
    end

    utils.debug('cast', 'CastWhat leave: %s -> %s', castWhat, castResult)
    return castResult
end

-- castReturn is what the chat events saw. The callers that read it (heals, cures, rezzes)
-- want the result, as the mac's use CastWhat's return value: a cancelled rez left it at
-- CAST_SUCCESS, and a bard's queued heal at CAST_NO_RESULT.
function Cast.castWhat(...)
    local result = castWhatInner(...)
    state.cast.castReturn, state.cast.castResult = result, result
    return result
end

return Cast
