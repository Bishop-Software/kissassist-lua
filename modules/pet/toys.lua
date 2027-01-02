-- pet/toys.lua — pet toys: summon or pick up each one and give it to the pet.

local mq = require('mq')

local Toys = {}
local _state, _utils, _cast, _movement

function Toys.init(state, utils, cast, movement)
    _state    = state
    _utils    = utils
    _cast     = cast
    _movement = movement
end

-- ---------------------------------------------------------------------------
-- Step 8.3: module-level toy-session state (reset at start of each petToys call)
-- ---------------------------------------------------------------------------
local _bagNum     = 0   -- working bag slot index (0 = not found yet)
local _bagNumLast = 0   -- last used slot (persists; 99 = inventory full)
local _itemsGiven = 0   -- items currently pending in GiveWnd trade window
local _toyItems   = {}  -- {name, slot, slot2} entries for return-on-reject tracking
local _toysToDo    = {}  -- toys my pet didn't get (see toysStillToDo)
local _toysRetryAt = 0

-- True when a toy my pet didn't get can be tried again: its cast failed, or its condition was
-- false and is true now. At most once a minute.
function Toys.toysStillToDo()
    if mq.gettime() < _toysRetryAt then return false end
    for _, condNo in ipairs(_toysToDo) do
        if condNo == 0 or require('modules.core.cond').eval(condNo) then return true end
    end
    return false
end

-- ---------------------------------------------------------------------------
-- Step 8.3: Item-giving helpers + Toys.petToys
-- ---------------------------------------------------------------------------

-- Cast a toy spell on self (creates item on cursor). Returns true if cancelled.
-- Mirrors Sub CastPetToys (kissassist.mac:5521-5558).
local function castPetToys(spell)
    local retryCount = 0
    local cancelled  = false
    while true do
        retryCount = retryCount + 1
        local ret = _cast.castWhat(spell, mq.TLO.Me.ID(), 'Pet-nomem')
        if ret == 'CAST_SUCCESS' then
            printf('\awCasting pet toy spell >> %s <<', spell)
            break
        elseif ret == 'CAST_FIZZLE' then
            if retryCount > 4 then cancelled = true; break end
            if not (mq.TLO.Me.GemTimer(spell)() or false)
               and (mq.TLO.Me.SpellReady(spell)() or false) then
                mq.delay(500)
            else
                mq.delay(500, function()
                    return not (mq.TLO.Me.GemTimer(spell)() or false)
                end)
            end
        elseif ret == 'CAST_RECOVER' then
            retryCount = retryCount - 1
            mq.delay(500, function()
                return not (mq.TLO.Me.SpellInCooldown() or false)
                   and not (mq.TLO.Me.GemTimer(spell)() or false)
                   and (mq.TLO.Me.SpellReady(spell)() or false)
            end)
        else
            cancelled = true; break
        end
    end
    return cancelled
end

