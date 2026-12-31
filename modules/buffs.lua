local mq     = require('mq')
local Helpers = require('modules.core.helpers')
local Config = require('modules.core.config')

local Buffs = {}
local _state, _utils, _cast, _heal, _comms, _cond

-- Dual tag set used in buffToCheck resolution and target-type dispatch.
local DUAL_TAGS = {
    dual=true, dualma=true, dualmelee=true, dualcaster=true,
    dualclass=true, ['dual!class']=true, dualmgb=true, dualme=true,
    dualmana=true, dualend=true,   -- Item|Dual|<buff>|Mana|<pct> / |End|<pct> (#298, not in the mac)
}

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

-- Class sets for |Endgroup / |Managroup stat-regen dispatch (mac:5160-5165).
local REGEN_END_CLASSES  = {BER=true,BST=true,MNK=true,PAL=true,RNG=true,ROG=true,SHD=true,WAR=true}
local REGEN_MANA_CLASSES = {BRD=true,BST=true,CLR=true,DRU=true,ENC=true,MAG=true,NEC=true,PAL=true,RNG=true,SHD=true,SHM=true,WIZ=true}

-- Parse pipe-delimited string by 1-based index (mac Arg[n,|] equivalent).
local function getListArg(list, idx)
    local count = 0
    for part in (list .. '|'):gmatch('([^|]*)|') do
        count = count + 1
        if count == idx then return part end
    end
    return ''
end

-- Mirrors Sub RegenOther (mac:5153): find lowest-stat group member and cast regen spell.
-- stat: 'Endurance' or 'Mana'. statPct: skip members above this threshold.
-- Returns true on CAST_SUCCESS.
local function regenOther(spellName, stat, statPct)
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
local function checkAura(spellName)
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
        local result = _cast.castWhat(spellName, mq.TLO.Me.ID(), 'buffs-nomem')
        if result == 'CAST_SUCCESS' then
            local t = os.clock() + 5
            while os.clock() < t and (mq.TLO.Cursor.ID() or 0) == 0 do mq.delay(100) end
            if (mq.TLO.Cursor.ID() or 0) ~= 0 then
                mq.cmd('/autoinventory')
                attempts = attempts + 1
            elseif attempts > 0 then
                printf('\aw[KA] Summon %s failed - check reagents/timer', itemName)
                return 'CAST_COMPONENTS'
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

-- Mirrors Sub CheckEndurance (mac:4820): cast endurance disc/AA on self.
local function checkEndurance(spellName)
    if mq.TLO.Me.Invis() then return 'CAST_CANCELLED' end
    if not mq.TLO.Me.Mount.ID() and mq.TLO.Me.Sitting() then mq.cmd('/stand') end
    local result = _cast.castWhat(spellName, mq.TLO.Me.ID(), 'CheckEndurance')
    if result == 'CAST_SUCCESS' then
        printf('\awCasting \at%s\aw for endurance.', spellName)
    end
    return result
end

-- ─── Group pets over DanNet (BuffsOn=2, mac:4579-4610) ───────────────────────

-- Classes whose pets the mac never buffs (mac:4580).
local NON_PET_CLASSES = {
    CLR = true, PAL = true, WIZ = true, BRD = true, BER = true,
    MNK = true, ROG = true, RNG = true, WAR = true,
}

-- DanNet answers are strings; read them as the mac's ${Bool[...]} does.
local function dnTrue(v)
    if v == nil then return false end
    local u = tostring(v):upper()
    return u ~= '' and u ~= 'NULL' and u ~= 'FALSE' and u ~= '0'
end
Buffs._dnTrue = dnTrue

-- The DanNet peer name for a character (plain 'name', or 'server_name' with
-- full names on), or nil when they aren't a DanNet peer.
function Buffs._danNetPeer(name)
    local want = (name or ''):lower()
    if want == '' then return nil end
    for peer in ((mq.TLO.DanNet.Peers() or ''):lower()):gmatch('([^|]+)') do
        if peer == want or peer:match('_([^_]+)$') == want then return peer end
    end
    return nil
end

-- /dquery a peer and wait for a fresh answer (QReceived changes). Returns the
-- answer string, or nil on timeout. Lua can't read the mac's -o variable, so
-- the answer comes from the DanNet TLO.
function Buffs._dquery(peer, query, timeoutMs)
    -- DanNet's Q/QReceived members aren't in the mq type definitions (checked live).
    ---@diagnostic disable-next-line: undefined-field
    local function received() return mq.TLO.DanNet(peer).QReceived(query)() or 0 end
    local before = received()
    mq.cmdf('/squelch /dquery %s -q "%s"', peer, query)
    mq.delay(timeoutMs or 1000, function() return received() ~= before end)
    if received() == before then return nil end
    ---@diagnostic disable-next-line: undefined-field
    return mq.TLO.DanNet(peer).Q(query)()
end

-- The pet ID of group member <name> when it should get <buff>: they're a
-- DanNet peer, the buff isn't blocked on their pet, the pet doesn't have it,
-- and it stacks (mac:4582-4590). Otherwise nil.
function Buffs._groupPetTargetDanNet(name, buff)
    local peer = Buffs._danNetPeer(name)
    if not peer then return nil end
    if dnTrue(Buffs._dquery(peer, string.format('Me.BlockedPetBuff[%s].ID', buff))) then return nil end
    if dnTrue(Buffs._dquery(peer, string.format('Me.Pet.Buff[%s]', buff))) then return nil end
    if not dnTrue(Buffs._dquery(peer, string.format('Spell[%s].StacksPet[0]', buff))) then return nil end
    local petID = tonumber(Buffs._dquery(peer, 'Me.Pet.ID')) or 0
    return petID > 0 and petID or nil
end

-- The same four facts about MY pet, read locally: what a pet owner sends back
-- for a PETBUFFQ actor request (Comms), and what the buffer uses for its own pet.
function Buffs.petBuffInfo(buff)
    local pet = mq.TLO.Me.Pet
    local slot = pet.Buff(buff)()
    return {
        petID   = pet.ID() or 0,
        has     = slot ~= nil and slot ~= 0,
        blocked = (mq.TLO.Me.BlockedPetBuff(buff).ID() or 0) ~= 0,
        stacks  = mq.TLO.Spell(buff).StacksPet() == true,  -- same as the mac's StacksPet[0] (checked live)
    }
end

-- Decide from a petBuffInfo table: the pet ID to buff, or nil.
function Buffs._petTargetFromInfo(info)
    if type(info) ~= 'table' or info.blocked or info.has or not info.stacks then return nil end
    local petID = tonumber(info.petID) or 0
    return petID > 0 and petID or nil
end

-- Ask a Lua KissAssist pet owner over actors (PETBUFFQ -> PETBUFFA, see
-- Comms) and wait up to timeoutMs for the answer. nil on no answer.
local _petReqSeq = 0
function Buffs._groupPetTargetActor(name, buff, timeoutMs)
    if not (_comms and _comms.send) then return nil end
    _petReqSeq = _petReqSeq + 1
    local reqID = string.format('%s:%d', Helpers.ownName(mq.TLO.Me.CleanName()) or '', _petReqSeq)
    local replies = _state.buffs.petBuffReplies
    replies[reqID] = nil
    _comms.send(name, 'PETBUFFQ', { buff = buff, reqID = reqID })
    mq.delay(timeoutMs or 1000, function() return replies[reqID] ~= nil end)
    local info = replies[reqID]
    replies[reqID] = nil
    return Buffs._petTargetFromInfo(info)
end

-- True when <name> (spawn <id>) runs the Lua port: its actor BUFFSTATE is
-- fresh, or it has sent us a BUFFS message.
local function isLuaPeer(name, id)
    local b = _state.buffs
    if ((b.memberBuffsExpiry or {})[id] or 0) > os.clock() then return true end
    return (b.remote or {})[name] ~= nil
end

-- Group member <name>'s pet ID when it should get <buff>, or nil. My own pet
-- is checked locally; a Lua KissAssist owner is asked over actors; anyone
-- else (a .mac character) over DanNet, when DanNet is on (mac:4581-4590).
function Buffs._groupPetTarget(name, id, buff)
    if name == '' then return nil end
    if name:lower() == (Helpers.ownName(mq.TLO.Me.CleanName()) or ''):lower() then
        return Buffs._petTargetFromInfo(Buffs.petBuffInfo(buff))
    end
    if isLuaPeer(name, id) then return Buffs._groupPetTargetActor(name, buff) end
    if _state.session.danNetOn then return Buffs._groupPetTargetDanNet(name, buff) end
    return nil
end

-- Tank branch of CheckForCombat (mac:592-597): cast each [Buffs] |End entry whose
-- endurance threshold I'm at or below, once its disc/AA is ready. Lets a tank
-- or pullertank recover endurance between fights without a full CheckBuffs.
function Buffs.checkEnduranceBuffs()
    for _, slot in ipairs(_state.buffs.buffsArray or {}) do
        local entry = slot and slot.name or ''
        if entry ~= '' and entry:lower() ~= 'null' then
            local spell, p2, p3 = Buffs._parseEntry(entry)
            if p2 == 'end' and spell ~= '' then spell = _utils.resolveSpellRank(spell) end
            if p2 == 'end' and spell ~= ''
                    and (mq.TLO.Me.PctEndurance() or 100) <= (tonumber(p3) or 0)
                    and (mq.TLO.Me.CombatAbilityReady(spell)() or mq.TLO.Me.AltAbilityReady(spell)()) then
                checkEndurance(spell)
            end
        end
    end
end

local BUFFS_FILE  = 'KissAssist_Buffs.ini'
local PET_ROLES   = { pettank=true, pullerpettank=true, hunterpettank=true }

-- Mirrors Sub CleanBuffsFile (mac:12425).
-- Removes entries from KissAssist_Buffs.ini that are from a different day or hour.
local function cleanBuffsFile()
    if _state.timers.cleanBuffs > os.clock() then return end
    local sectionStr = mq.TLO.Ini(BUFFS_FILE)() or ''
    local t = os.date('*t')
    local today = tostring(t.day)
    local hour  = tostring(t.hour)
    for section in sectionStr:gmatch('([^|]+)') do
        local entryDay = mq.TLO.Ini(BUFFS_FILE, section, 'Day')() or ''
        if entryDay ~= '' and entryDay ~= today then
            mq.cmd(string.format('/ini "%s" %s NULL NULL', BUFFS_FILE, section))
        elseif entryDay ~= '' then
            local entryHour = mq.TLO.Ini(BUFFS_FILE, section, 'Hour')() or ''
            if entryHour ~= '' and entryHour ~= hour then
                mq.cmd(string.format('/ini "%s" %s NULL NULL', BUFFS_FILE, section))
            end
        end
    end
    _state.timers.cleanBuffs = os.clock() + 600
end

-- Mirrors Sub WriteBuffs (mac:17072).
-- Broadcasts buff list via actors every 30s OOC so Lua chars sync without the INI file.
-- When danNetOn=true (mixed Lua/.mac group), also writes KissAssist_Buffs.ini for .mac chars.
function Buffs.writeBuffs()
    if _state.timers.writeBuffs > os.clock() then return end
    if not _state.misc.redguides then return end
    if (_state.combat.aggroTargetID or '') ~= '' then return end
    -- danNetOn guard removed: actors broadcast replaces INI for all-Lua groups;
    -- INI write is gated on danNetOn below for the mixed migration window.
    if mq.TLO.EverQuest.GameState() ~= 'INGAME' then return end

    -- blockedBuffsCount: state.lua defaults to 30 (emu); live servers use 40 (mac:17083-17087)

    local id   = tostring(mq.TLO.Me.ID() or 0)
    local zone = tostring(mq.TLO.Zone.ID() or 0)

    -- Collect buff list: long-duration slots (51 on Live) + short-duration slots (29), strip ':Permanent' suffix (mac:17098-17105)
    local bufflist  = ''
    local buffCount = 0
    local function collectWriteBuff(name)
        if name ~= '' and name ~= 'null' then
            local perm = name:find(':Permanent', 1, true)
            if perm and perm > 1 then name = name:sub(1, perm - 1) end
            bufflist  = bufflist .. name .. '|'
            buffCount = buffCount + 1
        end
    end
    for i = 1, (mq.TLO.Me.MaxBuffSlots() or 51) do
        collectWriteBuff(mq.TLO.Me.Buff(i).Name() or '')
    end
    ---@diagnostic disable-next-line: undefined-field
    if mq.TLO.Me.ShortBuff then
        for i = 1, 29 do
            ---@diagnostic disable-next-line: undefined-field
            collectWriteBuff(mq.TLO.Me.ShortBuff(i).Name() or '')
        end
    end

    -- Collect blocked buff list (mac:17109-17115)
    local blockedlist  = ''
    local blockedCount = 0
    for k = 1, _state.buffs.blockedBuffsCount do
        local name = mq.TLO.Me.BlockedBuff(k).Name() or ''
        if name ~= '' and name ~= 'null' then
            blockedlist  = blockedlist .. name .. '|'
            blockedCount = blockedCount + 1
        end
    end

    -- Actors broadcast: received by other Lua chars and stored in state.buffs.remote[charName]
    if _comms then
        _comms.broadcast('BUFFS', {
            charName    = Helpers.ownName(mq.TLO.Me.CleanName()) or '',
            role        = _state.session.role,
            buffList    = bufflist,
            blockedList = blockedlist,
            zone        = zone,
        })
        _comms.broadcastBuffState()
    end

    -- INI write: only when DanNet shim is active so .mac chars can still read it
    if _state.session.danNetOn then
        cleanBuffsFile()
        local t    = os.date('*t')
        local day  = tostring(t.day)
        local hour = tostring(t.hour)
        if not mq.TLO.Ini(BUFFS_FILE, id, 'Day')()  then mq.cmd(string.format('/ini "%s" %s Day %s',  BUFFS_FILE, id, day))  end
        if not mq.TLO.Ini(BUFFS_FILE, id, 'Hour')() then mq.cmd(string.format('/ini "%s" %s Hour %s', BUFFS_FILE, id, hour)) end
        if not mq.TLO.Ini(BUFFS_FILE, id, 'Zone')() then
            mq.cmd(string.format('/ini "%s" %s Zone %s', BUFFS_FILE, id, zone))
        end
        if not mq.TLO.Ini(BUFFS_FILE, id, 'Buffs')()        then mq.cmd(string.format('/ini "%s" %s Buffs ""',        BUFFS_FILE, id)) end
        if not mq.TLO.Ini(BUFFS_FILE, id, 'Blockedbuffs')() then mq.cmd(string.format('/ini "%s" %s Blockedbuffs ""', BUFFS_FILE, id)) end
        mq.cmd(string.format('/ini "%s" %s AmILooting 0', BUFFS_FILE, id))
        mq.cmd(string.format('/ini "%s" %s MyRole %s',    BUFFS_FILE, id, _state.session.role))
        mq.cmd(string.format('/ini "%s" %s Buffs "%s"', BUFFS_FILE, id, bufflist))
        if blockedlist ~= '' then
            mq.cmd(string.format('/ini "%s" %s Blockedbuffs "%s"', BUFFS_FILE, id, blockedlist))
        end
    end

    _state.timers.writeBuffs = os.clock() + 30
    _utils.debug('buffs', 'Buffs.writeBuffs: id=%s buffs=%d blocked=%d', id, buffCount, blockedCount)
end

-- Mirrors Sub WriteBuffsPet (mac:12364).
-- Writes pet's buff list to KissAssist_Buffs.ini; pettank roles only.
function Buffs.writeBuffsPet()
    if (mq.TLO.Me.Pet.ID() or 0) == 0 then return end
    if not PET_ROLES[_state.session.role] then return end
    if (_state.combat.aggroTargetID or '') ~= '' then return end
    if _state.timers.writeBuffsPet > os.clock() then return end
    if _state.session.danNetOn then return end
    if not _state.misc.redguides then return end

    cleanBuffsFile()

    local id  = tostring(mq.TLO.Me.Pet.ID())
    local t   = os.date('*t')
    local day = tostring(t.day)
    local hr  = tostring(t.hour)

    if not mq.TLO.Ini(BUFFS_FILE, id, 'Day')()  then mq.cmd(string.format('/ini "%s" %s Day %s',  BUFFS_FILE, id, day)) end
    if not mq.TLO.Ini(BUFFS_FILE, id, 'Hour')() then mq.cmd(string.format('/ini "%s" %s Hour %s', BUFFS_FILE, id, hr))  end
    if not mq.TLO.Ini(BUFFS_FILE, id, 'Zone')() then
        mq.cmd(string.format('/ini "%s" %s Zone %s', BUFFS_FILE, id, tostring(mq.TLO.Zone.ID() or 0)))
    end
    if not mq.TLO.Ini(BUFFS_FILE, id, 'Buffs')() then mq.cmd(string.format('/ini "%s" %s Buffs ""', BUFFS_FILE, id)) end

    -- Pet buffs via Me.PetBuff (no targeting needed; mac:12395-12406)
    local bufflist = ''
    local buffCount = 0
    for i = 1, 50 do
        local name = mq.TLO.Me.PetBuff(i).Name() or ''
        if name ~= '' then
            bufflist  = bufflist .. name .. '|'
            buffCount = buffCount + 1
        end
    end
    mq.cmd(string.format('/ini "%s" %s Buffs "%s"', BUFFS_FILE, id, bufflist))

    -- Blocked pet buffs: slots 0..39 (mac:12410-12416)
    local blockedlist = ''
    for k = 0, 39 do
        local name = mq.TLO.Me.BlockedPetBuff(k).Name() or ''
        if name ~= '' and name ~= 'null' then
            blockedlist = blockedlist .. name .. '|'
        end
    end
    if blockedlist ~= '' then
        mq.cmd(string.format('/ini "%s" %s Blockedbuffs "%s"', BUFFS_FILE, id, blockedlist))
    end

    _state.timers.writeBuffsPet = os.clock() + 30
    _utils.debug('buffs', 'Buffs.writeBuffsPet: id=%s buffs=%d', id, buffCount)
end

-- Mirrors Sub WriteBuffsMerc (mac:12318).
-- Writes mercenary's buff list to KissAssist_Buffs.ini.
function Buffs.writeBuffsMerc()
    if mq.TLO.Mercenary.State() ~= 'Active' then return end
    if (_state.combat.aggroTargetID or '') ~= '' then return end
    if _state.timers.writeBuffsMerc > os.clock() then return end
    if _state.session.danNetOn then return end
    if not _state.misc.redguides then return end
    if mq.TLO.EverQuest.GameState() ~= 'INGAME' then return end

    cleanBuffsFile()

    local id  = tostring(mq.TLO.Mercenary.ID() or 0)
    local t   = os.date('*t')
    local day = tostring(t.day)
    local hr  = tostring(t.hour)

    if not mq.TLO.Ini(BUFFS_FILE, id, 'Day')()  then mq.cmd(string.format('/ini "%s" %s Day %s',  BUFFS_FILE, id, day)) end
    if not mq.TLO.Ini(BUFFS_FILE, id, 'Hour')() then mq.cmd(string.format('/ini "%s" %s Hour %s', BUFFS_FILE, id, hr))  end
    if not mq.TLO.Ini(BUFFS_FILE, id, 'Zone')() then
        mq.cmd(string.format('/ini "%s" %s Zone %s', BUFFS_FILE, id, tostring(mq.TLO.Zone.ID() or 0)))
    end
    if not mq.TLO.Ini(BUFFS_FILE, id, 'Buffs')() then mq.cmd(string.format('/ini "%s" %s Buffs ""', BUFFS_FILE, id)) end

    -- Merc buffs: slots 1..15 via Mercenary.Buff (mac:12343-12355)
    -- Note: mac targets merc first to populate buffs; Mercenary.Buff TLO may not require it in Lua
    local bufflist = ''
    local buffCount = 0
    for i = 1, 15 do
        local name = mq.TLO.Mercenary.Buff(i).Name() or ''
        if name ~= '' then
            bufflist  = bufflist .. name .. '|'
            buffCount = buffCount + 1
        end
    end
    mq.cmd(string.format('/ini "%s" %s Buffs "%s"', BUFFS_FILE, id, bufflist))

    _state.timers.writeBuffsMerc = os.clock() + 30
    _utils.debug('buffs', 'Buffs.writeBuffsMerc: id=%s buffs=%d', id, buffCount)
end

-- Mirrors Sub CastMount (mac:13875). Scans buffsArray for |Mount entries and casts on self.
-- Public so init.lua can call it after rez (mac:6906/6968).
function Buffs.castMount()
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
function Buffs.castMana()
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
local function refuelPowerSource()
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
local function equipPowerSource()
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
local MA_TIMER = 7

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

-- Mirrors Sub CheckBuffs (mac:4170-4660).
-- Guards → PowerSource refuel → mount cast → per-entry loop.
-- Step 6.3: entry parsing + group-v + self target-type dispatch.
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

function Buffs.checkBuffs(forceGroup)
    forceGroup = forceGroup or false

    -- Guards (mac:4171)
    if not _state.buffs.buffsOn then return end
    if _state.session.iAmDead then return end
    if mq.TLO.Me.Hovering() then return end
    -- Bards are always "casting" a song; mac:4171 has no casting guard in CheckBuffs.
    if not _state.session.iAmABard then
        if (mq.TLO.Me.Casting.ID() or 0) ~= 0 or mq.TLO.Window('CastingWindow').Open() then return end
    end
    if mq.TLO.Me.Invis() and mq.TLO.Me.Class.Name() ~= 'Rogue' then return end
    if _state.session.chaseAssist and mq.TLO.Me.Moving() then return end
    if mq.TLO.Me.Moving() and _state.movement.whoToChase == mq.TLO.Me.Name() then return end

    -- PowerSource refuel (mac:4192)
    refuelPowerSource()

    -- Mount cast (mac:4200)
    Buffs.castMount()

    local savedTargetID = mq.TLO.Target.ID() or 0

    -- Per-entry loop (mac:4207)
    for i, slot in ipairs(_state.buffs.buffsArray) do
        if not slot then goto continue end
        local entry = slot.name or ''
        if mq.TLO.Me.Invis() then return end

        -- Drain events (mac:4208-4211)
        mq.doevents()
        if _state.session.paused then return end  -- soft pause (#353)

        -- A called target (/switchnow) with no aggro target: re-sync the combat
        -- target before buffing (mac:4212 CombatTargetCheck 0), so the aggro bail
        -- below sees it.
        if (_state.combat.calledTargetID or 0) ~= 0 and (tonumber(_state.combat.aggroTargetID) or 0) == 0 then
            require('modules.combat').combatTargetCheck(0)
        end

        -- Aggro bail (mac:4213)
        local aggroID = _state.combat.aggroTargetID
        if aggroID ~= '' and aggroID ~= '0' then
            local aggroNum = tonumber(aggroID) or 0
            if aggroNum ~= 0 then
                local aggroSpawn = mq.TLO.Spawn(aggroNum)
                if aggroSpawn and (aggroSpawn.Distance() or 999) < 200 then return end
            end
        end

        -- |0 skip (mac:4214)
        if entry:find('|0', 1, true) then goto continue end

        -- Interleaved cure / heal / rez (mac:4218-4227)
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

        -- Null skip (mac:4228)
        if entry == 'null' or entry == 'NULL' then goto continue end

        -- Entry parsing: |pipe-split, Dual normalization, alias/cond skip (mac:4233-4272)
        local spellToCast, p2, p3, p4, p5 = Buffs._parseEntry(entry)
        if p2 == 'alias' then goto continue end

        -- Evaluate embedded TLO expressions before any spell lookups.
        -- Mac auto-expands ${...} in variables; Lua requires an explicit mq.parse() call.
        if spellToCast:find('%$%{') then
            spellToCast = mq.parse(spellToCast)
            if spellToCast == 'NULL' or spellToCast == '' then
                printf('\ayKissAssist \awBuffs slot %d: TLO resolved to NULL - skipping (%s)', i, (slot.name or ''))
                goto continue
            end
        end
        if p3:find('%$%{') then p3 = mq.parse(p3) end

        -- Resolve base spell name to highest rank in the character's book before any TLO lookups.
        -- Allows INI entries like 'Aura of Foo|Aura' to match 'Aura of Foo Rk. II' automatically.
        if not DUAL_TAGS[p2] then
            spellToCast = _utils.resolveSpellRank(spellToCast)
        else
            p3 = _utils.resolveSpellRank(p3)
        end

        -- buffToCheck resolution: non-gold strips " Rk." suffix (mac:4273-4293)
        local buffToCheck
        if not _state.misc.redguides then
            if not DUAL_TAGS[p2] then
                local rkPos = spellToCast:find(' Rk%.', 1)
                buffToCheck = rkPos and spellToCast:sub(1, rkPos - 1) or spellToCast
            else
                local rkPos = p3:find(' Rk%.', 1)
                buffToCheck = rkPos and p3:sub(1, rkPos - 1) or p3
            end
        else
            buffToCheck = DUAL_TAGS[p2] and p3 or spellToCast
        end

        -- bookSpellTT: TargetType from spellbook entry; '0' when not in book (mac:4295-4305)
        local bookSpellTT = '0'
        local bookSlot = mq.TLO.Me.Book(spellToCast)()
        if bookSlot and bookSlot ~= 0 then
            local bookID = mq.TLO.Me.Book(bookSlot).ID()
            if bookID and bookID ~= 0 then
                bookSpellTT = mq.TLO.Spell(bookID).TargetType() or '0'
                -- mac:4297 (rev 040): unknown book TT is treated as single
                if bookSpellTT:lower() == 'unknown' then bookSpellTT = 'single' end
            end
        end

        local spellRange = tonumber(mq.TLO.Spell(spellToCast).Range()) or 0
        local aeRange    = tonumber(mq.TLO.Spell(spellToCast).AERange()) or 0
        if aeRange > spellRange then spellRange = aeRange end
        if spellRange == 0 then spellRange = 100 end

        -- Combat / invis / readBuffs timer bail (mac:4308-4309)
        if _state.combat.combatStart or (aggroID ~= '' and aggroID ~= '0') then return end
        if _state.session.iAmDead or mq.TLO.Me.Invis() then return end
        if _state.timers.readBuffs > os.clock() then return end

        local condNo = slot.condNo or 0
        if condNo > 0 and _cond and not _cond.eval(condNo) then goto continue end

        -- Target-type resolution: prefer book TT, fall back to direct spell TT (mac:4491, 4640)
        -- MQ2 returns capitalized strings ("Self", "Single", "Group v2") so lowercase before comparing.
        local spellTT     = (mq.TLO.Spell(spellToCast).TargetType() or ''):lower()
        local bookIs0     = (bookSpellTT == '0')
        local bookTTLower = bookSpellTT:lower()
        local isGroupV = (bookIs0 and spellTT:find('group v', 1, true) ~= nil)
                      or (not bookIs0 and bookTTLower:find('group v', 1, true) ~= nil)
        local isSelf   = (bookIs0 and spellTT:find('self', 1, true) ~= nil)
                      or (not bookIs0 and bookTTLower:find('self', 1, true) ~= nil)

        -- Ensure per-slot timer row exists for out-of-range indices
        if not _state.buffs.slotTimers[i] then
            _state.buffs.slotTimers[i] = {}
            for j = 0, 5 do _state.buffs.slotTimers[i][j] = 0 end
        end
        local timers_i = _state.buffs.slotTimers[i]

        -- |Dual|<buff>|Mana|<pct> and |Dual|<buff>|End|<pct> (#298, not in the mac):
        -- skip while <buff> (buffToCheck) is on me, else behave as |Mana|<pct> / |End|<pct>
        -- on the cast name. e.g. 'Unified Phoenix Feather|Dual|Grace of Unity|Mana|80'.
        if p2 == 'dualmana' or p2 == 'dualend' then
            local onMe = (mq.TLO.Me.Buff(buffToCheck).ID() or 0) ~= 0
                      or (mq.TLO.Me.Song(buffToCheck).ID() or 0) ~= 0
            local tag, thresh = Buffs._dualRegen(p2, p5, onMe)
            if not tag then goto continue end
            -- Dual entries resolve the rank of p3, not the cast name; |End's ready
            -- check needs the cast name's owned rank.
            spellToCast = _utils.resolveSpellRank(spellToCast)
            p2, p3, p4 = tag, thresh, ''
        end

        -- Special action tag chain (mac:4319-4403).
        -- Mirrors the mac's big if-elseif in CheckBuffs; each branch ends with goto continue
        -- so special-tag entries never fall through to the group/self/single cast loops.
        if p2 == 'endgroup' or p2 == 'managroup' then
            -- |Endgroup / |Managroup: regen on lowest-stat group member (mac:4319-4328)
            if (mq.TLO.Group.Members() or 0) > 0 then
                local stat    = (p2 == 'endgroup') and 'Endurance' or 'Mana'
                local didCast = regenOther(spellToCast, stat, tonumber(p3) or 0)
                if didCast then
                    local dur = tonumber(mq.TLO.Spell(spellToCast).Duration.TotalSeconds()) or 0
                    timers_i[0] = os.clock() + dur
                end
            end
            goto continue
        elseif p2 == 'mana' then
            -- |mana: cast mana-regen on self when thresholds met (mac:4329-4338)
            local pctMana    = tonumber(mq.TLO.Me.PctMana()) or 100
            local pctHPs     = tonumber(mq.TLO.Me.PctHPs())  or 100
            local manaThresh = tonumber(p3) or 0
            local hpThresh   = tonumber(p4) or 0
            if not (pctMana > manaThresh or pctHPs < hpThresh) then
                local result = _cast.castWhat(spellToCast, mq.TLO.Me.ID(), 'Mana')
                if result == 'CAST_COMPONENTS' then
                    mq.cmd(string.format('/echo You are missing components. Turning off %s.', spellToCast))
                    _state.buffs.buffsArray[i].name = 'NULL'
                end
            end
            goto continue
        elseif p2 == 'end' then
            -- |End: endurance disc/AA when below threshold (mac:4341-4342)
            local pctEnd = tonumber(mq.TLO.Me.PctEndurance()) or 100
            local thresh = tonumber(p3) or 0
            if pctEnd <= thresh then
                if timers_i[0] > os.clock() then goto continue end
                local caReady = mq.TLO.Me.CombatAbilityReady(spellToCast)()
                local aaReady = mq.TLO.Me.AltAbilityReady(spellToCast)()
                if caReady or aaReady then
                    local result = checkEndurance(spellToCast)
                    if result == 'CAST_INTERRUPTED' or result == 'CAST_NO_RESULT' then
                        timers_i[0] = os.clock() + 10
                    end
                end
            end
            goto continue
        elseif p2 == 'remove' then
            -- |Remove: /removebuff if buff/song slot active (mac:4344-4348)
            local buffID = mq.TLO.Me.Buff(spellToCast).ID() or 0
            local songID = mq.TLO.Me.Song(spellToCast).ID() or 0
            if buffID ~= 0 or songID ~= 0 then
                mq.cmd(string.format('/echo Removing Buff: %s', spellToCast))
                mq.cmd(string.format('/removebuff "%s"', spellToCast))
            end
            goto continue
        elseif p2 == 'mount' then
            -- |mount: handled by the pre-loop castMount() block; skip here (mac:13880)
            goto continue
        elseif p2 == 'me' then
            -- |me: self-only cast. Live Buff/Song check means clicking the buff off triggers
            -- an immediate recast — no long duration timer needed (unlike group member slots).
            -- timers_i[0] is only used for short fizzle/takehold backoffs.
            if (mq.TLO.Me.Buff(buffToCheck).ID() or 0) ~= 0
            or (mq.TLO.Me.Song(buffToCheck).ID() or 0) ~= 0 then goto continue end
            if timers_i[0] > os.clock() then goto continue end
            local result = _cast.castWhat(spellToCast, mq.TLO.Me.ID(), 'buffs-nomem')
            if result == 'CAST_FIZZLE' or result == 'CAST_INTERRUPTED' then
                timers_i[0] = os.clock() + 3  -- gem recovery ~2s; retry after brief backoff
            elseif result == 'CAST_TAKEHOLD' then
                timers_i[0] = os.clock() + 60  -- buff blocked; back off before retrying
            elseif result == 'CAST_COMPONENTS' then
                mq.cmd(string.format('/echo You are missing components. Turning off %s.', spellToCast))
                _state.buffs.buffsArray[i].name = 'NULL'
            end
            -- CAST_SUCCESS / CAST_HASBUFF / CAST_NO_RESULT: no timer; live check handles "already active"
            goto continue
        elseif p2 ~= 'begfor'
            and (tonumber(mq.TLO.Spell(spellToCast).Mana()) or 0) > 0
            and (tonumber(mq.TLO.Spell(spellToCast).Mana()) or 0) > (mq.TLO.Me.CurrentMana() or 0) then
            -- Global mana bail: inside elseif chain so it only fires for entries not caught
            -- by the branches above (Endgroup, mana, End, Remove, Mount) (mac:4350).
            goto continue
        elseif p2 == 'aura' then
            -- |Aura: cast aura if slot not already matching (mac:4353-4354)
            checkAura(spellToCast)
            goto continue
        elseif p2 == 'once' then
            -- |Once: cast once; disable entry on success (mac:4356-4361)
            if buffOnce(spellToCast) then
                _state.buffs.buffsArray[i].name = spellToCast .. '|0'
                mq.cmd(string.format('/echo Buffing Once with %s.', spellToCast))
            end
            goto continue
        elseif p2:lower() == 'summon' then
            -- |summon: cast summon spell until itemName count >= minCount (mac:4363-4369)
            local itemName = p3 or ''
            local minCount = tonumber(p4) or 1
            if itemName ~= '' and (mq.TLO.FindItemCount('=' .. itemName)() or 0) < minCount then
                local result = summonStuff(spellToCast, itemName, minCount)
                if result == 'CAST_COMPONENTS' then
                    mq.cmd(string.format('/echo You are missing components. Turning off %s.', spellToCast))
                    _state.buffs.buffsArray[i].name = 'NULL'
                end
            end
            goto continue
        elseif p2 == 'mgb' or p2 == 'dualmgb' then
            -- |mgb / |Dual|<buff>|mgb: only my own buff is checked (mac:4371)
            if buffToCheck == '' then buffToCheck = spellToCast end
            if (mq.TLO.Me.Buff(buffToCheck).ID() or 0) == 0
               and (mq.TLO.Me.Song(buffToCheck).ID() or 0) == 0
               and not massGroupBuff(spellToCast, bookIs0 and Buffs._castTargetType(spellToCast) or bookSpellTT) then
                _state.buffs.buffsArray[i].name = 'NULL'
            end
            goto continue
        elseif p2 == 'begfor' then
            -- |begfor: broadcast beg request if item/buff count below threshold (mac:4372-4393)
            if (timers_i[0] or 0) <= os.clock() then
                local count = tonumber(p3) or 0
                if count > 0 and p4 == 'alias' then
                    if p5 == 'BEGFORITEMS' then
                        if (mq.TLO.FindItemCount('=' .. spellToCast)() or 0) < count then
                            -- over actors, DanNet too for .mac boxes (#399; mac:4381 BroadCast)
                            if _comms then _comms.broadcast('BEG', { what = p5 }) end
                            timers_i[0] = os.clock() + 900
                        end
                    elseif p5 == 'BEGFORBUFFS' then
                        if (mq.TLO.Me.Buff(spellToCast).ID() or 0) == 0 then
                            if _comms then _comms.broadcast('BEG', { what = p5 }) end  -- mac:4386
                            timers_i[0] = os.clock() + 900
                        end
                    else
                        mq.cmd(string.format('/echo Invalid Option %s for Alias. Turning Option off.', p5))
                        _state.buffs.buffsArray[i].name = 'NULL'
                    end
                end
            end
            goto continue
        elseif spellToCast:find('command:', 1, true) then
            -- |command:: resolve |pet/|me/|ma tag then execute command (mac:4395-4399, TargetTag mac:4710-4723)
            local targetID
            if entry:find('|pet', 1, true) then
                targetID = mq.TLO.Me.Pet.ID() or 0
            elseif entry:find('|me', 1, true) then
                targetID = mq.TLO.Me.ID() or 0
            elseif entry:find('|ma', 1, true) then
                targetID = findMainAssist()
            else
                targetID = mq.TLO.Target.ID() or 0
            end
            _cast.castWhat(spellToCast, targetID, 'Buffs')
            goto continue
        end

        -- |MA with the main assist outside the group: cast on them (mac:4408-4457).
        -- One in the group is handled in the single-target branch.
        local maID, maInGroup = 0, false
        if p2 == 'ma' or p2 == 'dualma' or p2 == '!ma' then maID, maInGroup = findMainAssist() end
        if (p2 == 'ma' or p2 == 'dualma') and maID ~= 0 and not maInGroup then
            local theirs = (_state.buffs.memberBuffsExpiry[maID] or 0) > os.clock() and _state.buffs.memberBuffs[maID] or {}
            local onMe   = maID == mq.TLO.Me.ID() and ((mq.TLO.Me.Buff(buffToCheck).ID() or 0) ~= 0
                                                       or (mq.TLO.Me.Song(buffToCheck).ID() or 0) ~= 0)
            if (timers_i[MA_TIMER] or 0) > os.clock() or (theirs[buffToCheck] or 0) > os.clock() or onMe
               or (mq.TLO.Spawn(maID).Distance() or 999) > spellRange or isDead(maID) then
                goto continue
            end
            local result = _cast.castWhat(spellToCast, maID, 'buffs-nomem')
            if result == 'CAST_SUCCESS' or result == 'CAST_TAKEHOLD' then
                if result == 'CAST_SUCCESS' then
                    printf('\awBuffing \at%s\aw on \at%s', spellToCast, _state.session.mainAssist)
                end
                timers_i[MA_TIMER] = os.clock() + spellOrBuffDur(buffToCheck)
            elseif result == 'CAST_HASBUFF' then
                local left = tonumber(_state.buffs.hasBuffDuration) or 0
                timers_i[MA_TIMER] = os.clock() + (left > 0 and left or spellOrBuffDur(buffToCheck))
            elseif result == 'CAST_COMPONENTS' then
                mq.cmd(string.format('/echo You are missing components. Turning off %s.', spellToCast))
                _state.buffs.buffsArray[i].name = 'NULL'
            end
            goto continue
        end

        -- group v branch: cast group buff on self (mac:4491-4521)
        if isGroupV then
            -- Skip a group buff already on me, unless forced (/buffgroup, Buff Now):
            -- then recast it for group members who are missing it (mac:4466 ForceGroup).
            if not forceGroup
               and ((mq.TLO.Me.Buff(buffToCheck).ID() or 0) ~= 0
                    or (mq.TLO.Me.Song(buffToCheck).ID() or 0) ~= 0) then
                goto continue
            end
            mq.doevents()  -- drain WornOff
            if timers_i[0] > os.clock() then goto continue end

            local result = _cast.castWhat(spellToCast, mq.TLO.Me.ID(), 'buffs-nomem', nil, forceGroup)
            if result == 'CAST_SUCCESS' then
                mq.doevents()
                _state.timers.writeBuffs = 0
                Buffs.writeBuffs()
            elseif result == 'CAST_COMPONENTS' then
                mq.cmd(string.format('/echo You are missing components. Turning off %s.', spellToCast))
                _state.buffs.buffsArray[i].name = 'NULL'
                goto continue
            elseif result == 'CAST_TAKEHOLD' then
                local dur = tonumber(mq.TLO.Spell(buffToCheck).MyDuration.TotalSeconds()) or 0
                timers_i[0] = os.clock() + dur
            end
            if forceGroup then
                mq.delay(6000, function() return not mq.TLO.Me.SpellInCooldown() end)
            end
            goto continue

        -- self branch: check active buff/song then cast on self (mac:4640-4647)
        -- Dual-tagged entries bypass this: WillLand() is unreliable for AA-granted buffs;
        -- they fall through to isSingle where j==0 handles buffToCheck correctly.
        elseif isSelf and not DUAL_TAGS[p2] then
            local buffID   = mq.TLO.Me.Buff(buffToCheck).ID() or 0
            local songID   = mq.TLO.Me.Song(buffToCheck).ID() or 0
            local willLand = mq.TLO.Spell(buffToCheck).WillLand()
            -- Skip if active; skip if WillLand explicitly returns false (blocked/won't stack).
            -- nil means unknown (disc/AA/non-standard) — treat as "try anyway" so |me isn't
            -- required for every self-only spell whose WillLand TLO is unreliable.
            if buffID ~= 0 or songID ~= 0 or willLand == false then goto continue end

            if timers_i[0] > os.clock() then goto continue end

            local result = _cast.castWhat(spellToCast, mq.TLO.Me.ID(), 'buffs-nomem')
            if result == 'CAST_COMPONENTS' then
                mq.cmd(string.format('/echo You are missing components. Turning off %s.', spellToCast))
                _state.buffs.buffsArray[i].name = 'NULL'
            elseif result == 'CAST_TAKEHOLD' then
                timers_i[0] = os.clock() + 60
            end
            goto continue
        end

        -- single-target branch: buff each group member individually (mac:4523-4638)
        -- DUAL_TAGS entries always use this loop; j==0 handles buffToCheck correctly.
        local isSingle = (bookIs0 and spellTT:find('single', 1, true) ~= nil)
                      or (not bookIs0 and bookTTLower:find('single', 1, true) ~= nil)
                      or DUAL_TAGS[p2] ~= nil

        if isSingle then
            local groupCount = mq.TLO.Group.Members() or 0
            -- DUAL_TAGS self-only entries (dualme, me) must still check self when ungrouped.
            if groupCount > 0 or DUAL_TAGS[p2] ~= nil then
                local spellMana = tonumber(mq.TLO.Spell(spellToCast).Mana()) or 0
                -- Not in the mac: a Dual item/AA/spell with a Group v1/v2 effect lands on
                -- the whole group from one click. After the first click, time every
                -- member in range and stop, instead of clicking once per member.
                -- The buff counts too: Selo's Sonata (AA, Self) gives Selo's Accelerato (Group v2).
                local groupCast = DUAL_TAGS[p2] ~= nil and p2 ~= 'dualme'
                    and (Buffs._castTargetType(spellToCast):lower():find('group v', 1, true) ~= nil
                         or (mq.TLO.Spell(buffToCheck).TargetType() or ''):lower():find('group v', 1, true) ~= nil)
                local groupDone = false

                for j = groupCount, 0, -1 do
                    if mq.TLO.Me.Invis() then break end

                    local memberID = mq.TLO.Group.Member(j).ID() or 0
                    -- When ungrouped, Group.Member(0) is nil; fall back to Me directly.
                    if j == 0 and memberID == 0 then memberID = mq.TLO.Me.ID() or 0 end
                    if memberID == 0 then goto jcontinue end

                    local memberDist = mq.TLO.Spawn(memberID).Distance() or 999
                    if memberDist >= spellRange or isDead(memberID) then goto jcontinue end

                    if (timers_i[j] or 0) > os.clock() then goto jcontinue end

                    -- Skip if member already has this buff per actors BUFFSTATE data
                    do
                        local received = _state.buffs.memberBuffs[memberID]
                        local bsExpiry = _state.buffs.memberBuffsExpiry[memberID] or 0
                        if received and bsExpiry > os.clock() then
                            local buffExpiry = received[buffToCheck] or 0
                            if buffExpiry > os.clock() then
                                timers_i[j] = buffExpiry
                                goto jcontinue
                            end
                        end
                    end

                    -- |me / |dualme: self only (mac:4535)
                    if (p2 == 'me' or p2 == 'dualme') and j > 0 then goto jcontinue end

                    -- Per-cast mana check; break entire j loop if insufficient (mac:4536)
                    if mq.TLO.Me.CurrentMana() < spellMana then break end

                    -- Class and role filters (mac:4538-4542)
                    local memberClass = mq.TLO.Group.Member(j).Class.ShortName() or ''
                    if (p2 == 'caster'  or p2 == 'dualcaster') and not CASTER_CLASSES[memberClass] then goto jcontinue end
                    if (p2 == 'melee'   or p2 == 'dualmelee')  and not MELEE_CLASSES[memberClass]  then goto jcontinue end
                    if (p2 == 'class'   or p2 == 'dualclass')  and not classInList(memberClass, p5) then goto jcontinue end
                    if (p2 == '!class'  or p2 == 'dual!class') and     classInList(memberClass, p5) then goto jcontinue end
                    if (p2 == 'ma' or p2 == 'dualma') and memberID ~= maID then goto jcontinue end
                    if p2 == '!ma' and memberID == maID then goto jcontinue end

                    -- Self pre-cast buff check: for me/Dualme, buffToCheck may differ from
                    -- spellToCast (e.g. AA grants a different buff name), so check directly
                    -- rather than relying on castBuffsSpellCheck inside castWhat (mac:4535)
                    if j == 0 and buffToCheck ~= '' then
                        local bID = mq.TLO.Me.Buff(buffToCheck).ID() or 0
                        local sID = mq.TLO.Me.Song(buffToCheck).ID() or 0
                        if bID ~= 0 or sID ~= 0 then goto jcontinue end
                    end

                    -- Aggro bail mid-loop (mac:4544)
                    do
                        local agID = _state.combat.aggroTargetID
                        if agID ~= '' and agID ~= '0' then
                            local agNum = tonumber(agID) or 0
                            if agNum ~= 0 and (mq.TLO.Spawn(agNum).Distance() or 999) < 200 then return end
                        end
                    end

                    -- Gem timer wait: skip if > 6s cooldown; wait up to 6s if memed (mac:4546-4552)
                    local gemSlot = mq.TLO.Me.Gem(spellToCast)()
                    if gemSlot and gemSlot ~= 0 then
                        if (mq.TLO.Me.GemTimer(gemSlot).TotalSeconds() or 0) > 6 then goto jcontinue end
                        local deadline = os.clock() + 6
                        while not mq.TLO.Me.SpellReady(spellToCast)() and os.clock() < deadline do
                            local agID2 = _state.combat.aggroTargetID
                            if agID2 ~= '' and agID2 ~= '0' then
                                local agNum2 = tonumber(agID2) or 0
                                if agNum2 ~= 0 and (mq.TLO.Spawn(agNum2).Distance() or 999) < 200 then return end
                            end
                            mq.delay(250)
                        end
                    end

                    -- WornOff drain (mac:4553-4557)
                    mq.doevents()

                    _utils.debug('buffs', 'checkBuffs[%d] j=%d calling castWhat: %s on memberID=%d', i, j, spellToCast, memberID)
                    local result = _cast.castWhat(spellToCast, memberID, 'buffs-nomem')
                    _utils.debug('buffs', 'checkBuffs[%d] j=%d castWhat result: %s', i, j, result)
                    if result == 'CAST_SUCCESS' then
                        local memberName = (mq.TLO.Group.Member(j) and mq.TLO.Group.Member(j).CleanName()) or mq.TLO.Me.Name() or ''
                        if groupCast then memberName = 'the group' end
                        printf('\awBuffing \at%s\aw on \at%s', spellToCast, memberName)
                        timers_i[j] = os.clock() + spellOrBuffDur(buffToCheck)
                        groupDone = groupCast
                        mq.doevents()
                        if j == 0 then
                            _state.timers.writeBuffs = 0
                            Buffs.writeBuffs()
                        end
                    elseif result == 'CAST_HASBUFF' then
                        -- Use the target's remaining duration when castWhat reported it (mac:4569)
                        local left = tonumber(_state.buffs.hasBuffDuration) or 0
                        timers_i[j] = os.clock() + (left > 0 and left or spellOrBuffDur(buffToCheck))
                    elseif result == 'CAST_COMPONENTS' then
                        mq.cmd(string.format('/echo You are missing components. Turning off %s.', spellToCast))
                        _state.buffs.buffsArray[i].name = 'NULL'
                        goto jcontinue
                    elseif result == 'CAST_TAKEHOLD' then
                        timers_i[j] = os.clock() + spellOrBuffDur(buffToCheck)
                        groupDone = groupCast
                    elseif result == 'CAST_RECOVER' then
                        timers_i[j] = os.clock() + 5  -- item on reuse cooldown; retry in 5s
                    end

                    -- BuffsOn=2: also buff this member's pet (mac:4579-4610), checked
                    -- over actors for Lua characters or DanNet for .mac ones. Like
                    -- the mac, pets have no buff timer of their own: they're checked
                    -- each time the member's buff is.
                    if _state.buffs.buffGroupPets
                            and not NON_PET_CLASSES[memberClass]
                            and (mq.TLO.Group.Member(j).Pet.ID() or 0) ~= 0 then
                        local owner = mq.TLO.Group.Member(j).CleanName() or ''
                        local petID = Buffs._groupPetTarget(owner, memberID,
                            buffToCheck ~= '' and buffToCheck or spellToCast)
                        if petID then
                            mq.doevents()
                            -- Wait for a memmed spell to be ready (bounded; the mac waits forever).
                            if mq.TLO.Me.Gem(spellToCast)() then
                                local deadline = os.clock() + 6
                                while (mq.TLO.Me.SpellInCooldown() or not mq.TLO.Me.SpellReady(spellToCast)())
                                        and os.clock() < deadline do
                                    mq.delay(250)
                                end
                            end
                            local petResult = _cast.castWhat(spellToCast, petID, 'buffs-nomem')
                            if petResult == 'CAST_SUCCESS' then
                                printf('\awBuffing \at%s\aw on \at%s\aw Pet \at%s', spellToCast, owner,
                                    mq.TLO.Group.Member(j).Pet.CleanName() or '')
                                mq.doevents()
                            elseif petResult == 'CAST_COMPONENTS' then
                                mq.cmd(string.format('/echo You are missing components. Turning off %s.', spellToCast))
                                _state.buffs.buffsArray[i].name = 'NULL'
                                goto jcontinue
                            end
                        end
                    end

                    -- One group click covered everyone in range: time them all, stop.
                    if groupDone then
                        local expires = os.clock() + spellOrBuffDur(buffToCheck)
                        for k = 0, groupCount do
                            local kID = mq.TLO.Group.Member(k).ID() or 0
                            if k == 0 and kID == 0 then kID = mq.TLO.Me.ID() or 0 end
                            if kID ~= 0 and (mq.TLO.Spawn(kID).Distance() or 999) < spellRange then
                                timers_i[k] = expires
                            end
                        end
                        break
                    end

                    ::jcontinue::
                end

            else
                -- No group: cast on self unless a class-filter tag is present (mac:4614-4638)
                -- Pre-cast buff check mirrors the j==0 group-loop guard; needed here because
                -- Spell().MyDuration returns 0 for AA-granted buffs and timers_i[0] may be 0.
                if buffToCheck ~= '' then
                    local bID = mq.TLO.Me.Buff(buffToCheck).ID() or 0
                    local sID = mq.TLO.Me.Song(buffToCheck).ID() or 0
                    if bID ~= 0 or sID ~= 0 then goto continue end
                end
                if not CLASS_FILTER_TAGS[p2] then
                    mq.doevents()
                    local result = _cast.castWhat(spellToCast, mq.TLO.Me.ID(), 'buffs-nomem')
                    if result == 'CAST_SUCCESS' then
                        timers_i[0] = os.clock() + spellOrBuffDur(buffToCheck)
                        mq.doevents()
                        _state.timers.writeBuffs = 0
                        Buffs.writeBuffs()
                    elseif result == 'CAST_HASBUFF' then
                        timers_i[0] = os.clock() + spellOrBuffDur(buffToCheck)
                    elseif result == 'CAST_COMPONENTS' then
                        mq.cmd(string.format('/echo You are missing components. Turning off %s.', spellToCast))
                        _state.buffs.buffsArray[i].name = 'NULL'
                    end
                end
            end

        -- Cast on my pet: AAs that target it, and mage spells that buff me through it (mac:4656)
        elseif (mq.TLO.Me.Pet.ID() or 0) ~= 0
           and ((bookIs0 and spellTT:find('pet', 1, true) ~= nil)
                or PET_TARGET_WORDS[spellToCast:match('^%S+%s+(%S+)') or '']) then
            if timers_i[0] > os.clock()
               or (mq.TLO.Me.Buff(buffToCheck).ID() or 0) ~= 0 or (mq.TLO.Me.Song(buffToCheck).ID() or 0) ~= 0
               or (mq.TLO.Me.Pet.Buff(buffToCheck).ID() or 0) ~= 0 then
                goto continue
            end
            local result = _cast.castWhat(spellToCast, mq.TLO.Me.Pet.ID(), 'Buffs')
            if result == 'CAST_SUCCESS' or result == 'CAST_HASBUFF' then
                timers_i[0] = os.clock() + spellOrBuffDur(buffToCheck)
            end

        -- A clicky without a tag: click it on me (mac:4661). ItemReady finds worn items too.
        elseif not CLASS_FILTER_TAGS[p2] and mq.TLO.Me.ItemReady('=' .. spellToCast)() then
            local effect = mq.TLO.FindItem('=' .. spellToCast).Clicky.Spell
            local buff   = effect.Name() or buffToCheck
            if timers_i[0] > os.clock() or effect.WillLand() == 0
               or (mq.TLO.Me.Buff(buff).ID() or 0) ~= 0 or (mq.TLO.Me.Song(buff).ID() or 0) ~= 0 then
                goto continue
            end
            local result = _cast.castWhat(spellToCast, mq.TLO.Me.ID(), 'Buffs')
            if result == 'CAST_SUCCESS' or result == 'CAST_HASBUFF' then
                timers_i[0] = os.clock() + spellOrBuffDur(buff)
            elseif result == 'CAST_COMPONENTS' then
                mq.cmd(string.format('/echo You are missing components. Turning off %s.', spellToCast))
                _state.buffs.buffsArray[i].name = 'NULL'
            end
        end

        -- Only re-target when this entry actually changed the target
        if savedTargetID ~= 0 and (mq.TLO.Target.ID() or 0) ~= savedTargetID then
            mq.cmdf('/squelch /target id %d', savedTargetID)
        end

        ::continue::
    end

    equipPowerSource()

    -- Restore misc gem after buff pass (mac:4701-4705)
    if (_state.cast.miscGemRemem or 0) ~= 0 then
        local miscGem   = _state.cast.miscGem or 0
        local reMemSpell = _state.cast.reMemMiscSpell or ''
        if miscGem > 0 and reMemSpell ~= '' then
            local currentName = (mq.TLO.Me.Gem(miscGem).Name() or ''):lower()
            if currentName ~= reMemSpell:lower() or _state.cast.reMemCastLW then
                _state.cast.reMemCast       = true
                local prevDontMove          = _state.movement.dontMoveMe
                _state.movement.dontMoveMe  = true
                _cast.castReMem(reMemSpell, true, 'buffs')
                _state.movement.dontMoveMe  = prevDontMove  -- keep a configured DontMoveMe=1
            end
        end
    end

    -- Throttle the next pass to CheckBuffsTimer seconds (mac:4700). Joined,
    -- /buffgroup and WornOff reset it so those still rebuff right away.
    local endAggroID = _state.combat.aggroTargetID or ''
    if _state.timers.readBuffs <= os.clock()
       and (endAggroID == '' or endAggroID == '0') then
        _state.timers.readBuffs = os.clock() + (_state.buffs.checkBuffsTimer or 15)
    end
end

-- Mirrors Sub RemoveFromBegList (mac:13249): remove entry from kaBegForList string;
-- dedup AE-item entries (same alias+slot) and single-type duplicates.
local function removeFromBegList(entry, spellType)
    local entries = {}
    for e in (_state.buffs.kaBegForList .. '|'):gmatch('([^|]+)|') do
        entries[#entries + 1] = e
    end
    local part1 = entry:match('^([^:]*):') or ''
    local part3 = entry:match(':([^:]*)$') or ''
    -- Remove primary entry
    for k = 1, #entries do
        if entries[k] == entry then table.remove(entries, k) break end
    end
    -- AE-items or self: remove all entries with same alias+slot
    if part1 == 'BEGFORAEITEMS' or spellType == 'self' then
        local k = 1
        while k <= #entries do
            local ep1 = entries[k]:match('^([^:]*):') or ''
            local ep3 = entries[k]:match(':([^:]*)$') or ''
            if ep1 == part1 and ep3 == part3 then table.remove(entries, k)
            else k = k + 1 end
        end
    elseif spellType == 'single' then
        local k = 1
        while k <= #entries do
            if entries[k] == entry then table.remove(entries, k)
            else k = k + 1 end
        end
    end
    _state.buffs.kaBegForList = table.concat(entries, '|')
    if _state.buffs.kaBegForList == '' then _state.buffs.kaBegActive = false end
end

-- Mirrors Sub CheckBegforBuffs (mac:13199): process the cross-character buff-request queue.
-- Each entry format: alias:charName:buffArrayIdx (pipe-delimited list in kaBegForList).
function Buffs.checkBegforBuffs()
    if mq.TLO.Me.Invis() then return end
    if _state.buffs.kaBegForList == '' then return end

    local idx = 1
    while true do
        local entry = getListArg(_state.buffs.kaBegForList, idx)
        if entry == '' or entry == 'null' then
            if _state.buffs.kaBegForList == '' then _state.buffs.kaBegActive = false end
            break
        end
        if mq.TLO.Me.Invis() then break end

        local part2 = entry:match('^[^:]*:([^:]*):') or ''
        local part3 = entry:match(':([^:]*)$')        or ''

        -- Resolve buffToCast from buffsArray[part3]
        local buffIdx    = tonumber(part3) or 0
        local _bslot     = buffIdx > 0 and _state.buffs.buffsArray[buffIdx] or nil
        local buffEntry  = _bslot and _bslot.name or ''
        local buffToCast = buffEntry:match('^([^|]*)') or buffEntry

        -- Determine spell type (mac:13222-13228)
        local spellType = 'self'
        if buffToCast ~= '' then
            if _utils.bookSlot(buffToCast) then
                spellType = mq.TLO.Spell(buffToCast).TargetType() or 'self'
            elseif (mq.TLO.Me.AltAbility(buffToCast).ID() or 0) ~= 0 then
                local aaSpell = mq.TLO.Me.AltAbility(buffToCast).Spell
                spellType = (aaSpell and aaSpell.TargetType() or 'self')
            end
            spellType = spellType:lower()
        end

        if spellType ~= 'self' then
            local targetID = mq.TLO.Spawn('PC ' .. part2).ID() or 0

            -- Not in the zone any more: they can ask again
            if targetID == 0 then
                removeFromBegList(entry, spellType)
                goto begcontinue
            end

            -- memberBuffs check: skip cast if requester already has the buff (replaces INI read)
            local received = _state.buffs.memberBuffs[targetID]
            local bsExpiry = _state.buffs.memberBuffsExpiry[targetID] or 0
            if received and bsExpiry > os.clock() then
                if (received[buffToCast] or 0) > os.clock() then
                    removeFromBegList(entry, spellType)
                    goto begcontinue
                end
            end

            local result   = _cast.castWhat(buffToCast, targetID, 'Buffs')
            -- Still recovering (CAST_RECOVER) stays on the list for the next pass; the mac drops it
            if result == 'CAST_SUCCESS' or result == 'CAST_HASBUFF' then
                removeFromBegList(entry, spellType)
            elseif result == 'CAST_CANCELLED' then
                break
            else
                idx = idx + 1
            end
        else
            removeFromBegList(entry, 'self')
        end
        ::begcontinue::
    end
end

-- Per-entry pettoys|begfor timers (mac: PetBuff${i} timer outer 900).
local _petBegTimers = {}

-- Mirrors Sub CheckPetBuffs (mac:5402): apply pet buffs from petBuffsArray.
function Buffs.checkPetBuffs()
    if (mq.TLO.Me.Pet.ID() or 0) == 0 then return end
    if not _state.pet.on then return end
    if not _state.buffs.petBuffsOn then return end
    if _state.combat.combatStart then return end  -- mac:5407
    if _state.pull.pulling then return end  -- mac:5408
    if os.clock() < (_state.timers.petBuffCheck or 0) then return end
    if mq.TLO.Me.Invis() then return end

    _state.timers.petBuffCheck = os.clock() + 60

    for i = 1, #_state.buffs.petBuffsArray do
        mq.doevents()
        if (tonumber(_state.combat.aggroTargetID) or 0) ~= 0 then return end

        local pslot  = _state.buffs.petBuffsArray[i]
        if not pslot then goto petcontinue end
        local pcondNo = pslot.condNo or 0
        if pcondNo > 0 and _cond and not _cond.eval(pcondNo) then goto petcontinue end
        local entry = pslot.name or ''
        if entry:upper() == 'NULL' then goto petcontinue end

        local part1 = getListArg(entry, 1)
        local part2 = getListArg(entry, 2)
        local part3 = getListArg(entry, 3)

        if part2 ~= 'dual' then part3 = part1 end

        local pTempBuff = part3:match('^(.-)%s+Rk%.') or part3

        local foundPetBuff = false

        if _utils.bookSlot(part1) or (mq.TLO.Me.AltAbility(part1).ID() or 0) ~= 0 then
            for j = 1, 50 do
                if (mq.TLO.Me.PetBuff(j).Name() or ''):find(pTempBuff, 1, true) then
                    foundPetBuff = true
                    break
                end
            end
            if not foundPetBuff then
                local result = _cast.castWhat(part1, mq.TLO.Me.Pet.ID(), 'Pet-nomem')
                mq.delay(200)
                if result == 'CAST_SUCCESS' then
                    mq.cmd(string.format('/echo Buffing %s, my pet, with %s',
                        mq.TLO.Me.Pet.CleanName() or 'pet', part1))
                elseif result == 'CAST_COMPONENTS' then
                    mq.cmd(string.format('/echo You are missing components. Turning off %s.', part1))
                    _state.buffs.petBuffsArray[i].name = 'NULL'
                end
            end
        elseif (mq.TLO.FindItem('=' .. part1).ID() or 0) ~= 0 then
            for j = 1, 50 do
                if (mq.TLO.Me.PetBuff(j).Name() or ''):find(pTempBuff, 1, true) then
                    foundPetBuff = true
                    break
                end
            end
            if not foundPetBuff then
                local result = _cast.castWhat(part1, mq.TLO.Me.Pet.ID(), 'Pet')
                mq.delay(200)
                if result == 'CAST_SUCCESS' then
                    mq.cmd(string.format('/echo Buffing %s, my pet, with (%s)',
                        mq.TLO.Me.Pet.CleanName() or 'pet', part3))
                elseif result == 'CAST_COMPONENTS' then
                    mq.cmd(string.format('/echo You are missing components. Turning off %s.', part1))
                    _state.buffs.petBuffsArray[i].name = 'NULL'
                end
            end
        elseif part1 == 'pettoys' and part2 == 'begfor' then
            if (_petBegTimers[i] or 0) <= os.clock() then
                -- over actors, DanNet too for .mac boxes (#399; mac:5502 BroadCast)
                if _comms then _comms.broadcast('PETTOYS', { pet = mq.TLO.Me.Pet.Name() or '' }) end
                _petBegTimers[i] = os.clock() + 90
                _state.buffs.kaPetBegActive = true
            end
        end

        ::petcontinue::
    end

    -- Shrink pet if too tall (mac:5510-5514)
    local petHeight = tonumber(mq.TLO.Me.Pet.Height()) or 0
    if petHeight > 1.35 and _state.pet.shrinkOn and (_state.pet.shrinkSpell or '') ~= '' then
        _cast.castWhat(_state.pet.shrinkSpell, mq.TLO.Me.Pet.ID(), 'Pet')
        mq.delay(200)
    end

    -- Clear pet target (mac:5515)
    if (mq.TLO.Target.ID() or 0) == (mq.TLO.Me.Pet.ID() or -1) then
        mq.cmd('/squelch /target clear')
    end
end

-- Other characters' pets I gave toys to, by name. A pet with |begfor asks again every
-- 90 seconds for as long as it is out. Zoning gives a pet a new ID, so an ID that changed
-- in the same zone means a new pet with the same name.
local _toysGiven = {}

local function hasToys(petID)
    local rec = _toysGiven[mq.TLO.Spawn('id ' .. petID).CleanName() or '']
    if not rec then return false end
    local zone = mq.TLO.Zone.ID() or 0
    if rec.zone ~= zone then rec.id, rec.zone = petID, zone end
    return rec.id == petID
end

-- The pets of the others in my group, by name.
local PET_CLASSES = {shm=true, nec=true, mag=true, bst=true, dru=true, enc=true, shd=true}
local function groupPets()
    local names = {}
    for i = 1, 5 do
        local m = mq.TLO.Group.Member(i)
        if (m.ID() or 0) ~= 0 and (m.Pet.ID() or 0) ~= 0 and PET_CLASSES[(m.Class.ShortName() or ''):lower()] then
            names[#names + 1] = m.Pet.Name()
        end
    end
    return names
end

-- Mirrors Sub CheckBegforPetBuffs (mac:13307): pet toys other characters ask for. Each
-- entry in kaBegForPetList is a pet name or "group" (pipe-delimited). One try each: a pet
-- that got nothing asks again. Not in a fight or a pull, since giving takes a while.
function Buffs.checkBegforPetBuffs()
    local b = _state.buffs
    -- Take entry idx off the list and put others at the end. Straight into the state,
    -- since somebody else can ask while I'm giving.
    local function take(idx, others)
        local queue = {}
        for name in b.kaBegForPetList:gmatch('[^|]+') do queue[#queue + 1] = name end
        table.remove(queue, idx)
        for _, name in ipairs(others or {}) do queue[#queue + 1] = name end
        b.kaBegForPetList = table.concat(queue, '|')
    end

    local idx = 1
    while true do
        local name = getListArg(b.kaBegForPetList, idx)
        if name == '' or not _state.pet.toysOn or mq.TLO.Me.Invis() or (mq.TLO.Me.Pet.ID() or 0) == 0
           or _state.pull.pulling or _state.combat.combatStart
           or (tonumber(_state.combat.aggroTargetID) or 0) ~= 0 then
            break
        end
        local pet   = mq.TLO.Spawn('pet ' .. name)
        local petID = pet.ID() or 0
        if name:lower() == 'group' then
            mq.cmd('/echo I am giving pet toys to every Pet in Group except mine.')
            take(idx, groupPets())
        elseif petID == 0 or petID == mq.TLO.Me.Pet.ID() or hasToys(petID) then
            take(idx)
        elseif (pet.Distance() or 999) > (_state.movement.campRadius or 100) then
            idx = idx + 1  -- too far away to hand it anything: later
        else
            take(idx)
            mq.cmd(string.format('/echo Giving pet toys to (%s).', name))
            local cleanName = pet.CleanName() or ''
            if require('modules.pet').petToys(name) then
                _toysGiven[cleanName] = { id = petID, zone = mq.TLO.Zone.ID() or 0 }
            end
        end
    end
    b.kaPetBegActive = b.kaBegForPetList ~= ''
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
    _cast  = cast
    _heal  = heal
    _comms = comms  -- nil when Comms not yet init'd; writeBuffs guards with `if _comms`
    _cond  = cond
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
