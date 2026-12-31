-- Casting engine — CastTarget, CastCommand, CastSkill primitives (Step 3.1).
-- CastSpell/CastAA/CastDisc/CastItem added in Steps 3.2-3.3.
-- CastMem/CastReMem/CastMemSpell added in Step 3.4.
-- CastWhat dispatcher completed in Step 3.5.
local mq      = require('mq')
local Helpers = require('modules.core.helpers')

local Cast = {}

local Config = require('modules.core.config')
local Events = require('modules.control.events')
local Avoid = require('modules.movement.avoid')
local state, utils, _bard, _cond

-- Outcomes reported by a chat message after the cast itself completed. Casts that
-- otherwise judge success by cooldown (AA, item) take these over CAST_SUCCESS.
local LANDED_NO_EFFECT = { CAST_IMMUNE = true, CAST_RESISTED = true, CAST_TAKEHOLD = true }

-- sentFrom values that require immediate interrupt + blocking wait in queueCast.
local BARD_URGENT = {
    SingleHeal=true, GroupHeal=true, Cure=true,
    BreakMez=true,
}

-- Bard mez casts. These go direct (BARD_DIRECT_CAST), not through the queue: a
-- queued song reports CAST_SUCCESS once it starts, so a resist or immune never
-- came back to mezMobs, and the melee medley resumed on the add just mezzed
-- (mac:7501-7502 CastBardCheck 0, "Mob to mez was getting DOTed"). castWhat
-- then targets the kill target again before the medley resumes (mac:7569).
local BARD_MEZ = { Mez=true, MezMobs=true }

