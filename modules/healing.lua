local mq     = require('mq')
local Config = require('modules.core.config')

local Heal = {}

local _state, _utils, _cast, _cond, _movement, _comms

-- Spell priority table for SHD/NEC corpse summoning (mac:15386-15422).
-- Checked in order; first entry whose spell is memmed AND whose maxLevel >= target level is used.
-- Summon Remains AA handled separately (requires coffins > 3).
local SUMMON_CORPSE_SPELLS = {
    { spell = "Tormentor's Proclamation",   maxLevel = 999 },
    { spell = "Death's Proclamation",       maxLevel = 125 },
    { spell = "Thanatos' Proclamation",     maxLevel = 120 },
    { spell = "Duskreaper's Proclamation",  maxLevel = 115 },
    { spell = "Shadereaper's Proclamation", maxLevel = 110 },
    { spell = "Stormreaper's Proclamation", maxLevel = 105 },
    { spell = "Reaper's Proclamation",      maxLevel = 100 },
    { spell = "Reaper's Decree",            maxLevel = 95  },
    { spell = "Reaper's Beckon",            maxLevel = 90  },
    { spell = "Reaper's Call",              maxLevel = 85  },
    { spell = "Procure Corpse",             maxLevel = 80  },
    { spell = "Exhumer's Corpse",           maxLevel = 75  },
    { spell = "Conjure Corpse",             maxLevel = 70  },
}

