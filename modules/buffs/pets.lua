-- buffs/pets.lua — buffs on my pet, and pet toys other characters ask for.

local mq      = require('mq')
local Beg     = require('modules.buffs.beg')

local Pets = {}
local _state, _utils, _cast, _comms, _cond

function Pets.init(state, utils, cast, comms, cond)
    _state = state
    _utils = utils
    _cast  = cast
    _comms = comms
    _cond  = cond
end

local getListArg = Beg.getListArg

-- Per-entry pettoys|begfor timers (mac: PetBuff${i} timer outer 900).
local _petBegTimers = {}

-- Mirrors Sub CheckPetBuffs (mac:5402): apply pet buffs from petBuffsArray.
function Pets.checkPetBuffs()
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
function Pets.checkBegforPetBuffs()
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

return Pets
