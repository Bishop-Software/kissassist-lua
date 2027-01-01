local mq      = require('mq')
local Config  = require('modules.core.config')
local Share   = require('modules.buffs.share')
local Beg     = require('modules.buffs.beg')
local Pets    = require('modules.buffs.pets')
local Regen   = require('modules.buffs.regen')
local Check   = require('modules.buffs.check')

local Buffs = {}
local _state, _utils

local MA_TIMER = Check.MA_TIMER

-- ─── Public functions in modules/buffs/ ───────────────────────────────────────

Buffs._danNetPeer           = Share._danNetPeer
Buffs._dquery               = Share._dquery
Buffs._groupPetTargetDanNet = Share._groupPetTargetDanNet
Buffs.petBuffInfo           = Share.petBuffInfo
Buffs._petTargetFromInfo    = Share._petTargetFromInfo
Buffs._groupPetTargetActor  = Share._groupPetTargetActor
Buffs._groupPetTarget       = Share._groupPetTarget
Buffs.writeBuffs            = Share.writeBuffs
Buffs.writeBuffsPet         = Share.writeBuffsPet
Buffs.writeBuffsMerc        = Share.writeBuffsMerc
Buffs._dnTrue               = Share._dnTrue

Buffs.checkBegforBuffs = Beg.checkBegforBuffs

Buffs.checkPetBuffs       = Pets.checkPetBuffs
Buffs.checkBegforPetBuffs = Pets.checkBegforPetBuffs

Buffs.checkEnduranceBuffs = Regen.checkEnduranceBuffs
Buffs.castMount           = Regen.castMount
Buffs.castMana            = Regen.castMana

Buffs.checkBuffs = Check.checkBuffs