-- sentFrom values for out-of-combat buff/support casts. Bards must NOT queue these:
-- the MQ2Medley once-queue only fires while a medley is actively cycling, so a queued
-- buff can sit unfired (or land late) while checkBuffs re-queues it every loop ("Adding
-- to once queue" spam with nothing landing). Instead pause the medley, cast directly,
-- and let castWhat's resumeMedley restart it — works whether or not a medley is running.
local BARD_DIRECT_CAST = {
    Buffs=true, ['buffs-nomem']=true, BuffOnce=true, CheckAura=true,
    Regenother=true, CheckEndurance=true, CastMount=true, CastMana=true,
    Mana=true, Pet=true, ['Pet-nomem']=true,
    Mez=true, MezMobs=true,
    -- Bard charm: direct too, for the same reason as mez (a queued song reported
    -- CAST_SUCCESS once it started, so a resist or immune never reached Charm.cast) (#390)
    CharmMobs=true,
}

-- sentFrom values (lowercase) that shouldInterrupt never stops. The mac stops only DPS
-- for a heal (mac:3266); the port also stops buffs and the like, but not these.
local NEVER_INTERRUPT = {
    singleheal=true, groupheal=true, heal=true, cure=true,
    mez=true, mezmobs=true, breakmez=true, charmmobs=true, charmmezdebuff=true, mezdebuff=true,
    rezcheck=true, rezchecka=true, rezcheckg=true, rezcheckx=true, ['summoncorpse-nomem']=true,
    groupescape=true, pull=true,
}

-- sentFrom values (lowercase) cancelled when the mob dies or the MA needs a heal (mac:2872).
local DPS_SENTFROM = { dps=true, burn=true, gom=true }

function Cast.init(s, u)
    state = s
    utils = u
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

-- Remember the spells in the misc gems, which castReMem puts back after a buff or
-- heal used the gem. Not part of loadSettings: during a swap it would record that spell.
-- oldGem, oldGemLW (a config reload): only a gem that changed is remembered again.
function Cast.rememberMiscGems(oldGem, oldGemLW)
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

-- Wire Bard module after Bard.init; called from init.lua (Step 8.7).
function Cast.setBard(bard)
    _bard = bard
end

-- Wire Cond module after Cond.init; called from init.lua (Step 11.3).
function Cast.setCond(cond)
    _cond = cond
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

-- Forward declaration — castMemSpell is defined later in this file.
local castMemSpell

-- True only when the character actually has heals for others configured. Life taps
-- ('tap' entries) don't count: they only heal the caster. Guards the
-- heal-driven DPS abort/interrupt: with HealsOn set but an empty heal array,
-- singleHealPoint(MA) defaults to 99 (healing.lua:95-96), so DPS would abort
-- every time the MA dropped below 70% to make room for a heal that never exists.
local function haveHeals()
    if (state.heal.healsOn or 0) == 0 then return false end
    if #(state.heal.groupHealArray or {}) > 0 then return true end
    for _, slot in ipairs(state.heal.healsArray or {}) do
        local tag = ((slot.name or ''):match('^[^|]+|[^|]+|([^|]*)') or ''):lower()
        if not tag:find('tap', 1, true) then return true end
    end
    return false
end

-- True for a living spawn below healAt percent. A dead player who hasn't released still
-- has a spawn, at 0%: that one needs a rez, not a heal.
local function needsHeal(spawn, healAt)
    return (spawn.PctHPs() or 100) < healAt and not spawn.Dead() and not spawn.Hovering()
end

-- True when a DPS/burn cast should stop because the MA needs a heal (mac:3267).
-- Never when I'm the MA: a tank would cancel its own life taps while hurt.
function Cast.maNeedsHeal()
    if state.session.iAmMA or not haveHeals() then return false end
    local cls = (mq.TLO.Me.Class.ShortName() or ''):lower()
    if cls == 'nec' or cls == 'mag' then return false end
    local maName = state.session.mainAssist or ''
    if maName == '' then return false end
    local healAt = math.min(state.heal.singleHealPointMA or 70, 70)
    return needsHeal(mq.TLO.Spawn('=' .. maName), healAt)
end

-- ─── CastingInterruptOn ───────────────────────────────────────────────────────

-- Mirrors mac:2895 CastingInterruptOn bitmask check.
-- Returns true when the currently-casting sentFrom context should be aborted
-- because a higher-priority action is waiting. Only checks cheap State fields
-- that are already maintained by the main loop — no SpawnCount scans.
-- Bitmask values: 2=buffs 4=heals 8=dps 16=mez 32=cure (62 = all)
local function shouldInterrupt(sentFrom)
    local cio = state.cast.castingInterruptOn or 0
    if cio == 0 then return false end
    if NEVER_INTERRUPT[(sentFrom or ''):lower()] then return false end
    -- Heal needed (bit value 4)
    if bit32.band(cio, 4) ~= 0 and haveHeals() then
        local cls = (mq.TLO.Me.Class.ShortName() or ''):lower()
        if cls ~= 'nec' and cls ~= 'mag' then
            local maName   = state.session.mainAssist or ''
            local healFloor = math.min(state.heal.singleHealPointMA or 70, 70)
            if maName ~= '' and needsHeal(mq.TLO.Spawn('=' .. maName), healFloor) then
                return true
            end
            local watchPct = state.heal.groupWatchPct or 20
            for i = 0, (mq.TLO.Group.Members() or 0) do
                local m = mq.TLO.Group.Member(i)
                if m and needsHeal(m, watchPct) then return true end
            end
        end
    end
    -- Cure needed (bit value 32)
    if bit32.band(cio, 32) ~= 0 and state.heal.needCuring then
        return true
    end
    -- Mez broke (bit value 16)
    if bit32.band(cio, 16) ~= 0 and state.mez.broke then
        return true
    end
    return false
end

-- The mob on me when it's within 200, else nil. aggroTargetID only changes between casts;
-- the mac's is a live look at the Auto Hater slot (mac:16242), so look there too.
local function mobNear()
    local id   = tonumber(state.combat.aggroTargetID) or 0
    local slot = state.combat.xTSlot or 0
    if id == 0 and slot > 0 then id = mq.TLO.Me.XTarget(slot).ID() or 0 end
    if id ~= 0 and (mq.TLO.Spawn(id).Distance() or 999) < 200 then return id end
    return nil
end

-- Why a heal or buff cast isn't needed any more or can't land, else nil (mac:3231
-- CastInteruptHeals, mac:3286 CastInteruptBuffs). Checks the one the spell is cast on,
-- not the current target as the mac does: a new target doesn't change where it lands.
-- mobBefore: the mob on me when the cast started, which doesn't stop it.
local BUFFS_INTERRUPT = { buffs=true, ['buffs-nomem']=true, regenother=true }
local function noLongerUseful(spellName, sentFrom, whatID, mobBefore)
    local cio  = state.cast.castingInterruptOn or 0
    local from = (sentFrom or ''):lower()
    local id   = tonumber(whatID) or 0
    if id == 0 then return nil end
    if from == 'singleheal' and bit32.band(cio, 4) ~= 0 then
        -- castHealPct: the heal entry's HP%. An entry at 65 or lower is an emergency heal:
        -- it goes on until the target is full. Promised heals land later, so they go on.
        local healAt = state.heal.castHealPct or 0
        local spawn  = mq.TLO.Spawn('id ' .. id)
        if healAt == 0 or spawn.Type() == 'NPC' or spellName:lower():find('promised', 1, true) then return nil end
        local pct = spawn.PctHPs() or 0
        if pct > (healAt > 65 and healAt or 98) then return string.format('target is at %d%% health', pct) end
    elseif BUFFS_INTERRUPT[from] and bit32.band(cio, 2) ~= 0 then
        local spell = mq.TLO.Spell(spellName)
        local range = math.max(tonumber(spell.MyRange()) or tonumber(spell.Range()) or 0, tonumber(spell.AERange()) or 0)
        if range == 0 then return nil end
        if mq.TLO.Me.Invis() then return 'I am invisible' end
        local spawn = mq.TLO.Spawn('id ' .. id)
        if (spawn.ID() or 0) == 0 or spawn.Type() == 'Corpse' or spawn.Dead() or spawn.Hovering() then
            return 'target is dead or gone'
        end
        if (spawn.Distance() or 0) > range then return 'target is out of range' end
        local mob = mobNear()
        if mob and mob ~= mobBefore then return 'a mob is attacking' end
    end
    return nil
end

-- True when a pull cast can stop early because the pull already drew aggro
-- (mac: ${sentFrom.Find[pull]} && ${PullAggroTargetID}). MQ string compares are
-- case-insensitive and Pull passes 'Pull', so lowercase before matching.
local function pullHasAggro(sentFrom)
    return (sentFrom or ''):lower():find('pull', 1, true) ~= nil
        and utils.pullAggroID() > 0
end

-- True when two spell names are the same spell, rank ignored ("Slumber of the
-- Diabo Rk. II" and "Slumber of the Diabo"). Case-insensitive, like MQ compares.
function Cast.sameSpell(a, b)
    local function base(n)
        return ((n or ''):gsub('%s+Rk%.%s*%w+$', '')):lower()
    end
    local x, y = base(a), base(b)
    return x ~= '' and x == y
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
        end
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

-- ─── CastMemSpell ─────────────────────────────────────────────────────────────

-- Mirrors CastMemSpell (kissassist.mac:3177-3227).
-- Low-level /memspell gemNum "spell" with cursor cleanup and already-memed guard.
-- forceIt > 0: unmem from that slot first (used by CastReMem for LW spell restore).
castMemSpell = function(spellToMem, gemNum, forceIt)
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

-- ─── Public API ───────────────────────────────────────────────────────────────

Cast.castTarget   = castTarget
Cast.castCommand  = castCommand
Cast.castSkill    = castSkill
Cast.castSpell    = castSpell
Cast.castAA       = castAA
Cast.castDisc     = castDisc
Cast.castItem     = castItem
Cast.castMemSpell = castMemSpell
Cast.castMem      = castMem
Cast.castReMem    = castReMem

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

-- ─── DPS Stacking Check ───────────────────────────────────────────────────────

-- Mirrors CastDPSSpellCheck (kissassist.mac:2919).
-- Returns true if spellName (or its SPA-470 trigger) is already on the current
-- target and was cast by me — prevents re-casting active DoTs.
local function castDPSSpellCheck(spellName)
    local myName = mq.TLO.Me.CleanName() or ''
    local tgt    = mq.TLO.Target
    if (tgt.Buff(spellName).ID() or 0) ~= 0
            and (tgt.Buff(spellName).Caster() or '') == myName then
        return true
    end
    if mq.TLO.Spell(spellName).HasSPA(470)() then
        local numFX = mq.TLO.Spell(spellName).NumEffects() or 0
        for k = 1, numFX do
            if (mq.TLO.Spell(spellName).Attrib(k)() or 0) == 470 then
                local trigName = mq.TLO.Spell(spellName).Trigger(k).Name() or ''
                if trigName ~= ''
                        and (tgt.Buff(trigName).ID() or 0) ~= 0
                        and (tgt.Buff(trigName).Caster() or '') == myName then
                    return true
                end
            end
        end
    end
    return false
end

-- ─── Mash Buttons ─────────────────────────────────────────────────────────────

-- Manual target mode: the player owns target selection. Sync myTargetID to the
-- live NPC they currently have targeted so DPS/mash/debuff/melee follow the
-- player's pick instead of re-locking onto the script's tracked mob. Returns true
-- when manual mode is active, so callers can skip their own re-lock.
local function syncManualTarget()
    if not state.combat.manualTargetMode then return false end
    local tID   = mq.TLO.Target.ID() or 0
    local tType = (mq.TLO.Target.Type() or ''):lower()
    if tID ~= 0 and tType ~= 'corpse' and tType ~= 'pc' and tType ~= 'mercenary' then
        state.combat.myTargetID   = tID
        state.combat.myTargetName = mq.TLO.Target.CleanName() or ''
    end
    return true
end

-- Mirrors MashButtons (kissassist.mac:1973).
-- Iterates MashArray and fires any ready instant-cast AA/disc/item/skill each tick.
-- With TargetSwitchingOn, an MA whose target differs from MyTargetID adopts it
-- (mac:1979-1980 CombatTargetCheck 1); otherwise retarget MyTargetID.
local function mashButtons()
    if not state.combat.dpsOn then return end
    -- Bards: Casting.ID stays non-zero while songs play — same gate as cast.lua:201.
    if not state.session.iAmABard and (mq.TLO.Me.Casting.ID() or 0) ~= 0 then return end
    local meState = mq.TLO.Me.State() or ''
    if meState ~= 'STAND' and meState ~= 'MOUNT' then return end

    if syncManualTarget() then  -- luacheck: ignore 542 (Manual Target Swapping: the player's pick wins)
    elseif state.combat.targetSwitchingOn then
        local tID = mq.TLO.Target.ID() or 0
        if state.session.iAmMA and tID ~= 0 and tID ~= state.combat.myTargetID then
            require('modules.combat').combatTargetCheck(1)
        end
    elseif (mq.TLO.Target.ID() or 0) ~= state.combat.myTargetID then
        mq.cmdf('/squelch /target id %d', state.combat.myTargetID)
        local t = os.clock() + 0.5
        while os.clock() < t do
            if mq.TLO.Target.ID() == state.combat.myTargetID then break end
            mq.delay(50)
        end
    end

    local mashArr = state.arrays.mashArray
    for i = 1, #mashArr do
        if not state.session.iAmABard and (mq.TLO.Me.Casting.ID() or 0) ~= 0 then return end
        local entry = mashArr[i]
        if not entry or entry == 'null' then return end
        local name = entry:match('^([^|]+)') or entry
        if name == '' or name == 'null' then return end
        if (mq.TLO.Target.ID() or 0) == 0 then return end
        if (mq.TLO.Target.Type() or ''):lower() == 'corpse' then return end
        -- Condition guard
        if _cond then
            local cp = entry:find('|cond', 1, true)
            if cp then
                local condNo = tonumber(entry:lower():match('|cond(%d+)')) or 0
                if condNo > 0 and not _cond.eval(condNo) then goto next_mash end
            end
        end
        name = Config.expandName(name)
        if name == '' then goto next_mash end
        -- Bard: never issue raw /useitem|/alt act|/disc|/doability here — a song is
        -- almost always mid-cast, so the client rejects them with "You can't use that
        -- command while casting" every tick. Route through castWhat, which queues
        -- items/AAs/spells via MQ2Medley and pause/resumes discs (same as the DPS
        -- rotation). The bard-exempt casting gate above lets us reach this point.
        if state.session.iAmABard and _bard then
            Cast.castWhat(name, mq.TLO.Target.ID() or 0, 'mash')
            goto next_mash
        end
        -- Me.CombatAbility* need the exact ranked name (Grisly Blade -> Grisly Blade Rk. II).
        local discName = utils.resolveCastRank(name)
        if (mq.TLO.FindItem('=' .. name).ID() or 0) ~= 0 and mq.TLO.Me.ItemReady(name)() then
            mq.cmd('/useitem "' .. name .. '"')
            mq.delay(100)
            mq.cmd('/echo ## Mashing >> ' .. name .. ' <<')
        elseif (mq.TLO.Me.AltAbility(name).ID() or 0) ~= 0
                and mq.TLO.Me.AltAbilityReady(name)()
                and (mq.TLO.Me.AltAbility(name).Type() or 0) ~= 5
                and name:lower() ~= 'twincast' then
            mq.cmdf('/squelch /alt act %d', mq.TLO.Me.AltAbility(name).ID() or 0)
            mq.delay(100)
            if not mq.TLO.Me.AltAbilityReady(name)() then
                mq.cmd('/echo ## Mashing >> ' .. name .. ' <<')
            end
        -- No CombatAbilityTimer check (mac:1998 has one): it reads "0" when the disc is
        -- ready, which is true in Lua, and CombatAbilityReady already covers it.
        elseif mq.TLO.Me.CombatAbility(discName)() ~= nil
                and mq.TLO.Me.CombatAbilityReady(discName)()
                and (mq.TLO.Spell(discName).EnduranceCost() or 0) < (mq.TLO.Me.CurrentEndurance() or 0) then
            ---@diagnostic disable-next-line: undefined-field
            local isEmu = (mq.TLO.MacroQuest.Build() or 0) == 4
            if not isEmu then
                local ranked = mq.TLO.Me.CombatAbility(discName)() or discName
                mq.cmdf('/squelch /disc %d', mq.TLO.Me.CombatAbility(ranked).ID() or 0)
            else
                mq.cmdf('/squelch /disc "%s"', discName)
            end
            mq.delay(100)
            if not mq.TLO.Me.CombatAbilityReady(discName)() then
                mq.cmd('/echo ## Mashing >> ' .. name .. ' <<')
            end
        elseif (mq.TLO.Me.Skill(name)() or 0) > 0 and mq.TLO.Me.AbilityReady(name)() then
            mq.cmdf('/squelch /doability "%s"', name)
            mq.delay(100)
            if not mq.TLO.Me.AbilityReady(name)() then
                mq.cmd('/echo ## Mashing >> ' .. name .. ' <<')
            end
        elseif name:find('command:', 1, true) then
            mq.cmdf('/docommand %s', name:sub(9))
            mq.cmd('/echo ## Mashing >> ' .. name .. ' <<')
        end
        ::next_mash::
    end
end

local function hasWeave()
    local w = state.arrays.weaveArray[1]
    return w ~= nil and w ~= 'null'
end

-- Mirrors CastWeave (kissassist.mac:3004). Fires the first ready |weave entry
-- (AA, item or disc; spells are excluded because this runs during the spell global
-- cooldown) at tarID. Returns true when one was cast.
-- The mac's CombatTargetCheck on a target switch is simplified to using the
-- current myTargetID, like mashButtons.
function Cast.castWeave(tarID)
    local meState = mq.TLO.Me.State() or ''
    if meState ~= 'STAND' and meState ~= 'MOUNT' then return false end
    -- mac: DPSWeaveDelay timer starts at sub entry and is waited out after a cast.
    local delayEnd = os.clock() + 0.2
    local weaveArr = state.arrays.weaveArray
    for i = 1, #weaveArr do
        local entry = weaveArr[i]
        if not entry or entry == 'null' then return false end
        local name, atStr = entry:match('^([^|]*)|?([^|]*)')
        local at = tonumber(atStr) or 0
        -- mac:3017 — an entry without HP%, no target, or a corpse ends the pass.
        if at == 0 or not tarID or tarID == 0 then return false end
        local spawn = mq.TLO.Spawn('id ' .. tarID)
        if (spawn.ID() or 0) == 0 or (spawn.Type() or ''):lower() == 'corpse' then return false end
        -- mac:3018 — DPSOn==1 respects each entry's HP%; DPSOn==2 ignores it.
        if state.combat.dpsOn and not state.combat.dpsOnOoc and at < (spawn.PctHPs() or 0) then
            goto next_weave
        end
        do
            local condNo = tonumber(entry:lower():match('|cond(%d+)')) or 0
            if condNo > 0 and _cond and not _cond.eval(condNo) then goto next_weave end
            if name:find('%$%{') then
                name = mq.parse(name)
                if name == 'NULL' or name == '' then goto next_weave end
            end
            local discName = utils.resolveCastRank(name)
            if mq.TLO.Me.AltAbilityReady(name)() or mq.TLO.Me.ItemReady(name)()
                    or mq.TLO.Me.CombatAbilityReady(discName)() then
                local result = Cast.castWhat(name, tarID, 'weave')
                while os.clock() < delayEnd do
                    mq.doevents()
                    mq.delay(10)
                end
                if result == 'CAST_SUCCESS' then
                    printf('-- Weaving: %s', name)
                    return true
                end
            end
        end
        ::next_weave::
    end
    return false
end

-- ─── Combat Cast (DPS Rotation) ───────────────────────────────────────────────

-- Mirrors CombatCast (kissassist.mac:1616).
-- Compute per-slot timer expiry after a successful cast (mac ABTimer/DPSTimer logic).
-- daMod: optional modifier string from INI entry (e.g. '+0', '-30', '300').
--   '+N'/'-N' → timer = baseDuration + N seconds
--   plain 'N'  → timer = N seconds (fixed; mac:1807-1810)
-- Returns an os.clock() timestamp; 0 means no timer applies.
local function setSlotTimer(spellName, tType, daMod)
    -- 'once' / 'maonce' target types: suppress for 5 minutes (mac:1778-1779)
    if tType == 'once' or tType == 'maonce' then
        return os.clock() + 300
    end

    local function applyMod(baseDur)
        return Helpers.applyDAMod(baseDur, daMod)
    end

    -- Item: use buff duration; fall back to clicky reuse time for instant clickies (mac:1781-1782)
    local item = mq.TLO.FindItem('=' .. spellName)
    if item and (item.ID() or 0) ~= 0 then
        local dur = applyMod(item.Spell.Duration.TotalSeconds() or 0)
        if dur == 0 then
            -- Instant clicky with no buff — gate by remaining reuse time so slot isn't polled every tick.
            -- TimerReady() returns tenths of a second remaining until the item is usable.
            local reuse = (item.TimerReady() or 0) / 10
            dur = applyMod(reuse)
        end
        return dur > 0 and os.clock() + dur or 0
    end
    -- AA: use AA spell duration, then trigger duration (mac:1817-1830)
    local aa = mq.TLO.Me.AltAbility(spellName)
    if aa and (aa.ID() or 0) ~= 0 then
        ---@diagnostic disable-next-line: undefined-field
        local dur = aa.Spell.MyDuration.TotalSeconds() or 0
        ---@diagnostic disable-next-line: undefined-field
        -- Trigger needs an index in Lua (mac's ${...Spell.Trigger} means Trigger[1])
        if dur == 0 then dur = aa.Spell.Trigger(1).MyDuration.TotalSeconds() or 0 end
        dur = applyMod(dur)
        return dur > 0 and os.clock() + dur or 0
    end
    -- Spell (book or disc): use MyDuration (mac:1790-1814)
    local dur = applyMod(mq.TLO.Spell(spellName).MyDuration.TotalSeconds() or 0)
    return dur > 0 and os.clock() + dur or 0
end

-- Iterates the DPS array (starting after debuff slots), casts each ready spell/AA/disc,
-- weaves |weave entries during the spell global cooldown (castWeave), then calls
-- mashButtons. Returns 'tcnc' if a cast signals no-combat restart.
function Cast.combatCast()
    utils.debug('cast', 'combatCast enter')
    -- Don't attempt to cast while dead or hovering as a corpse ("too distracted").
    if state.session.iAmDead or mq.TLO.Me.Hovering() then return end
    -- Bards: Casting.ID stays non-zero while songs play — same gate as cast.lua:201.
    if not state.session.iAmABard and (mq.TLO.Me.Casting.ID() or 0) ~= 0 then return end

    -- Manual target mode: adopt the player's current target before the DPS loop
    -- and mashButtons run, so casting follows the player's pick (no snap-back).
    syncManualTarget()

    local dpsArr = state.combat.dpsArray

    -- If nothing to cast in DPS slots, still run mash
    if #dpsArr == 0 then
        mashButtons()
        return
    end

    local myID = state.combat.myTargetID
    if (mq.TLO.Target.ID() or 0) ~= 0 and mq.TLO.Target.ID() ~= myID then
        if myID == 0 then return end
    end
    local weaveCheck = false
    for i = 1, #dpsArr do
      -- Entry body is a do-block so the ::next_dps:: label below sits outside its locals
      -- (Lua forbids a goto jumping into a local's scope once the label isn't last).
      do
        -- Drain all pending events before each entry (mirrors inner EventFlag while loop)
        repeat
            state.combat.eventFlag = false
            mq.doevents()
        until not state.combat.eventFlag

        myID = state.combat.myTargetID
        if (mq.TLO.Spawn('id ' .. myID).Type() or ''):lower() == 'corpse'
                or (mq.TLO.Spawn('id ' .. myID).ID() or 0) == 0
                or state.dps.paused or Avoid.running() then
            return
        end

        local slot = dpsArr[i]
        if not slot then break end
        local condNo = slot.condNo or 0
        if condNo > 0 and _cond and not _cond.eval(condNo) then goto next_dps end
        local entry = slot.name or ''
        if entry == 'null' or entry == '' then break end

        -- Skip slot if per-slot cooldown timer has not expired (mac ABTimer/DPSTimer; Step 13.1)
        if os.clock() < (state.combat.slotTimers[i] or 0) then goto next_dps end

        -- Skip weave/mash/ambush-tagged entries (handled by other subsystems)
        if entry:find('|weave', 1, true) or entry:find('|mash', 1, true)
                or entry:find('|ambush', 1, true) then
            goto next_dps
        end

        -- Parse |-delimited fields: spellName|hpThresh|targetType|opt4|opt5
        -- DAMod= can appear in part3 or part4 (mac:1674-1686).
        local parts = {}
        for part in (entry .. '|'):gmatch('([^|]*)|') do
            parts[#parts + 1] = part
        end
        local spellName   = parts[1] or ''
        if spellName:find('%$%{') then
            spellName = mq.parse(spellName)
            if spellName == 'NULL' or spellName == '' then goto next_dps end
        end
        local hpThreshStr = parts[2] or ''
        local targetType  = parts[3] or ''
        local part4       = parts[4] or ''
        local daMod       = '+0'
        if targetType:find('DAMod=', 1, true) then
            daMod      = targetType:match('DAMod=(.+)') or '+0'
            targetType = ''
        elseif part4:find('DAMod=', 1, true) then
            daMod = part4:match('DAMod=(.+)') or '+0'
        end

        if spellName == '' or spellName == 'null' then goto next_dps end

        local hpThresh = tonumber(hpThreshStr)
        -- No HP% (or 0): skip just this entry, like the mac (mac:1668 Int[Arg2] > 0).
        if not hpThresh or hpThresh <= 0 then goto next_dps end

        -- IAmMA or DPSOn off → use global AssistAt; otherwise use per-entry threshold
        local dpsAt = (state.combat.dpsOn and not state.session.iAmMA)
                      and hpThresh or state.combat.assistAt

        -- Skip entry if nothing is ready to fire
        local rankName = mq.TLO.Spell(spellName).RankName() or spellName
        local isCmd    = spellName:find('command:', 1, true) ~= nil
        if not isCmd
                and not state.session.iAmABard
                and not mq.TLO.Me.SpellReady(rankName)()
                and not mq.TLO.Me.AltAbilityReady(spellName)()
                and not mq.TLO.Me.CombatAbilityReady(rankName)()
                and not mq.TLO.Me.AbilityReady(spellName)()
                and not mq.TLO.Me.ItemReady(spellName)() then
            goto next_dps
        end

        -- Mezzed guard: non-MA only casts Utility Detrimental on mezzed targets
        if mq.TLO.Target.Mezzed.ID() and not state.session.iAmMA then
            if (mq.TLO.Spell(spellName).Category() or '') ~= 'Utility Detrimental' then
                goto next_dps
            end
        end

        -- HP% gate (mac:1727)
        local targetHP = mq.TLO.Spawn('id ' .. myID).PctHPs() or 0
        -- Lower bound: stop entire rotation when mob is near death (mac DPSSkip)
        local dpsSkip = state.combat.dpsSkip or 0
        if dpsSkip > 0 and targetHP <= dpsSkip then return end
        -- Upper bound: skip slot when mob HP is above the entry's HP%; DPSOn=2 ignores it
        if state.combat.dpsOn and not state.combat.dpsOnOoc and targetHP > dpsAt then goto next_dps end

        -- Resolve cast target
        local castTargetID = myID
        local tType = targetType:lower()
        if tType == 'me' or tType == 'feign' then
            castTargetID = mq.TLO.Me.ID() or 0
        elseif tType == 'ma' or tType == 'maonce' then
            if state.session.role:find('pettank') then
                castTargetID = mq.TLO.Me.Pet.ID() or 0
            else
                castTargetID = mq.TLO.Spawn('=' .. state.session.mainAssist).ID() or 0
            end
        else
            local gIdx = tType:match('^group(%d)$')
            if gIdx then
                local member = mq.TLO.Group.Member(tonumber(gIdx) or 0)
                castTargetID = member and (member.ID() or 0) or 0
            end
        end

        -- Self-buff skip: already active on me
        if tType == 'me' then
            if (mq.TLO.Me.Buff(spellName).ID() or 0) ~= 0
                    or (mq.TLO.Me.Song(spellName).ID() or 0) ~= 0 then
                goto next_dps
            end
        end

        -- Drop attack for self/MA targeted casts when not the MA
        if (tType == 'me' or tType == 'ma') and mq.TLO.Me.Combat() and not state.session.iAmMA then
            mq.cmd('/attack off')
            local t = os.clock() + 0.5
            while os.clock() < t and mq.TLO.Me.Combat() do mq.delay(50) end
        end

        -- Global spell cooldown on a memorized gem spell (mac:1743-1757): DPSOn=1
        -- skips the entry; DPSOn=2 waits the cooldown out and then casts it, so the
        -- list keeps strict priority order.
        if mq.TLO.Me.SpellInCooldown() and not state.session.iAmABard then
            -- Only weave entries fire during the global cooldown (mac:1742-1747).
            if hasWeave() then
                Cast.castWeave(myID)
                weaveCheck = true
            end
            if mq.TLO.Me.Gem(spellName)() and (mq.TLO.Spawn('id ' .. myID).ID() or 0) ~= 0 then
                if not state.combat.dpsOnOoc then goto next_dps end
                mq.delay(3000, function() return not mq.TLO.Me.SpellInCooldown() end)
                if mq.TLO.Me.SpellInCooldown() then goto next_dps end
            end
        end

        -- DPS stacking check: don't re-cast DoT/spell already on target from me
        if not isCmd and (tType == '' or tType == 'mob' or tType == 'target') then
            if castDPSSpellCheck(spellName) then goto next_dps end
            -- Skip spells this mob already came back immune to (cleared in combatReset)
            local immune = state.combat.dpsImmune[castTargetID]
            if immune and immune[spellName] then goto next_dps end
        end

        -- Cast and handle result
        local result = Cast.castWhat(spellName, castTargetID, 'dps')
        utils.debug('cast', 'combatCast [%d] %s -> %s', i, spellName, result or 'nil')

        -- Restore melee if we dropped attack for a self/MA spell
        if state.combat.meleeOn and not mq.TLO.Me.Combat()
                and not Avoid.noMelee(state.combat.myTargetID)
                and mq.TLO.Target.ID() == state.combat.myTargetID then
            mq.cmd('/squelch /attack on')
        end

        if result == 'CAST_COND_FAILED' then goto next_dps end
        if result == 'tcnc' then return 'tcnc' end

        state.dps.lastCast = spellName
        mq.doevents()

        if result == 'CAST_SUCCESS' then
            local castTType = mq.TLO.Spell(spellName).TargetType() or ''
            if castTType == 'Self' or castTType:find('Group') then
                printf('** %s on >> %s <<', spellName, mq.TLO.Me.CleanName() or '')
            elseif (mq.TLO.Spawn('id ' .. myID).ID() or 0) ~= 0 then
                printf('** %s on >> %s <<', spellName,
                    mq.TLO.Spawn('id ' .. castTargetID).CleanName() or '')
            end
            if not isCmd then
                local expiry = setSlotTimer(spellName, tType, daMod)
                -- Fallback: zero-duration spells use DPSInterval as their cooldown (mac:1813-1814)
                if expiry == 0 and (state.combat.dpsInterval or 0) > 0 then
                    expiry = os.clock() + state.combat.dpsInterval
                end
                state.combat.slotTimers[i] = expiry
            end
            -- Feign-death sequence (mac:1783-1788; Step 13.3)
            -- tType 'feign' casts an FD ability on self, waits for aggro to drop, then stands.
            if tType == 'feign' then
                local fdClasses = { BST=true, MNK=true, NEC=true, SHD=true }
                if fdClasses[mq.TLO.Me.Class.ShortName() or ''] then
                    -- Wait up to 3s for feign state (mac: /delay 30 Me.State==FEIGN)
                    mq.delay(3000, function()
                        return mq.TLO.Me.Feigning() or (mq.TLO.Me.Dead() or false)
                    end)
                    if not (mq.TLO.Me.Dead() or false) then
                        -- Override slot timer to 60s: mob needs time to re-path (mac: FDTimer${i} 60s)
                        state.combat.slotTimers[i] = os.clock() + 60
                        -- Wait up to 10s for feign to break naturally (mac: /delay 10s Me.State!=FEIGN)
                        mq.delay(10000, function()
                            return not mq.TLO.Me.Feigning() or (mq.TLO.Me.Dead() or false)
                        end)
                        -- Stand if still feigning and able (mac:1788)
                        if mq.TLO.Me.Feigning() and not mq.TLO.Me.Sitting() then
                            mq.cmd('/stand')
                        end
                    end
                end
            end
        elseif result == 'CAST_RESISTED' then
            printf('** %s - RESISTED', mq.TLO.Spawn('id ' .. castTargetID).CleanName() or '')
        elseif result == 'CAST_IMMUNE' then
            -- Remember per mob so the rotation stops re-casting it every gem refresh.
            -- Not in the .mac, which only handles IMMUNE for debuffs/mez.
            if not isCmd and (tType == '' or tType == 'mob' or tType == 'target') then
                local immune = state.combat.dpsImmune[castTargetID] or {}
                immune[spellName] = true
                state.combat.dpsImmune[castTargetID] = immune
            end
            printf('** %s - IMMUNE to %s, skipping it on this mob',
                mq.TLO.Spawn('id ' .. castTargetID).CleanName() or '', spellName)
        elseif result == 'CAST_INTERRUPTED' or result == 'CAST_CANCELLED'
                or result == 'CAST_FIZZLE' then
            -- Interrupted/fizzled/cancelled casts do NOT start the gem's recast timer,
            -- so the SpellReady gate above stays open and the rotation would re-cast this
            -- same slot on every pass (begin->interrupt spam). Apply a short backoff so
            -- the rotation moves on instead of hammering a spell that can't complete.
            if not isCmd then
                state.combat.slotTimers[i] = os.clock() + (state.combat.dpsInterval or 2)
            end
        end

        -- After-cast target-switch check (mac:1860-1867; Step 13.4)
        -- Re-query the group assist target; if MA switched mobs mid-rotation, update and restart.
        if state.combat.targetSwitchingOn then
            local newID = mq.TLO.Me.GroupAssistTarget.ID() or 0
            if (newID ~= 0 and newID ~= myID) or myID == 0 then
                if newID ~= 0 then
                    state.combat.myTargetID   = newID
                    state.combat.myTargetName = mq.TLO.Spawn('id ' .. newID).CleanName() or ''
                end
                if state.session.iAmMA then
                    return          -- MA: outer fight loop restarts combatCast from slot 1
                elseif state.combat.meleeOn and not mq.TLO.Me.Combat() then
                    return 'tcnc'   -- non-MA: out of combat, signal restart (mac:1865-1867)
                end
            end
        end

      end
        ::next_dps::
        -- Bottom of each entry: weave if still in the global cooldown, or if nothing
        -- was woven for this entry yet (mac:1870-1872).
        if hasWeave() and (mq.TLO.Me.SpellInCooldown() or not weaveCheck) then
            Cast.castWeave(state.combat.myTargetID)
        end
        weaveCheck = false
    end

    mashButtons()
end

-- ─── Burn sequence (mac:11770) ────────────────────────────────────────────────
-- NOTE: debuffCast / Cast.doDebuffStuff moved to modules/cc/debuff.lua (M14.3)

function Cast.doBurn()
    -- Guards (mac:11771-11773)
    if mq.TLO.Me.Hovering() then return end
    if state.movement.returnToCamp
       and (mq.TLO.Zone.ID() or 0) ~= state.movement.campZone then return end
    if not state.combat.burnOn then
        printf('Leaving Burn. Burn is turned Off.')
        return
    end

    -- Announce on first activation (mac:11782 BroadCast r): to DanNet peers when
    -- connected, else a local echo (Comms.announce).
    if not state.combat.burnActive then
        require('modules.control.comms').announce('BURN ACTIVATED => Autobots Transform <=', 'r')
    end

    -- Tribute (mac:11783-11787)
    if state.combat.useTribute and not mq.TLO.Me.TributeActive() then
        mq.cmd('/squelch /tribute personal on')
        mq.cmd('/squelch /trophy personal on')
        state.timers.tribute = os.clock() + 590
    end

    -- Bard: burn songs first; switching sets later would drop the AAs queued below (#438)
    if state.session.iAmABard and _bard then _bard.doBardStuff(true) end

    -- Iterate burn array (mac:11788-11825)
    for i, entry in ipairs(state.combat.burnArray) do
        if mq.TLO.Me.Hovering() then break end

        local spellName, targetType, condNo = Config.parseBurnEntry(entry)

        spellName = Config.expandName(spellName)
        if spellName:lower() == 'null' or spellName == '' then goto next_burn end

        -- Resolve target ID (mac:11799-11812); Mob, abort, and anything else → current target
        local tType = targetType:lower()
        local burnTargetID
        if tType == 'me' then
            burnTargetID = mq.TLO.Me.ID() or 0
        elseif tType == 'ma' then
            burnTargetID = mq.TLO.Spawn('=' .. state.session.mainAssist).ID() or 0
        elseif tType == 'pet' then
            burnTargetID = mq.TLO.Me.Pet.ID() or 0
        else
            burnTargetID = state.combat.myTargetID
        end

        -- castWhat evaluates condNo and returns CAST_COND_FAILED when it's false
        local result = Cast.castWhat(spellName, burnTargetID, 'burn', condNo)

        if result == 'CAST_SUCCESS' then
            printf('Casting >> BURN%d:%s', i, spellName)
            if not state.session.iAmABard then
                local deadline = os.clock() + 10
                while os.clock() < deadline
                      and (mq.TLO.Me.Casting.ID() or 0) ~= 0
                      and mq.TLO.Window('CastingWindow').Open() do
                    mq.delay(50)
                end
            end
        end

        ::next_burn::
    end

    state.combat.burnActive = true
end

function Cast.checkTribute()
    local t = state.timers.tribute or 0
    if t == 0 then return end
    if os.clock() >= t and mq.TLO.Me.TributeActive() then
        mq.cmd('/squelch /tribute personal off')
        mq.cmd('/squelch /trophy personal off')
        state.timers.tribute = 0
    end
end

-- ─── LoadSpellSet ─────────────────────────────────────────────────────────────

-- Mirrors LoadSpellSet (kissassist.mac:15219) and Bind_MemMySpells (kissassist.mac:14131).
-- Mode 1: /memspellset <name>, wait gemSlots*500ms, refresh misc gem state.
-- Mode 2: iterate Gem1..GemN from config, resolve rank, mem each slot, refresh misc gem state.
function Cast.loadSpellSet()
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

return Cast
