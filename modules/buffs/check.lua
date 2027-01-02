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

-- Mirrors Sub CheckBuffs (mac:4170-4660).
-- Guards → PowerSource refuel → mount cast → per-entry loop.
-- Step 6.3: entry parsing + group-v + self target-type dispatch.
function Check.checkBuffs(forceGroup)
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
            -- Skip if active; skip if WillLand is 0 (blocked/won't stack; else it's the slot).
            -- nil means unknown (disc/AA/non-standard) — treat as "try anyway" so |me isn't
            -- required for every self-only spell whose WillLand TLO is unreliable.
            if buffID ~= 0 or songID ~= 0 or willLand == 0 then goto continue end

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
                        break  -- nobody else can get it either (the mac tries them all)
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
                                break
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
                if not CLASS_FILTER_TAGS[p2] and timers_i[0] <= os.clock() then
                    mq.doevents()
                    local result = _cast.castWhat(spellToCast, mq.TLO.Me.ID(), 'buffs-nomem')
                    if result == 'CAST_SUCCESS' then
                        -- No timer: the buff check above recasts it as soon as it's gone
                        mq.doevents()
                        _state.timers.writeBuffs = 0
                        Buffs.writeBuffs()
                    elseif result == 'CAST_HASBUFF' or result == 'CAST_TAKEHOLD' then
                        timers_i[0] = os.clock() + 60  -- blocked by another buff; look again in a minute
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

return Check
