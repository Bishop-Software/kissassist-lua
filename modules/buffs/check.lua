-- buffs/check.lua — CheckBuffs: the pass over the [Buffs] list.

local mq      = require('mq')
local Regen   = require('modules.buffs.regen')
local Share   = require('modules.buffs.share')

local Check = {}
local _state, _utils, _cast, _heal, _comms, _cond
local Buffs  -- modules/buffs.lua facade

function Check.init(state, utils, cast, heal, comms, cond, buffs)
    _state = state
    _utils = utils
    _cast  = cast
    _heal  = heal
    _comms = comms
    _cond  = cond
    Buffs  = buffs
end

local regenOther = Regen.regenOther
local checkAura = Regen.checkAura
local checkEndurance = Regen.checkEndurance
local refuelPowerSource = Regen.refuelPowerSource
local equipPowerSource = Regen.equipPowerSource
local NON_PET_CLASSES = Share.NON_PET_CLASSES

-- Dual tag set used in buffToCheck resolution and target-type dispatch.
local DUAL_TAGS = {
    dual=true, dualma=true, dualmelee=true, dualcaster=true,
    dualclass=true, ['dual!class']=true, dualmgb=true, dualme=true,
    dualmana=true, dualend=true,   -- Item|Dual|<buff>|Mana|<pct> / |End|<pct> (#298, not in the mac)
}

-- Class sets for |caster / |Melee filter tags (mac:4538).
local CASTER_CLASSES = { CLR=true, DRU=true, SHM=true, BST=true, ENC=true, MAG=true, NEC=true, PAL=true, SHD=true, RNG=true, WIZ=true }
local MELEE_CLASSES  = { BRD=true, BER=true, BST=true, MNK=true, PAL=true, ROG=true, RNG=true, SHD=true, WAR=true }

-- Tag set that implies single-target filtering; suppresses no-group fallback (mac:4614).
local CLASS_FILTER_TAGS = {
    ma=true, ['!ma']=true, melee=true, caster=true,
    dualma=true, dualmelee=true, dualcaster=true,
    ['class']=true, ['!class']=true, dualclass=true, ['dual!class']=true,
}

local function classInList(shortName, classList)
    for cls in (classList .. ','):gmatch('([^,]+),') do
        if cls == shortName then return true end
    end
    return false
end

-- Mirrors Sub BuffOnce (mac:4727): cast once; returns true on CAST_SUCCESS so caller
-- can set the entry to spellName|0.
local function buffOnce(spellName)
    if mq.TLO.Me.Invis() then return false end
    return _cast.castWhat(spellName, mq.TLO.Me.ID(), 'BuffOnce') == 'CAST_SUCCESS'
end

-- Mirrors Sub SummonStuff (mac:4839): cast a summon spell until itemName count >= minCount.
-- INI format: Spell|summon|ItemName|MinCount
local function summonStuff(spellName, itemName, minCount)
    if mq.TLO.Me.Invis() then return 'CAST_CANCELLED' end
    if (mq.TLO.FindItemCount('=' .. itemName)() or 0) >= minCount then return 'CAST_SUCCESS' end
    local attempts = 0
    while (mq.TLO.FindItemCount('=' .. itemName)() or 0) < minCount do
        if (mq.TLO.Me.FreeInventory() or 0) == 0 then
            printf('\aw[KA] No free inventory - skipping summon of %s', itemName)
            break
        end
        -- If spellName is itself an item clicky, check its recast timer
        if (mq.TLO.FindItemCount('=' .. spellName)() or 0) > 0
                and (mq.TLO.FindItem('=' .. spellName).Timer() or 0) ~= 0 then
            return 'CAST_NOT_READY'
        end
        if (mq.TLO.Cursor.ID() or 0) ~= 0 then mq.cmd('/autoinventory') end
        local before = mq.TLO.FindItemCount('=' .. itemName)() or 0
        local result = _cast.castWhat(spellName, mq.TLO.Me.ID(), 'buffs-nomem')
        if result == 'CAST_SUCCESS' then
            local t = os.clock() + 5
            while os.clock() < t and (mq.TLO.Cursor.ID() or 0) == 0 do mq.delay(100) end
            if (mq.TLO.Cursor.ID() or 0) ~= 0 then
                mq.cmd('/autoinventory')
                attempts = attempts + 1
            elseif (mq.TLO.FindItemCount('=' .. itemName)() or 0) > before then
                attempts = attempts + 1  -- went straight into a bag
            elseif attempts > 0 then
                printf('\aw[KA] Summon %s failed - check reagents/timer', itemName)
                return 'CAST_COMPONENTS'
            else
                break  -- nothing came: try again next pass (the mac keeps casting)
            end
        elseif result == 'CAST_COMPONENTS' then
            return 'CAST_COMPONENTS'
        else
            break
        end
        if attempts > 5 then break end
    end
    return 'CAST_SUCCESS'
end

-- |mgb: Tranquil Blessings, then the group buff (mac:7089 MassGroupBuff). Returns false
-- when the entry can never work and should be turned off.
local function massGroupBuff(spellName, targetType)
    if not targetType:lower():find('group v', 1, true) then
        printf('\ayKissAssist: \aw%s is not a group buff, so it can\'t be mass cast. Turning it off.', spellName)
        return false
    end
    if (mq.TLO.Me.AltAbility('Tranquil Blessings').ID() or 0) == 0 then
        printf('\ayKissAssist: \awYou don\'t have the Tranquil Blessings AA. Turning off %s.', spellName)
        return false
    end
    local resting = { ACTIVE = true, RESTING = true }
    if not resting[(mq.TLO.Me.CombatState() or ''):upper()] then return true end
    local mana = tonumber(mq.TLO.Spell(spellName).Mana()) or 0
    if not mq.TLO.Me.AltAbilityReady('Tranquil Blessings')() or (mq.TLO.Me.CurrentMana() or 0) < mana * 2 then return true end
    if _cast.castWhat('Tranquil Blessings', mq.TLO.Me.ID(), 'buffs-nomem') == 'CAST_SUCCESS' then
        _cast.castWhat(spellName, mq.TLO.Me.ID(), 'buffs-nomem')
    end
    return true
end

-- The main assist's ID (0 if not in the zone), and whether they're in my group.
-- A dead player who hasn't released still has a spawn: no buffs for that one.
local function isDead(id)
    local spawn = mq.TLO.Spawn(id)
    return spawn.Dead() or spawn.Hovering() or false
end

local function findMainAssist()
    local name = _state.session.mainAssist or ''
    local id   = name ~= '' and mq.TLO.Spawn('=' .. name).ID() or 0
    if id == 0 then return 0, false end
    for j = 0, (mq.TLO.Group.Members() or 0) do
        if mq.TLO.Group.Member(j).ID() == id then return id, true end
    end
    return id, false
end

-- The slot timer for a main assist outside the group (mac Buff#GM7).
Check.MA_TIMER = 7
local MA_TIMER = Check.MA_TIMER

-- Mage spells cast on the pet that give me a buff (mac:4656), by their second word.
local PET_TARGET_WORDS = { Symbiosis = true, Siphon = true, Simulacrum = true, Draw = true }

-- Returns the timer duration (seconds) to set after casting buffName.
-- Spell().MyDuration returns 0 for AA-granted buffs; fall back to the live
-- buff/song duration so the slot timer reflects the actual buff window.
local function spellOrBuffDur(buffName)
    local dur = tonumber(mq.TLO.Spell(buffName).MyDuration.TotalSeconds()) or 0
    if dur == 0 then
        dur = tonumber(mq.TLO.Me.Buff(buffName).Duration.TotalSeconds()) or 0
    end
    if dur == 0 then
        dur = tonumber(mq.TLO.Me.Song(buffName).Duration.TotalSeconds()) or 0
    end
    if dur == 0 then dur = 60 end
    return dur
end

-- ─── Entries with a special tag (mac:4319-4403) ──────────────────────────────
-- One function per tag. They get the entry as a table: its index i, its text, the spell
-- to cast, the buff to look for, p2 (the tag) to p5, the spellbook's target type and the
-- entry's timers.

-- No components left: say so and take the entry off the list until a restart.
local function turnOff(e)
    mq.cmd(string.format('/echo You are missing components. Turning off %s.', e.spell))
    _state.buffs.buffsArray[e.i].name = 'NULL'
end

local function onMe(buff)
    return (mq.TLO.Me.Buff(buff).ID() or 0) ~= 0 or (mq.TLO.Me.Song(buff).ID() or 0) ~= 0
end

-- |Endgroup / |Managroup: regen on lowest-stat group member (mac:4319-4328)
local function castRegenOther(e)
    if (mq.TLO.Group.Members() or 0) == 0 then return end
    local stat = (e.p2 == 'endgroup') and 'Endurance' or 'Mana'
    if regenOther(e.spell, stat, tonumber(e.p3) or 0) then
        e.timers[0] = os.clock() + (tonumber(mq.TLO.Spell(e.spell).Duration.TotalSeconds()) or 0)
    end
end

-- |mana: cast mana-regen on self when thresholds met (mac:4329-4338)
local function castMana(e)
    local pctMana = tonumber(mq.TLO.Me.PctMana()) or 100
    local pctHPs  = tonumber(mq.TLO.Me.PctHPs())  or 100
    if pctMana > (tonumber(e.p3) or 0) or pctHPs < (tonumber(e.p4) or 0) then return end
    if _cast.castWhat(e.spell, mq.TLO.Me.ID(), 'Mana') == 'CAST_COMPONENTS' then turnOff(e) end
end

-- |End: endurance disc/AA when below threshold (mac:4341-4342)
local function castEndurance(e)
    if (tonumber(mq.TLO.Me.PctEndurance()) or 100) > (tonumber(e.p3) or 0) then return end
    if e.timers[0] > os.clock() then return end
    if not (mq.TLO.Me.CombatAbilityReady(e.spell)() or mq.TLO.Me.AltAbilityReady(e.spell)()) then return end
    local result = checkEndurance(e.spell)
    if result == 'CAST_INTERRUPTED' or result == 'CAST_NO_RESULT' then
        e.timers[0] = os.clock() + 10
    end
end

-- |Remove: /removebuff if buff/song slot active (mac:4344-4348)
local function removeBuff(e)
    if not onMe(e.spell) then return end
    mq.cmd(string.format('/echo Removing Buff: %s', e.spell))
    mq.cmd(string.format('/removebuff "%s"', e.spell))
end

-- |me: self-only cast. Live Buff/Song check means clicking the buff off triggers
-- an immediate recast — no long duration timer needed (unlike group member slots).
-- e.timers[0] is only used for short fizzle/takehold backoffs.
local function castOnMe(e)
    if onMe(e.buff) or e.timers[0] > os.clock() then return end
    local result = _cast.castWhat(e.spell, mq.TLO.Me.ID(), 'buffs-nomem')
    if result == 'CAST_FIZZLE' or result == 'CAST_INTERRUPTED' then
        e.timers[0] = os.clock() + 3  -- gem recovery ~2s; retry after brief backoff
    elseif result == 'CAST_TAKEHOLD' then
        e.timers[0] = os.clock() + 60  -- buff blocked; back off before retrying
    elseif result == 'CAST_COMPONENTS' then
        turnOff(e)
    end
    -- CAST_SUCCESS / CAST_HASBUFF / CAST_NO_RESULT: no timer; live check handles "already active"
end

-- |begfor: broadcast beg request if item/buff count below threshold (mac:4372-4393)
local function begFor(e)
    if e.timers[0] > os.clock() then return end
    local count = tonumber(e.p3) or 0
    if count <= 0 or e.p4 ~= 'alias' then return end
    local need
    if e.p5 == 'BEGFORITEMS' then
        need = (mq.TLO.FindItemCount('=' .. e.spell)() or 0) < count
    elseif e.p5 == 'BEGFORBUFFS' then
        need = (mq.TLO.Me.Buff(e.spell).ID() or 0) == 0
    else
        mq.cmd(string.format('/echo Invalid Option %s for Alias. Turning Option off.', e.p5))
        _state.buffs.buffsArray[e.i].name = 'NULL'
    end
    if need then
        -- over actors, DanNet too for .mac boxes (#399; mac:4381, 4386 BroadCast)
        if _comms then _comms.broadcast('BEG', { what = e.p5 }) end
        e.timers[0] = os.clock() + 900
    end
end

-- |Aura: cast aura if slot not already matching (mac:4353-4354)
local function castAura(e)
    checkAura(e.spell)
end

-- |Once: cast once; disable entry on success (mac:4356-4361)
local function castOnce(e)
    if buffOnce(e.spell) then
        _state.buffs.buffsArray[e.i].name = e.spell .. '|0'
        mq.cmd(string.format('/echo Buffing Once with %s.', e.spell))
    end
end

-- |summon: cast summon spell until itemName count >= minCount (mac:4363-4369)
local function castSummon(e)
    local minCount = tonumber(e.p4) or 1
    if e.p3 ~= '' and (mq.TLO.FindItemCount('=' .. e.p3)() or 0) < minCount
       and summonStuff(e.spell, e.p3, minCount) == 'CAST_COMPONENTS' then
        turnOff(e)
    end
end

-- |mgb / |Dual|<buff>|mgb: only my own buff is checked (mac:4371)
local function castMgb(e)
    if onMe(e.buff ~= '' and e.buff or e.spell) then return end
    if not massGroupBuff(e.spell, e.bookIs0 and Buffs._castTargetType(e.spell) or e.bookTT) then
        _state.buffs.buffsArray[e.i].name = 'NULL'
    end
end

-- |command:: resolve |pet/|me/|ma tag then execute command (mac:4395-4399, TargetTag mac:4710-4723)
local function runCommand(e)
    local targetID
    if e.text:find('|pet', 1, true) then
        targetID = mq.TLO.Me.Pet.ID() or 0
    elseif e.text:find('|me', 1, true) then
        targetID = mq.TLO.Me.ID() or 0
    elseif e.text:find('|ma', 1, true) then
        targetID = findMainAssist()
    else
        targetID = mq.TLO.Target.ID() or 0
    end
    _cast.castWhat(e.spell, targetID, 'Buffs')
end

-- Tags that don't look at the spell's mana cost, and the ones that are skipped without
-- enough mana for it (mac:4350).
local TAGS = {
    endgroup = castRegenOther, managroup = castRegenOther, mana = castMana, ['end'] = castEndurance,
    remove = removeBuff, me = castOnMe, begfor = begFor,
    mount = function() end,  -- cast by castMount() before the list (mac:13880)
}
local MANA_TAGS = { aura = castAura, once = castOnce, summon = castSummon, mgb = castMgb, dualmgb = castMgb }

-- Handle an entry with a special tag, or one I don't have the mana for. Returns false when
-- it is a plain buff, to be cast by its target type.
local function castTag(e)
    -- |Dual|<buff>|Mana|<pct> and |Dual|<buff>|End|<pct> (#298, not in the mac):
    -- skip while <buff> is on me, else behave as |Mana|<pct> / |End|<pct> on the cast
    -- name. e.g. 'Unified Phoenix Feather|Dual|Grace of Unity|Mana|80'.
    if e.p2 == 'dualmana' or e.p2 == 'dualend' then
        local tag, thresh = Buffs._dualRegen(e.p2, e.p5, onMe(e.buff))
        if not tag then return true end
        -- Dual entries resolve the rank of p3, not the cast name; |End's ready
        -- check needs the cast name's owned rank.
        e.spell = _utils.resolveSpellRank(e.spell)
        e.p2, e.p3, e.p4 = tag, thresh, ''
    end

    local cast = TAGS[e.p2]
    if not cast then
        if (tonumber(mq.TLO.Spell(e.spell).Mana()) or 0) > (mq.TLO.Me.CurrentMana() or 0) then return true end
        cast = MANA_TAGS[e.p2] or (e.spell:find('command:', 1, true) and runCommand)
    end
    if not cast then return false end
    cast(e)
    return true
end

-- ─── Entries without a special tag: cast by target type ─────────────────────
-- STOP ends the whole pass. SKIP goes on to the next entry and leaves my target as it is;
-- nil goes on to the next entry and puts my target back first.
local STOP, SKIP = 'stop', 'skip'

-- Is the mob we have aggro from close enough to stop buffing for? (mac:4213)
local function mobClose(aggroID)
    local id = tonumber(aggroID) or 0
    return id ~= 0 and (mq.TLO.Spawn(id).Distance() or 999) < 200
end

-- When a member's buff list, sent over actors, says they have this buff: until when (else 0)
local function toldUntil(id, buff)
    if (_state.buffs.memberBuffsExpiry[id] or 0) <= os.clock() then return 0 end
    return (_state.buffs.memberBuffs[id] or {})[buff] or 0
end

-- How long to wait when the target has the buff already: the time left on it when
-- castWhat reported that (mac:4569)
local function hasBuffDur(buff)
    local left = tonumber(_state.buffs.hasBuffDuration) or 0
    return left > 0 and left or spellOrBuffDur(buff)
end

-- My own buffs changed: tell the other characters now
local function tellOthers()
    mq.doevents()
    _state.timers.writeBuffs = 0
    Buffs.writeBuffs()
end

-- |MA with the main assist outside the group: cast on them (mac:4408-4457).
local function castOnOutsideMA(e)
    local id = e.maID
    if (e.timers[MA_TIMER] or 0) > os.clock() or toldUntil(id, e.buff) > os.clock()
       or (id == mq.TLO.Me.ID() and onMe(e.buff))
       or (mq.TLO.Spawn(id).Distance() or 999) > e.range or isDead(id) then
        return
    end
    local result = _cast.castWhat(e.spell, id, 'buffs-nomem')
    if result == 'CAST_SUCCESS' or result == 'CAST_TAKEHOLD' then
        if result == 'CAST_SUCCESS' then
            printf('\awBuffing \at%s\aw on \at%s', e.spell, _state.session.mainAssist)
        end
        e.timers[MA_TIMER] = os.clock() + spellOrBuffDur(e.buff)
    elseif result == 'CAST_HASBUFF' then
        e.timers[MA_TIMER] = os.clock() + hasBuffDur(e.buff)
    elseif result == 'CAST_COMPONENTS' then
        turnOff(e)
    end
end

-- Group v1/v2: cast group buff on self (mac:4491-4521)
local function castGroupBuff(e, forceGroup)
    -- Skip a group buff already on me, unless forced (/buffgroup, Buff Now):
    -- then recast it for group members who are missing it (mac:4466 ForceGroup).
    if not forceGroup and onMe(e.buff) then return end
    mq.doevents()  -- drain WornOff
    if e.timers[0] > os.clock() then return end

    local result = _cast.castWhat(e.spell, mq.TLO.Me.ID(), 'buffs-nomem', nil, forceGroup)
    if result == 'CAST_SUCCESS' then
        tellOthers()
    elseif result == 'CAST_COMPONENTS' then
        turnOff(e)
        return
    elseif result == 'CAST_TAKEHOLD' then
        e.timers[0] = os.clock() + (tonumber(mq.TLO.Spell(e.buff).MyDuration.TotalSeconds()) or 0)
    end
    if forceGroup then
        mq.delay(6000, function() return not mq.TLO.Me.SpellInCooldown() end)
    end
end

-- Self: check active buff/song then cast on self (mac:4640-4647)
local function castSelfBuff(e)
    -- Skip if active; skip if WillLand is 0 (blocked/won't stack; else it's the slot).
    -- nil means unknown (disc/AA/non-standard) — treat as "try anyway" so |me isn't
    -- required for every self-only spell whose WillLand TLO is unreliable.
    if onMe(e.buff) or mq.TLO.Spell(e.buff).WillLand() == 0 then return end
    if e.timers[0] > os.clock() then return end

    local result = _cast.castWhat(e.spell, mq.TLO.Me.ID(), 'buffs-nomem')
    if result == 'CAST_COMPONENTS' then
        turnOff(e)
    elseif result == 'CAST_TAKEHOLD' then
        e.timers[0] = os.clock() + 60
    end
end

-- When ungrouped, Group.Member(0) is nil; fall back to Me directly.
local function memberID(j)
    local id = mq.TLO.Group.Member(j).ID() or 0
    if j == 0 and id == 0 then id = mq.TLO.Me.ID() or 0 end
    return id
end

-- Is group member j here, and not known to have the buff?
local function memberDue(e, j, id)
    if id == 0 or (mq.TLO.Spawn(id).Distance() or 999) >= e.range or isDead(id) then return false end
    if (e.timers[j] or 0) > os.clock() then return false end
    local told = toldUntil(id, e.buff)
    if told > os.clock() then
        e.timers[j] = told
        return false
    end
    return true
end

-- Does the entry's tag want group member j, and if that's me, don't I have the buff?
local function memberWanted(e, j, id)
    local tag, class = e.p2, mq.TLO.Group.Member(j).Class.ShortName() or ''
    if tag == 'dualme' and j > 0 then return false end  -- self only (mac:4535)
    -- Class and role filters (mac:4538-4542)
    if (tag == 'caster' or tag == 'dualcaster') and not CASTER_CLASSES[class] then return false end
    if (tag == 'melee'  or tag == 'dualmelee')  and not MELEE_CLASSES[class]  then return false end
    if (tag == 'class'  or tag == 'dualclass')  and not classInList(class, e.p5) then return false end
    if (tag == '!class' or tag == 'dual!class') and     classInList(class, e.p5) then return false end
    if (tag == 'ma'     or tag == 'dualma')     and id ~= e.maID then return false end
    if tag == '!ma' and id == e.maID then return false end
    -- The buff may have another name than the spell (e.g. an AA), so check it directly
    -- rather than relying on castBuffsSpellCheck inside castWhat (mac:4535)
    return not (j == 0 and e.buff ~= '' and onMe(e.buff))
end

-- Gem timer wait: skip if > 6s cooldown; wait up to 6s if memed (mac:4546-4552).
-- Returns SKIP, STOP (a mob came) or nil to cast.
local function waitForGem(e)
    local gem = mq.TLO.Me.Gem(e.spell)()
    if not gem or gem == 0 then return nil end
    if (mq.TLO.Me.GemTimer(gem).TotalSeconds() or 0) > 6 then return SKIP end
    local deadline = os.clock() + 6
    while not mq.TLO.Me.SpellReady(e.spell)() and os.clock() < deadline do
        if mobClose(_state.combat.aggroTargetID) then return STOP end
        mq.delay(250)
    end
end

-- Cast on group member j and set their timer. Returns castWhat's result.
local function castOnMember(e, j, id, groupCast)
    mq.doevents()  -- WornOff drain (mac:4553-4557)
    _utils.debug('buffs', 'checkBuffs[%d] j=%d calling castWhat: %s on memberID=%d', e.i, j, e.spell, id)
    local result = _cast.castWhat(e.spell, id, 'buffs-nomem')
    _utils.debug('buffs', 'checkBuffs[%d] j=%d castWhat result: %s', e.i, j, result)
    if result == 'CAST_SUCCESS' then
        local name = (mq.TLO.Group.Member(j) and mq.TLO.Group.Member(j).CleanName()) or mq.TLO.Me.Name() or ''
        printf('\awBuffing \at%s\aw on \at%s', e.spell, groupCast and 'the group' or name)
        e.timers[j] = os.clock() + spellOrBuffDur(e.buff)
        if j == 0 then tellOthers() else mq.doevents() end
    elseif result == 'CAST_HASBUFF' then
        e.timers[j] = os.clock() + hasBuffDur(e.buff)
    elseif result == 'CAST_COMPONENTS' then
        turnOff(e)
    elseif result == 'CAST_TAKEHOLD' then
        e.timers[j] = os.clock() + spellOrBuffDur(e.buff)
    elseif result == 'CAST_RECOVER' then
        e.timers[j] = os.clock() + 5  -- item on reuse cooldown; retry in 5s
    end
    return result
end

-- BuffsOn=2: also buff this member's pet (mac:4579-4610), checked over actors for Lua
-- characters or DanNet for .mac ones. Like the mac, pets have no buff timer of their
-- own: they're checked each time the member's buff is. Returns castWhat's result.
local function castOnMemberPet(e, j, id)
    local member = mq.TLO.Group.Member(j)
    if not _state.buffs.buffGroupPets or NON_PET_CLASSES[member.Class.ShortName() or '']
       or (member.Pet.ID() or 0) == 0 then
        return nil
    end
    local owner = member.CleanName() or ''
    local petID = Buffs._groupPetTarget(owner, id, e.buff ~= '' and e.buff or e.spell)
    if not petID then return nil end
    mq.doevents()
    -- Wait for a memmed spell to be ready (bounded; the mac waits forever).
    if mq.TLO.Me.Gem(e.spell)() then
        local deadline = os.clock() + 6
        while (mq.TLO.Me.SpellInCooldown() or not mq.TLO.Me.SpellReady(e.spell)()) and os.clock() < deadline do
            mq.delay(250)
        end
    end
    local result = _cast.castWhat(e.spell, petID, 'buffs-nomem')
    if result == 'CAST_SUCCESS' then
        printf('\awBuffing \at%s\aw on \at%s\aw Pet \at%s', e.spell, owner,
            mq.TLO.Group.Member(j).Pet.CleanName() or '')
        mq.doevents()
    elseif result == 'CAST_COMPONENTS' then
        turnOff(e)
    end
    return result
end

-- Single target: buff each group member individually, last one first (mac:4523-4638).
-- Dual entries always come here; j == 0 handles their buff correctly, also when ungrouped.
local function castOnMembers(e, groupCount)
    local mana = tonumber(mq.TLO.Spell(e.spell).Mana()) or 0
    -- Not in the mac: a Dual item/AA/spell with a Group v1/v2 effect lands on
    -- the whole group from one click. After the first click, time every
    -- member in range and stop, instead of clicking once per member.
    -- The buff counts too: Selo's Sonata (AA, Self) gives Selo's Accelerato (Group v2).
    local groupCast = DUAL_TAGS[e.p2] ~= nil and e.p2 ~= 'dualme'
        and (Buffs._castTargetType(e.spell):lower():find('group v', 1, true) ~= nil
             or (mq.TLO.Spell(e.buff).TargetType() or ''):lower():find('group v', 1, true) ~= nil)

    for j = groupCount, 0, -1 do
        if mq.TLO.Me.Invis() then return end
        local id = memberID(j)
        if memberDue(e, j, id) then
            -- Not enough mana: nobody else either (mac:4536)
            if mq.TLO.Me.CurrentMana() < mana then return end
            if memberWanted(e, j, id) then
                if mobClose(_state.combat.aggroTargetID) then return STOP end  -- mac:4544
                local wait = waitForGem(e)
                if wait == STOP then return STOP end
                if wait ~= SKIP then
                    local result = castOnMember(e, j, id, groupCast)
                    -- No components: nobody else can get it either (the mac tries them all)
                    if result == 'CAST_COMPONENTS' then return end
                    if castOnMemberPet(e, j, id) == 'CAST_COMPONENTS' then return end

                    -- One group click covered everyone in range: time them all, stop.
                    if groupCast and (result == 'CAST_SUCCESS' or result == 'CAST_TAKEHOLD') then
                        local expires = os.clock() + spellOrBuffDur(e.buff)
                        for k = 0, groupCount do
                            local kID = memberID(k)
                            if kID ~= 0 and (mq.TLO.Spawn(kID).Distance() or 999) < e.range then
                                e.timers[k] = expires
                            end
                        end
                        return
                    end
                end
            end
        end
    end
end

-- Single target without a group: cast on self unless a class-filter tag is present (mac:4614-4638)
local function castUngrouped(e)
    -- Check the buff itself: Spell().MyDuration returns 0 for AA-granted buffs and
    -- e.timers[0] may be 0.
    if e.buff ~= '' and onMe(e.buff) then return SKIP end
    if CLASS_FILTER_TAGS[e.p2] or e.timers[0] > os.clock() then return end
    mq.doevents()
    local result = _cast.castWhat(e.spell, mq.TLO.Me.ID(), 'buffs-nomem')
    if result == 'CAST_SUCCESS' then
        tellOthers()  -- no timer: the buff check above recasts it as soon as it's gone
    elseif result == 'CAST_HASBUFF' or result == 'CAST_TAKEHOLD' then
        e.timers[0] = os.clock() + 60  -- blocked by another buff; look again in a minute
    elseif result == 'CAST_COMPONENTS' then
        turnOff(e)
    end
end

-- Cast on my pet: AAs that target it, and mage spells that buff me through it (mac:4656)
local function castOnPet(e)
    -- Pet.Buff by name is the buff's slot number, not a spell: it has no .ID
    if e.timers[0] > os.clock() or onMe(e.buff) or (mq.TLO.Me.Pet.Buff(e.buff)() or 0) ~= 0 then return SKIP end
    local result = _cast.castWhat(e.spell, mq.TLO.Me.Pet.ID(), 'Buffs')
    if result == 'CAST_SUCCESS' or result == 'CAST_HASBUFF' then
        e.timers[0] = os.clock() + spellOrBuffDur(e.buff)
    end
end

-- A clicky without a tag: click it on me (mac:4661)
local function clickItem(e)
    local effect = mq.TLO.FindItem('=' .. e.spell).Clicky.Spell
    local buff   = effect.Name() or e.buff
    if e.timers[0] > os.clock() or effect.WillLand() == 0 or onMe(buff) then return SKIP end
    local result = _cast.castWhat(e.spell, mq.TLO.Me.ID(), 'Buffs')
    if result == 'CAST_SUCCESS' or result == 'CAST_HASBUFF' then
        e.timers[0] = os.clock() + spellOrBuffDur(buff)
    elseif result == 'CAST_COMPONENTS' then
        turnOff(e)
    end
end

-- Cast a plain buff by its target type. Returns STOP, SKIP or nil (see above).
local function castByTarget(e, forceGroup)
    -- A main assist in the group is handled with the other members.
    if e.p2 == 'ma' or e.p2 == 'dualma' or e.p2 == '!ma' then
        local inGroup
        e.maID, inGroup = findMainAssist()
        if e.p2 ~= '!ma' and e.maID ~= 0 and not inGroup then
            castOnOutsideMA(e)
            return SKIP
        end
    end

    local dual = DUAL_TAGS[e.p2] ~= nil
    if e.targetType:find('group v', 1, true) then
        castGroupBuff(e, forceGroup)
        return SKIP
    elseif e.targetType:find('self', 1, true) and not dual then
        -- Dual entries bypass this: WillLand() is unreliable for AA-granted buffs.
        castSelfBuff(e)
        return SKIP
    elseif e.targetType:find('single', 1, true) or dual then
        local groupCount = mq.TLO.Group.Members() or 0
        if groupCount > 0 or dual then return castOnMembers(e, groupCount) end
        return castUngrouped(e)
    elseif (mq.TLO.Me.Pet.ID() or 0) ~= 0
       and ((e.bookIs0 and e.targetType:find('pet', 1, true))
            or PET_TARGET_WORDS[e.spell:match('^%S+%s+(%S+)') or '']) then
        return castOnPet(e)
    -- ItemReady finds worn items too.
    elseif not CLASS_FILTER_TAGS[e.p2] and mq.TLO.Me.ItemReady('=' .. e.spell)() then
        return clickItem(e)
    end
end

-- ─── The pass ─────────────────────────────────────────────────────────────────

-- May a pass run at all? (mac:4171)
local function canBuff()
    if not _state.buffs.buffsOn or _state.session.iAmDead or mq.TLO.Me.Hovering() then return false end
    -- Bards are always "casting" a song; mac:4171 has no casting guard in CheckBuffs.
    if not _state.session.iAmABard
       and ((mq.TLO.Me.Casting.ID() or 0) ~= 0 or mq.TLO.Window('CastingWindow').Open()) then
        return false
    end
    if mq.TLO.Me.Invis() and mq.TLO.Me.Class.Name() ~= 'Rogue' then return false end
    return not (mq.TLO.Me.Moving()
                and (_state.session.chaseAssist or _state.movement.whoToChase == mq.TLO.Me.Name()))
end

-- Interleaved cure / heal / rez (mac:4218-4227)
local function healBetween()
    if _state.heal.curesOn > 0 then
        _heal.checkCures('Combat')
    elseif _state.heal.healsOn > 0 then
        if _state.timers.lastHealCheck <= os.clock() then
            _heal.checkHealth('CheckBuffs')
            if _state.heal.healInterval > 0 then
                _state.timers.lastHealCheck = os.clock() + _state.heal.healInterval
            end
        end
    elseif _state.heal.autoRezOn > 0 then
        _heal.rezCheck('group')
    end
end

local function withoutRank(name)
    local rkPos = name:find(' Rk%.', 1)
    return rkPos and name:sub(1, rkPos - 1) or name
end

-- Read entry i: |pipe-split, Dual normalization, ${...}, ranks (mac:4233-4293). Returns nil
-- for an alias or a ${...} without a value.
local function readEntry(i, text)
    local spell, p2, p3, p4, p5 = Buffs._parseEntry(text)
    if p2 == 'alias' then return nil end

    -- Evaluate embedded TLO expressions before any spell lookups.
    -- Mac auto-expands ${...} in variables; Lua requires an explicit mq.parse() call.
    if spell:find('%$%{') then
        spell = mq.parse(spell)
        if spell == 'NULL' or spell == '' then
            printf('\ayKissAssist \awBuffs slot %d: TLO resolved to NULL - skipping (%s)', i, text)
            return nil
        end
    end
    if p3:find('%$%{') then p3 = mq.parse(p3) end

    -- Resolve base spell name to highest rank in the character's book before any TLO lookups.
    -- Allows INI entries like 'Aura of Foo|Aura' to match 'Aura of Foo Rk. II' automatically.
    local buff
    if DUAL_TAGS[p2] then
        p3   = _utils.resolveSpellRank(p3)
        buff = p3
    else
        spell = _utils.resolveSpellRank(spell)
        buff  = spell
    end
    -- Non-gold buffs have no rank in their name (mac:4273-4293)
    if not _state.misc.redguides then buff = withoutRank(buff) end
    return { i = i, text = text, spell = spell, buff = buff, p2 = p2, p3 = p3, p4 = p4, p5 = p5 }
end

-- Add what the spell says: its range and target type (mac:4295-4305, 4491, 4640), and the
-- entry's timers.
local function addSpellInfo(e)
    -- bookTT: TargetType from spellbook entry; '0' when not in book
    e.bookTT = '0'
    local bookSlot = mq.TLO.Me.Book(e.spell)()
    if bookSlot and bookSlot ~= 0 then
        local bookID = mq.TLO.Me.Book(bookSlot).ID()
        if bookID and bookID ~= 0 then
            e.bookTT = mq.TLO.Spell(bookID).TargetType() or '0'
            -- mac:4297 (rev 040): unknown book TT is treated as single
            if e.bookTT:lower() == 'unknown' then e.bookTT = 'single' end
        end
    end
    e.bookIs0 = e.bookTT == '0'
    -- Prefer book TT, fall back to direct spell TT. MQ2 returns capitalized strings
    -- ("Self", "Single", "Group v2") so lowercase before comparing.
    e.targetType = (e.bookIs0 and mq.TLO.Spell(e.spell).TargetType() or e.bookTT):lower()

    local range = math.max(tonumber(mq.TLO.Spell(e.spell).Range()) or 0, tonumber(mq.TLO.Spell(e.spell).AERange()) or 0)
    e.range = range == 0 and 100 or range

    -- Ensure per-slot timer row exists for out-of-range indices
    local timers = _state.buffs.slotTimers
    if not timers[e.i] then
        timers[e.i] = {}
        for j = 0, 5 do timers[e.i][j] = 0 end
    end
    e.timers = timers[e.i]
end

-- One entry of the list. Returns STOP, SKIP or nil (see above).
local function checkEntry(i, slot, forceGroup)
    local text = slot.name or ''
    if mq.TLO.Me.Invis() then return STOP end

    -- Drain events (mac:4208-4211)
    mq.doevents()
    if _state.session.paused then return STOP end  -- soft pause (#353)

    -- A called target (/switchnow) with no aggro target: re-sync the combat
    -- target before buffing (mac:4212 CombatTargetCheck 0), so the aggro bail
    -- below sees it.
    if (_state.combat.calledTargetID or 0) ~= 0 and (tonumber(_state.combat.aggroTargetID) or 0) == 0 then
        require('modules.combat').combatTargetCheck(0)
    end

    -- Aggro bail (mac:4213)
    local aggroID = _state.combat.aggroTargetID
    if mobClose(aggroID) then return STOP end

    if text:find('|0', 1, true) then return SKIP end  -- mac:4214
    healBetween()
    if text == 'null' or text == 'NULL' then return SKIP end  -- mac:4228

    local e = readEntry(i, text)
    if not e then return SKIP end

    -- Combat / invis / readBuffs timer bail (mac:4308-4309)
    if _state.combat.combatStart or (aggroID ~= '' and aggroID ~= '0') then return STOP end
    if _state.session.iAmDead or mq.TLO.Me.Invis() then return STOP end
    if _state.timers.readBuffs > os.clock() then return STOP end

    local condNo = slot.condNo or 0
    if condNo > 0 and _cond and not _cond.eval(condNo) then return SKIP end

    addSpellInfo(e)
    if castTag(e) then return SKIP end
    return castByTarget(e, forceGroup)
end

-- Restore misc gem after buff pass (mac:4701-4705)
local function restoreMiscGem()
    local c = _state.cast
    if (c.miscGemRemem or 0) == 0 then return end
    local miscGem, spell = c.miscGem or 0, c.reMemMiscSpell or ''
    if miscGem <= 0 or spell == '' then return end
    local currentName = (mq.TLO.Me.Gem(miscGem).Name() or ''):lower()
    if currentName ~= spell:lower() or c.reMemCastLW then
        c.reMemCast                = true
        local prevDontMove         = _state.movement.dontMoveMe
        _state.movement.dontMoveMe = true
        _cast.castReMem(spell, true, 'buffs')
        _state.movement.dontMoveMe = prevDontMove  -- keep a configured DontMoveMe=1
    end
end

-- Mirrors Sub CheckBuffs (mac:4170-4660).
-- Guards → PowerSource refuel → mount cast → each entry → power source, spare gem, timer.
function Check.checkBuffs(forceGroup)
    if not canBuff() then return end

    refuelPowerSource()  -- mac:4192
    Buffs.castMount()    -- mac:4200

    local savedTargetID = mq.TLO.Target.ID() or 0
    for i, slot in ipairs(_state.buffs.buffsArray) do  -- mac:4207
        local result = SKIP ---@type string?
        if slot then result = checkEntry(i, slot, forceGroup or false) end
        if result == STOP then return end
        -- Only re-target when the target actually changed
        if result ~= SKIP and savedTargetID ~= 0 and (mq.TLO.Target.ID() or 0) ~= savedTargetID then
            mq.cmdf('/squelch /target id %d', savedTargetID)
        end
    end

    equipPowerSource()
    restoreMiscGem()

    -- Throttle the next pass to CheckBuffsTimer seconds (mac:4700). Joined,
    -- /buffgroup and WornOff reset it so those still rebuff right away.
    local aggroID = _state.combat.aggroTargetID or ''
    if _state.timers.readBuffs <= os.clock() and (aggroID == '' or aggroID == '0') then
        _state.timers.readBuffs = os.clock() + (_state.buffs.checkBuffsTimer or 15)
    end
end

return Check
