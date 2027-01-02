local mq     = require('mq')
local Config = require('modules.core.config')
local Toys   = require('modules.pet.toys')

local Pet = {}
local _state, _utils, _cast, _buffs

-- Public functions in modules/pet/
Pet.petToys = Toys.petToys

-- Roles where pet guard/follow stance is actively managed
local PULL_ROLES    = {puller=true, pullertank=true, pettank=true, pullerpettank=true}
-- Roles where pet taunt should be ON
local PETTANK_ROLES = {pettank=true, pullerpettank=true, hunterpettank=true}

-- ---------------------------------------------------------------------------
-- Step 8.1: Pet.init — scaffold + INI wiring
-- ---------------------------------------------------------------------------

function Pet.init(state, utils, cast, buffs, movement)
    _state = state
    _utils = utils
    _cast  = cast
    _buffs = buffs
    Toys.init(state, utils, cast, movement)
    _state.pet.toysGave = _state.pet.toysGave or ''
    Pet.loadSettings()
end

-- The [Pet] settings not loaded by Buffs.loadSettings, which owns: on, shrinkOn,
-- shrinkSpell, toysOn, toysArray.
function Pet.loadSettings()
    _state.pet.spell         = Config.get('Pet', 'PetSpell',        '') or ''
    _state.pet.focus         = Config.get('Pet', 'PetFocus',        '') or ''
    -- 0=off, 1=pending (send command once), 2=already sent this pet
    _state.pet.focusOn       = tonumber(Config.get('Pet', 'PetFocusOn', '0')) or 0
    _state.pet.holdOn        = tonumber(Config.get('Pet', 'PetHoldOn',  '1')) or 1
    _state.pet.suspend       = Config.get('Pet', 'PetSuspend',      '0') == '1'
    _state.pet.tauntOverride = Config.get('Pet', 'PetTauntOverride', '0') == '1'
    _state.pet.toysDone      = false
    _state.pet.petRampageOn  = Config.get('Pet', 'PetRampPullWait', '0') == '1'
    _state.pet.forceHealOnMed = Config.get('Pet', 'PetForceHealOnMed', '0') == '1'  -- mac:4141
    _state.pet.moveWhenHit    = (tonumber(Config.get('Pet', 'MoveWhenHit', '0')) or 0) ~= 0  -- mac:14826

    _utils.debug('pet', 'Pet.loadSettings: spell=%s focusOn=%d holdOn=%d suspend=%s',
        _state.pet.spell, _state.pet.focusOn,
        _state.pet.holdOn, tostring(_state.pet.suspend))
end

-- ---------------------------------------------------------------------------
-- Step 8.2: petStateCheck + Pet.doPetStuff
-- ---------------------------------------------------------------------------

-- Toggle Companion's Suspension AA; updates state.pet.activeState after cast.
-- Mirrors Sub PetStateCheck (kissassist.mac:5191-5206).
local function petStateCheck()
    local suspAA = mq.TLO.Me.AltAbility("Companion's Suspension")
    if (suspAA() or 0) > 0 then
        while not mq.TLO.Me.AltAbilityReady("Companion's Suspension")() do
            printf('\awWaiting on Suspend Minion AA to be ready.')
            mq.delay(1000)
        end
        mq.cmd('/alt act ' .. (mq.TLO.Me.AltAbility("Companion's Suspension").ID() or 0))
        mq.delay(5000, function() return not (mq.TLO.Window('CastingWindow').Open() or false) end)
        mq.doevents()
    else
        printf('\awYou do not have the "Companion\'s Suspension" AA, PetSuspend being turned off.')
        _state.pet.suspend = false
    end
    if (mq.TLO.Me.Pet.ID() or 0) > 0 then
        _state.pet.activeState = true
    end
end

local function petUp()
    return (mq.TLO.Me.Pet.ID() or 0) > 0
end

