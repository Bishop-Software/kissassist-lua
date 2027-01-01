-- cast/rules.lua — when a cast should stop or isn't needed: CastingInterruptOn, heals the
-- MA needs, a mob closing in, aggro from a pull; and how a bard's casts are routed.

local mq = require('mq')

local Rules = {}
local state, utils

function Rules.init(s, u)
    state = s
    utils = u
end

-- sentFrom values that require immediate interrupt + blocking wait in queueCast.
Rules.BARD_URGENT = {
    SingleHeal=true, GroupHeal=true, Cure=true,
    BreakMez=true,
}

-- sentFrom values for out-of-combat buff/support casts. Bards must NOT queue these:
-- the MQ2Medley once-queue only fires while a medley is actively cycling, so a queued
-- buff can sit unfired (or land late) while checkBuffs re-queues it every loop ("Adding
-- to once queue" spam with nothing landing). Instead pause the medley, cast directly,
-- and let castWhat's resumeMedley restart it — works whether or not a medley is running.
Rules.BARD_DIRECT_CAST = {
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
function Rules.maNeedsHeal()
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
function Rules.sameSpell(a, b)
    local function base(n)
        return ((n or ''):gsub('%s+Rk%.%s*%w+$', '')):lower()
    end
    local x, y = base(a), base(b)
    return x ~= '' and x == y
end

Rules.shouldInterrupt = shouldInterrupt
Rules.mobNear         = mobNear
Rules.noLongerUseful  = noLongerUseful
Rules.pullHasAggro    = pullHasAggro

return Rules
