-- cast/methods.lua — the ways to use one ability: CastTarget, CastCommand, CastSkill,
-- CastSpell, CastAA, CastDisc and CastItem. Cast.castWhat (cast.lua) picks which.

local mq     = require('mq')
local Events = require('modules.control.events')
local Avoid  = require('modules.movement.avoid')
local Rules  = require('modules.cast.rules')

local Methods = {}
local state, utils, _bard
local Cast  -- modules/cast.lua facade

local BARD_URGENT      = Rules.BARD_URGENT
local BARD_DIRECT_CAST = Rules.BARD_DIRECT_CAST

local shouldInterrupt = Rules.shouldInterrupt
local mobNear         = Rules.mobNear
local noLongerUseful  = Rules.noLongerUseful
local pullHasAggro    = Rules.pullHasAggro

-- Outcomes reported by a chat message after the cast itself completed. Casts that
-- otherwise judge success by cooldown (AA, item) take these over CAST_SUCCESS.
local LANDED_NO_EFFECT = { CAST_IMMUNE = true, CAST_RESISTED = true, CAST_TAKEHOLD = true }

-- sentFrom values (lowercase) cancelled when the mob dies or the MA needs a heal (mac:2872).
local DPS_SENTFROM = { dps=true, burn=true, gom=true }

function Methods.init(s, u, cast)
    state = s
    utils = u
    Cast  = cast
end

function Methods.setBard(bard)
    _bard = bard
end

-- ─── Primitives ───────────────────────────────────────────────────────────────

-- Mirrors CastTarget (kissassist.mac:3069-3078).
-- Clear current target then acquire targetID. Polls up to 500ms each step.
local function castTarget(targetID)
    if not targetID or targetID == 0 then return end
    mq.cmd('/squelch /target clear')
    local t0 = os.clock() + 0.5
    while os.clock() < t0 do
        if not mq.TLO.Target.ID() or mq.TLO.Target.ID() == 0 then break end
        mq.delay(50)
    end
    mq.cmdf('/squelch /target id %d', targetID)
    local t1 = os.clock() + 0.5
    while os.clock() < t1 do
        if (mq.TLO.Target.ID() or 0) == targetID then break end
        mq.delay(50)
    end
    utils.debug('cast', 'CastTarget %d -> got %d', targetID, mq.TLO.Target.ID() or 0)
end

-- Mirrors CastCommand (kissassist.mac:2807-2815).
-- Strips "command:" prefix (8 chars) and executes the remainder via /docommand.
local function castCommand(spellName)
    local cmd = spellName:sub(9)
    utils.debug('cast', 'CastCommand: %s', cmd)
    mq.cmdf('/docommand %s', cmd)
    mq.delay(250)
    return 'CAST_SUCCESS'
end

-- Mirrors CastSkill (kissassist.mac:2819-2829).
-- Invis guard (except SingleHeal); /doability; poll up to 1s for ability to go not-ready.
local function castSkill(spellName, sentFrom)
    if mq.TLO.Me.Invis() and sentFrom ~= 'SingleHeal' then
        utils.debug('cast', 'CastSkill cancelled - invisible')
        return 'CAST_CANCELLED'
    end
    -- Bard: /doability collides with the mid-cast song. Skills can't be queued
    -- through MQ2Medley (not songs/AAs/items), so pause the medley, fire once, and
    -- resume — same approach as castDisc.
    if state.session.iAmABard and _bard then
        if not mq.TLO.Me.AbilityReady(spellName)() then return 'CAST_RECOVER' end
        _bard.pauseMedley()
        mq.cmdf('/doability "%s"', spellName)
        mq.delay(100)
        _bard.resumeMedley()
        utils.debug('cast', 'CastSkill (bard): /doability %s', spellName)
        return 'CAST_SUCCESS'
    end
    utils.debug('cast', 'CastSkill: %s', spellName)
    mq.cmdf('/doability "%s"', spellName)
    local timeout = os.clock() + 1.0  -- 20 ticks × 50ms
    while os.clock() < timeout do
        if not mq.TLO.Me.AbilityReady(spellName)() then
            return 'CAST_SUCCESS'
        end
        mq.delay(50)
    end
    return 'CAST_SUCCESS'