-- PetFocus is "FocusPet|FocusSlot|FocusBuff" (mac:5220-5233). current is what the slot holds
-- now; pet is '' when there's no slot, so nothing is swapped.
local function readFocus(focus)
    local parts = {}
    for p in (focus .. '|'):gmatch('([^|]*)|') do parts[#parts + 1] = p end
    local f = { pet = parts[1] or '', slot = parts[2] or '', buff = parts[3] or '', current = '' }
    if f.slot == '' or f.slot == 'null' then
        f.pet, f.slot = '', ''
    elseif f.slot ~= 'buff' then
        f.current = mq.TLO.Me.Inventory(f.slot).Name() or ''
    end
    return f
end

-- Before summoning: put the focus item on, or cast its buff (mac:5245-5258). Returns true when
-- an item was swapped.
local function equipFocus(f)
    if f.pet == '' or (mq.TLO.FindItemCount('=' .. f.pet)() or 0) <= 0 then return false end
    if f.slot ~= 'buff' then
        if (mq.TLO.Cursor.ID() or 0) > 0 or f.pet == f.current then return false end
        mq.cmd(string.format('/exchange "%s" %s', f.pet, f.slot))
        mq.delay(1000)
        return true
    end
    if f.buff ~= '' and f.buff ~= 'null'
       and (mq.TLO.Me.Buff(f.buff).ID() or 0) <= 0
       and (mq.TLO.Me.Song(f.buff).ID() or 0) <= 0 then
        _cast.castWhat(f.pet, mq.TLO.Me.ID(), 'DoPetStuff')
    end
    return false
end

-- One try at the pet spell. Returns false when components are missing.
local function castPetSpell(petSpell)
    printf('\awARISE %s', petSpell)
    if _cast.castWhat(petSpell, mq.TLO.Me.ID(), 'DoPetStuff') == 'CAST_COMPONENTS' then
        printf('\awYou are missing components to make this pet.')
        return false
    end
    mq.delay(1000, petUp)
    return true
end

local function newPet(petSpell)
    printf('\awMy pet is now: %s from %s', mq.TLO.Me.Pet.CleanName() or '', petSpell)
    _state.pet.activeState = true
end

-- PetSuspend on: get the suspended pet back, or summon one to keep and one to use
-- (mac:5274-5306). Returns false when components are missing.
local function summonWithSuspend(petSpell, canCast, clicky)
    local p = _state.pet
    if p.totCount == 1 and not p.activeState and p.suspendState then
        printf('\awI have a suspended pet, summoning it now!')
        petStateCheck()
    end
    if p.totCount >= 2 or p.suspendState or p.activeState or not canCast then return true end
    local deadline = mq.gettime() + 60000
    while mq.gettime() < deadline do
        if not castPetSpell(petSpell) then return false end
        if petUp() then
            newPet(petSpell)
            _buffs.checkPetBuffs()
            if p.toysOn then Pet.petToys(mq.TLO.Me.Pet.CleanName() or '') end
            petStateCheck()
            if p.totCount == 2 or not p.suspend then break end
        elseif clicky then
            break
        end
        -- No pet: summon again before using the suspend AA (mac:5293)
    end
    return true
end

-- PetSuspend off (mac:5307-5328). Returns false when components are missing.
local function summonOne(petSpell, canCast, clicky)
    if not canCast then return true end
    local deadline = mq.gettime() + 60000
    repeat
        if not castPetSpell(petSpell) then return false end
    until clicky or mq.gettime() >= deadline or petUp()
    if petUp() then newPet(petSpell) end
    return true
end

-- No pet and enough mana for one (mac:5237-5328). Returns false when components are missing.
local function summonPet(petSpell, canCast, clicky, focus)
    local p = _state.pet
    printf('\awI have no pet. %ss live longer when we have pets.', mq.TLO.Me.Class() or '')
    p.activeState = false
    p.toysGave    = ''
    if p.focusOn == 2 then p.focusOn = 1 end
    if p.holdOn  == 2 then p.holdOn  = 1 end

    local focusSwitch = equipFocus(focus)
    mq.doevents()
    mq.delay(300)

    local summon = p.suspend and summonWithSuspend or summonOne
    local ok     = summon(petSpell, canCast, clicky)
    -- Focus swap-back (mac:5324-5327). The mac only does it with PetSuspend off.
    if focusSwitch and (mq.TLO.Cursor.ID() or 0) <= 0 then
        mq.cmd(string.format('/exchange "%s" %s', focus.current, focus.slot))
        mq.delay(1000)
    end
    return ok
end

local function setStance(stance)
    if (mq.TLO.Pet.Stance() or ''):upper() ~= stance then mq.cmd('/pet ' .. stance:lower()) end
end

-- Stance for puller and pet tank roles, then hold and focus once per pet
-- (mac:5334-5344, 5353-5373).
local function setOrders()
    local s = _state
    if PULL_ROLES[s.session.role] then
        local inCamp = not s.session.chaseAssist
            and (mq.TLO.Me.Pet.Distance() or 0) <= (s.movement.campRadius or 100)
        setStance(inCamp and 'GUARD' or 'FOLLOW')
    end
    if s.pet.holdOn == 1 then
        mq.cmd(_utils.petHoldCommand())
        s.pet.holdOn = 2
    end
    if s.pet.focusOn == 1 then
        mq.cmd('/pet focus on')
        s.pet.focusOn = 2
    end
end

-- Taunt on for pet tank roles, off for the rest (mac:5374-5382)
local function setTaunt()
    if not petUp() or _state.pet.tauntOverride then return end
    local want = PETTANK_ROLES[_state.session.role] or false
    if (mq.TLO.Pet.Taunt() or false) ~= want then mq.cmd('/pet taunt ' .. (want and 'on' or 'off')) end
end

-- Once per pet, and again for the toys that are still to do (mac:5386-5389)
local function giveToys()
    if not petUp() or not _state.pet.toysOn then return end
    local name = mq.TLO.Me.Pet.CleanName() or ''
    if not _state.pet.toysGave:find(name, 1, true) or Toys.toysStillToDo() then Pet.petToys(name) end
end

-- pettank/hunterpettank: I'm away from camp but the pet is guarding it, so call it (mac:5391)
local function callPetFromCamp()
    local role = _state.session.role
    if role ~= 'pettank' and role ~= 'hunterpettank' then return end
    local mv = _state.movement
    local function fromCamp(y, x) return math.sqrt((y - mv.campY)^2 + (x - mv.campX)^2) end
    local campRad = mv.campRadius or 100
    if fromCamp(mq.TLO.Me.Y(), mq.TLO.Me.X()) > campRad
       and fromCamp(mq.TLO.Me.Pet.Y() or mv.campY, mq.TLO.Me.Pet.X() or mv.campX) <= campRad
       and (mq.TLO.Pet.Stance() or ''):upper() == 'GUARD' then
        mq.cmd('/pet follow')
    end
end

-- MiscGemRemem: remem misc gem if pet is out and gem drifted (mac:5392-5396)
local function rememMiscGem()
    local cast, movement = _state.cast, _state.movement
    local miscGem = cast.miscGem or 0
    if not petUp() or miscGem <= 0 or (cast.miscGemRemem or 0) == 0 then return end
    local gemName = mq.TLO.Me.Gem(miscGem).Name() or ''
    if gemName == (cast.reMemMiscSpell or '') or not _cast.castMemSpell then return end
    local prevDontMove = movement.dontMoveMe
    movement.dontMoveMe = true
    _cast.castMemSpell(cast.reMemMiscSpell, miscGem, false, 'DoPetStuff')
    movement.dontMoveMe = prevDontMove
end

-- Summon, focus-swap, stance, hold/focus setup for the pet.
-- Mirrors Sub DoPetStuff (kissassist.mac:5210-5398).
function Pet.doPetStuff()
    local s = _state

    -- Entry guards (mac:5211-5212)
    if not s.pet.on then return end
    if s.movement.returnToCamp and s.movement.campZone ~= mq.TLO.Zone.ID() then return end
    if (tonumber(s.combat.aggroTargetID) or 0) ~= 0 then return end
    if mq.TLO.Me.Invis() then return end
    if mq.TLO.Me.Hovering() then return end

    -- Event drain (mac:5213-5217)
    mq.doevents()

    local petSpell = s.pet.spell
    if petSpell == '' then return end
    local focus = readFocus(s.pet.focus)

    -- Familiar banish (mac:5235). Any class, as in the mac's DoPetStuff.
    if _utils.isFamiliarName(mq.TLO.Me.Pet.CleanName(), mq.TLO.Me.Name()) then
        mq.cmd('/pet get lost')
    end

    local hasPet  = petUp()
    local petMana = mq.TLO.Spell(petSpell).Mana() or 999999
    -- PetSpell can also be an item like the mage epic, or an AA (mac:5267): clicked once a
    -- pass, when it's ready
    local inBook  = _utils.bookSlot(petSpell) ~= nil
    local clicky  = not inBook and ((mq.TLO.Me.ItemReady('=' .. petSpell)() or false)
                                    or (mq.TLO.Me.AltAbilityReady(petSpell)() or false))
    if clicky then petMana = 0 end

    local summon = not hasPet and petMana <= (mq.TLO.Me.CurrentMana() or 0)
    if summon and not summonPet(petSpell, inBook or clicky, clicky, focus) then return end
    if hasPet or summon then setOrders() end
    setTaunt()
    _buffs.checkPetBuffs()  -- mac:5383
    giveToys()
    callPetFromCamp()
    rememMiscGem()

    _utils.debug('pet', 'Pet.doPetStuff: done (pet=%d)', mq.TLO.Me.Pet.ID() or 0)
end

-- ---------------------------------------------------------------------------
-- Pet.checkRampPets — wait for rampage pets to poof before the next pull.
-- Port of CheckRampPets (kissassist.mac:9571-9585).
-- ---------------------------------------------------------------------------

function Pet.checkRampPets()
    if mq.TLO.Me.CombatState() == 'COMBAT' then return end
    local myName = mq.TLO.Me.CleanName() or ''
    for i = 0, 20 do
        local petSpawn = mq.TLO.Spawn(myName .. "'s_pet0" .. i)
        if (petSpawn.ID() or 0) > 0 then
            printf('\aw+++ My rampage pet is up: (%s|%d), HOLDING . . .',
                petSpawn.Name() or '', petSpawn.ID() or 0)
            while (petSpawn.ID() or 0) > 0 and mq.TLO.Me.CombatState() ~= 'COMBAT' do
                mq.delay(100)
            end
            if mq.TLO.Me.CombatState() == 'COMBAT' then return end
        end
    end
end

return Pet
