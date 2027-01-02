local mq     = require('mq')
local Config = require('modules.core.config')
local Med    = require('modules.healing.med')
local Cures  = require('modules.healing.cures')
local Rez    = require('modules.healing.rez')

local Heal = {}

local _state, _utils, _cast, _cond

-- ─── Public functions in modules/healing/ ─────────────────────────────────────

Heal.doPetMedStuff = Med.doPetMedStuff
Heal.doWeMed       = Med.doWeMed

Heal.writeDebuffs   = Cures.writeDebuffs
Heal._cureTargetIDs = Cures._cureTargetIDs
Heal.checkCures     = Cures.checkCures

Heal.rezCheck       = Rez.rezCheck
Heal.recoverCorpses = Rez.recoverCorpses
Heal.grabCorpse     = Rez.grabCorpse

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
    _state = state
    _utils = utils
    _cast  = cast
    _cond  = cond

    Med.init(state, utils, cast, cond, movement, comms, Heal)
    Cures.init(state, utils, cast, cond, comms, Heal)
    Rez.init(state, utils, cast, cond, movement, comms, Heal)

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

return Heal
