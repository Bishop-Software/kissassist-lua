-- buffs/share.lua — buff lists shared with other characters, and whether a group member's pet needs a buff.

local mq      = require('mq')
local Helpers = require('modules.core.helpers')

local Share = {}
local _state, _utils, _comms
local Buffs  -- modules/buffs.lua facade

function Share.init(state, utils, comms, buffs)
    _state = state
    _utils = utils
    _comms = comms  -- nil when Comms not yet init'd; writeBuffs guards with `if _comms`
    Buffs  = buffs
end

-- ─── Group pets over DanNet (BuffsOn=2, mac:4579-4610) ───────────────────────

-- Classes whose pets the mac never buffs (mac:4580).
Share.NON_PET_CLASSES = {
    CLR = true, PAL = true, WIZ = true, BRD = true, BER = true,
    MNK = true, ROG = true, RNG = true, WAR = true,
}

-- DanNet answers are strings; read them as the mac's ${Bool[...]} does.
local function dnTrue(v)
    if v == nil then return false end
    local u = tostring(v):upper()
    return u ~= '' and u ~= 'NULL' and u ~= 'FALSE' and u ~= '0'
end
Share._dnTrue = dnTrue

-- The DanNet peer name for a character (plain 'name', or 'server_name' with
-- full names on), or nil when they aren't a DanNet peer.
function Share._danNetPeer(name)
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
function Share._dquery(peer, query, timeoutMs)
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
function Share._groupPetTargetDanNet(name, buff)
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
function Share.petBuffInfo(buff)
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
function Share._petTargetFromInfo(info)
    if type(info) ~= 'table' or info.blocked or info.has or not info.stacks then return nil end
    local petID = tonumber(info.petID) or 0
    return petID > 0 and petID or nil
end

-- Ask a Lua KissAssist pet owner over actors (PETBUFFQ -> PETBUFFA, see
-- Comms) and wait up to timeoutMs for the answer. nil on no answer.
local _petReqSeq = 0
function Share._groupPetTargetActor(name, buff, timeoutMs)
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
function Share._groupPetTarget(name, id, buff)
    if name == '' then return nil end
    if name:lower() == (Helpers.ownName(mq.TLO.Me.CleanName()) or ''):lower() then
        return Buffs._petTargetFromInfo(Buffs.petBuffInfo(buff))
    end
    if isLuaPeer(name, id) then return Buffs._groupPetTargetActor(name, buff) end
    if _state.session.danNetOn then return Buffs._groupPetTargetDanNet(name, buff) end
    return nil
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
function Share.writeBuffs()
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
function Share.writeBuffsPet()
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
function Share.writeBuffsMerc()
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

return Share
