-- buffs/regen.lua — mana, endurance, auras, mount and power source.

local mq      = require('mq')

local Regen = {}
local _state, _utils, _cast, _cond
local Buffs  -- modules/buffs.lua facade

function Regen.init(state, utils, cast, cond, buffs)
    _state = state
    _utils = utils
    _cast  = cast
    _cond  = cond
    Buffs  = buffs
end

-- Class sets for |Endgroup / |Managroup stat-regen dispatch (mac:5160-5165).
local REGEN_END_CLASSES  = {BER=true,BST=true,MNK=true,PAL=true,RNG=true,ROG=true,SHD=true,WAR=true}
local REGEN_MANA_CLASSES = {BRD=true,BST=true,CLR=true,DRU=true,ENC=true,MAG=true,NEC=true,PAL=true,RNG=true,SHD=true,SHM=true,WIZ=true}

-- Mirrors Sub RegenOther (mac:5153): find lowest-stat group member and cast regen spell.
-- stat: 'Endurance' or 'Mana'. statPct: skip members above this threshold.
-- Returns true on CAST_SUCCESS.
function Regen.regenOther(spellName, stat, statPct)
    if mq.TLO.Me.Invis() then return false end
    local classSet = (stat == 'Endurance') and REGEN_END_CLASSES or REGEN_MANA_CLASSES
    local groupCount = mq.TLO.Group.Members() or 0
    for j = 1, groupCount do
        local memberID = mq.TLO.Group.Member(j).ID() or 0
        if memberID == 0 then goto rgcontinue end
        local cls = mq.TLO.Group.Member(j).Class.ShortName() or ''
        if not classSet[cls] then goto rgcontinue end
        if (_state.combat.aggroTargetID or '') ~= '' then return false end
        if spellName:find('Rallying Call', 1, true) then
            local maID = (_state.session.mainAssist ~= '')
                     and (mq.TLO.Spawn('PC ' .. _state.session.mainAssist).ID() or 0) or 0
            if memberID == maID then goto rgcontinue end
        end
        if cls == 'BRD' and (spellName == 'Dichotomic Psalm' or spellName == 'Quiet Miracle') then
            goto rgcontinue
        end
        local curStat = (stat == 'Endurance')
            and (tonumber(mq.TLO.Group.Member(j).CurrentEndurance()) or 0)
            or  (tonumber(mq.TLO.Group.Member(j).CurrentMana())      or 0)
        if curStat <= statPct and curStat >= 1 then
            local result = _cast.castWhat(spellName, memberID, 'Regenother')
            if result == 'CAST_SUCCESS' then
                printf('\awCasting \at%s\aw on \at%s\aw for %s.',
                    spellName, mq.TLO.Group.Member(j).CleanName() or '', stat)
                return true
            end
        end
        ::rgcontinue::
    end
    return false
end

-- Mirrors Sub CheckAura (mac:4742): cast aura spell if the aura slot doesn't match.
function Regen.checkAura(spellName)
    if mq.TLO.Me.Invis() then return end
    local auraName = spellName
    local rkPos = spellName:find(' Rk.', 1, true)
    if rkPos then auraName = spellName:sub(1, rkPos - 1) end
    local tempAura = ''
    if     spellName:find("Disciple's Aura",       1, true) then auraName  = 'Disciples Aura'
    elseif mq.TLO.Me.Class.Name() == 'Cleric'
       and spellName:find('Reverent',               1, true) then auraName  = 'Reverent Aura'
    elseif spellName:find('Mana Reiteration',       1, true) then auraName  = 'Mana Recursion Aura'
    elseif spellName:find('Mana Reiterate',         1, true) then auraName  = 'Mana Reiterate Aura'
    elseif spellName:find('Mana Reverberation',     1, true) then auraName  = 'Mana Rev.'
    elseif spellName:find('Mana Resurgence',        1, true) then auraName  = 'Mana Resurgence Aura'
    elseif spellName:find('Mana Repercussion Aura', 1, true) then auraName  = 'Mana Rep. Aura'
    elseif spellName:find('Runic Radiance Aura',    1, true) then auraName  = 'Runic Rad. Aura'
    elseif spellName:find('Arcane Distillect',      1, true) then tempAura  = 'Arcane Distillect'
    elseif spellName:find('Earthen Strength',       1, true) then tempAura  = 'Earthen Strength Effect'
    elseif spellName:find("Rathe's Strength",       1, true) then tempAura  = "Rathe's Strength Effect"
    end
    local cls   = mq.TLO.Me.Class.ShortName() or ''
    local aura1 = mq.TLO.Me.Aura(1).Name() or ''
    local aura2 = mq.TLO.Me.Aura(2).Name() or ''
    if cls == 'MAG' and tempAura ~= '' then
        if aura1:find(tempAura, 1, true) then return end
        if (mq.TLO.Me.Pet.ID() or 0) ~= 0 and (mq.TLO.Me.Pet.Distance() or 999) < 175 then
            for k = 1, 50 do
                if (mq.TLO.Me.PetBuff(k).Name() or ''):find(tempAura, 1, true) then return end
            end
        end
    elseif cls == 'CLR' or cls == 'ENC' then
        if aura1:find(auraName, 1, true) or aura2:find(auraName, 1, true) then return end
    else
        if aura1:find(auraName, 1, true) then return end
    end
    local DISC_AURA = {BER=true, MNK=true, ROG=true, WAR=true}
    if DISC_AURA[cls] and (mq.TLO.Me.CurrentEndurance() or 0) > 500 then
        mq.cmd(string.format('/disc "%s"', spellName))
        mq.delay(1000)
        while (mq.TLO.Me.Casting.ID() or 0) ~= 0 do mq.delay(250) end
    else
        _cast.castWhat(spellName, mq.TLO.Me.ID(), 'CheckAura')
    end
