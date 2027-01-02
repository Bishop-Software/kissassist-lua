-- healing/rez.lua — rezzing, and summoning or dragging corpses.

local mq = require('mq')

local Rez = {}
local _state, _utils, _cast, _cond, _movement, _comms, Heal

function Rez.init(state, utils, cast, cond, movement, comms, heal)
    _state    = state
    _utils    = utils
    _cast     = cast
    _cond     = cond
    _movement = movement
    _comms    = comms
    Heal      = heal
end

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

-- Port of Sub RezCheck (mac:6834). Scans for dead group members / self and rezzes them.
-- Phase order: MA corpse → self (if !rezMeLast) → group slots 1-5 → self (if rezMeLast)
-- → OOC guild/fellowship/XTarget pass → OOC autoRezAll pass with CorpseRezCheck
-- try-count tracking.
-- autoRezOn: 0=off 1=normal 2=OOC-only (mac:6836, 6840).
function Rez.rezCheck()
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
function Rez.recoverCorpses(rc_flag, rc_dist)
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
function Rez.grabCorpse(checkFlag)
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

return Rez