-- Move a named item from inventory to cursor; track slot for return-on-reject.
-- Mirrors Sub PickUpItem (kissassist.mac:5562-5582).
local function pickUpItem(itemName)
    if (mq.TLO.FindItemCount('=' .. itemName)() or 0) == 0 then return end
    local fi    = mq.TLO.FindItem('=' .. itemName)
    local slot  = fi.ItemSlot() or 0
    local slot2 = fi.ItemSlot2() or -1
    -- Mac adjusts: slots >22 are inside containers (subtract 22 for pack index)
    if slot > 22 then slot = slot - 22 end
    -- ItemSlot2 is 0-based inside bag; convert to 1-based for /itemnotify
    if slot2 > -1 then slot2 = slot2 + 1 end

    _toyItems[#_toyItems + 1] = {name = itemName, slot = slot, slot2 = slot2}

    if slot2 < 0 then
        mq.cmd('/nomodkey /itemnotify pack' .. slot .. ' leftmouseup')
    else
        mq.cmdf('/nomodkey /itemnotify in pack%s %s leftmouseup', slot, slot2)
    end
    mq.delay(2000, function() return (mq.TLO.Cursor.ID() or 0) > 0 end)
end

-- Find an empty top-level inventory bag slot for holding summoned containers.
-- Sets _bagNum; sets _bagNumLast=99 if inventory is full.
-- Mirrors Sub OpenInvSlot (kissassist.mac:5836-5879).
local function openInvSlot()
    if _bagNum ~= 0 then return end
    -- Cursor must be clear or we cannot place a bag: put away what's on it (mac:5844)
    for _ = 1, 5 do
        if (mq.TLO.Cursor.ID() or 0) == 0 or (mq.TLO.Me.FreeInventory() or 0) == 0 then break end
        mq.cmd('/autoinventory')
        mq.delay(1000, function() return (mq.TLO.Cursor.ID() or 0) == 0 end)
    end
    if (mq.TLO.Cursor.ID() or 0) > 0 then
        _bagNumLast = 99
        return
    end
    local maxSlots = mq.TLO.Me.NumBagSlots() or 10
    -- Pass 1: find a slot with no item at all (truly empty)
    for i = 1, maxSlots do
        if not (mq.TLO.Me.Inventory('pack' .. i).Container() or false) then
            if (mq.TLO.Me.Inventory('pack' .. i).ID() or 0) == 0 then
                _bagNum = i
                break
            end
        end
    end
    -- Pass 2: find a non-container slot when free inventory > 1
    if _bagNum == 0 then
        for i = 1, maxSlots do
            if not (mq.TLO.Me.Inventory('pack' .. i).Container() or false) then
                if (mq.TLO.Me.FreeInventory() or 0) > 1 then
                    _bagNum = i
                else
                    _bagNumLast = 99
                end
                break
            end
        end
    end
    if _bagNum ~= 0 and _bagNum ~= _bagNumLast then
        _bagNumLast = _bagNum
        printf('\awPet Toys: Inventory slot %d is empty, using that one.', _bagNum)
    end
end

-- Destroy the summoned phantom/arcane bag in _bagNum if all contents are NoRent.
-- Mirrors Sub DestroyBag (kissassist.mac:5885-5917).
local function destroyBag()
    local inv   = mq.TLO.Me.Inventory('pack' .. _bagNum)
    local slots = inv.Container() or 0
    if (inv.Items() or 0) > 0 then
        for j = 1, slots do
            local item = inv.Item(j)
            if (item.Name() or '') ~= '' and not (item.NoRent() or false) then
                printf('\awBag has non-summoned item(s). Aborting delete. Pet Toys Off.')
                _state.pet.toysOn = false
                return
            end
        end
    end
    local name = inv.Name() or ''
    local isSummonedBag = name:find('Arcane Weapon Pack',   1, true)
                       or name:find('Arcane Armor Pack',    1, true)
                       or name:find('Arcane Heirloom Pack', 1, true)
                       or name:find('Phantom Weapon Pack',  1, true)
                       or name:find('Phantom Armor Pack',   1, true)
                       or name:find('Phantom Heirloom Pack',1, true)
                       or name:find('Phantom Satchel',      1, true)
                       or name:find('Pouch of Quellious',   1, true)
    if isSummonedBag then
        mq.cmd('/nomodkey /itemnotify pack' .. _bagNum .. ' leftmouseup')
        mq.delay(5000, function() return (mq.TLO.Cursor.ID() or 0) > 0 end)
        local curName = mq.TLO.Cursor.Name() or ''
        if (curName:find('Pack', 1, true) and (curName:find('Arcane', 1, true) or curName:find('Phantom', 1, true)))
           or curName:find('Phantom Satchel',    1, true)
           or curName:find('Pouch of Quellious', 1, true) then
            mq.cmd('/destroy')
        end
        mq.delay(2000, function() return (mq.TLO.Cursor.ID() or 0) == 0 end)
    end
end

-- Target pet, move cursor item into trade window, confirm give.
-- gItem='giveitems' flushes the current trade window without picking up anything new.
-- Mirrors Sub GiveTo (kissassist.mac:5923-6031).
local function giveTo(gItem, gTarget, giveNow)
    if gItem ~= 'giveitems' then
        -- Target the pet
        if (mq.TLO.Target.ID() or 0) ~= gTarget then
            mq.cmd('/target id ' .. gTarget)
            mq.delay(2000, function() return (mq.TLO.Target.ID() or 0) == gTarget end)
        end
        -- Move close enough for trade
        local dist    = mq.TLO.Target.Distance() or 0
        local campRad = _state.movement.campRadius or 100
        if dist > 5 and dist <= campRad then
            mq.cmd('/moveto id ' .. gTarget .. ' mdist 5')
            mq.delay(5000, function() return mq.TLO.MoveTo.Stopped() or false end)
        end
        if (mq.TLO.Me.Mount.ID() or 0) > 0 then
            mq.cmd('/dismount')
            mq.delay(2000, function() return (mq.TLO.Me.Mount.ID() or 0) == 0 end)
        end
        if mq.TLO.Me.Levitating() then
            mq.cmd('/removelev')
            mq.delay(2000, function() return not mq.TLO.Me.Levitating() end)
        end
        -- Ensure item is on cursor
        if (mq.TLO.Cursor.ID() or 0) == 0 then
            if (mq.TLO.FindItemCount('=' .. gItem)() or 0) > 0 then
                pickUpItem(gItem)
            else
                printf('\awItem: %s Not Found in Inventory. Check item name.', gItem)
                return
            end
        end
        local gItemID   = mq.TLO.FindItem('=' .. gItem).ID() or 0
        local dropCount = 0
        while (mq.TLO.Cursor.ID() or 0) > 0 and dropCount < 4 do
            if mq.TLO.Cursor.NoRent() then
                if (mq.TLO.Cursor.ID() or 0) == gItemID then
                    mq.cmd('/nomodkey /click left target')
                    mq.delay(2000, function() return (mq.TLO.Cursor.ID() or 0) == 0 end)
                    _itemsGiven = _itemsGiven + 1
                else
                    printf('\awItem: %s Not on cursor. Dropping to inventory.', gItem)
                    mq.cmd('/autoinventory')
                    mq.delay(1000)
                end
            else
                printf('\awItem: %s is not Summoned. Dropping to inventory.', mq.TLO.Cursor.Name() or '')
                mq.cmd('/autoinventory')
                mq.delay(1000)
            end
            dropCount = dropCount + 1
        end
        if (mq.TLO.Cursor.ID() or 0) > 0 then
            printf('\awItem still on Cursor. Wrong item or inventory full.')
            return
        end
    else
        giveNow = true
    end

    -- Confirm trade when window opens
    mq.delay(3000, function() return mq.TLO.Window('GiveWnd').Open() or false end)
    if mq.TLO.Window('GiveWnd').Open() then
        if giveNow or _itemsGiven == 4 then
            mq.cmd('/notify GiveWnd GVW_Give_Button leftmouseup')
            printf('\awGiving Item(s) to %s', mq.TLO.Target.CleanName() or 'pet')
            mq.delay(2000, function() return not (mq.TLO.Window('GiveWnd').Open() or false) end)
            mq.delay(1500)
            _itemsGiven = 0
        end
    end

    -- Handle rejected/returned item: put back where it came from (mac:5995-6029)
    local dropCount = 0
    while (mq.TLO.Cursor.ID() or 0) > 0 and dropCount < 8 do
        local curName = mq.TLO.Cursor.Name() or ''
        local returned = false
        for idx, entry in ipairs(_toyItems) do
            if entry ~= 'removed' and entry.name == curName then
                if entry.slot2 < 0 then
                    mq.cmd('/nomodkey /itemnotify pack' .. entry.slot .. ' leftmouseup')
                else
                    mq.cmdf('/nomodkey /itemnotify in pack%s %s leftmouseup', entry.slot, entry.slot2)
                end
                _toyItems[idx] = 'removed'
                returned = true
                break
            end
        end
        if not returned then
            if mq.TLO.Cursor.NoRent() then
                mq.cmd('/destroy')
            else
                mq.cmd('/autoinventory')
            end
        end
        mq.delay(2000, function() return (mq.TLO.Cursor.ID() or 0) == 0 end)
        dropCount = dropCount + 1
    end
    if giveNow then _toyItems = {} end
end

-- Main pet toy orchestration. Casts or retrieves each toy and gives it to the pet.
-- Mirrors Sub PetToys (kissassist.mac:5586-5830). Returns true when it gave something.
function Toys.petToys(petName)
    if (mq.TLO.Me.Pet.ID() or 0) == 0 then return end

    -- Reset toy-session state
    _bagNum     = 0
    _itemsGiven = 0
    _toyItems   = {}
    openInvSlot()

    local petID    = mq.TLO.Spawn('pet ' .. petName).ID() or 0
    local petLevel = petID > 0 and (mq.TLO.Spawn('id ' .. petID).Level() or 1) or 1

    local s = _state
    if not s.pet.toysOn then return end
    if _bagNumLast == 99 then
        printf('\awInventory is full. Pet Toys disabled.')
        s.pet.toysOn = false
        return
    end
    if _bagNum == 0 then
        printf('\awNo empty Top Inventory slot. Pet Toys disabled.')
        s.pet.toysOn = false
        return
    end

    local isMyPet  = (mq.TLO.Me.Pet.CleanName() or '') == petName
    local toysTemp = s.pet.toysGave
    local gave     = false
    local toDo     = {}  -- condition number of each toy to try again, 0 for a failed cast

    if isMyPet then
        _toysToDo    = toDo
        _toysRetryAt = mq.gettime() + 60000
        if not toysTemp:find(petName, 1, true) then
            toysTemp       = petName
            s.pet.toysGave = petName
        end
    else
        toysTemp = ''
    end

    local invWasOpen = mq.TLO.Window('InventoryWindow').Open() or false
    local gaveItem   = invWasOpen

    -- Iterate toys array (mac:5636-5823)
    for i = 1, #(s.pet.toysArray or {}) do
        local rawEntry = s.pet.toysArray[i] or ''
        if rawEntry == 'Null' or rawEntry == '' then goto continue end

        -- A |condN entry is only given while condition N is true (mac:5639-5652);
        -- Cond.eval is true for everything when ConOn is off, as in the mac.
        local condNo = tonumber(rawEntry:lower():match('|cond(%d+)')) or 0
        if condNo > 0 and not require('modules.core.cond').eval(condNo) then
            toDo[#toDo + 1] = condNo
            goto continue
        end
        -- Strip |cond... suffix
        local fullText = rawEntry:match('^(.-)%|[Cc][Oo][Nn][Dd]') or rawEntry

        -- Parse pipe-delimited: PetToySpell|Item1|Item2...
        local parts = {}
        for p in (fullText .. '|'):gmatch('([^|]*)|') do parts[#parts + 1] = p end
        local pCount1     = #parts
        local petToySpell = parts[1] or ''
        local pIdx        = 1
        local secondPart, lastPart, petToyCheck

        if pCount1 > 1 then
            pIdx       = 2
            secondPart = parts[2] or ''
            lastPart   = parts[3] or ''
            if secondPart ~= '' and secondPart ~= 'null' and lastPart == secondPart then
                petToyCheck = ':' .. secondPart .. '2'
            else
                petToyCheck = ':' .. secondPart .. '1'
            end
        else
            petToySpell = fullText
            secondPart  = ''
            petToyCheck = petToySpell .. ':'
        end

        -- Skip-already-given and level-76 auto-equip guards (isMyPet only)
        if isMyPet then
            if toysTemp:find(petName, 1, true) and toysTemp:find(petToyCheck, 1, true) then
                goto continue
            end
            if petLevel >= 76 then
                local lc = petToySpell:lower()
                if lc:find('muzzle') or lc:find('visor') or lc:find('belt') or lc:find('plate') then
                    goto continue
                end
            end
        end

        local spellInBook = _utils.bookSlot(petToySpell) ~= nil
        local invItem     = petToySpell:lower() == 'inventory'
                            and (mq.TLO.FindItemCount('=' .. secondPart)() or 0) > 0

        if spellInBook or invItem then
            local castFlag1

            if spellInBook then
                if castPetToys(petToySpell) then
                    toDo[#toDo + 1] = 0
                    goto continue
                end
                mq.delay(15000, function() return (mq.TLO.Cursor.ID() or 0) > 0 end)
                if (mq.TLO.Cursor.ID() or 0) == 0 then return gave end
            end

            -- Handle summoned container on cursor (mac:5695-5741)
            local cursorName = mq.TLO.Cursor.Name() or ''
            if (mq.TLO.Cursor.Container() or false) or cursorName:find('Folded', 1, true) then
                castFlag1 = 0
                local slotOpen = (mq.TLO.Me.Inventory('pack' .. _bagNum).ID() or 0) == 0
                mq.cmd('/nomodkey /itemnotify pack' .. _bagNum .. ' leftmouseup')
                while true do
                    if not slotOpen then
                        mq.delay(3000, function() return (mq.TLO.Cursor.ID() or 0) > 0 end)
                    else
                        mq.delay(2000, function() return (mq.TLO.Cursor.ID() or 0) == 0 end)
                    end
                    if (mq.TLO.Cursor.ID() or 0) > 0 then
                        if not (mq.TLO.Cursor.Container() or false) then
                            mq.cmd('/autoinventory')
                        else
                            mq.cmd('/nomodkey /itemnotify pack' .. _bagNum .. ' leftmouseup')
                        end
                    end
                    mq.delay(2000, function() return (mq.TLO.Cursor.ID() or 0) == 0 end)
                    if (mq.TLO.Cursor.ID() or 0) > 0 then mq.cmd('/autoinventory') end
                    local packName = mq.TLO.Me.Inventory('pack' .. _bagNum).Name() or ''
                    if packName:lower():find('folded') then
                        mq.cmd('/nomodkey /itemnotify pack' .. _bagNum .. ' rightmouseup')
                        printf('\awOpening %s', packName)
                        mq.delay(1000)
                        mq.delay(3000, function() return mq.TLO.Window('CastingWindow').Open() or false end)
                        slotOpen = false
                    else
                        mq.delay(1000)
                        break
                    end
                end
                if mq.TLO.Me.Inventory('pack' .. _bagNum).Container() then
                    mq.cmd('/nomodkey /itemnotify pack' .. _bagNum .. ' rightmouseup')
                    mq.delay(1000)
                end
            elseif cursorName:find('Summoned:', 1, true) then
                castFlag1 = 1
            else
                castFlag1 = 0
            end

            -- Give loop: hand each pipe-part item to the pet (mac:5743-5795)
            while true do
                if (mq.TLO.FindItemCount('=' .. secondPart)() or 0) > 0 then
                    giveTo(secondPart, petID, false)
                elseif (mq.TLO.Cursor.ID() or 0) > 0 then
                    secondPart = mq.TLO.Cursor.Name() or ''
                    giveTo(secondPart, petID, true)
                elseif pIdx == 1 and secondPart == '' then
                    castFlag1 = 2
                    break
                else
                    break
                end
                mq.delay(1000)

                -- Record this item as given
                gave = true
                if toysTemp:find(':' .. secondPart .. '1', 1, true) then
                    toysTemp = toysTemp .. string.format('|%s:%s2', petToySpell, secondPart)
                else
                    toysTemp = toysTemp .. string.format('|%s:%s1', petToySpell, secondPart)
                end
                if isMyPet then s.pet.toysGave = toysTemp end

                -- Advance to next pipe segment; skip already-given or auto-equipped items
                lastPart   = secondPart
                secondPart = ''
                while pIdx < pCount1 do
                    pIdx = pIdx + 1
                    local candidate = parts[pIdx] or ''
                    if candidate == '' then break end
                    if candidate ~= 'null' and candidate == lastPart then
                        petToyCheck = ':' .. candidate .. '2'
                    else
                        petToyCheck = ':' .. candidate .. '1'
                    end
                    local skip = false
                    if isMyPet then
                        if toysTemp:find(petName, 1, true) and toysTemp:find(petToyCheck, 1, true) then
                            skip = true
                        end
                        if not skip and petLevel >= 76 then
                            local lc = petToySpell:lower()
                            if lc:find('muzzle') or lc:find('visor') or lc:find('belt') or lc:find('plate') then
                                skip = true
                            end
                        end
                    end
                    if not skip then
                        secondPart = candidate
                        break
                    end
                    lastPart = candidate
                end

                if secondPart == '' or secondPart == 'null' then break end
                -- Summoned-item path: flush window then re-cast for next item
                if castFlag1 == 1 then
                    if mq.TLO.Window('GiveWnd').Open() then giveTo('giveitems', petID, true) end
                    if castPetToys(petToySpell) then
                        toDo[#toDo + 1] = 0
                        break
                    end
                    mq.delay(15000, function() return (mq.TLO.Cursor.ID() or 0) > 0 end)
                end
            end

            -- castFlag1==2: heirloom-bag path — give everything in the bag slot (mac:5796-5810)
            if castFlag1 == 2 then
                secondPart = ''
                local bagSlots = mq.TLO.Me.Inventory('pack' .. _bagNum).Container() or 0
                for j = 1, bagSlots do
                    if petToySpell:lower():find('heirloom', 1, true) and isMyPet and j < 4 then
                        goto next_j
                    end
                    local jItem = mq.TLO.Me.Inventory('pack' .. _bagNum).Item(j)
                    if (jItem.ID() or 0) > 0 and (jItem.Name() or '') ~= '' then
                        secondPart = jItem.Name() or ''
                        giveTo(secondPart, petID, false)
                        gave = true
                    end
                    mq.delay(1000)
                    ::next_j::
                end
                if secondPart ~= '' and not toysTemp:find(petToySpell, 1, true) then
                    toysTemp = toysTemp .. '|' .. petToySpell .. ':AllContents'
                    if isMyPet then s.pet.toysGave = toysTemp end
                end
            end

            -- Flush any remaining trade window items
            if mq.TLO.Window('GiveWnd').Open() then giveTo('giveitems', petID, true) end

            -- Destroy the summoned bag if it's a known phantom/arcane pack (mac:5814-5820)
            local packName = mq.TLO.Me.Inventory('pack' .. _bagNum).Name() or ''
            if packName:find('Arcane Weapon Pack',    1, true)
               or packName:find('Arcane Armor Pack',   1, true)
               or packName:find('Arcane Heirloom Pack',1, true)
               or packName:find('Phantom Weapon Pack', 1, true)
               or packName:find('Phantom Armor Pack',  1, true)
               or packName:find('Phantom Heirloom Pack',1,true)
               or packName:find('Phantom Satchel',     1, true)
               or packName:find('Pouch of Quellious',  1, true) then
                destroyBag()
            end
        end

        ::continue::
    end

    -- Finalise (mac:5824-5829)
    if isMyPet then
        s.pet.toysGave = toysTemp
    end
    -- Close inventory window if it wasn't open before petToys opened it
    if mq.TLO.Window('InventoryWindow').Open() and not gaveItem then
        mq.cmd('/keypress inventory')
    end
    s.pet.toysDone = true
    if _movement and s.movement.returnToCamp then
        _movement.doWeMove(0, 'PetToys')
    end

    _utils.debug('pet', 'Pet.petToys: done (petName=%s)', petName)
    return gave
end

return Toys