end

-- Mirrors Sub CheckEndurance (mac:4820): cast endurance disc/AA on self.
function Regen.checkEndurance(spellName)
    if mq.TLO.Me.Invis() then return 'CAST_CANCELLED' end
    if not mq.TLO.Me.Mount.ID() and mq.TLO.Me.Sitting() then mq.cmd('/stand') end
    local result = _cast.castWhat(spellName, mq.TLO.Me.ID(), 'CheckEndurance')
    if result == 'CAST_SUCCESS' then
        printf('\awCasting \at%s\aw for endurance.', spellName)
    end
    return result
end

-- Tank branch of CheckForCombat (mac:592-597): cast each [Buffs] |End entry whose
-- endurance threshold I'm at or below, once its disc/AA is ready. Lets a tank
-- or pullertank recover endurance between fights without a full CheckBuffs.
function Regen.checkEnduranceBuffs()
    for _, slot in ipairs(_state.buffs.buffsArray or {}) do
        local entry = slot and slot.name or ''
        if entry ~= '' and entry:lower() ~= 'null' then
            local spell, p2, p3 = Buffs._parseEntry(entry)
            if p2 == 'end' and spell ~= '' then spell = _utils.resolveSpellRank(spell) end
            if p2 == 'end' and spell ~= ''
                    and (mq.TLO.Me.PctEndurance() or 100) <= (tonumber(p3) or 0)
                    and (mq.TLO.Me.CombatAbilityReady(spell)() or mq.TLO.Me.AltAbilityReady(spell)()) then
                Regen.checkEndurance(spell)
            end
        end
    end
end

