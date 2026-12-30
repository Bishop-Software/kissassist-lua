local mq     = require('mq')
local Helpers = require('modules.core.helpers')
local Config = require('modules.core.config')
local Avoid  = require('modules.movement.avoid')

local Debuff = {}
local _state, _utils, _cast, _healing, _cond, _combat

-- Parse "SpellName[|condNNN]" → { spell, condNo }
local function parseDebuffEntry(raw)
    local cond    = ''
    local condPos = raw:lower():find('|cond%d')
    if condPos then
        cond = raw:sub(condPos + 1)
        raw  = raw:sub(1, condPos - 1)
    end
    return {
        spell  = raw,
        condNo = tonumber(cond:lower():match('cond(%d+)')) or 0,
    }
end

function Debuff.init(state, utils, cast, healing, cond, combat)
    _state   = state
    _utils   = utils
    _cast    = cast
    _healing = healing
    _cond    = cond
    _combat  = combat
    Debuff.loadSettings()
end

-- [Debuff] from the config into State.
function Debuff.loadSettings()
    _state.debuff.on = tonumber(Config.get('Debuff', 'DebuffOn', '0')) or 0
    Debuff.loadList()

    _utils.debug('debuff', 'Debuff.loadSettings: on=%d size=%d count=%d',
        _state.debuff.on, _state.debuff.size, _state.debuff.count)
end