-- One list from the config into State: 'Heals' (with the AutoRez entries and
-- the derived heal points and group heals) or 'Cures'. Called at init and by
-- Control.setEntries when the GUI edits a list, so an edit loads exactly what a
-- restart would.
function Heal.loadList(section)
    local h = _state.heal
    if section == 'Heals' then
        h.healsArray, h.autoRezArray = {}, {}
        h.groupHealArray, h.groupHealTimers = {}, {}
        h.singleHealPoint, h.singleHealPointMA, h.singleHealPointRange = 0, 0, 0
        local healsRaw = Config.get('Heals', 'Heals', nil)
        if type(healsRaw) == 'table' then
            for _, slot in ipairs(Config.parseCondArray(healsRaw)) do
                if slot and slot.name and slot.name ~= '' and slot.name ~= 'NULL' and slot.name ~= 'null' then
                    -- Rez spells live in the Heals array tagged with a rez type in the 3rd
                    -- field (e.g. 'Gift of Resurrection|0|rez'). The .mac hoists these out of
                    -- Heals into a dedicated AutoRez array at load (mac:6087-6111); mirror that
                    -- so rezWithCheck can find them and the heal rotation ignores them.
                    local rezType = (slot.name:match('^[^|]+|[^|]+|([^|]*)') or ''):lower()
                    if rezType:find('rez', 1, true) then
                        h.autoRezArray[#h.autoRezArray + 1] = slot
                    else
                        h.healsArray[#h.healsArray + 1] = slot
                    end
                end
            end
        end

        -- Derive singleHealPoint/MA/Range from healsArray (mirrors FindSingleHeals, mac:12012)
        for _, entry in ipairs(h.healsArray) do
            local spell = entry.name:match('^([^|]+)') or ''
            local pct   = tonumber(entry.name:match('^[^|]+|([^|]+)')) or 0
            local tag   = (entry.name:match('^[^|]+|[^|]+|([^|]*)') or ''):lower()
            if tag == 'ma' then
                if pct > h.singleHealPointMA then h.singleHealPointMA = pct end
            else
                if pct > h.singleHealPoint then h.singleHealPoint = pct end
            end
            local r = mq.TLO.Spell(spell).Range() or 0
            if r > h.singleHealPointRange then h.singleHealPointRange = r end
        end
        if h.singleHealPoint    == 0 then h.singleHealPoint    = 99  end
        if h.singleHealPointMA  == 0 then h.singleHealPointMA  = h.singleHealPoint end
        if h.singleHealPointRange == 0 then h.singleHealPointRange = 200 end
        -- Build groupHealArray from healsArray (mirrors FindGroupHeals mac:12075).
        -- Include spells whose TargetType contains 'group' (catches Group v2/v3 etc.)
        -- or TargetType 'Targeted AE' when the entry tag is not 'MA' or 'ME'.
        for _, entry in ipairs(h.healsArray) do
            local spell = entry.name:match('^([^|]+)') or ''
            local tag   = entry.name:match('^[^|]+|[^|]+|([^|]*)') or ''
            if spell ~= '' then
                local tt    = mq.TLO.Spell(spell).TargetType() or ''
                local ttLow = tt:lower()
                local isGroup = ttLow:find('group', 1, true) ~= nil
                local isAE    = tt == 'Targeted AE' and tag ~= 'MA' and tag ~= 'ME'
                local isSingleSelf = ttLow == 'self' or ttLow == 'single'
                if (isGroup or isAE) and not isSingleSelf then
                    local n = #h.groupHealArray + 1
                    h.groupHealArray[n]  = entry
                    h.groupHealTimers[n] = 0
                end
            end
        end

        -- [Heals] AutoRez entries: SpellName|arg2|RezType (rez/rezooc/rezcombat)
        local autoRezRaw = Config.get('Heals', 'AutoRez', nil)
        if type(autoRezRaw) == 'table' then
            for _, slot in ipairs(Config.parseCondArray(autoRezRaw)) do
                if slot and slot.name and slot.name ~= '' and slot.name ~= 'NULL' and slot.name ~= 'null' then
                    h.autoRezArray[#h.autoRezArray + 1] = slot
                end
            end
        end
    elseif section == 'Cures' then
        h.curesArray = {}
        local curesRaw = Config.get('Cures', 'Cures', nil)
        if type(curesRaw) == 'table' then
            for _, slot in ipairs(Config.parseCondArray(curesRaw)) do
                if slot and slot.name and slot.name ~= '' and slot.name ~= 'NULL' and slot.name ~= 'null' then
                    h.curesArray[#h.curesArray + 1] = slot
                end
            end
        end
    end
end

function Heal.init(state, utils, cast, cond, movement, comms)
    _state    = state
    _utils    = utils
    _cast     = cast
    _cond     = cond
    _movement = movement
    _comms    = comms

    -- Derive medStat from class once (Mana for casters, Endurance for melee/hybrids without mana; mirrors DoWeMed mac:3852)
    local MANA_CLASSES = {BST=true,BRD=true,CLR=true,DRU=true,ENC=true,MAG=true,NEC=true,PAL=true,RNG=true,SHM=true,SHD=true,WIZ=true}
    local initClass = mq.TLO.Me.Class.ShortName() or ''
    _state.heal.medStat = MANA_CLASSES[initClass] and 'Mana' or 'Endurance'

    Heal.loadSettings()
end

-- The heal, cure and med settings from the config into State. Mirrors Bind_Settings
-- heals/cures/general-med sections (kissassist.mac:14750). Defaults match LoadIni
-- defaults in the mac.
function Heal.loadSettings()
    -- [General] medding (GroupWatchOn/GroupWatchCheck are read by modules/pull/groupwatch.lua)
    _state.heal.medOn           = Config.get('General', 'MedOn',     '1') == '1'
    _state.heal.medStart        = tonumber(Config.get('General', 'MedStart',   '20'))  or 20
    _state.heal.medStop         = tonumber(Config.get('General', 'MedStop',    '100')) or 100
    _state.heal.medCombat       = Config.get('General', 'MedCombat', '0') == '1'
    local rawCRO = tonumber(Config.get('General', 'CorpseRecoveryOn', '0')) or 0
    if rawCRO == 1 then
        local cls = (mq.TLO.Me.Class.ShortName() or ''):lower()
        if cls == 'shd' or cls == 'nec' then
            local coffins = mq.TLO.FindItemCount('Tiny Jade Inlaid Coffin')() or 0
            if coffins < 2 or (mq.TLO.Me.Level() or 0) < 70 then rawCRO = 2 end
        elseif cls == 'rog' then
            if not mq.TLO.Me.AltAbility('Shroud of Stealth')() then rawCRO = 2 end
        else
            rawCRO = 2
        end
    end
    _state.heal.corpsRecoveryOn = rawCRO

    -- [Heals]
    _state.heal.healsOn         = tonumber(Config.get('Heals', 'HealsOn', '0')) or 0
    _state.heal.healInterval    = tonumber(Config.get('Heals', 'HealInterval', '0'))  or 0
    _state.heal.autoRezOn       = tonumber(Config.get('Heals', 'AutoRezOn', '0')) or 0
    -- XTarHeal: 0 off, 1 group + XTarget slots, 2 XTarget slots only (mac:6412, 6446)
    _state.heal.xTarHeal        = tonumber(Config.get('Heals', 'XTarHeal', '0')) or 0
    _state.heal.xTarHealList    = Config.get('Heals', 'XTarHealList',    '')  or ''
    _state.heal.xTarToHeal      = {}
    if _state.heal.xTarHeal > 0 then Heal.setXTargetHealList(_state.heal.xTarHealList) end  -- mac:14784
    _state.heal.healGroupPetsOn = Config.get('Heals', 'HealGroupPetsOn', '0') == '1'
    _state.heal.rezMeLast       = Config.get('Heals', 'RezMeLast',       '0') == '1'
    -- Lua-only switch for the OOC guild/fellowship rez pass; the mac always runs it.
    _state.heal.rezGuildFellowship = Config.get('Heals', 'RezGuildFellowship', '1') ~= '0'

    Heal.loadList('Heals')
    -- Wire session flag used by castMem guard (cast.lua:488)
    _state.session.heals = _state.heal.healsOn > 0

    -- [Cures]
    _state.heal.curesOn = tonumber(Config.get('Cures', 'CuresOn', '0')) or 0

    Heal.loadList('Cures')

    _utils.debug('heals', string.format(
        'Heal.loadSettings done - healsOn=%d(%d spells) groupHeals=%d curesOn=%d(%d) autoRezOn=%d(%d) medOn=%s medStat=%s medStart=%d medStop=%d sHP=%d sHPma=%d sHPrange=%d',
        _state.heal.healsOn, #_state.heal.healsArray, #_state.heal.groupHealArray,
        _state.heal.curesOn, #_state.heal.curesArray,
        _state.heal.autoRezOn, #_state.heal.autoRezArray,
        tostring(_state.heal.medOn), _state.heal.medStat, _state.heal.medStart, _state.heal.medStop,
        _state.heal.singleHealPoint, _state.heal.singleHealPointMA, _state.heal.singleHealPointRange))
end

-- Classes that can cast heals on others (mirrors mac:6393 Select list)
local HEALING_CLASSES = {BST=true, CLR=true, ENC=true, SHM=true, DRU=true, RNG=true, PAL=true}

-- Most heal passes checkHealth runs back to back (HealAgain re-scans)
local MAX_HEAL_PASSES = 5

-- Classes that can cast group heals (mac:6522)
local GROUP_HEAL_CLASSES = {BST=true, CLR=true, SHM=true, DRU=true, PAL=true}

-- When a tap with a duration can be cast again (mac Spell${i}GM0), by spell name.
local _tapUntil = {}

-- 'tap' heal entry: a life tap cast on the fight target when my own HP is at or
-- below its HP% (mac:6604-6625). Returns true if the heal pass should stop there;
-- false (not usable now, or the cast didn't land) moves on to the next entry.
local function castTap(spell)
    local mobID = _state.combat.myTargetID or 0
    if _state.pull.pulled or not _state.combat.combatStart or mobID == 0 then return false end
    if os.clock() < (_tapUntil[spell] or 0) then return false end
    local mob = mq.TLO.Spawn('id ' .. mobID)
    if (mob.ID() or 0) == 0 or (mob.Type() or ''):lower() == 'corpse' then return false end
    local sp    = mq.TLO.Spell(spell)
    local range = tonumber(sp.Range()) or 0
    if range == 0 then range = 100 end
    if (mob.Distance() or 9999) > range then return false end
    -- An AE tap would wake a mezzed mob: try the next entry (#444)
    if require('modules.cc.mezlist').wouldWake(spell, mobID) then return false end

    _utils.debug('heals', 'castTap: %s on id %d', spell, mobID)
    local result = _cast.castWhat(spell, mobID, 'SingleHeal')
    if result == 'CAST_SUCCESS' then
        printf('\ag** %s for >> %s <<', spell, mq.TLO.Me.CleanName() or '')
        local dur = tonumber(sp.MyDuration.TotalSeconds()) or 0
        if dur > 0 then _tapUntil[spell] = os.clock() + dur end
        return true
    end
    return result == 'CAST_CANCELLED' or result == 'CAST_CASTING'
end

-- Iterate healsArray to find and cast the first spell whose threshold covers hpPct.
-- Mirrors Sub SingleHeal dispatch (mac:6546). targetID must already be resolved.
local function singleHeal(name, targetID, hpPct, sentFrom)
    if mq.TLO.Me.Moving() or mq.TLO.Me.Hovering() then return end
    if mq.TLO.Me.Invis() and _state.combat.aggroTargetID == '' then return end
    if not targetID or targetID == 0 then return end

    local tgt       = mq.TLO.Spawn('id ' .. targetID)
    local tgtType   = (tgt.Type() or ''):lower()
    local tgtClass  = tgt.Class.ShortName() or ''
    local tgtDist   = tgt.Distance() or 9999
    local inGroup   = (mq.TLO.Spawn('id ' .. targetID .. ' group').ID() or 0) ~= 0
    local myID      = mq.TLO.Me.ID() or 0
    local maID      = mq.TLO.Spawn('=' .. (_state.session.mainAssist or '')).ID() or 0
    local myClass   = mq.TLO.Me.Class.ShortName() or ''
    local petsOn    = _state.heal.healGroupPetsOn

    -- class / !class lists are comma-separated class short names in field 4
    local function classListed(list)
        for c in (list or ''):gmatch('[^,]+') do
            if c:upper() == tgtClass then return true end
        end
        return false
    end

    for _, slot in ipairs(_state.heal.healsArray) do
        if not slot then goto next_sh end
        local condNo    = slot.condNo or 0
        if condNo > 0 and _cond and not _cond.eval(condNo) then goto next_sh end
        local entry     = slot.name or ''
        local parts     = {}
        for p in (entry .. '|'):gmatch('([^|]*)|') do parts[#parts + 1] = p end
        local spell     = parts[1] or ''
        local threshold = tonumber(parts[2]) or 0
        local tag       = (parts[3] or ''):lower()
        if spell == '' or threshold <= 0 or hpPct > threshold then goto next_sh end

        -- Tag filters (mac:6585-6594)
        if tag == 'pet' and tgtType ~= 'pet' then goto next_sh end
        if tag == 'me' and targetID ~= myID then goto next_sh end
        if tag == '!me' and targetID == myID then goto next_sh end
        if tag == 'class' and not classListed(parts[4]) then goto next_sh end
        if tag == '!class' and classListed(parts[4]) then goto next_sh end
        if tag == 'pet' and not petsOn then goto next_sh end
        if tag == 'ma' and targetID ~= maID then goto next_sh end
        if tag == '!ma' and targetID == maID then goto next_sh end
        -- Life taps go on the fight target and only heal me
        if tag:find('tap', 1, true) then
            if targetID == myID and castTap(spell) then return end
            goto next_sh
        end
        -- Nuke heals are cast on a mob, never on the friend being healed (not ported)
        if tag:find('mob', 1, true) then goto next_sh end

        do
            local sp       = mq.TLO.Spell(spell)
            local tt       = sp.TargetType() or ''
            -- Group-only spells (mac:6595-6601)
            if tt:lower() == 'group v1' and not inGroup then goto next_sh end
            local groupOnlyLine = spell:find('Aegis of Superior Divinity', 1, true)
                or spell:find('Harmony of the Soul', 1, true)
                or spell:find('Divine Arbitration', 1, true)
            if groupOnlyLine and (tgtType == 'pet' or not inGroup) then goto next_sh end
            if (myClass == 'DRU' or myClass == 'SHM') and not inGroup
               and (spell:find('Intervention', 1, true) or spell:find('Survival', 1, true)) then
                goto next_sh
            end
            -- Range (mac:6580-6584): AERange for group spells, 100 if unknown
            local range = tonumber(sp.Range()) or 0
            if tt:find('Group v', 1, true) then range = tonumber(sp.AERange()) or 0 end
            if range == 0 then range = 100 end
            if tgtDist > range then goto next_sh end
        end

        _utils.debug('heals', string.format('singleHeal: %s (%d%%) -> %s', name, hpPct, spell))
        _state.heal.castHealPct = threshold  -- castSpell stops the heal above it (mac SHealPct)
        _cast.castWhat(spell, targetID, sentFrom)
        _state.heal.castHealPct = 0
        if _state.cast.castReturn == 'CAST_SUCCESS' then
            printf('\ag** %s on >> %s <<', spell, name or '')
            -- Check health again right away, except after healing a berserker (mac:6716)
            if tgtClass ~= 'BER' then _state.heal.healAgain = true end
        elseif _state.cast.castReturn == 'CAST_CANCELLED' then
            _state.heal.healAgain = true  -- mac:6718-6720
        end
        -- This heal can't be used right now: try the next one instead of giving up
        if _state.cast.castReturn == 'CAST_COND_FAILED' or _state.cast.castReturn == 'CAST_NOT_FOUND' then
            goto next_sh
        end
        do return end
        ::next_sh::
    end
end

-- Build heal.xTarToHeal, the XTarget slots XTarHeal watches, from XTarHealList.
-- Port of Sub SetXTargetHealList (mac:15266-15321):
--   '5|6|7' or '5'  those slots; a 0 or non-number ends the list (so the mac's
--                   placeholder text "Xtar slots here Example: 5|6|7" means none)
--   'all'           every slot not set to Auto Hater (warns about those)
--   'auto'          the same, without the warnings
--   'autopc'        only slots set to Specific PC
-- The mac tests Select[HealList,...] with the literal word, so auto/autopc never
-- matched there; they're ported as intended. Returns the slot list.
function Heal.setXTargetHealList(list)
    local slots = {}
    local total = (_state.combat and _state.combat.xSlotTotal) or 20
    local v     = tostring(list or ''):match('^%s*(.-)%s*$'):lower()
    if v == 'all' or v == 'auto' or v == 'autopc' then
        for i = 1, total do
            local tt = mq.TLO.Me.XTarget(i).TargetType() or ''
            if tt == 'Auto Hater' then
                if v == 'all' then
                    printf('\ayXTarget %d is assigned as Auto Hater. You may want to fix this when using the ALL tag.', i)
                end
            elseif v ~= 'autopc' or tt == 'Specific PC' then
                slots[#slots + 1] = i
            end
        end
    elseif v ~= '' and v ~= 'null' then
        for entry in v:gmatch('[^|]+') do
            local n = math.floor(tonumber(entry) or 0)
            if n == 0 then break end
            if n > 0 and n <= total then
                slots[#slots + 1] = n
                if (mq.TLO.Me.XTarget(n).TargetType() or '') == 'Auto Hater' then
                    printf('\ayXTarget %d is assigned as Auto Hater. You may want to fix this.', n)
                end
            end
        end
    end
    _state.heal.xTarToHeal = slots
    return slots
end

-- Heal my own pet with the heal list's 'pet' entries (e.g. 'Mend Companion|60|pet').
-- Port of Sub DoPetHealStuff (mac:6777-6795), called from checkHealth while PetOn is
-- set and the pet is hurt. Unlike the group scan's 'pet' entries, this doesn't need
-- HealGroupPetsOn. Stops after the first heal that lands; the mac keeps going down
-- the list, but HealAgain re-scans right after a heal anyway. The mac's
-- PetHealTimer is set but never read, so it isn't ported.
function Heal.doPetHealStuff()
    local pet   = mq.TLO.Me.Pet
    local petID = pet.ID() or 0
    if petID == 0 then return end
    local petPct  = pet.PctHPs() or 100
    local petDist = pet.Distance() or 9999
    for _, slot in ipairs(_state.heal.healsArray or {}) do
        local parts = {}
        for p in ((slot.name or '') .. '|'):gmatch('([^|]*)|') do parts[#parts + 1] = p end
        local spell     = parts[1] or ''
        local threshold = tonumber(parts[2]) or 0
        local tag       = (parts[3] or ''):lower()
        local condNo    = slot.condNo or 0
        if tag == 'pet' and spell ~= '' and threshold > 0 and petPct <= threshold
                and (condNo == 0 or not _cond or _cond.eval(condNo)) then
            local range = tonumber(mq.TLO.Spell(spell).Range()) or 0
            if range == 0 then range = 100 end  -- as singleHeal
            if petDist < range then
                _utils.debug('heals', string.format('doPetHealStuff: pet %d%% -> %s', petPct, spell))
                _cast.castWhat(spell, petID, 'Heal')
                if _state.cast.castReturn == 'CAST_SUCCESS' then
                    printf('\ag** %s on >> %s <<', spell, pet.CleanName() or 'pet')
                    _state.heal.healAgain = true
                    return
                end
            end
        end
    end
end

-- One pass of Sub CheckHealth's heal loop (mac:6385-6532): self, MA, most hurt
-- (group and XTarget), group heal, my pet. Returns true to end the loop early.
local function healPass()
    local healsOnVal = _state.heal.healsOn

    -- Self-heal check; a self heal that lands starts the pass over (mac:6389-6391)
    local selfPct = mq.TLO.Me.PctHPs() or 100
    if selfPct < _state.heal.singleHealPoint then
        singleHeal(mq.TLO.Me.CleanName(), mq.TLO.Me.ID(), selfPct, 'SingleHeal')
        if _state.heal.healAgain then return false end
    end

    -- Self-only mode: stop here (mac:6392)
    if healsOnVal == 4 then return true end

    -- Only classes that can heal others check the MA and the group (mac:6394); the
    -- group heal and pet heal checks below still run for everyone, as in the mac.
    local myClass       = mq.TLO.Me.Class.ShortName() or ''
    local canHealOthers = HEALING_CLASSES[myClass] or false

    -- MA out-of-group heal (healsOn 1 or 3)
    if canHealOthers and (healsOnVal == 1 or healsOnVal == 3) then
        local maName = _state.session.mainAssist
        if maName ~= '' then
            ---@diagnostic disable-next-line: undefined-field
            local maID  = mq.TLO.Spawn('=' .. maName .. ' pc').ID()  or 0
            ---@diagnostic disable-next-line: undefined-field
            local maPct = mq.TLO.Spawn('=' .. maName .. ' pc').PctHPs() or 100
            ---@diagnostic disable-next-line: undefined-field
            local maType = mq.TLO.Spawn('=' .. maName .. ' pc').Type() or ''
            if maID ~= 0 and maType ~= 'corpse' and maID ~= mq.TLO.Me.ID()
                    and maPct < _state.heal.singleHealPointMA then
                singleHeal(maName, maID, maPct, 'SingleHeal')
            end
        end
    end

    -- Most-hurt scan (healsOn 1 or 2, mac:6405): group members unless XTarHeal is 2
    -- (XTarget only), then the XTarHealList slots when XTarHeal is on.
    local xTarHeal  = _state.heal.xTarHeal or 0
    local inAGroup  = (mq.TLO.Group.Members() or 0) > 0
    if canHealOthers and (healsOnVal == 1 or healsOnVal == 2) and (inAGroup or xTarHeal > 0) then
        local mostHurtName = ''
        local mostHurtID   = 0
        local mostHurtPct  = 100
        -- HealsOn=2 leaves the MA (and the MA's pet) to the MA heal path (mac:6414)
        local skipMAID = 0
        if healsOnVal == 2 and (_state.session.mainAssist or '') ~= '' then
            skipMAID = mq.TLO.Spawn('=' .. _state.session.mainAssist).ID() or 0
        end

        for i = 0, (inAGroup and xTarHeal ~= 2) and 5 or -1 do
            local m = mq.TLO.Group.Member(i)
            ---@diagnostic disable-next-line: undefined-field
            local mID   = m and m.ID()       or 0
            ---@diagnostic disable-next-line: undefined-field
            if skipMAID ~= 0 and (mID == skipMAID or (m and (m.Pet.ID() or 0) == skipMAID)) then
                goto next_member
            end
            ---@diagnostic disable-next-line: undefined-field
            local mType = m and m.Type()     or ''
            ---@diagnostic disable-next-line: undefined-field
            local mPct  = m and m.PctHPs()   or 100
            ---@diagnostic disable-next-line: undefined-field
            local mDist = m and m.Distance() or 9999

            if mID > 0 and mType ~= 'corpse' and mPct >= 1
                    and mDist <= _state.heal.singleHealPointRange then
                ---@diagnostic disable-next-line: undefined-field
                local mClass = m and m.Class.ShortName() or ''
                ---@diagnostic disable-next-line: undefined-field
                local mLevel = m and m.Level() or 0
                -- Berserkers at 95+ only healed below 70% (mac:6418)
                local eligible = (mClass ~= 'BER') or (mLevel < 95) or (mPct < 70)
                if eligible and mPct < mostHurtPct then
                    ---@diagnostic disable-next-line: undefined-field
                    mostHurtName = m.CleanName() or ''
                    mostHurtID   = mID
                    mostHurtPct  = mPct
                end

                -- Pet check (mac:6435). Cleric/wizard "pets" (hammers, swords) aren't healed.
                if _state.heal.healGroupPetsOn and mClass ~= 'CLR' and mClass ~= 'WIZ' then
                    ---@diagnostic disable-next-line: undefined-field
                    local petID  = m.Pet.ID()     or 0
                    ---@diagnostic disable-next-line: undefined-field
                    local petPct = m.Pet.PctHPs() or 100
                    if petID > 0 and petPct < mostHurtPct then
                        ---@diagnostic disable-next-line: undefined-field
                        mostHurtName = m.Pet.CleanName() or ''
                        mostHurtID   = petID
                        mostHurtPct  = petPct
                    end
                end
            end
            ::next_member::
        end

        -- XTarget slots (mac:6446-6460, 6497-6511). The Auto Hater slot holds mobs.
        if xTarHeal > 0 then
            for _, slot in ipairs(_state.heal.xTarToHeal or {}) do
                if slot ~= _state.combat.xTSlot then
                    local x    = mq.TLO.Me.XTarget(slot)
                    local xID  = x.ID() or 0
                    local xPct = x.PctHPs() or 100
                    if xID > 0 and (x.Type() or ''):lower() ~= 'corpse' and xPct >= 1
                            and (x.Distance() or 9999) <= _state.heal.singleHealPointRange
                            and xPct < mostHurtPct then
                        mostHurtName = x.CleanName() or ''
                        mostHurtID   = xID
                        mostHurtPct  = xPct
                    end
                end
            end
        end

        if mostHurtID ~= 0 and mostHurtPct < _state.heal.singleHealPoint then
            singleHeal(mostHurtName, mostHurtID, mostHurtPct, 'SingleHeal')
        end
    end

    -- Group heal dispatch: only for group-heal-capable classes when 2+ members are below 90% HP (mac:6522-6530)
    if GROUP_HEAL_CLASSES[myClass] then
        ---@diagnostic disable-next-line: undefined-field
        local avgHPs = mq.TLO.Group.AvgHPs() or 100
        ---@diagnostic disable-next-line: undefined-field
        local injured90 = mq.TLO.Group.Injured(90)() or 0
        if avgHPs < 100 and (mq.TLO.Group.Members() or 0) > 0 and injured90 > 1 then
            Heal.doGroupHealStuff()
        end
    end

    -- My own pet (mac:6531): any class with a 'pet' heal in the list.
    if _state.pet and _state.pet.on and (mq.TLO.Me.Pet.ID() or 0) > 0
            and (mq.TLO.Me.Pet.PctHPs() or 100) < 100 then
        Heal.doPetHealStuff()
    end
    return false
end

-- Port of Sub CheckHealth (mac:6368). Identifies who needs healing and dispatches singleHeal.
-- sentFrom: caller tag ('MainLoop', 'CheckForCombat', etc.)
function Heal.checkHealth(sentFrom)
    if _state.heal.healsOn == 0 then return end
    if (mq.TLO.Me.Casting.ID() or 0) ~= 0 then return end
    if mq.TLO.Me.Invis() and _state.combat.aggroTargetID == '' then return end
    -- mac:6369 skips only when medding WITH MedCombat; a stale medding flag must not block combat heals.
    if _state.heal.medding and _state.heal.medCombat then return end

    _utils.debug('heals', 'checkHealth enter ' .. sentFrom)

    -- HealAgain (mac:6383-6385): after a heal lands or a cast is cancelled, check
    -- again straight away instead of on the next main-loop pass. The mac can also
    -- repeat after other failed casts and has no limit; this repeats only for those
    -- two, at most MAX_HEAL_PASSES times in a row.
    for _ = 1, MAX_HEAL_PASSES do
        _state.heal.healAgain = false
        if healPass() or not _state.heal.healAgain then break end
    end
    _state.heal.healAgain = false

    -- Note: Heal.checkCures() is called from the combat loop (Step 5.6), not here,
    --       because checkCures() calls checkHealth() internally (mac:12617,12763).
    if _state.heal.autoRezOn > 0 then Heal.rezCheck() end

    _utils.debug('heals', 'checkHealth leave ' .. sentFrom)
end

-- Port of Sub DoGroupHealStuff (mac:6739). Iterates groupHealArray (group-target spells filtered
-- from healsArray at init). Fires the first spell whose threshold covers 2+ injured members and
-- whose per-slot HoT timer has expired. sentFrom='GroupHeal' bypasses the invis guard in castWhat.
function Heal.doGroupHealStuff()
    _utils.debug('heals', 'doGroupHealStuff enter')

    mq.doevents()

    for i, slot in ipairs(_state.heal.groupHealArray) do
        if not slot then break end
        local entry = slot.name or ''
        local spell = entry:match('^([^|]+)') or ''
        local pct   = tonumber(entry:match('^[^|]+|([^|]+)')) or 0
        -- Mac returns on first empty/zero-threshold entry (mac:6749)
        if spell == '' or pct == 0 then break end
        local condNo = slot.condNo or 0
        if condNo > 0 and _cond and not _cond.eval(condNo) then goto next_gh end

        if os.clock() >= _state.heal.groupHealTimers[i] then
            ---@diagnostic disable-next-line: undefined-field
            local injured = mq.TLO.Group.Injured(pct)() or 0
            if injured > 1 then
                _utils.debug('heals', string.format('doGroupHealStuff: %s pct=%d injured=%d', spell, pct, injured))
                _cast.castWhat(spell, mq.TLO.Me.ID(), 'GroupHeal')
                if _state.cast.castReturn == 'CAST_SUCCESS' then
                    printf('\ag** %s on >> Group <<', spell)
                    local dur = mq.TLO.Spell(spell).MyDuration.TotalSeconds() or 0
                    _state.heal.groupHealTimers[i] = os.clock() + dur
                    _state.heal.healAgain = true
                    _utils.debug('heals', string.format('doGroupHealStuff: %s cast ok, timer=%ds', spell, dur))
                    return
                end
            end
        end
        ::next_gh::
    end

    _utils.debug('heals', 'doGroupHealStuff leave')
end

-- Port of DoPetMedStuff, the end of Sub DoWeMed (mac:4141-4163). A pullerpettank
-- or hunterpettank whose pet is at or below 50% HP (or any time with
-- PetForceHealOnMed) heals the pet up to MedStop before the next pull. The mac
-- blocks in a loop; here heal.petMedding holds pulls (init.lua Phase 9,
-- findMobToPull, the Pull tab's hold line) and each call casts one |pet heal.
-- The hold ends when the pet is gone, reaches MedStop, or a mob has aggro.
-- Like the mac, the heals are tried from the bottom of the list up and the
-- entry's HP field only has to be non-zero (the pet need not be under it).
local PET_MED_ROLES = { pullerpettank = true, hunterpettank = true }
function Heal.doPetMedStuff()
    local h     = _state.heal
    local pet   = mq.TLO.Me.Pet
    local petID = pet.ID() or 0
    if not PET_MED_ROLES[_state.session.role] or petID == 0
            or _state.combat.aggroTargetID ~= '' then
        h.petMedding = false
        return
    end
    local petPct = pet.PctHPs() or 100
    if petPct >= h.medStop then
        if h.petMedding then _utils.debug('heals', 'doPetMedStuff: pet healed up') end
        h.petMedding = false
        return
    end
    if mq.TLO.Me.Invis() then return end  -- mac:4141; a cast would break invis
    if not h.petMedding then
        if petPct > 50 and not _state.pet.forceHealOnMed then return end
        h.petMedding = true
        printf('\ayWaiting on pet to full health before next pull')
    end

    local list    = h.healsArray or {}
    local petDist = pet.Distance() or 9999
    for j = #list, 1, -1 do
        local slot  = list[j]
        local parts = {}
        for p in ((slot.name or '') .. '|'):gmatch('([^|]*)|') do parts[#parts + 1] = p end
        local spell  = parts[1] or ''
        local hp     = tonumber(parts[2]) or 0
        local condNo = slot.condNo or 0
        if (parts[3] or ''):lower() == 'pet' and spell ~= '' and hp ~= 0
                and (condNo == 0 or not _cond or _cond.eval(condNo)) then
            local range = tonumber(mq.TLO.Spell(spell).Range()) or 0
            if range == 0 then range = 100 end  -- as doPetHealStuff
            if petDist < range then
                _utils.debug('heals', string.format('doPetMedStuff: pet %d%% -> %s', petPct, spell))
                _cast.castWhat(spell, petID, 'Med')
                if _state.cast.castReturn == 'CAST_SUCCESS' then
                    _comms.announce(string.format('%s on  >> %s <<', spell, pet.CleanName() or 'pet'), 'o')
                end
                return
            end
        end
    end
end

-- Roles that med their own health back up before pulling (mac:4102).
local HP_MED_ROLES = { puller = true, pullerpettank = true, hunter = true, hunterpettank = true }

local function announce(msg)
    if _comms and _comms.announce then _comms.announce(msg, 't') else printf('%s', msg) end
end

-- Port of Sub DoWeMed (mac:3836), non-blocking: heal.medding holds pulls and
-- each call sits, checks the stat, and ends the med at MedStop.
--   * Mana/endurance med below MedStart (mac:3873).
--   * MeddingInterrupted (mac:3875-3955, state 1): a mob ending a med leaves
--     heal.medInterrupted set, and after the fight the med resumes up to
--     MedStop even above MedStart ("Medding Interrupted ... time to Resume").
--     States 2-5 are the PullPause rest and GroupWatch waits, whose holds in
--     the port already survive a fight (Holds.pullPauseCheck, GroupWatch).
--   * Puller/hunter roles at or below 50% health med their HP up to MedStop
--     (mac:4102-4139, state 6), heal.medHP. Unlike the mac, an interrupted HP
--     med doesn't turn every later check into a mana med (its state 6 sticks).
--   * A bard stops its medley before it sits (mac:3917-3926 CastBardCheck 0 +
--     /twist clear); Bard.doBardStuff leaves the OOC medley off while medding.
--     With a MedMedley set it sings that instead (mac TwistMed, Bard.singMed):
--     one song seated, several standing. Not for an HP med (mac:4102 just sits).
-- Not ported: MedForceOn (MA sitting) and the medding
-- CalledTargetID handling. Called from the main loop (init.lua).
function Heal.doWeMed()
    local h = _state.heal
    local isBard = _state.session.iAmABard
    -- One pass of posture: sing the med songs or stop the medley, then sit.
    local function sitOrSing(stopSongs)
        if isBard then
            local bard = require('modules.bard')
            local how  = not h.medHP and bard.singMed() or nil
            if how == 'stand' then return end
            if not how and stopSongs then bard.stopMedley() end
        end
        if not mq.TLO.Me.Mount.ID() and not mq.TLO.Me.Sitting() then mq.cmd('/sit') end
    end
    local function endSongs()
        if isBard then require('modules.bard').endMed() end
    end
    if not h.medOn then
        endSongs()
        -- MedOn turned off mid-med: don't keep holding pulls
        h.medding, h.medHP, h.medInterrupted, h.petMedding = false, false, false, false
        return
    end
    -- Wait out a cast, but not a bard's song: the OOC medley keeps one playing
    -- nearly all the time, so waiting on it would mean a bard never meds.
    local bardSong = isBard and (mq.TLO.Me.BardSongPlaying() or _state.bard.medPlaying)
    if not bardSong and ((mq.TLO.Me.Casting.ID() or 0) ~= 0 or mq.TLO.Window('CastingWindow').Open()) then return end
    -- Only med in combat if medCombat is on (mac:3838). A mob on us ends a med
    -- in progress, as the mac's med loop does (mac:4042-4053); otherwise a stale
    -- medding flag would keep holding pulls (chain pulls) through the fight.
    if not h.medCombat and _state.combat.aggroTargetID ~= '' then
        if h.medding and not h.medHP and not h.medInterrupted then
            h.medInterrupted = true  -- resume after the fight (mac MeddingInterrupted)
            _utils.debug('heals', 'doWeMed: med interrupted by a mob')
        end
        h.medding, h.medHP, h.petMedding = false, false, false
        endSongs()
        return
    end
    if mq.TLO.Me.Moving() then return end
    Heal.doPetMedStuff()

    local stat = h.medStat
    if stat == '' then return end
    local me = mq.TLO.Me
    local pct
    if stat == 'Mana' then pct = me.PctMana() or 100 else pct = me.PctEndurance() or 100 end

    if not h.medding then
        local resume = h.medInterrupted and pct < h.medStop
        if pct < h.medStart or resume then
            h.medding, h.medHP = true, false
            printf('\awMedding until %s %d%% (now %d%%)', stat, h.medStop, pct)
            if pct < h.medStart then
                announce(string.format('My %s is %d%% time to med.', stat, pct))
            else
                announce(string.format('Medding Interrupted. My %s is %d%% time to Resume.', stat, pct))
            end
        elseif h.medInterrupted then
            h.medInterrupted = false  -- already back at MedStop
        elseif HP_MED_ROLES[_state.session.role] and (me.PctHPs() or 100) <= 50 then
            h.medding, h.medHP = true, true
            printf('\awMedding to 100%% health')
            local mv = _state.movement
            if mv.returnToCamp and _movement and (mv.campX ~= 0 or mv.campY ~= 0) then
                local dy, dx = (me.Y() or 0) - mv.campY, (me.X() or 0) - mv.campX
                if math.sqrt(dx * dx + dy * dy) > 15 then _movement.doWeMove(0, 'dowemed') end
            end
        else
            return
        end
        -- mac:3917-3926: a bard stops its songs before it sits to med
        sitOrSing(true)
        return
    end

    local cur = h.medHP and (me.PctHPs() or 100) or pct
    if cur >= h.medStop then
        _utils.debug('heals', string.format('doWeMed: done medding %s at %d%%', h.medHP and 'HP' or stat, cur))
        h.medding, h.medHP, h.medInterrupted = false, false, false
        endSongs()
        -- Stay seated through a PullPause rest (Pull.pullPauseCheck stands us)
        -- or while GroupWatch waits on a member (it stands us when done).
        if me.Sitting() and not _state.pull.pauseHold and (h.gwWatchID or 0) == 0 then
            mq.cmd('/stand')
        end
    else
        -- Stop a song that started mid-med (a queued buff, say) unless it's a
        -- med song, and re-sit if something stood us up
        sitOrSing(bardSong)
    end
end

-- Port of Sub RezWithCheck (mac:6799). Selects the first ready rez spell from autoRezArray
-- that is legal for the current combat state. Returns spell name string or nil.
-- who='status': skip condition evaluation (just probe readiness).
-- RezType field (arg3): rez=always, rezooc=OOC-only, rezcombat=combat-only.
local function rezWithCheck()
    local inCombat = _state.combat.combatStart
        or (mq.TLO.SpawnCount('xtarhater radius ' .. (_state.combat.meleeDistance or 30))() or 0) > 0

    for _, slot in ipairs(_state.heal.autoRezArray) do
        if not slot then break end
        local entry = slot.name or ''
        if entry == '' or entry == 'null' or entry == 'NULL' then break end
        local condNo = slot.condNo or 0
        if condNo > 0 and _cond and not _cond.eval(condNo) then goto next_rz end
        local parts = {}
        for p in (entry .. '|'):gmatch('([^|]*)|') do parts[#parts + 1] = p end
        local spellName = parts[1] or ''
        local rezType   = (parts[3] or ''):lower()
        if spellName == '' then break end

        -- Validate rez type; stop on first unknown (mac:6807-6810)
        if rezType ~= 'rez' and rezType ~= 'rezooc' and rezType ~= 'rezcombat' then
            if rezType ~= '' and rezType ~= 'null' then
                _utils.debug('heals', 'rezWithCheck: invalid rez type ' .. rezType)
            end
            break
        end

        -- Filter by combat state, then check readiness (mac:6811-6817)
        local combatFiltered = (inCombat and rezType == 'rezooc')
                            or (not inCombat and rezType == 'rezcombat')
        if not combatFiltered then
            local rankName = mq.TLO.Spell(spellName).RankName() or spellName
            local ready = mq.TLO.Me.SpellReady(rankName)()
                or mq.TLO.Me.AltAbilityReady(spellName)()
                or mq.TLO.Me.ItemReady(spellName)()
            if ready then return spellName end
        end
        ::next_rz::
    end
    return nil
end

-- Port of Sub WriteDebuffs (mac:12569). Writes self-debuff state to KissAssist_Buffs.ini
-- for cross-character healer awareness. Called from main loop and after self-cures.
-- Only the non-DanNet path is implemented (DanNet is deprecated in the Lua port).
function Heal.writeDebuffs()
    local buffFile = _state.session.buffFileName
    local meID     = mq.TLO.Me.ID()

    ---@diagnostic disable-next-line: undefined-field
    local poison   = mq.TLO.Me.Poisoned.ID()   or 0
    ---@diagnostic disable-next-line: undefined-field
    local disease  = mq.TLO.Me.Diseased.ID()   or 0
    ---@diagnostic disable-next-line: undefined-field
    local cursed   = mq.TLO.Me.Cursed.ID()     or 0
    ---@diagnostic disable-next-line: undefined-field
    local restless = mq.TLO.Me.Song('Restless Curse').ID() or 0
    ---@diagnostic disable-next-line: undefined-field
    local corrupt  = mq.TLO.Me.Corrupted.ID()  or 0
    ---@diagnostic disable-next-line: undefined-field
    local mezzed   = mq.TLO.Me.Mezzed.ID()     or 0

    local curseTotal  = cursed + restless
    local debuffTotal = poison + disease + curseTotal + corrupt + mezzed

    if debuffTotal > 0 then
        if not _state.heal.needCuring then
            _state.heal.needCuring = true
            local debuffList = string.format('%d|%d|%d|%d|%d|%d',
                debuffTotal, poison, disease, curseTotal, corrupt, mezzed)
            mq.cmdf('/ini "%s" "%s" Debuffs "%s"', buffFile, tostring(meID), debuffList)
            _utils.debug('heals', 'writeDebuffs: writing ' .. debuffList)
            if _comms then
                _comms.broadcast('DEBUFFS', {
                    spawnID = meID,
                    total   = debuffTotal,
                    poison  = poison,
                    disease = disease,
                    curse   = curseTotal,
                    corrupt = corrupt,
                    mezzed  = mezzed,
                })
            end
        end
    else
        if _state.heal.needCuring then
            _state.heal.needCuring = false
            mq.cmdf('/ini "%s" "%s" Debuffs ""', buffFile, tostring(meID))
            _utils.debug('heals', 'writeDebuffs: cleared')
            if _comms then
                _comms.broadcast('DEBUFFS', { spawnID = meID, total = 0 })
            end
        end
    end
end

-- Who checkCures looks at (mac:12624-12644). CuresOn=2: self only. Otherwise the
-- boxes that wrote to this MacroQuest folder's KissAssist_Buffs.ini (.mac boxes
-- included) plus the kissassist-lua boxes that sent DEBUFFS over actors, on any
-- PC (#399); no duplicates. Nobody known: self.
function Heal._cureTargetIDs(curesOnVal, buffFile, meID)
    local idList = {}
    if curesOnVal == 2 then return { meID } end
    local seen = {}
    local function addID(n)
        n = tonumber(n)
        if n and n > 0 and not seen[n] then seen[n] = true; idList[#idList + 1] = n end
    end
    local sections = mq.TLO.Ini(buffFile)() or ''
    for id in sections:gmatch('[^|\n,]+') do addID(id) end
    for id in pairs(_state.heal.groupDebuffs or {}) do addID(id) end
    if #idList == 0 then idList[1] = meID end
    return idList
end

-- Port of Sub CheckCures (mac:12596). Iterates curesArray, checks targets for matching debuffs
-- via KissAssist_Buffs.ini (non-DanNet path), calls castWhat with sentFrom='Cure'.
-- CuresOn: 0=off 1=everyone-in-zone 2=self-only 3=group-only.
-- Also clears the MezBroke flag set by events.lua's onMezBroke.
function Heal.checkCures()
    if _state.heal.curesOn == 0 then return end
    if (mq.TLO.Me.Casting.ID() or 0) ~= 0 then return end
    if mq.TLO.Me.Invis() and _state.combat.aggroTargetID == '' then return end
    -- mac:12599: return when medding AND medCombat (don't interrupt combat-med for cures)
    if _state.heal.medding and _state.heal.medCombat then return end

    _utils.debug('heals', 'checkCures enter')

    local curesOnVal = _state.heal.curesOn
    local buffFile   = _state.session.buffFileName
    local meID       = mq.TLO.Me.ID()

    local idList = Heal._cureTargetIDs(curesOnVal, buffFile, meID)

    for _, targetID in ipairs(idList) do
        local spawn     = mq.TLO.Spawn('id ' .. tostring(targetID))
        local spawnType = spawn and spawn.Type() or ''
        if spawnType == '' or spawnType == 'Corpse' then goto next_target end
        local dist = spawn.Distance() or 9999
        if dist > 100 then goto next_target end

        -- CuresOn=3: skip targets not in our group, if there is one (mac:12657)
        if curesOnVal == 3 and (mq.TLO.Group.Members() or 0) > 0 then
            local inGroup = false
            for gi = 0, (mq.TLO.Group.Members() or 0) do
                local gm = mq.TLO.Group.Member(gi)
                ---@diagnostic disable-next-line: undefined-field
                if gm and gm.ID() == targetID then inGroup = true; break end
            end
            if not inGroup then goto next_target end
        end

        local cureCast = false

        for _, slot in ipairs(_state.heal.curesArray) do
            if not slot then goto next_cure end
            local condNo = slot.condNo or 0
            if condNo > 0 and _cond and not _cond.eval(condNo) then goto next_cure end
            local entry = slot.name or ''
            if entry == '' or entry == 'null' or entry == 'NULL' then goto next_cure end

            -- Parse: SpellName[|debuffType[|scope][|condN]] (mac:12665-12686)
            local parts = {}
            for p in (entry .. '|'):gmatch('([^|]*)|') do parts[#parts + 1] = p end
            local spellName = parts[1] or ''
            local arg2      = (parts[2] or ''):lower()
            local arg3      = (parts[3] or ''):lower()
            if spellName == '' then goto next_cure end

            -- Resolve debuff type and scope from pipe-delimited fields
            local debuffType, scope
            if arg2 == '' or arg2:find('cond', 1, true) then
                debuffType = ''; scope = 'everyone'
            elseif arg2 == 'me' then
                debuffType = ''; scope = 'me'
            else
                debuffType = arg2
                scope = (arg3 == 'me') and 'me' or 'everyone'
            end

            if scope == 'me' and targetID ~= meID then goto next_cure end

            -- Spell ready check: skip if nothing can cast it (mac:12695)
            local rankName = mq.TLO.Spell(spellName).RankName() or spellName
            local ready = mq.TLO.Me.SpellReady(rankName)()
                or mq.TLO.Me.AltAbilityReady(spellName)()
                or mq.TLO.Me.CombatAbilityReady(rankName)()
                or mq.TLO.Me.ItemReady(spellName)()
            if not ready then goto next_cure end

            -- Get debuff state: live TLO for self, ini cache for others (mac:12700-12727)
            local poison, disease, curse, corrupt, mezzed
            if targetID == meID then
                ---@diagnostic disable-next-line: undefined-field
                poison  = mq.TLO.Me.Poisoned.ID()  or 0
                ---@diagnostic disable-next-line: undefined-field
                disease = mq.TLO.Me.Diseased.ID()  or 0
                ---@diagnostic disable-next-line: undefined-field
                local cursedID  = mq.TLO.Me.Cursed.ID() or 0
                ---@diagnostic disable-next-line: undefined-field
                local restlesID = mq.TLO.Me.Song('Restless Curse').ID() or 0
                curse   = cursedID + restlesID
                ---@diagnostic disable-next-line: undefined-field
                corrupt = mq.TLO.Me.Corrupted.ID() or 0
                ---@diagnostic disable-next-line: undefined-field
                mezzed  = mq.TLO.Me.Mezzed.ID()   or 0
                if (poison + disease + curse + corrupt + mezzed) == 0 then break end
            else
                -- Prefer real-time actor broadcast; fall back to INI for .mac chars.
                local gd = _state.heal.groupDebuffs[tostring(targetID)]
                if gd then
                    poison  = gd.poison  or 0
                    disease = gd.disease or 0
                    curse   = gd.curse   or 0
                    corrupt = gd.corrupt or 0
                    mezzed  = gd.mezzed  or 0
                    if (poison + disease + curse + corrupt + mezzed) == 0 then break end
                else
                    local raw = mq.TLO.Ini(buffFile, tostring(targetID), 'Debuffs')() or '0'
                    local rp  = {}
                    for p in (raw .. '|'):gmatch('([^|]*)|') do rp[#rp + 1] = p end
                    if (tonumber(rp[1]) or 0) == 0 then break end  -- no debuffs recorded for this target
                    poison  = tonumber(rp[2]) or 0
                    disease = tonumber(rp[3]) or 0
                    curse   = tonumber(rp[4]) or 0
                    corrupt = tonumber(rp[5]) or 0
                    mezzed  = tonumber(rp[6]) or 0
                end
            end

            -- Debuff type match (mac:12729-12744)
            local shouldCure = false
            if debuffType == '' then
                shouldCure = true
            elseif debuffType == 'poison'     then shouldCure = poison  > 0
            elseif debuffType == 'disease'    then shouldCure = disease > 0
            elseif debuffType == 'curse'      then shouldCure = curse   > 0
            elseif debuffType == 'corruption' then shouldCure = corrupt > 0
            elseif debuffType == 'mezzed'     then shouldCure = mezzed  > 0
            end
            if not shouldCure then goto next_cure end

            -- Group spell + out-of-group target guard (mac:12746)
            do
                local tt = mq.TLO.Spell(spellName).TargetType() or ''
                if tt:lower():find('group v1', 1, true) then
                    local inGroup = false
                    for gi = 0, (mq.TLO.Group.Members() or 0) do
                        local gm = mq.TLO.Group.Member(gi)
                        ---@diagnostic disable-next-line: undefined-field
                        if gm and gm.ID() == targetID then inGroup = true; break end
                    end
                    if not inGroup then goto next_cure end
                end
            end

            _utils.debug('heals', string.format('checkCures: %s -> id=%d (%s)', spellName, targetID, debuffType))
            _cast.castWhat(spellName, targetID, 'Cure')
            if _state.cast.castReturn == 'CAST_SUCCESS' then
                ---@diagnostic disable-next-line: undefined-field
                _comms.announce(string.format('CURING: >> %s << with %s',
                    spawn.CleanName() or '', spellName), 'o')
                cureCast = true
                -- Re-check heals after a cure (mac:12761-12764)
                if _state.heal.healsOn > 0 then
                    Heal.checkHealth('CheckCures')
                end
            end

            ::next_cure::
        end

        -- After self-cure, refresh debuff ini entry (mac:12768-12776)
        if targetID == meID and cureCast then
            Heal.writeDebuffs()
        end

        ::next_target::
    end

    -- Clear the MezBroke flag set by events.lua's onMezBroke
    _state.mez.broke = false

    _utils.debug('heals', 'checkCures leave')
end

-- Port of Sub RezCheck (mac:6834). Scans for dead group members / self and rezzes them.
-- Phase order: MA corpse → self (if !rezMeLast) → group slots 1-5 → self (if rezMeLast)
-- → OOC guild/fellowship/XTarget pass → OOC autoRezAll pass with CorpseRezCheck
-- try-count tracking.
-- autoRezOn: 0=off 1=normal 2=OOC-only (mac:6836, 6840).
function Heal.rezCheck()
    if _state.heal.autoRezOn == 0 then return end
    ---@diagnostic disable-next-line: undefined-field
    local isInst = mq.TLO.Zone.IsInstance and mq.TLO.Zone.IsInstance() or false
    if _state.misc.dmz and not isInst then return end
    if mq.TLO.Me.Hovering() then return end
    if mq.TLO.Me.Invis() and _state.combat.aggroTargetID == '' then return end
    -- autoRezOn==2: rez only OOC; abort if in combat (mac:6840)
    if _state.heal.autoRezOn == 2 and _state.combat.aggroTargetID ~= '' then return end

    -- Quick probe: if no rez spell is ready at all, bail out early (mac:6855-6860)
    if not rezWithCheck() then
        _utils.debug('heals', 'rezCheck: no rez ready')
        return
    end

    _utils.debug('heals', 'rezCheck enter')

    local RZ_RADIUS   = 150
    local meName      = mq.TLO.Me.CleanName() or ''
    local maName      = _state.session.mainAssist

    -- Cast a rez spell at corpseID, broadcast msg on success, set oocRezTimers[corpseID].
    -- Returns true on CAST_SUCCESS.
    local function doRez(spell, corpseID, broadcastMsg, timerSecs)
        mq.cmdf('/squelch /tar id %d', corpseID)
        mq.delay(500, function() return mq.TLO.Target.ID() == corpseID end)
        if mq.TLO.Target.ID() ~= corpseID then return false end
        if (mq.TLO.Target.Distance() or 9999) > _state.movement.campRadius then
            mq.cmd('/corpse')
            mq.delay(500)
        end
        _cast.castWhat(spell, corpseID, 'RezCheck')
        if _state.cast.castReturn == 'CAST_SUCCESS' then
            _comms.announce(broadcastMsg, 'o')
            _state.heal.oocRezTimers[corpseID] = os.clock() + timerSecs
            mq.cmd('/squelch /target clear')
            return true
        end
        return false
    end

    -- Phase 1: MA corpse (mac:6862-6882)
    if maName ~= '' then
        local maCorpseID = mq.TLO.Spawn(
            string.format('pccorpse %s radius %d zradius 50', maName, RZ_RADIUS)).ID() or 0
        if maCorpseID ~= 0 then
            local spell = rezWithCheck()
            if spell and os.clock() >= (_state.heal.oocRezTimers[maCorpseID] or 0) then
                _utils.debug('heals', 'rezCheck: rezzing MA ' .. maName)
                doRez(spell, maCorpseID, 'REZZING MA =>> ' .. maName .. ' <<=', 60)
            end
        end
    end

    -- Self rez helper (mac:6886-6911 and 6947-6973)
    local function rezSelf()
        local corpseID = mq.TLO.Spawn(
            string.format('pccorpse %s radius %d zradius 50', meName, RZ_RADIUS)).ID() or 0
        if corpseID == 0 then return end
        local spell = rezWithCheck()
        if not spell then return end
        if os.clock() < (_state.heal.oocRezTimers[corpseID] or 0) then return end
        _utils.debug('heals', 'rezCheck: rezzing self')
        doRez(spell, corpseID, 'REZZING ME =>> ' .. meName .. ' <<=', 60)
    end

    -- Group rez helper — slots 1-5 (mac:6914-6945)
    local function rezGroup()
        for i = 1, 5 do
            local spell = rezWithCheck()
            if not spell then break end

            local m = mq.TLO.Group.Member(i)
            ---@diagnostic disable-next-line: undefined-field
            local memberName = m and m.CleanName() or ''
            if memberName == '' or memberName == maName then goto next_gm end

            ---@diagnostic disable-next-line: undefined-field
            local otherZone = m and m.OtherZone() or false
            -- Skip a Call-of-style rez when the member is in the SAME zone — those
            -- AAs are reserved for cross-zone rez (mac:6920).
            if spell:find('Call of', 1, true) and not otherZone then goto next_gm end

            do
                local corpseID = mq.TLO.Spawn(memberName .. ' pccorpse').ID() or 0
                if corpseID == 0 then goto next_gm end

                if os.clock() < (_state.heal.battleRezTimers[i] or 0) then goto next_gm end

                local dist = mq.TLO.Spawn('id ' .. tostring(corpseID)).Distance() or 9999
                if dist > 100 then goto next_gm end

                _utils.debug('heals', 'rezCheck: rezzing group member ' .. memberName)
                mq.cmdf('/squelch /tar id %d', corpseID)
                mq.delay(500, function() return mq.TLO.Target.ID() == corpseID end)
                if mq.TLO.Target.ID() ~= corpseID then goto next_gm end
                if (mq.TLO.Target.Distance() or 9999) > _state.movement.campRadius then
                    mq.cmd('/corpse')
                    mq.delay(500)
                end
                _cast.castWhat(spell, corpseID, 'RezCheckG')
                if _state.cast.castReturn == 'CAST_SUCCESS' then
                    local isCallOfWild = spell:find('Call of', 1, true)
                    if _state.combat.combatStart then
                        _comms.announce(string.format('BATTLE REZZED =>> %s <<=', memberName), 'o')
                        _state.heal.battleRezTimers[i] = os.clock() + (isCallOfWild and 360 or 180)
                    else
                        _comms.announce(string.format('REZZED =>> %s <<=', memberName), 'o')
                        _state.heal.battleRezTimers[i] = os.clock() + (isCallOfWild and 360 or 60)
                    end
                    mq.cmd('/squelch /target clear')
                else
                    -- On failure, throttle retries for this slot (mac:6940)
                    if memberName ~= maName then
                        _state.heal.battleRezTimers[i] = os.clock() + 60
                    end
                end
            end

            ::next_gm::
        end
    end

    -- Phase 2+3: self then group, or group then self depending on rezMeLast (mac:6884, 6946)
    if not _state.heal.rezMeLast then
        rezSelf()
        rezGroup()
    else
        rezGroup()
        rezSelf()
    end

    -- Phase 4: OOC rez of guild, fellowship and XTarHeal XTarget corpses (mac:6976-7018).
    -- Each corpse at most every 3 minutes (oocRezTimers). Deviations: an unguilded
    -- rezzer doesn't count unguilded corpses as guild mates (the mac's
    -- Guild.Equal[${Me.Guild}] matches NULL to NULL), and the XTarget match is
    -- per corpse (the mac never clears RezXTarget between corpses).
    -- RezGuildFellowship=0 (Lua-only) drops the guild and fellowship matches;
    -- XTarget corpses still follow XTarHeal.
    local rezGF = _state.heal.rezGuildFellowship ~= false
    if not _state.combat.combatStart and (rezGF or (_state.heal.xTarHeal or 0) > 0) then
        local filter = 'pccorpse radius ' .. RZ_RADIUS .. ' zradius 50'
        local corpseCount = mq.TLO.SpawnCount(filter)() or 0
        if corpseCount > 0 then
            local myCorpseID = mq.TLO.Spawn(
                string.format('pccorpse %s radius %d zradius 50', meName, RZ_RADIUS)).ID() or 0
            local myGuild = mq.TLO.Me.Guild() or ''
            -- Corpses on the XTarHeal slots (the Auto Hater slot holds mobs; mac:6987-6996)
            local xtCorpse = {}
            if (_state.heal.xTarHeal or 0) > 0 then
                for _, slot in ipairs(_state.heal.xTarToHeal or {}) do
                    if slot ~= 0 and slot ~= _state.combat.xTSlot then
                        local x  = mq.TLO.Me.XTarget(slot)
                        local id = x.ID() or 0
                        if id ~= 0 and (x.Type() or ''):lower() == 'corpse' then xtCorpse[id] = true end
                    end
                end
            end
            for j = 1, corpseCount do
                local spell = rezWithCheck()
                if not spell then break end
                ---@diagnostic disable-next-line: undefined-field
                local corpse = mq.TLO.NearestSpawn(j, filter)
                local id     = corpse.ID() or 0
                if id == 0 or id == myCorpseID then goto next_x end
                if (corpse.Type() or ''):lower() ~= 'corpse' then goto next_x end
                if os.clock() < (_state.heal.oocRezTimers[id] or 0) then goto next_x end
                do
                    local cname = corpse.CleanName() or ''
                    local owner = cname:match("^(.-)'s corpse") or cname
                    local guild = corpse.Guild() or ''
                    local inGuild = rezGF and myGuild ~= '' and guild == myGuild
                    local fm = rezGF and owner ~= '' and mq.TLO.Me.Fellowship.Member(owner) or nil
                    local inFellowship = fm ~= nil and fm() ~= nil
                    if not (inGuild or inFellowship or xtCorpse[id]) then goto next_x end
                    -- A Call of the Wild style rez is for players who aren't in zone (mac:7003)
                    if spell:find('Call of', 1, true)
                            and (mq.TLO.SpawnCount('pc =' .. owner)() or 0) > 0 then
                        goto next_x
                    end
                    mq.cmdf('/squelch /tar id %d', id)
                    mq.delay(1000, function() return mq.TLO.Target.ID() == id end)
                    if mq.TLO.Target.ID() ~= id then goto next_x end
                    if (mq.TLO.Target.Distance() or 9999) > RZ_RADIUS then goto next_x end
                    _utils.debug('heals', string.format('rezCheck: OOC rez %s (guild=%s fellowship=%s xtarget=%s)',
                        cname, tostring(inGuild), tostring(inFellowship), tostring(xtCorpse[id] == true)))
                    _cast.castWhat(spell, id, 'RezCheckX')
                    if _state.cast.castReturn == 'CAST_SUCCESS' then
                        _comms.announce(string.format('Rezzing =>> %s <<=', cname), 'o')
                        _state.heal.oocRezTimers[id] = os.clock() + 180
                        mq.cmd('/squelch /target clear')
                    end
                end
                ::next_x::
            end
        end
    end

    -- Phase 5: OOC autoRezAll — rez any nearby pccorpse up to 3 times (mac:7018-7081)
    if not _state.combat.combatStart and _state.heal.autoRezAll then
        local corpseCount = mq.TLO.SpawnCount(
            'pccorpse radius ' .. RZ_RADIUS .. ' zradius 50')() or 0
        if corpseCount > 0 then
            for j = 1, corpseCount do
                local spell = rezWithCheck()
                if not spell then break end

                ---@diagnostic disable-next-line: undefined-field
                local corpseID = mq.TLO.NearestSpawn(j,
                    'pccorpse radius ' .. RZ_RADIUS .. ' zradius 50').ID() or 0
                if corpseID == 0 then goto next_ra end
                -- Skip own corpse (already handled above)
                if corpseID == mq.TLO.Spawn(
                    string.format('pccorpse %s radius %d zradius 50', meName, RZ_RADIUS)).ID() then
                    goto next_ra
                end
                if os.clock() < (_state.heal.oocRezTimers[corpseID] or 0) then goto next_ra end

                -- Parse try count from corpseRezCheck (mac:7030-7044)
                local crc     = _state.heal.corpseRezCheck
                local tryStr  = crc:match(tostring(corpseID) .. ':(%d+)|')
                local tries   = tonumber(tryStr) or 0

                if tries < 3 then
                    local corpseSpawn = mq.TLO.Spawn('id ' .. tostring(corpseID))
                    local dist = corpseSpawn and corpseSpawn.Distance() or 9999
                    if dist <= RZ_RADIUS then
                        local rezName = corpseSpawn and corpseSpawn.CleanName() or ''
                        _cast.castWhat(spell, corpseID, 'RezCheckA')
                        if _state.cast.castReturn == 'CAST_SUCCESS' then
                            tries = tries + 1
                            _comms.announce(string.format('Rezzing =>> %s for the %d Time<<=',
                                rezName, tries), 'o')
                            _state.heal.oocRezTimers[corpseID] = os.clock() + 180
                            -- Update corpseRezCheck string (mac:7055-7059)
                            if tryStr then
                                _state.heal.corpseRezCheck = crc:gsub(
                                    tostring(corpseID) .. ':%d+|',
                                    tostring(corpseID) .. ':' .. tries .. '|')
                            else
                                _state.heal.corpseRezCheck =
                                    string.format('%s:%s|%s', corpseID, tries, crc)
                            end
                            mq.cmd('/squelch /target clear')
                        end
                    end
                end

                ::next_ra::
            end
        else
            -- No corpses remain: prune oocRezTimers and reset corpseRezCheck (mac:7067-7080)
            for id in pairs(_state.heal.oocRezTimers) do
                local s = mq.TLO.Spawn('id ' .. tostring(id))
                if not s or (s.Type() or '') ~= 'Corpse' then
                    _state.heal.oocRezTimers[id] = nil
                end
            end
            _state.heal.corpseRezCheck = 'null'
        end
    end

    _utils.debug('heals', 'rezCheck leave')
end

-- Port of Sub RecoverCorpses (mac:15331).
-- rc_flag: "me" = own corpse only; nil/other = self + group scan.
-- rc_dist: summon threshold distance (default 150).
-- Returns true if at least one corpse was summoned.
function Heal.recoverCorpses(rc_flag, rc_dist)
    if (tonumber(_state.combat.aggroTargetID) or 0) ~= 0 then return false end
    if mq.TLO.Me.Invis() then return false end

    local cls = (mq.TLO.Me.Class.ShortName() or ''):lower()
    if cls ~= 'shd' and cls ~= 'nec' and cls ~= 'rog' then return false end

    -- ROG: unsupported (mac:15457)
    if cls == 'rog' then
        mq.cmd('/echo Rogues are not supported for corpse recovery at this time.')
        _state.heal.corpsRecoveryOn = 2
        return false
    end

    -- SHD/NEC: require at least 2 Tiny Jade Inlaid Coffins (mac:15349)
    local coffins = mq.TLO.FindItemCount('Tiny Jade Inlaid Coffin')() or 0
    if coffins < 2 then
        _state.heal.corpsRecoveryOn = 2
        return false
    end

    rc_dist = rc_dist or 150

    -- Return to camp before summoning if ReturnToCamp is on (mac:15346)
    if _state.movement.returnToCamp and _movement then
        local campY = _state.movement.campY or 0
        local campX = _state.movement.campX or 0
        if mq.TLO.Math.Distance(campY .. ',' .. campX)() > 10 then
            _movement.doWeMove(1, 'summoncorpse')
        end
    end

    -- No corpses at all: exit early (mac:15347)
    local selfName = mq.TLO.Me.CleanName() or ''
    if (mq.TLO.SpawnCount('pccorpse ' .. selfName)() or 0) == 0
       and (mq.TLO.SpawnCount('pccorpse group')() or 0) == 0 then
        return false
    end

    local summoned = false

    while true do
        coffins = mq.TLO.FindItemCount('Tiny Jade Inlaid Coffin')() or 0
        if coffins < 2 then break end  -- the last ones went on the previous corpse (mac:15386)

        -- Find a candidate: own corpse beyond threshold first (mac:15357)
        local summonID    = 0
        local summonLevel = 0
        local selfCorpse  = mq.TLO.NearestSpawn('1,' .. selfName .. ' pccorpse')
        if selfCorpse and (selfCorpse.ID() or 0) ~= 0 then
            if (selfCorpse.Distance3D() or 0) > rc_dist then
                summonID    = mq.TLO.Me.ID() or 0
                summonLevel = mq.TLO.Me.Level() or 0
            end
        end

        -- If no self-candidate and not "me"-only, scan group members (mac:15363)
        if summonID == 0 and rc_flag ~= 'me' then
            for i = 1, 5 do
                local member = mq.TLO.Group.Member(i)
                if not member or (member.ID() or 0) == 0 then goto next_member end
                if member.OtherZone() then goto next_member end
                if (member.Type() or ''):lower() == 'corpse' then goto next_member end
                if (member.Distance3D() or 999) > 100 then goto next_member end

                local mName  = member.CleanName() or ''
                local mCount = mq.TLO.SpawnCount(mName .. ' pccorpse')() or 0
                for j = 1, mCount do
                    local cs = mq.TLO.NearestSpawn(j .. ',' .. mName .. ' pccorpse')
                    if cs and (cs.Distance3D() or 0) > rc_dist then
                        summonID    = member.ID() or 0
                        summonLevel = member.Level() or 0
                        break
                    end
                end
                if summonID ~= 0 then break end
                ::next_member::
            end
        end

        if summonID == 0 then break end

        -- Select summon method (mac:15383)
        local useWhat = nil
        if mq.TLO.Me.AltAbilityReady('Summon Remains')() and coffins > 3 then
            useWhat = 'Summon Remains'
        else
            for _, entry in ipairs(SUMMON_CORPSE_SPELLS) do
                if mq.TLO.Me.Spell(entry.spell).ID() and summonLevel <= entry.maxLevel then
                    useWhat = entry.spell
                    break
                end
            end
        end

        if not useWhat then break end

        -- Wait for global cooldown (mac:15426)
        local cooldownEnd = os.clock() + 5
        while mq.TLO.Me.SpellInCooldown() and os.clock() < cooldownEnd do
            mq.delay(50)
        end

        -- Wait for spell ready (mac:15431), up to 35s
        if mq.TLO.Me.Gem(useWhat)() then
            local readyEnd = os.clock() + 35
            while not mq.TLO.Me.SpellReady(useWhat)() and os.clock() < readyEnd do
                if _state.session.chaseAssist and _movement then
                    _movement.doWeChase(0, 'summoncorpse')
                else
                    mq.doevents()
                end
                mq.delay(50)  -- doWeChase can return without yielding
            end
            if not mq.TLO.Me.SpellReady(useWhat)() then break end
        end

        if mq.TLO.Me.Invis() then break end

        -- Target and cast (mac:15444)
        if (mq.TLO.Target.ID() or 0) ~= summonID then
            mq.cmdf('/squelch /target id %d', summonID)
            mq.delay(500, function() return (mq.TLO.Target.ID() or 0) == summonID end)
        end

        local result = _cast.castWhat(useWhat, summonID, 'summoncorpse-nomem', 0, 0)
        if result == 'CAST_SUCCESS' then
            local tgtName = (mq.TLO.Spawn('id ' .. summonID).CleanName() or '')
            if _comms then
                _comms.announce('Summoned Corpse for: ' .. tgtName .. ' Using: ' .. useWhat)
            end
            summoned = true
            mq.delay(200)
        else
            break
        end

        if rc_flag == 'me' then break end
    end

    return summoned
end

-- Port of Sub GrabCorpse (mac:15467).
-- checkFlag==1: summon if far, drag if within 89 (main pull loop).
-- checkFlag==2: drag if outside camp radius (nav approach path).
function Heal.grabCorpse(checkFlag)
    local selfName = mq.TLO.Me.CleanName() or ''
    if checkFlag == 1 then
        if (mq.TLO.SpawnCount('pccorpse ' .. selfName)() or 0) == 0 then return end
        -- Summon if nearest own corpse is beyond 89 units (mac:15473)
        if _state.heal.corpsRecoveryOn == 1 then
            local nearest = mq.TLO.NearestSpawn('1,' .. selfName .. ' pccorpse')
            if nearest and (nearest.Distance3D() or 0) > 89 then
                Heal.recoverCorpses('me', 89)
                mq.delay(300)
            end
        end
        -- Drag if own corpse is now within 89 (mac:15478)
        if (mq.TLO.SpawnCount('pccorpse ' .. selfName .. ' radius 89')() or 0) > 0 then
            mq.cmd('/corpsedrag')
            _state.misc.dragCorpse = true
        end
    elseif checkFlag == 2 then
        -- Drag if outside camp radius — puller found own corpse on nav path (mac:15484)
        local campY = _state.movement.campY or 0
        local campX = _state.movement.campX or 0
        local distToCamp = mq.TLO.Math.Distance(campY .. ',' .. campX)() or 0
        if distToCamp >= (_state.movement.campRadius or 50) then
            mq.cmdf('/target %s', selfName)
            mq.delay(100)
            mq.cmd('/corpsedrag')
            _state.misc.dragCorpse = true
            mq.cmd('/echo Hey I found my corpse. Running back to camp for a rez')
        end
    end
end

return Heal
