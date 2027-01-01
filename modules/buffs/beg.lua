-- buffs/beg.lua — buffs other characters ask for.

local mq      = require('mq')

local Beg = {}
local _state, _utils, _cast

function Beg.init(state, utils, cast)
    _state = state
    _utils = utils
    _cast  = cast
end

-- Parse pipe-delimited string by 1-based index (mac Arg[n,|] equivalent).
function Beg.getListArg(list, idx)
    local count = 0
    for part in (list .. '|'):gmatch('([^|]*)|') do
        count = count + 1
        if count == idx then return part end
    end
    return ''
end
local getListArg = Beg.getListArg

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
function Beg.checkBegforBuffs()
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

return Beg