-- The [Debuff] list from the config into State. Called at init and by
-- Control.setEntries when the GUI edits the list.
function Debuff.loadList()
    local debuffSize = tonumber(Config.get('Debuff', 'DebuffSize', '0')) or 0
    local debuffRaw  = Config.get('Debuff', 'Debuff', nil) or {}

    _state.debuff.size  = debuffSize
    _state.debuff.slots = {}
    _state.debuff.count = 0

    for i = 1, debuffSize do
        local raw = debuffRaw[i] or 'null'
        if raw ~= 'null' and raw ~= '' then
            local slot = parseDebuffEntry(raw)
            if slot.spell ~= '' then
                _state.debuff.slots[#_state.debuff.slots + 1] = slot
                _state.debuff.count = _state.debuff.count + 1
            end
        end
    end
end

-- Scan XTarget auto-haters in melee range with LOS; return array of spawn IDs.
-- Mirrors the XTarget scan in Sub DoDebuffStuff (kissassist.mac:7654-7700).
local function debuffRadar()
    local results  = {}
    local xTotal   = _state.combat.xSlotTotal
    local maxDist  = _state.combat.meleeDistance

    for j = 1, xTotal do
        local xt = mq.TLO.Me.XTarget(j)
        if not xt then goto next end
        local xtID = xt.ID() or 0
        if xtID == 0 then goto next end
        if (xt.TargetType() or '') ~= 'Auto Hater' then goto next end

        local sp = mq.TLO.Spawn('id ' .. xtID)
        if not sp or (sp.ID() or 0) == 0 then goto next end
        if (sp.Type() or ''):lower() == 'corpse' then goto next end
        if (sp.Distance() or 999) >= maxDist then goto next end
        if not sp.LineOfSight() then goto next end

        -- Skip PCs and PC-owned pets (mac:7680-7683)
        local spType = (sp.Type() or ''):lower()
        if spType == 'pc' then goto next end
        if spType == 'pet' then
            local masterSp = mq.TLO.Spawn('id ' .. (sp.Master.ID() or 0))
            if masterSp and (masterSp.Type() or ''):lower() == 'pc' then goto next end
        end

        results[#results + 1] = xtID
        ::next::
    end

    return results
end

-- Port of Sub DebuffCast (kissassist.mac:7730).
-- Iterates debuff slots against a single target; fwait=true waits up to 2s for readiness.
-- beforeCast (optional) runs right before each cast, once a debuff is due and ready.
function Debuff.cast(targetID, fwait, beforeCast)
    local debuffCount = _state.debuff.count or 0
    if debuffCount == 0 then return end

    local sp = mq.TLO.Spawn('id ' .. targetID)
    if not sp or (sp.ID() or 0) == 0 then return end
    if (sp.Type() or ''):lower() == 'corpse' then return end

    local tidStr = tostring(targetID)

    for i = 1, debuffCount do
        local slot = _state.debuff.slots[i]
        if not slot then break end

        local spellName = slot.spell or ''
        if spellName == '' or spellName == 'null' then goto next_debuff end

        -- Condition gate (mac:7736)
        if slot.condNo and slot.condNo ~= 0 and _cond then
            if not _cond.eval(slot.condNo) then goto next_debuff end
        end

        -- DBOTimer/DBOList: skip if mob was recently debuffed with this slot (mac:7634-7648)
        local dboExpiry = (_state.debuff.timers or {})[i] or 0
        if os.clock() < dboExpiry then
            local list = (_state.debuff.lists or {})[i] or ''
            if Helpers.hasID(list, targetID) then goto next_debuff end
        end

        -- Check effective cast range (mac:7759-7763)
        local castRange = mq.TLO.Spell(spellName).Range() or 0
        local aeRange   = mq.TLO.Spell(spellName).AERange() or 0
        local effRange  = (castRange >= aeRange) and castRange or aeRange
        if effRange == 0 then effRange = _state.combat.meleeDistance end
        if (sp.Distance() or 999) > effRange then goto next_debuff end

        -- Check readiness (mac:7755-7757); fwait=true: wait up to 2s for primary mob
        local rankName = mq.TLO.Spell(spellName).RankName() or spellName
        local ready = mq.TLO.Me.SpellReady(rankName)()
                   or mq.TLO.Me.AltAbilityReady(spellName)()
                   or mq.TLO.Me.CombatAbilityReady(rankName)()
                   or mq.TLO.Me.ItemReady('=' .. spellName)()
        if not ready then
            if fwait then
                local waitUntil = os.clock() + 2
                while os.clock() < waitUntil do
                    mq.doevents()
                    if _healing and (_state.heal.healsOn or 0) ~= 0 then
                        _healing.checkHealth('DebuffCast')
                    end
                    mq.delay(100)
                    if mq.TLO.Me.SpellReady(rankName)()
                       or mq.TLO.Me.AltAbilityReady(spellName)()
                       or mq.TLO.Me.CombatAbilityReady(rankName)()
                       or mq.TLO.Me.ItemReady('=' .. spellName)() then
                        ready = true
                        break
                    end
                end
            end
            if not ready then goto next_debuff end
        end

        -- GroupEscape check before each slot cast (mac:7858)
        if _combat then _combat.groupEscape() end

        if beforeCast then beforeCast() end

        -- Cast via central dispatcher (mac:7738-7744)
        local result = _cast.castWhat(spellName, targetID, 'DebuffCast')
        _utils.debug('debuff', 'Debuff.cast [%d] %s on %d -> %s', i, spellName, targetID, result or 'nil')

        if result == 'CAST_SUCCESS' then
            -- Track: update DBOList and set DBOTimer (mac:7744+)
            local existing = _state.debuff.lists[i] or ''
            if not Helpers.hasID(existing, targetID) then
                _state.debuff.lists[i] = existing .. '|' .. tidStr
            end
            -- Duration source varies by ability type (mac:7961-7967): items use their clicky
            -- spell's duration, AAs use the AA spell's, everything else the spell itself.
            local duration
            if (mq.TLO.FindItem('=' .. spellName).ID() or 0) ~= 0 then
                duration = mq.TLO.FindItem('=' .. spellName).Spell.Duration.TotalSeconds()
            elseif (mq.TLO.Me.AltAbility(spellName).ID() or 0) ~= 0 then
                duration = mq.TLO.Me.AltAbility(spellName).Spell.Duration.TotalSeconds()
            else
                duration = mq.TLO.Spell(spellName).Duration.TotalSeconds()
            end
            _state.debuff.timers[i] = os.clock() + (duration or 30)
            printf('** Debuff %s on %s', spellName, sp.CleanName() or '')
        elseif result == 'CAST_IMMUNE' or result == 'CAST_TAKEHOLD' then
            -- Suppress retries for a long window (mac:7748-7750)
            _state.debuff.timers[i] = os.clock() + 600
            local list = _state.debuff.lists[i] or ''
            if not Helpers.hasID(list, targetID) then
                _state.debuff.lists[i] = list .. '|' .. tidStr
            end
        end

        ::next_debuff::
    end
end

-- Port of Sub DoDebuffStuff (kissassist.mac:7613).
-- Guards, cleans stale tracking, then casts on primary and XTarget haters.
function Debuff.check(firstMobID)
    if (_state.debuff.on or 0) == 0 then return end
    if (_state.debuff.count or 0) == 0 then return end
    if mq.TLO.Window('RespawnWnd').Open() then return end
    -- Mez gets the first chance at each mob: wait until this pass's mez work is
    -- done (mac:7616 MezOn && !MezMobDone), so we don't debuff a mob due a mez.
    if (_state.mez.on or 0) > 0 and not _state.mez.mobDone then return end
    if _state.dps.paused then return end
    if _state.misc.dmz and not mq.TLO.Me.InInstance() then return end

    -- No myTargetID and MA is present as non-merc: skip (mac:7616)
    if (_state.combat.myTargetID or 0) == 0 then
        local maID = mq.TLO.Spawn('=' .. (_state.session.mainAssist or '')).ID() or 0
        if maID ~= 0 and (mq.TLO.Spawn('id ' .. maID).Type() or '') ~= 'Mercenary' then return end
    end

    -- Bard+MA: skip when in active combat to avoid interruption (mac:7628-7631)
    if _state.session.iAmABard and _state.session.iAmMA
       and (_state.combat.myTargetID or 0) ~= 0
       and (_state.combat.aggroTargetID or '') ~= '' then
        return
    end

    mq.doevents()

    -- Clean stale entries from dboLists (dead/far/corpse mobs) (mac:7641-7648)
    for i = 1, (_state.debuff.count or 0) do
        local list = (_state.debuff.lists or {})[i] or ''
        if list ~= '' then
            local cleaned = ''
            for idStr in list:gmatch('|(%d+)') do
                local id = tonumber(idStr) or 0
                if id ~= 0 then
                    local mob = mq.TLO.Spawn('id ' .. id)
                    if mob and (mob.ID() or 0) ~= 0
                       and (mob.Distance() or 999) <= 200
                       and (mob.Type() or ''):lower() ~= 'corpse' then
                        cleaned = cleaned .. '|' .. idStr
                    end
                end
            end
            _state.debuff.lists[i] = cleaned
        end
    end

    -- Debuff primary target (mac:7653)
    if firstMobID and firstMobID ~= 0 then
        local fType = (mq.TLO.Spawn('id ' .. firstMobID).Type() or ''):lower()
        if fType == 'npc' or fType == 'pet' then
            Debuff.cast(firstMobID, true)
        end
    end

    -- Debuff additional XTarget auto-haters in range (mac:7654-7700)
    local haters = debuffRadar()
    local wasAttacking = false
    for _, xtID in ipairs(haters) do
        mq.doevents()
        if _state.dps.paused then return end
        if xtID == firstMobID then goto next_xt end

        -- Drop melee briefly for off-target cast (mac:7686-7690); restored after loop.
        -- Only when a debuff is about to be cast: the mac drops it for every extra mob,
        -- so attack went off and on each pass with nothing to cast.
        local function dropMelee()
            if _state.combat.meleeOn and mq.TLO.Me.Combat()
               and (not _state.session.iAmMA or xtID ~= (mq.TLO.Target.ID() or 0)) then
                mq.cmd('/attack off')
                mq.delay(500, function() return not mq.TLO.Me.Combat() end)
                wasAttacking = true
            end
        end

        local fwait = (_state.debuff.on == 2 and not _state.combat.burnCalled)
        Debuff.cast(xtID, fwait, dropMelee)

        ::next_xt::
    end

    -- Restore target to primary mob and resume melee (mac:7701-7707). Attack only goes
    -- on with the primary targeted, also when a cast never moved the target.
    local myID = _state.combat.myTargetID or 0
    if myID ~= 0 and (mq.TLO.Spawn('id ' .. myID).Type() or ''):lower() ~= 'corpse' then
        local resume = wasAttacking
        if (mq.TLO.Target.ID() or 0) ~= myID then
            mq.cmd('/target id ' .. myID)
            mq.delay(1000, function() return (mq.TLO.Target.ID() or 0) == myID end)
            resume = resume or _state.combat.attacking
        end
        if resume and _state.combat.meleeOn and not Avoid.noMelee(myID) and (mq.TLO.Target.ID() or 0) == myID then
            mq.cmd('/squelch /attack on')
        end
    end

    _utils.debug('debuff', 'Debuff.check: leave')
end

-- Clear all per-fight debuff tracking (call on combat end).
function Debuff.resetFight()
    _state.debuff.timers = {}
    _state.debuff.lists  = {}
end

return Debuff