-- Mirrors Sub CastMount (mac:13875). Scans buffsArray for |Mount entries and casts on self.
-- Public so init.lua can call it after rez (mac:6906/6968).
function Regen.castMount()
    if not _state.misc.mountOn then return end
    if (mq.TLO.Me.Mount.ID() or 0) ~= 0 then return end
    if mq.TLO.Me.CombatState() == 'COMBAT' then return end
    local zType = mq.TLO.Zone.Type()
    if not mq.TLO.Zone.Outdoor() and zType ~= 1 and zType ~= 2 and zType ~= 5 then return end
    for _, slot in ipairs(_state.buffs.buffsArray) do
        if (mq.TLO.Me.Mount.ID() or 0) ~= 0 then break end
        if not slot then goto mcontinue end
        local entry = slot.name or ''
        if entry:find('|0', 1, true) then goto mcontinue end
        local parts = {}
        for part in (entry .. '|'):gmatch('([^|]*)|') do parts[#parts + 1] = part end
        if (parts[2] or ''):lower() ~= 'mount' then goto mcontinue end
        local spellName = parts[1] or ''
        if spellName == '' then goto mcontinue end
        if mq.TLO.Me.FeetWet() then goto mcontinue end
        local condNo = slot.condNo or 0
        if condNo > 0 and _cond and not _cond.eval(condNo) then goto mcontinue end
        _cast.castWhat(spellName, mq.TLO.Me.ID(), 'CastMount')
        ::mcontinue::
    end
end

-- Mirrors Sub CastMana (mac:13892). Scans buffsArray for |mana entries and casts on self.
-- Called from combat loop and OOC main loop independently of the full checkBuffs cycle.
function Regen.castMana()
    if mq.TLO.Me.Invis() then return end
    if _state.timers.justZoned > os.clock() then return end
    if (mq.TLO.Me.Buff('Revival Sickness').ID() or 0) ~= 0 then return end

    for i, slot in ipairs(_state.buffs.buffsArray) do
        if not slot then goto mncontinue end
        local entry = slot.name or ''

        local parts = {}
        for part in (entry .. '|'):gmatch('([^|]*)|') do parts[#parts + 1] = part end
        if (parts[2] or ''):lower() ~= 'mana' then goto mncontinue end

        local spellName  = parts[1] or ''
        if spellName == '' then goto mncontinue end

        local manaThresh = tonumber(parts[3]) or 0
        local hpFloor    = tonumber(parts[4]) or 0
        local pctMana    = tonumber(mq.TLO.Me.PctMana()) or 100
        local pctHPs     = tonumber(mq.TLO.Me.PctHPs())  or 100
        if pctMana > manaThresh or pctHPs <= hpFloor then goto mncontinue end

        -- Dichotomic Psalm: never as a bard, who can't gain from it, and only with
        -- enough endurance (mac:13917)
        if spellName:find('Dichotomic Psalm', 1, true)
           and (_state.session.iAmABard or (tonumber(mq.TLO.Me.CurrentEndurance()) or 0) < 6600) then
            goto mncontinue
        end

        -- Per-slot cooldown: skip if Druid Growth timer still active (mac:13919 BufXGM0 check)
        if _state.buffs.slotTimers[i] and (_state.buffs.slotTimers[i][0] or 0) > os.clock() then
            goto mncontinue
        end

        local result = _cast.castWhat(spellName, mq.TLO.Me.ID(), 'CastMana', slot.condNo)
        if result == 'CAST_SUCCESS' then
            -- Druid Growth: set per-slot cooldown to spell duration + 5s (mac:13926)
            if mq.TLO.Me.Class.ShortName() == 'DRU'
                and spellName:find('Growth', 1, true)
                and (mq.TLO.Spell(spellName).Skill() or '') == 'Conjuration' then
                if not _state.buffs.slotTimers[i] then
                    _state.buffs.slotTimers[i] = {}
                    for j = 0, 5 do _state.buffs.slotTimers[i][j] = 0 end
                end
                local dur = tonumber(mq.TLO.Spell(spellName).Duration.TotalSeconds()) or 0
                _state.buffs.slotTimers[i][0] = os.clock() + dur + 5
            end
            -- Stop scanning if aggro fires mid-cast (mac:13929)
            local ag = _state.combat.aggroTargetID or ''
            if ag ~= '' and ag ~= '0' then break end
        elseif result == 'CAST_COMPONENTS' then
            mq.cmd(string.format('/echo Missing components for %s - disabling.', spellName))
            _state.buffs.buffsArray[i].name = 'NULL'
        end

        ::mncontinue::
    end
end

-- Mirrors PowerSource refuel block (mac:4192-4198).
-- If the PowerSource item has no charges, clicks it to cursor then destroys it to refill.
function Regen.refuelPowerSource()
    local ps = _state.buffs.powerSource
    if ps == '' or ps:upper() == 'NULL' then return end
    local item = mq.TLO.Me.Inventory('powersource')
    if not item.Name() or item.Name() == '' then return end
    if item.Power() and item.Power() ~= 0 then return end
    if (mq.TLO.Cursor.ID() or 0) ~= 0 then mq.cmd('/autoinventory') end
    mq.cmd(string.format('/itemnotify "%s" leftmouseup', ps))
    mq.delay(5000, function() return (mq.TLO.Cursor.ID() or 0) ~= 0 end)
    if mq.TLO.Cursor.Name() == ps then
        mq.cmd('/destroy')
        mq.delay(5000, function() return (mq.TLO.Cursor.ID() or 0) == 0 end)
    end
end

-- Put on the next power source from the bags when the slot is empty (mac:4690).
function Regen.equipPowerSource()
    local ps = _state.buffs.powerSource
    if ps == '' or ps:upper() == 'NULL' then return end
    if (mq.TLO.Me.Inventory('powersource').Name() or '') ~= '' then return end
    if (mq.TLO.FindItemCount('=' .. ps)() or 0) == 0 then return end
    local attunes = mq.TLO.FindItem('=' .. ps).Attuneable()
    mq.cmdf('/exchange "%s" powersource', ps)
    if attunes then
        local function asking() return mq.TLO.Window('ConfirmationDialogBox').Open() == true end
        mq.delay(2000, asking)
        if asking() then mq.cmd('/notify ConfirmationDialogBox CD_Yes_Button leftmouseup') end
    end
end

return Regen