end

-- A song's cast time in seconds (3 when MQ can't say).
local function songCastSeconds(name)
    local ok, s = pcall(function() return mq.TLO.Spell(name).MyCastTime.TotalSeconds() end)
    return (ok and tonumber(s)) or 3
end

-- ─── CastSpell ────────────────────────────────────────────────────────────────

-- Mirrors CastSpell (kissassist.mac:2833-2915).
-- Polls State.cast.castReturn (set by events.lua) while Me.Casting.ID is live.
-- Retries up to 2× on FIZZLE/INTERRUPT/RESIST when recast time ≤ 2s.
-- CastingInterruptOn is handled by shouldInterrupt() above.
local function castSpell(spellName, sentFrom, whatID)
    -- Invis guard
    if mq.TLO.Me.Invis() and sentFrom ~= 'SingleHeal' and sentFrom ~= 'GroupHeal'
            and sentFrom ~= 'Buffs' and sentFrom ~= 'buffs-nomem' then
        utils.debug('cast', 'CastSpell cancelled - invisible')
        return 'CAST_CANCELLED'
    end

    -- Splash (free-target) check
    if (mq.TLO.Spell(spellName).TargetType() or '') == 'Free Target'
            and not mq.TLO.Target.CanSplashLand() then
        printf('\aw Skip %s - splash will not land here.', spellName)
        return 'CAST_NO_RESULT'
    end

    -- Bard: route through MQ2Medley queue instead of pause/cast/resume.
    -- Urgent sentFroms interrupt the current song and block until fired.
    -- DPS rotation is fire-and-forget so the combat loop is not blocked.
    -- Buff/support casts pause the medley and fall through to a direct /cast so
    -- they actually land (the once-queue only fires while a medley is cycling).
    if state.session.iAmABard and _bard then
        if BARD_DIRECT_CAST[sentFrom] then
            _bard.pauseMedley()
        else
            local urgent = BARD_URGENT[sentFrom] or false
            return _bard.queueCast(spellName, urgent, urgent)
        end
    end

    -- Gem guard
    if not mq.TLO.Me.Gem(spellName)() then
        printf('\aw Skip Casting %s. Spell Not Memed.', spellName)
        return 'CAST_NO_RESULT'
    end

    local wasSitting  = mq.TLO.Me.Sitting()
    local mobBefore   = mobNear()
    local castResult  = 'CAST_SUCCESS'
    local maxTries    = 2
    local tryNum      = 0

    while true do
        -- Wait for gem recast timer to clear
        while (mq.TLO.Me.GemTimer(spellName)() or 0) > 0
                and not mq.TLO.Me.SpellReady(spellName)() do
            if Avoid.tick() then return 'CAST_CANCELLED' end
            mq.delay(250)
        end

        -- Stand up before casting (skip if mounted — mount handles movement)
        if not mq.TLO.Me.Mount.ID() and mq.TLO.Me.Sitting() then
            mq.cmd('/stand')
            local t = os.clock() + 0.5
            while os.clock() < t and mq.TLO.Me.Sitting() do mq.delay(50) end
        end

        -- Wait for stun to clear before attempting cast (mac:Event_CAST_STUNNED)
        if mq.TLO.Me.Stunned() then
            local stunEnd = os.clock() + 3
            while mq.TLO.Me.Stunned() and os.clock() < stunEnd do mq.delay(100) end
        end

        -- Arm cast state; onCastBegin event will also set SUCCESS optimistically
        -- Bards: Casting.ID stays non-zero between medley songs; mac:2469 gates this on !IAmABard.
        if not state.session.iAmABard and (mq.TLO.Me.Casting.ID() or 0) ~= 0 then return 'CAST_NO_RESULT' end
        -- Bard: drop the resist lines the medley's songs left in the event queue,
        -- or the poll below reads one of them as this cast's result.
        if state.session.iAmABard then
            Events.doCastEvents()
            state.cast.lastResisted = ''
        end
        state.cast.castReturn = 'CAST_SUCCESS'
        mq.cmdf('/cast "%s"', spellName)
        utils.debug('cast', 'CastSpell: /cast "%s"', spellName)
        mq.delay(100)   -- let CAST_BEGIN event fire
        tryNum = tryNum + 1

        -- Poll while the spell is actively casting. A bard's Casting.ID stays set
        -- after the song ends (nothing replaces it with the medley paused), so for
        -- a bard the cast is over once the casting window has opened and closed
        -- again, as the mac waits on both (mac:2862); backstop: cast time + 1.5 s.
        local isBard  = state.session.iAmABard
        local timeout = os.clock() + 30
        local songEnd = isBard and (os.clock() + songCastSeconds(spellName) + 1.5) or timeout
        local sawWindow = false
        while os.clock() < timeout do
            mq.delay(100)
            Events.doCastEvents()
            if (mq.TLO.Me.Casting.ID() or 0) == 0 then break end
            if state.cast.castReturn == 'CAST_CANCELLED' then break end
            if Avoid.tick() then return 'CAST_CANCELLED' end  -- running from a mob (#420)
            if isBard then
                local open = mq.TLO.Window('CastingWindow').Open()
                if open then sawWindow = true end
                if (sawWindow and not open) or os.clock() >= songEnd then break end
            end
            -- Pull short-circuit: aggro achieved, no need to finish cast
            if pullHasAggro(sentFrom) then
                mq.cmd('/stopcast')
                return 'CAST_SUCCESS'
            end
            -- Abort DPS/burn cast if target is dead or MA needs a heal (mac:3255)
            -- not on a player, e.g. a |Me or GoM entry (mac:3259)
            if DPS_SENTFROM[(sentFrom or ''):lower()] and mq.TLO.Target.Type() ~= 'PC' then
                local tgt = mq.TLO.Target
                if (tgt.ID() or 0) == 0 or (tgt.PctHPs() or 100) < 1
                        or (tgt.Type() or '') == 'corpse' then
                    mq.cmd('/stopcast')
                    return 'CAST_CANCELLED'
                end
                if Cast.maNeedsHeal() then
                    mq.cmd('/stopcast')
                    return 'CAST_CANCELLED'
                end
            end
            -- CastingInterruptOn: interrupt for higher-priority cast (mac:2895)
            if shouldInterrupt(sentFrom) then
                mq.cmd('/stopcast')
                return 'CAST_CANCELLED'
            end
            local why = noLongerUseful(spellName, sentFrom, whatID, mobBefore)
            if why then
                mq.cmd('/stopcast')
                printf('\aw%s interrupted: %s.', spellName, why)
                return 'CAST_CANCELLED'
            end
        end

        mq.delay(100)   -- let final cast-result event settle
        Events.doCastEvents()

        if state.cast.castReturn == 'CAST_CANCELLED' then break end
        -- Bard: a resist only counts if it names this spell (not a song's).
        if state.session.iAmABard and state.cast.castReturn == 'CAST_RESISTED'
                and not Cast.sameSpell(state.cast.lastResisted, spellName) then
            state.cast.castReturn = 'CAST_SUCCESS'
        end
        castResult = state.cast.castReturn

        -- Pull short-circuit (post-cast, e.g. resisted but mob is running)
        if pullHasAggro(sentFrom) then
            return 'CAST_SUCCESS'
        end

        -- Retry on STUNNED: wait for stun to clear then loop back (mac:Event_CAST_STUNNED)
        if castResult == 'CAST_STUNNED' then
            local stunEnd = os.clock() + 3
            while mq.TLO.Me.Stunned() and os.clock() < stunEnd do mq.delay(100) end
            -- continue outer loop → cast again once stun clears
        end

        -- Retry on FIZZLE / INTERRUPTED / RESISTED if recast is short
        local retryable = castResult == 'CAST_FIZZLE'
                       or castResult == 'CAST_INTERRUPTED'
                       or castResult == 'CAST_RESISTED'
                       or castResult == 'CAST_STUNNED'
        if tryNum < maxTries and retryable then
            ---@diagnostic disable-next-line: undefined-field
            local recast = mq.TLO.Spell(spellName).RecastTime.TotalSeconds() or 99
            if recast <= 2 then
                while (mq.TLO.Me.GemTimer(spellName)() or 0) > 0
                        and not mq.TLO.Me.SpellReady(spellName)() do
                    mq.delay(250)
                end
                -- continue outer loop → cast again
            else
                break
            end
        else
            break
        end
    end

    -- Bard: end the song still showing as cast before the medley resumes (mac:2909-2910)
    if state.session.iAmABard and (mq.TLO.Me.Casting.ID() or 0) ~= 0 then mq.cmd('/stopcast') end

    -- Restore sit state if we were sitting and combat hasn't started
    if wasSitting and not mq.TLO.Me.Sitting() and not state.combat.combatStart then
        mq.cmd('/sit')
    end

    utils.debug('cast', 'CastSpell result: %s', castResult)
    return castResult
end

-- ─── CastAA ───────────────────────────────────────────────────────────────────

-- Mirrors CastAA (kissassist.mac:2639-2705).
-- Banestrike race/distance/combat guard; /alt act ID; poll until AA consumed or
-- cast window clears. Bards queue the AA through MQ2Medley.
local function castAA(whatAA, sentFrom)

    if mq.TLO.Me.Invis() and sentFrom ~= 'SingleHeal' and sentFrom ~= 'GroupHeal'
            and sentFrom ~= 'Buffs' and sentFrom ~= 'buffs-nomem' then
        return 'CAST_CANCELLED'
    end

    -- Bard: queue ALL AAs (instant and cast-time) through MQ2Medley. A raw /alt act
    -- for an instant AA collides with the mid-cast song ("You can't use that command
    -- while casting") every tick; queuing interleaves it into the song rotation
    -- cleanly. Gate on readiness so a cooling-down AA isn't queued, and let combatCast
    -- set a slot timer on the returned CAST_SUCCESS so it isn't re-queued per tick.
    if state.session.iAmABard and _bard then
        -- castWhat sends a bard here even with the AA on cooldown. Check before the
        -- direct path too: otherwise it stops the medley, the wait below sees "not
        -- ready, not casting" and reports CAST_SUCCESS (e.g. a |Endgroup Rallying
        -- Call re-"cast" every pass, stopping and restarting the medley each time).
        if not mq.TLO.Me.AltAbilityReady(whatAA)() then return 'CAST_RECOVER' end
        if BARD_DIRECT_CAST[sentFrom] then
            _bard.pauseMedley()  -- fall through to direct /alt act; castWhat resumes
        else
            local urgent = BARD_URGENT[sentFrom] or false
            utils.debug('cast', 'CastAA (bard queue): %s', whatAA)
            return _bard.queueCast(whatAA, urgent, urgent)
        end
    end

    local aaID    = mq.TLO.Me.AltAbility(whatAA).ID() or 0
    local castTime = mq.TLO.Me.AltAbility(whatAA).Spell.CastTime() or 0

    if not mq.TLO.Me.Mount.ID() and mq.TLO.Me.Sitting() then
        mq.cmd('/stand')
        local t = os.clock() + 0.5
        while os.clock() < t and mq.TLO.Me.Sitting() do mq.delay(50) end
    end

    if (mq.TLO.Me.Casting.ID() or 0) ~= 0 then return 'CAST_NO_RESULT' end
    state.cast.castReturn = 'CAST_SUCCESS'
    mq.cmdf('/alt act %d', aaID)
    utils.debug('cast', 'CastAA: /alt act %d (%s)', aaID, whatAA)

    -- Wait for casting window to open when the AA has a cast time
    if castTime > 0 then
        local tw = os.clock() + 0.5
        while os.clock() < tw and not mq.TLO.Window('CastingWindow').Open() do
            mq.delay(50)
        end
    end

    local castResult = 'CAST_SUCCESS'
    local timeout    = os.clock() + 30
    while os.clock() < timeout do
        mq.delay(100)
        if Avoid.tick() then return 'CAST_CANCELLED' end
        if pullHasAggro(sentFrom) then
            return 'CAST_SUCCESS'
        end
        local casting = (mq.TLO.Me.Casting.ID() or 0) ~= 0
        -- CastingInterruptOn: interrupt for higher-priority cast (mac:2895). Only during
        -- the cast: an instant AA has already gone off.
        if casting and shouldInterrupt(sentFrom) then
            mq.cmd('/stopcast')
            return 'CAST_CANCELLED'
        end
        local aaReady = mq.TLO.Me.AltAbilityReady(whatAA)()
        -- AA consumed and cast window clear → success
        if not aaReady and not casting then
            castResult = 'CAST_SUCCESS'
            break
        end
        -- Cast window closed but AA still ready → something else ended it
        if not casting then
            castResult = state.cast.castReturn
            break
        end
    end

    mq.delay(100)   -- let final cast-result event settle
    Events.doCastEvents()
    if castResult == 'CAST_SUCCESS' and LANDED_NO_EFFECT[state.cast.castReturn] then
        castResult = state.cast.castReturn
    end

    utils.debug('cast', 'CastAA result: %s', castResult)
    return castResult
end

-- ─── CastDisc ─────────────────────────────────────────────────────────────────

-- Mirrors CastDisc (kissassist.mac:2761-2803).
-- Skips if a self-targeted duration disc is already active. Uses /disc ID on live
-- MQ (MacroQuest.Build != 4) or /disc name on emu.
local function castDisc(whatDisc, sentFrom)
    if mq.TLO.Me.Invis() and sentFrom ~= 'SingleHeal' and sentFrom ~= 'GroupHeal'
            and sentFrom ~= 'Buffs' and sentFrom ~= 'buffs-nomem' then
        return 'CAST_CANCELLED'
    end

    -- Only cast if: no duration, OR (self-target + no active disc), OR non-self target, OR has DurationWindow
    local hasDuration = (mq.TLO.Spell(whatDisc).Duration.TotalSeconds() or 0) > 0
    local targetType  = mq.TLO.Spell(whatDisc).TargetType() or ''
    local isSelf      = targetType == 'Self'
    local activeDisc  = (mq.TLO.Me.ActiveDisc.ID() or 0) ~= 0
    local durWindow   = mq.TLO.Spell(whatDisc).DurationWindow() or false
    local shouldCast  = not hasDuration
                     or (hasDuration and isSelf and not activeDisc)
                     or not isSelf
                     or durWindow
    if not shouldCast then
        utils.debug('cast', 'CastDisc skip - active self-disc: %s', whatDisc)
        return 'CAST_SUCCESS'
    end

    -- Bard: fire the disc once if ready, then return. Bards sing continuously, so the
    -- retry loop below would re-issue /disc while a song is mid-cast and spam
    -- "You can't use that command while casting". Pause the medley, fire once, resume —
    -- mirrors the instant-ability bard handling in castAA/castItem and the .mac's CastBardCheck.
    ---@diagnostic disable-next-line: undefined-field
    local isEmu = (mq.TLO.MacroQuest.Build() or 0) == 4

    if state.session.iAmABard and _bard then
        if mq.TLO.Me.CombatAbilityReady(whatDisc)() then
            _bard.pauseMedley()
            if isEmu then
                mq.cmdf('/disc "%s"', whatDisc)
            else
                local ranked = mq.TLO.Me.CombatAbility(whatDisc)() or whatDisc
                local discID = mq.TLO.Me.CombatAbility(ranked).ID() or 0
                mq.cmdf('/disc %d', discID)
            end
            utils.debug('cast', 'CastDisc (bard): /disc %s', whatDisc)
            mq.delay(1000, function() return not mq.TLO.Me.CombatAbilityReady(whatDisc)() end)
            _bard.resumeMedley()
            -- Not in the mac (CastDisc always reports success): a disc still ready
            -- didn't fire (e.g. an offensive disc on a friendly target), so a
            -- caller that prints on success doesn't print every pass.
            if not isEmu and mq.TLO.Me.CombatAbilityReady(whatDisc)() then
                utils.debug('cast', 'CastDisc (bard): %s did not fire', whatDisc)
                return 'CAST_NO_RESULT'
            end
        end
        return 'CAST_SUCCESS'
    end

    -- Determine how long to retry (mirrors .mac's WaitTimerCD timer)
    ---@diagnostic disable-next-line: undefined-field
    local recast  = mq.TLO.Spell(whatDisc).RecastTime.TotalSeconds() or 0
    local waitSec = 1.0
    if recast > 0 then
        waitSec = recast < 3 and recast or 3.0
    end

    local timeout = os.clock() + waitSec
    -- Not in the mac: stop trying once the game says another disc is running.
    Events.doCastEvents()
    state.cast.discInUse = false

    while mq.TLO.Me.CombatAbilityReady(whatDisc)() and os.clock() < timeout do
        if (mq.TLO.Me.Casting.ID() or 0) ~= 0 then return 'CAST_NO_RESULT' end
        if not isEmu then
            local ranked = mq.TLO.Me.CombatAbility(whatDisc)() or whatDisc
            local discID = mq.TLO.Me.CombatAbility(ranked).ID() or 0
            mq.cmdf('/disc %d', discID)
        else
            mq.cmdf('/disc "%s"', whatDisc)
        end
        utils.debug('cast', 'CastDisc: /disc %s', whatDisc)
        mq.delay(100)

        -- Emu: CombatAbilityReady always true for timeless discs — break after one attempt
        if isEmu then
            ---@diagnostic disable-next-line: undefined-field
            local recastID = mq.TLO.Spell(whatDisc).RecastTimerID() or -1
            if recastID == -1 then break end
        end

        -- Wait for disc to fire (up to 1s)
        if not isEmu and (mq.TLO.Spell(whatDisc).MyCastTime() or 0) > 0 then
            local castTimeout = os.clock() + 2.0
            while os.clock() < castTimeout do
                mq.delay(100)
                if Avoid.tick() then return 'CAST_CANCELLED' end
                if (mq.TLO.Me.Casting.ID() or 0) == 0 then break end
            end
        end

        local t = os.clock() + 1.0
        while os.clock() < t and mq.TLO.Me.CombatAbilityReady(whatDisc)() do
            mq.delay(50)
            Events.doCastEvents()
            if state.cast.discInUse then break end
        end
        if state.cast.discInUse then break end
    end

    -- Not in the mac: still ready after the retries means it never fired.
    if not isEmu and mq.TLO.Me.CombatAbilityReady(whatDisc)() then
        utils.debug('cast', 'CastDisc result: CAST_NO_RESULT, %s did not fire', whatDisc)
        return 'CAST_NO_RESULT'
    end
    utils.debug('cast', 'CastDisc result: CAST_SUCCESS (%s)', whatDisc)
    return 'CAST_SUCCESS'
end

-- ─── CastItem ─────────────────────────────────────────────────────────────────

-- Mirrors CastItem (kissassist.mac:2709-2757).
-- Prestige/subscription guard; /useitem; polls CastingWindow if item has cast time.
-- Returns SUCCESS when item goes on cooldown or summoned item is consumed.
local function castItem(whatItem, sentFrom)
    -- Block prestige items for non-gold accounts
    local sub = mq.TLO.Me.Subscription() or ''
    ---@diagnostic disable-next-line: undefined-field
    local isPrestige = mq.TLO.FindItem('=' .. whatItem).Prestige()
    if sub:lower() ~= 'gold' and isPrestige then
        return 'CAST_NO_RESULT'
    end

    if mq.TLO.Me.Invis() and sentFrom ~= 'SingleHeal' and sentFrom ~= 'GroupHeal'
            and sentFrom ~= 'Buffs' and sentFrom ~= 'buffs-nomem' then
        return 'CAST_CANCELLED'
    end

    -- Bard: interleave the clicky into the medley via /medley queue instead of stopping the
    -- song rotation. MQ2Medley supports queuing items (see cmd-medley.md) and fires them on the
    -- target without the stop/reload gap that /medley stop + /useitem incurs. Queue every clicky
    -- (not just cast-time ones): equipped clickies read CastTime as 0 because FindItem can't see
    -- them, and a direct /useitem on those collides with the active song. Always return
    -- CAST_SUCCESS so combatCast sets a slot timer and avoids per-tick spam.
    if state.session.iAmABard and _bard then
        if not mq.TLO.Me.ItemReady('=' .. whatItem)() then return 'CAST_RECOVER' end
        if BARD_DIRECT_CAST[sentFrom] then
            _bard.pauseMedley()  -- fall through to direct /useitem; castWhat resumes
        else
            local tID    = mq.TLO.Target.ID() or 0
            local urgent = BARD_URGENT[sentFrom] or false
            utils.debug('cast', 'CastItem (bard queue): "%s" -targetid|%d', whatItem, tID)
            return _bard.queueCast(whatItem, urgent, urgent, tID)
        end
    end

    ---@diagnostic disable-next-line: undefined-field
    local _castTimeObj = mq.TLO.FindItem('=' .. whatItem).Clicky.CastTime
    local castTime = (_castTimeObj and _castTimeObj.TotalSeconds and _castTimeObj.TotalSeconds()) or 0

    if not mq.TLO.Me.Mount.ID() and mq.TLO.Me.Sitting() then
        mq.cmd('/stand')
        local t = os.clock() + 0.5
        while os.clock() < t and mq.TLO.Me.Sitting() do mq.delay(50) end
    end

    state.cast.castReturn = 'CAST_SUCCESS'
    mq.cmdf('/useitem "%s"', whatItem)
    utils.debug('cast', 'CastItem: /useitem "%s" (castTime=%.2f)', whatItem, castTime)

    if castTime > 0 then
        -- Wait for casting window
        local tw = os.clock() + 0.5
        while os.clock() < tw and not mq.TLO.Window('CastingWindow').Open() do
            mq.delay(50)
        end
        -- Poll while casting
        local timeout = os.clock() + 30
        while os.clock() < timeout do
            mq.delay(100)
            if Avoid.tick() then return 'CAST_CANCELLED' end
            if pullHasAggro(sentFrom) then
                return 'CAST_SUCCESS'
            end
            if (mq.TLO.Me.Casting.ID() or 0) == 0
                    or not mq.TLO.Window('CastingWindow').Open() then
                break
            end
        end
    else
        -- castTime=0 because FindItem can't see equipped items (e.g. charm slot clickies).
        -- Poll up to 500ms for the cast to start (EQ client needs a frame or two after /useitem).
        local castDetected = false
        local detectEnd = os.clock() + 0.5
        while os.clock() < detectEnd do
            mq.delay(50)
            if mq.TLO.Window('CastingWindow').Open()
               or (mq.TLO.Me.Casting.ID() or 0) ~= 0 then
                castDetected = true
                break
            end
        end
        -- If a cast started, wait for it to complete before returning.
        if castDetected then
            local timeout = os.clock() + 30
            while os.clock() < timeout do
                mq.delay(100)
                if Avoid.tick() then return 'CAST_CANCELLED' end
                if not mq.TLO.Window('CastingWindow').Open()
                        and (mq.TLO.Me.Casting.ID() or 0) == 0 then
                    break
                end
            end
        end
    end

    mq.delay(100)   -- let final cast-result event settle
    Events.doCastEvents()
    local castResult = state.cast.castReturn

    -- SUCCESS if item went on cooldown OR summoned item was consumed, unless the
    -- target reported immune/resisted/did not take hold
    local itemReady  = mq.TLO.Me.ItemReady('=' .. whatItem)()
    local itemExists = (mq.TLO.FindItem('=' .. whatItem).ID() or 0) ~= 0
    if (not itemReady or not itemExists) and not LANDED_NO_EFFECT[castResult] then
        castResult = 'CAST_SUCCESS'
    end

    utils.debug('cast', 'CastItem result: %s', castResult)
    return castResult
end

Methods.castTarget  = castTarget
Methods.castCommand = castCommand
Methods.castSkill   = castSkill
Methods.castSpell   = castSpell
Methods.castAA      = castAA
Methods.castDisc    = castDisc
Methods.castItem    = castItem

return Methods