-- Split a [Buffs] entry (|cond already stripped) into spellToCast, p2..p5, mirroring
-- the mac's parse and Dual normalization (mac:4233-4272). p2 and p4 are lowercased;
-- p2 == 'alias' means skip the entry.
function Buffs._parseEntry(entry)
    local spellToCast, p2, p3, p4, p5 = entry, '', '', '', ''
    local parts = {}
    for part in (entry .. '|'):gmatch('([^|]*)|') do parts[#parts + 1] = part end
    if #parts >= 2 and (parts[2] or '') ~= '' then
        spellToCast = parts[1] or ''
        p2          = (parts[2] or ''):lower()
        p3          = parts[3] or ''
        p4          = (parts[4] or ''):lower()
        p5          = parts[5] or ''
        if p2 == 'dual' then
            if     p4 == 'ma'     then p2 = 'dualma'
            elseif p4 == 'melee'  then p2 = 'dualmelee'
            elseif p4 == 'caster' then p2 = 'dualcaster'
            elseif p4 == 'class'  then p2 = 'dualclass'
            elseif p4 == '!class' then p2 = 'dual!class'
            elseif p4 == 'mgb'    then p2 = 'dualmgb'
            elseif p4 == 'me'     then p2 = 'dualme'
            -- Not in the mac (#298): Dual with a self mana/endurance threshold in p5.
            elseif p4 == 'mana'   then p2 = 'dualmana'
            elseif p4 == 'end'    then p2 = 'dualend'
            end
        elseif p2 == 'class' or p2 == '!class' then
            p5 = p3
        elseif p2:sub(1, 4) == 'cond' then
            p2 = ''
        end
    end
    return spellToCast, p2, p3, p4, p5
end

-- #298: decide a dualmana/dualend entry. Returns nil while the Dual buff is on me
-- (skip), else the plain tag ('mana' / 'end') and the threshold to hand to it.
---@param p2 string
---@param threshold string
---@param buffOnMe boolean
---@return string|nil tag
---@return string threshold
function Buffs._dualRegen(p2, threshold, buffOnMe)
    if buffOnMe then return nil, threshold end
    return (p2 == 'dualmana') and 'mana' or 'end', threshold
end

-- Target type of what a [Buffs] entry casts: an item's click effect, an AA's
-- spell, else the spell itself ('' if none). Spell(<item name>) is empty, so
-- the mac never sees a Dual item click as a group buff.
---@param name string
---@return string
function Buffs._castTargetType(name)
    local item = mq.TLO.FindItem('=' .. name)
    if (item.ID() or 0) ~= 0 then return item.Clicky.Spell.TargetType() or '' end
    local aa = mq.TLO.Me.AltAbility(name)
    if (aa.ID() or 0) ~= 0 then return aa.Spell.TargetType() or '' end
    return mq.TLO.Spell(name).TargetType() or ''
end

-- Death strips buffs, but the slot timers still hold the old durations, so a |Dual
-- clicky or a single-target buff would wait them out. Clear them for whoever died:
-- no spawnID = me, else that group member (Comms DIED). Not in the mac.
-- Called from an event and an actor callback: no mq.delay in here.
function Buffs.memberDied(spawnID)
    local slot
    if not spawnID then
        slot = 0
    else
        _state.buffs.memberBuffs[spawnID]       = nil
        _state.buffs.memberBuffsExpiry[spawnID] = nil
        for j = 1, (mq.TLO.Group.Members() or 0) do
            if (mq.TLO.Group.Member(j).ID() or 0) == spawnID then slot = j break end
        end
    end
    if not slot then return end
    for _, timers in pairs(_state.buffs.slotTimers) do timers[slot] = 0 end
    _state.timers.readBuffs = 0
    _utils.debug('buffs', 'memberDied: cleared buff timers for group slot %d', slot)
end

local function noRank(name) return (name:gsub('%s+Rk%.%s*%a+%s*$', '')):lower() end

-- One of my buffs wore off a group member early (WornOff event, mac:12241-12290): clear
-- that member's timer on the entries that give it, so the next pass rebuffs them. The
-- game names the rank and the entry may not, so ranks are ignored. Returns true when an
-- entry matched. Called from an event: no mq.delay in here.
function Buffs.woreOff(spell, target)
    local b = _state.buffs
    if not b.rebuffOn then return false end
    local slot
    for j = 1, (mq.TLO.Group.Members() or 0) do
        if mq.TLO.Group.Member(j).Name() == target then slot = j break end
    end
    if not slot and target == _state.session.mainAssist then slot = MA_TIMER end
    if not slot then return false end

    local wanted, matched = noRank(spell), false
    for i, entry in ipairs(b.buffsArray) do
        for part in ((entry and entry.name or '') .. '|'):gmatch('([^|]*)|') do
            if noRank(part) == wanted then
                matched = true
                local timers = b.slotTimers[i]
                if timers then timers[slot], timers[0] = 0, 0 end
                break
            end
        end
    end
    if not matched then return false end

    -- Their last buff list still has it, which would time them again.
    for name in pairs(b.memberBuffs[mq.TLO.Group.Member(slot).ID() or 0] or {}) do
        if noRank(name) == wanted then b.memberBuffs[mq.TLO.Group.Member(slot).ID()][name] = nil end
    end
    -- A group spell is skipped while I have it myself, unless forced.
    if (mq.TLO.Spell(spell).TargetType() or ''):lower():find('^group') then b.forceBuffs = true end
    _state.timers.readBuffs = 0
    _utils.debug('buffs', 'woreOff: %s on group slot %d, timer cleared', spell, slot)
    return true
end

-- Buff Now: drop the rebuff timers of everyone whose buffs can be checked, so the
-- pass goes by the buffs they really have. A timer runs for the buff's full duration
-- even if the buff was lost early. That's me, and members with a fresh buff list
-- (the pass times them again if they still have the buff); the others keep theirs.
function Buffs.recheckTimers()
    local b, slots = _state.buffs, { 0 }
    for j = 1, (mq.TLO.Group.Members() or 0) do
        local id = mq.TLO.Group.Member(j).ID() or 0
        if b.memberBuffs[id] and (b.memberBuffsExpiry[id] or 0) > os.clock() then slots[#slots + 1] = j end
    end
    for _, timers in pairs(b.slotTimers) do
        for _, j in ipairs(slots) do timers[j] = 0 end
    end
end

-- Why a buff pass would bail right away (checkBuffs' guards and its aggro
-- bail), or nil if it would run. For /kactl buff now, which otherwise does
-- nothing visible when skipped.
function Buffs.skipReason()
    local s = _state
    if not s.buffs.buffsOn then return 'buffs are off' end
    if s.session.iAmDead or mq.TLO.Me.Hovering() then return 'dead' end
    if s.combat.combatStart then return 'in a fight' end
    local aggroNum = tonumber(s.combat.aggroTargetID) or 0
    if aggroNum ~= 0 then return 'a mob is on XTarget' end
    if not s.session.iAmABard
       and ((mq.TLO.Me.Casting.ID() or 0) ~= 0 or mq.TLO.Window('CastingWindow').Open()) then
        return 'casting'
    end
    if mq.TLO.Me.Invis() and mq.TLO.Me.Class.Name() ~= 'Rogue' then return 'invisible' end
    if mq.TLO.Me.Moving() and (s.session.chaseAssist or s.movement.whoToChase == mq.TLO.Me.Name()) then
        return 'moving'
    end
    return nil
end

-- Mirrors Bind_Settings buff loading (kissassist.mac:14657-14671) and
-- Pet buff loading from [Pet] INI section.
-- One list from the config into State: 'Buffs', 'PetBuffs' or 'PetToys'.
-- Called at init and by Control.setEntries when the GUI edits a list, so an
-- edit loads exactly what a restart would.
local function condSlots(section, key)
    local out = {}
    local raw = Config.get(section, key, nil)
    if type(raw) == 'table' then
        for _, slot in ipairs(Config.parseCondArray(raw)) do
            if slot and slot.name and slot.name ~= '' then out[#out + 1] = slot end
        end
    end
    return out
end

function Buffs.loadList(name)
    if name == 'Buffs' then
        _state.buffs.buffsArray = condSlots('Buffs', 'Buffs')
    elseif name == 'PetBuffs' then
        _state.buffs.petBuffsArray = condSlots('Pet', 'PetBuffs')
    elseif name == 'PetToys' then
        local toys = {}
        local raw = Config.get('Pet', 'PetToys', nil)
        if type(raw) == 'table' then
            for _, v in ipairs(raw) do
                if v and v ~= '' then toys[#toys + 1] = v end
            end
        end
        _state.pet.toysArray = toys
    end
end

function Buffs.init(state, utils, cast, heal, comms, cond)
    _state = state
    _utils = utils
    Share.init(state, utils, comms, Buffs)
    Beg.init(state, utils, cast)
    Pets.init(state, utils, cast, comms, cond)
    Regen.init(state, utils, cast, cond, Buffs)
    Check.init(state, utils, cast, heal, comms, cond, Buffs)
    Buffs.loadSettings()
end

-- The [Buffs] settings, the [Pet] ones for buffs, shrink and toys, MountOn and
-- DanNetOn from the config into State.
function Buffs.loadSettings()
    -- DanNetOn comes from the config, as in the mac, and only counts when MQ2DanNet
    -- is loaded. It turns on the KissAssist_Buffs.ini write and /dgge relays for
    -- .mac characters; the actor buff broadcast runs either way.
    local wantDanNet = Config.get('General', 'DanNetOn', '0') == '1'
    local hasDanNet  = mq.TLO.Plugin('MQ2DanNet').IsLoaded() == true
    _state.session.danNetOn = wantDanNet and hasDanNet
    if wantDanNet and not hasDanNet then
        printf('\ayKissAssist: \awDanNetOn=1 but MQ2DanNet is not loaded; DanNet relay off for this session.')
    elseif _state.session.danNetOn then
        printf('\ayKissAssist: \awMQ2DanNet relay active for mixed Lua/.mac groups.')
    end

    -- [Buffs] section
    -- BuffsOn: 0 off, 1 on, 2 on and also buff group members' pets over DanNet (mac:4579)
    local buffsOnVal             = tonumber(Config.get('Buffs', 'BuffsOn', '0')) or 0
    _state.buffs.buffsOn         = buffsOnVal >= 1
    _state.buffs.buffGroupPets   = buffsOnVal == 2
    _state.buffs.rebuffOn        = Config.get('Buffs', 'RebuffOn',       '1') == '1'
    _state.buffs.checkBuffsTimer = tonumber(Config.get('Buffs', 'CheckBuffsTimer', '10')) or 10
    _state.buffs.powerSource     = Config.get('Buffs', 'PowerSource',    '') or ''

    Buffs.loadList('Buffs')

    -- Mount toggle from [General] (mac:4200); mount spell comes from |Mount entry in buffsArray
    _state.misc.mountOn = Config.get('General', 'MountOn', '1') == '1'

    -- [Pet] buff list
    _state.buffs.petBuffsOn = Config.get('Pet', 'PetBuffsOn', '0') == '1'
    Buffs.loadList('PetBuffs')

    -- [Pet] on / shrink / toys fields
    _state.pet.on          = Config.get('Pet', 'PetOn',          '0') == '1'
    _state.pet.shrinkOn    = Config.get('Pet', 'PetShrinkOn',    '0') == '1'
    _state.pet.shrinkSpell = Config.get('Pet', 'PetShrinkSpell', '') or ''
    _state.pet.toysOn      = Config.get('Pet', 'PetToysOn',      '0') == '1'
    Buffs.loadList('PetToys')

    _utils.debug('buffs',
        'Buffs.loadSettings: buffsOn=%s buffs#=%d petBuffsOn=%s petBuffs#=%d rebuffOn=%s checkBuffsTimer=%d mountOn=%s danNetOn=%s',
        tostring(_state.buffs.buffsOn),
        #_state.buffs.buffsArray,
        tostring(_state.buffs.petBuffsOn),
        #_state.buffs.petBuffsArray,
        tostring(_state.buffs.rebuffOn),
        _state.buffs.checkBuffsTimer,
        tostring(_state.misc.mountOn),
        tostring(_state.session.danNetOn))
end

return Buffs
