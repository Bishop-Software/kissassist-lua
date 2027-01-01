-- cast/dps.lua — the DPS rotation: MashButtons, weaves, CombatCast, burns and tribute.

local mq      = require('mq')
local Helpers = require('modules.core.helpers')
local Config  = require('modules.core.config')
local Avoid   = require('modules.movement.avoid')
local Util    = require('modules.combat.util')

local Dps = {}
local state, utils, _bard, _cond
local Cast  -- modules/cast.lua facade; castWhat is called through it

function Dps.init(s, u, cast)
    state = s
    utils = u
    Cast  = cast
end

function Dps.setBard(bard)
    _bard = bard
end

function Dps.setCond(cond)
    _cond = cond
end

-- ─── DPS Stacking Check ───────────────────────────────────────────────────────

-- Mirrors CastDPSSpellCheck (kissassist.mac:2919).
-- Returns true if spellName (or its SPA-470 trigger) is already on the current
-- target and was cast by me — prevents re-casting active DoTs.
local function castDPSSpellCheck(spellName)
    local myName = mq.TLO.Me.CleanName() or ''
    local tgt    = mq.TLO.Target
    if (tgt.Buff(spellName).ID() or 0) ~= 0
            and (tgt.Buff(spellName).Caster() or '') == myName then
        return true
    end
    if mq.TLO.Spell(spellName).HasSPA(470)() then
        local numFX = mq.TLO.Spell(spellName).NumEffects() or 0
        for k = 1, numFX do
            if (mq.TLO.Spell(spellName).Attrib(k)() or 0) == 470 then
                local trigName = mq.TLO.Spell(spellName).Trigger(k).Name() or ''
                if trigName ~= ''
                        and (tgt.Buff(trigName).ID() or 0) ~= 0
                        and (tgt.Buff(trigName).Caster() or '') == myName then
                    return true
                end
            end
        end
    end
    return false
end

-- ─── Mash Buttons ─────────────────────────────────────────────────────────────

-- Manual target mode: the player owns target selection. Sync myTargetID to the
-- live NPC they currently have targeted so DPS/mash/debuff/melee follow the
-- player's pick instead of re-locking onto the script's tracked mob. Returns true
-- when manual mode is active, so callers can skip their own re-lock.
local function syncManualTarget()
    if not state.combat.manualTargetMode then return false end
    local tID   = mq.TLO.Target.ID() or 0
    local tType = (mq.TLO.Target.Type() or ''):lower()
    if tID ~= 0 and tType ~= 'corpse' and tType ~= 'pc' and tType ~= 'mercenary' then
        state.combat.myTargetID   = tID
        state.combat.myTargetName = mq.TLO.Target.CleanName() or ''
    end
    return true
end

-- Mirrors MashButtons (kissassist.mac:1973).
-- Iterates MashArray and fires any ready instant-cast AA/disc/item/skill each tick.
-- With TargetSwitchingOn, an MA whose target differs from MyTargetID adopts it
-- (mac:1979-1980 CombatTargetCheck 1); otherwise retarget MyTargetID.
local function mashButtons()
    if not state.combat.dpsOn then return end
    -- Bards: Casting.ID stays non-zero while songs play — same gate as cast.lua:201.
    if not state.session.iAmABard and (mq.TLO.Me.Casting.ID() or 0) ~= 0 then return end
    local meState = mq.TLO.Me.State() or ''
    if meState ~= 'STAND' and meState ~= 'MOUNT' then return end

    if syncManualTarget() then  -- luacheck: ignore 542 (Manual Target Swapping: the player's pick wins)
    elseif state.combat.targetSwitchingOn then
        local tID = mq.TLO.Target.ID() or 0
        if state.session.iAmMA and tID ~= 0 and tID ~= state.combat.myTargetID then
            require('modules.combat').combatTargetCheck(1)
        end
    elseif (mq.TLO.Target.ID() or 0) ~= state.combat.myTargetID then
        mq.cmdf('/squelch /target id %d', state.combat.myTargetID)
        local t = os.clock() + 0.5
        while os.clock() < t do
            if mq.TLO.Target.ID() == state.combat.myTargetID then break end
            mq.delay(50)
        end
    end

    local mashArr = state.arrays.mashArray
    for i = 1, #mashArr do
        if not state.session.iAmABard and (mq.TLO.Me.Casting.ID() or 0) ~= 0 then return end
        local entry = mashArr[i]
        if not entry or entry == 'null' then return end
        local name = entry:match('^([^|]+)') or entry
        if name == '' or name == 'null' then return end
        if (mq.TLO.Target.ID() or 0) == 0 then return end
        if (mq.TLO.Target.Type() or ''):lower() == 'corpse' then return end
        -- Condition guard
        if _cond then
            local cp = entry:find('|cond', 1, true)
            if cp then
                local condNo = tonumber(entry:lower():match('|cond(%d+)')) or 0
                if condNo > 0 and not _cond.eval(condNo) then goto next_mash end
            end
        end
        name = Config.expandName(name)
        if name == '' then goto next_mash end
        -- Bard: never issue raw /useitem|/alt act|/disc|/doability here — a song is
        -- almost always mid-cast, so the client rejects them with "You can't use that
        -- command while casting" every tick. Route through castWhat, which queues
        -- items/AAs/spells via MQ2Medley and pause/resumes discs (same as the DPS
        -- rotation). The bard-exempt casting gate above lets us reach this point.
        if state.session.iAmABard and _bard then
            Cast.castWhat(name, mq.TLO.Target.ID() or 0, 'mash')
            goto next_mash
        end
        -- Me.CombatAbility* need the exact ranked name (Grisly Blade -> Grisly Blade Rk. II).
        local discName = utils.resolveCastRank(name)
        if (mq.TLO.FindItem('=' .. name).ID() or 0) ~= 0 and mq.TLO.Me.ItemReady(name)() then
            mq.cmd('/useitem "' .. name .. '"')
            mq.delay(100)
            mq.cmd('/echo ## Mashing >> ' .. name .. ' <<')
        elseif (mq.TLO.Me.AltAbility(name).ID() or 0) ~= 0
                and mq.TLO.Me.AltAbilityReady(name)()
                and (mq.TLO.Me.AltAbility(name).Type() or 0) ~= 5
                and name:lower() ~= 'twincast' then
            mq.cmdf('/squelch /alt act %d', mq.TLO.Me.AltAbility(name).ID() or 0)
            mq.delay(100)
            if not mq.TLO.Me.AltAbilityReady(name)() then
                mq.cmd('/echo ## Mashing >> ' .. name .. ' <<')
            end
        -- No CombatAbilityTimer check (mac:1998 has one): it reads "0" when the disc is
        -- ready, which is true in Lua, and CombatAbilityReady already covers it.
        elseif mq.TLO.Me.CombatAbility(discName)() ~= nil
                and mq.TLO.Me.CombatAbilityReady(discName)()
                and (mq.TLO.Spell(discName).EnduranceCost() or 0) < (mq.TLO.Me.CurrentEndurance() or 0) then
            ---@diagnostic disable-next-line: undefined-field
            local isEmu = (mq.TLO.MacroQuest.Build() or 0) == 4
            if not isEmu then
                local ranked = mq.TLO.Me.CombatAbility(discName)() or discName
                mq.cmdf('/squelch /disc %d', mq.TLO.Me.CombatAbility(ranked).ID() or 0)
            else
                mq.cmdf('/squelch /disc "%s"', discName)
            end
            mq.delay(100)
            if not mq.TLO.Me.CombatAbilityReady(discName)() then
                mq.cmd('/echo ## Mashing >> ' .. name .. ' <<')
            end
        elseif (mq.TLO.Me.Skill(name)() or 0) > 0 and mq.TLO.Me.AbilityReady(name)() then
            mq.cmdf('/squelch /doability "%s"', name)
            mq.delay(100)
            if not mq.TLO.Me.AbilityReady(name)() then
                mq.cmd('/echo ## Mashing >> ' .. name .. ' <<')
            end
        elseif name:find('command:', 1, true) then
            mq.cmdf('/docommand %s', name:sub(9))
            mq.cmd('/echo ## Mashing >> ' .. name .. ' <<')
        end
        ::next_mash::
    end
end

local function hasWeave()
    local w = state.arrays.weaveArray[1]
    return w ~= nil and w ~= 'null'
end

-- Mirrors CastWeave (kissassist.mac:3004). Fires the first ready |weave entry
-- (AA, item or disc; spells are excluded because this runs during the spell global
-- cooldown) at tarID. Returns true when one was cast.
-- The mac's CombatTargetCheck on a target switch is simplified to using the
-- current myTargetID, like mashButtons.
function Dps.castWeave(tarID)
    local meState = mq.TLO.Me.State() or ''
    if meState ~= 'STAND' and meState ~= 'MOUNT' then return false end
    -- mac: DPSWeaveDelay timer starts at sub entry and is waited out after a cast.
    local delayEnd = os.clock() + 0.2
    local weaveArr = state.arrays.weaveArray
    for i = 1, #weaveArr do
        local entry = weaveArr[i]
        if not entry or entry == 'null' then return false end
        local name, atStr = entry:match('^([^|]*)|?([^|]*)')
        local at = tonumber(atStr) or 0
        -- mac:3017 — an entry without HP%, no target, or a corpse ends the pass.
        if at == 0 or not tarID or tarID == 0 then return false end
        local spawn = mq.TLO.Spawn('id ' .. tarID)
        if (spawn.ID() or 0) == 0 or (spawn.Type() or ''):lower() == 'corpse' then return false end
        -- mac:3018 — DPSOn==1 respects each entry's HP%; DPSOn==2 ignores it.
        if state.combat.dpsOn and not state.combat.dpsOnOoc and at < (spawn.PctHPs() or 0) then
            goto next_weave
        end
        do
            local condNo = tonumber(entry:lower():match('|cond(%d+)')) or 0
            if condNo > 0 and _cond and not _cond.eval(condNo) then goto next_weave end
            if name:find('%$%{') then
                name = mq.parse(name)
                if name == 'NULL' or name == '' then goto next_weave end
            end
            local discName = utils.resolveCastRank(name)
            if mq.TLO.Me.AltAbilityReady(name)() or mq.TLO.Me.ItemReady(name)()
                    or mq.TLO.Me.CombatAbilityReady(discName)() then
                local result = Cast.castWhat(name, tarID, 'weave')
                while os.clock() < delayEnd do
                    mq.doevents()
                    mq.delay(10)
                end
                if result == 'CAST_SUCCESS' then
                    printf('-- Weaving: %s', name)
                    return true
                end
            end
        end
        ::next_weave::
    end
    return false
end

-- ─── Combat Cast (DPS Rotation) ───────────────────────────────────────────────

-- Mirrors CombatCast (kissassist.mac:1616).
-- Compute per-slot timer expiry after a successful cast (mac ABTimer/DPSTimer logic).
-- daMod: optional modifier string from INI entry (e.g. '+0', '-30', '300').
--   '+N'/'-N' → timer = baseDuration + N seconds
--   plain 'N'  → timer = N seconds (fixed; mac:1807-1810)
-- Returns an os.clock() timestamp; 0 means no timer applies.
local function setSlotTimer(spellName, tType, daMod)
    -- 'once' / 'maonce' target types: suppress for 5 minutes (mac:1778-1779)
    if tType == 'once' or tType == 'maonce' then
        return os.clock() + 300
    end

    local function applyMod(baseDur)
        return Helpers.applyDAMod(baseDur, daMod)
    end

    -- Item: use buff duration; fall back to clicky reuse time for instant clickies (mac:1781-1782)
    local item = mq.TLO.FindItem('=' .. spellName)
    if item and (item.ID() or 0) ~= 0 then
        local dur = applyMod(item.Spell.Duration.TotalSeconds() or 0)
        if dur == 0 then
            -- Instant clicky with no buff — gate by remaining reuse time so slot isn't polled every tick.
            -- TimerReady() returns tenths of a second remaining until the item is usable.
            local reuse = (item.TimerReady() or 0) / 10
            dur = applyMod(reuse)
        end
        return dur > 0 and os.clock() + dur or 0
    end
    -- AA: use AA spell duration, then trigger duration (mac:1817-1830)
    local aa = mq.TLO.Me.AltAbility(spellName)
    if aa and (aa.ID() or 0) ~= 0 then
        ---@diagnostic disable-next-line: undefined-field
        local dur = aa.Spell.MyDuration.TotalSeconds() or 0
        ---@diagnostic disable-next-line: undefined-field
        -- Trigger needs an index in Lua (mac's ${...Spell.Trigger} means Trigger[1])
        if dur == 0 then dur = aa.Spell.Trigger(1).MyDuration.TotalSeconds() or 0 end
        dur = applyMod(dur)
        return dur > 0 and os.clock() + dur or 0
    end
    -- Spell (book or disc): use MyDuration (mac:1790-1814)
    local dur = applyMod(mq.TLO.Spell(spellName).MyDuration.TotalSeconds() or 0)
    return dur > 0 and os.clock() + dur or 0
end

-- setSlotTimer, or DPSInterval for spells without a duration (mac:1813-1814)
local function slotExpiry(spellName, tType, daMod)
    local expiry = setSlotTimer(spellName, tType, daMod)
    if expiry == 0 and (state.combat.dpsInterval or 0) > 0 then
        expiry = os.clock() + state.combat.dpsInterval
    end
    return expiry
end

-- Iterates the DPS array (starting after debuff slots), casts each ready spell/AA/disc,
-- weaves |weave entries during the spell global cooldown (castWeave), then calls
-- mashButtons. Returns 'tcnc' if a cast signals no-combat restart.
function Dps.combatCast()
    utils.debug('cast', 'combatCast enter')
    -- Don't attempt to cast while dead or hovering as a corpse ("too distracted").
    if state.session.iAmDead or mq.TLO.Me.Hovering() then return end
    -- Bards: Casting.ID stays non-zero while songs play — same gate as cast.lua:201.
    if not state.session.iAmABard and (mq.TLO.Me.Casting.ID() or 0) ~= 0 then return end

    -- Manual target mode: adopt the player's current target before the DPS loop
    -- and mashButtons run, so casting follows the player's pick (no snap-back).
    syncManualTarget()

    local dpsArr = state.combat.dpsArray

    -- If nothing to cast in DPS slots, still run mash
    if #dpsArr == 0 then
        mashButtons()
        return
    end

    local myID = state.combat.myTargetID
    if (mq.TLO.Target.ID() or 0) ~= 0 and mq.TLO.Target.ID() ~= myID then
        if myID == 0 then return end
    end
    local weaveCheck = false
    for i = 1, #dpsArr do
      -- Entry body is a do-block so the ::next_dps:: label below sits outside its locals
      -- (Lua forbids a goto jumping into a local's scope once the label isn't last).
      do
        -- Drain all pending events before each entry (mirrors inner EventFlag while loop)
        repeat
            state.combat.eventFlag = false
            mq.doevents()
        until not state.combat.eventFlag

        myID = state.combat.myTargetID
        if (mq.TLO.Spawn('id ' .. myID).Type() or ''):lower() == 'corpse'
                or (mq.TLO.Spawn('id ' .. myID).ID() or 0) == 0
                or state.dps.paused or Avoid.running() then
            return
        end

        local slot = dpsArr[i]
        if not slot then break end
        local condNo = slot.condNo or 0
        if condNo > 0 and _cond and not _cond.eval(condNo) then goto next_dps end
        local entry = slot.name or ''
        if entry == 'null' or entry == '' then break end

        -- Skip slot if per-slot cooldown timer has not expired (mac ABTimer/DPSTimer; Step 13.1)
        if os.clock() < (state.combat.slotTimers[i] or 0) then goto next_dps end

        -- Skip weave/mash/ambush-tagged entries (handled by other subsystems)
        if entry:find('|weave', 1, true) or entry:find('|mash', 1, true)
                or entry:find('|ambush', 1, true) then
            goto next_dps
        end

        -- Parse |-delimited fields: spellName|hpThresh|targetType|opt4|opt5
        -- DAMod= can appear in part3 or part4 (mac:1674-1686).
        local parts = {}
        for part in (entry .. '|'):gmatch('([^|]*)|') do
            parts[#parts + 1] = part
        end
        local spellName   = parts[1] or ''
        if spellName:find('%$%{') then
            spellName = mq.parse(spellName)
            if spellName == 'NULL' or spellName == '' then goto next_dps end
        end
        local hpThreshStr = parts[2] or ''
        local targetType  = parts[3] or ''
        local part4       = parts[4] or ''
        local daMod       = '+0'
        if targetType:find('DAMod=', 1, true) then
            daMod      = targetType:match('DAMod=(.+)') or '+0'
            targetType = ''
        elseif part4:find('DAMod=', 1, true) then
            daMod = part4:match('DAMod=(.+)') or '+0'
        end

        if spellName == '' or spellName == 'null' then goto next_dps end

        local hpThresh = tonumber(hpThreshStr)
        -- No HP% (or 0): skip just this entry, like the mac (mac:1668 Int[Arg2] > 0).
        if not hpThresh or hpThresh <= 0 then goto next_dps end

        -- IAmMA or DPSOn off → use global AssistAt; otherwise use per-entry threshold
        local dpsAt = (state.combat.dpsOn and not state.session.iAmMA)
                      and hpThresh or state.combat.assistAt

        -- Skip entry if nothing is ready to fire
        local rankName = mq.TLO.Spell(spellName).RankName() or spellName
        local isCmd    = spellName:find('command:', 1, true) ~= nil
        -- Every gem reads not ready during the global cooldown. DPSOn=2 waits that out
        -- below, unless the gem's own recast takes longer.
        local waitForGem = state.combat.dpsOnOoc and mq.TLO.Me.SpellInCooldown()
                           and mq.TLO.Me.Gem(spellName)() ~= nil
                           and (mq.TLO.Me.GemTimer(rankName)() or 0) <= 3000
        if not isCmd
                and not state.session.iAmABard
                and not waitForGem
                and not mq.TLO.Me.SpellReady(rankName)()
                and not mq.TLO.Me.AltAbilityReady(spellName)()
                and not mq.TLO.Me.CombatAbilityReady(rankName)()
                and not mq.TLO.Me.AbilityReady(spellName)()
                and not mq.TLO.Me.ItemReady(spellName)() then
            goto next_dps
        end

        -- Mezzed guard: non-MA only casts Utility Detrimental on mezzed targets
        if mq.TLO.Target.Mezzed.ID() and not state.session.iAmMA then
            if (mq.TLO.Spell(spellName).Category() or '') ~= 'Utility Detrimental' then
                goto next_dps
            end
        end

        -- HP% gate (mac:1727)
        local targetHP = mq.TLO.Spawn('id ' .. myID).PctHPs() or 0
        -- Lower bound: stop entire rotation when mob is near death (mac DPSSkip)
        local dpsSkip = state.combat.dpsSkip or 0
        if dpsSkip > 0 and targetHP <= dpsSkip then return end
        -- Upper bound: skip slot when mob HP is above the entry's HP%; DPSOn=2 ignores it
        if state.combat.dpsOn and not state.combat.dpsOnOoc and targetHP > dpsAt then goto next_dps end

        -- Resolve cast target
        local castTargetID = myID
        local tType = targetType:lower()
        if tType == 'me' or tType == 'feign' then
            castTargetID = mq.TLO.Me.ID() or 0
        elseif tType == 'ma' or tType == 'maonce' then
            if state.session.role:find('pettank') then
                castTargetID = mq.TLO.Me.Pet.ID() or 0
            else
                castTargetID = mq.TLO.Spawn('=' .. state.session.mainAssist).ID() or 0
            end
        else
            local gIdx = tType:match('^group(%d)$')
            if gIdx then
                local member = mq.TLO.Group.Member(tonumber(gIdx) or 0)
                castTargetID = member and (member.ID() or 0) or 0
            end
        end
        -- Nobody there (no such group member, no pet, MA not in zone): with ID 0 the cast
        -- would go to the current target
        if castTargetID == 0 and not isCmd then goto next_dps end

        -- Self-buff skip: already active on me
        if tType == 'me' then
            if (mq.TLO.Me.Buff(spellName).ID() or 0) ~= 0
                    or (mq.TLO.Me.Song(spellName).ID() or 0) ~= 0 then
                goto next_dps
            end
        end

        -- DPS stacking check: don't re-cast DoT/spell already on target from me
        if not isCmd and (tType == '' or tType == 'mob' or tType == 'target') then
            if castDPSSpellCheck(spellName) then goto next_dps end
            -- Skip spells this mob already came back immune to (cleared in combatReset)
            local immune = state.combat.dpsImmune[castTargetID]
            if immune and immune[spellName] then goto next_dps end
        end

        -- Global spell cooldown on a memorized gem spell (mac:1743-1757): DPSOn=1
        -- skips the entry; DPSOn=2 waits the cooldown out and then casts it, so the
        -- list keeps strict priority order.
        if mq.TLO.Me.SpellInCooldown() and not state.session.iAmABard then
            -- Only weave entries fire during the global cooldown (mac:1742-1747).
            if hasWeave() then
                Cast.castWeave(myID)
                weaveCheck = true
            end
            if mq.TLO.Me.Gem(spellName)() and (mq.TLO.Spawn('id ' .. myID).ID() or 0) ~= 0 then
                if not state.combat.dpsOnOoc then goto next_dps end
                mq.delay(3000, function() return mq.TLO.Me.SpellReady(rankName)() == true end)
                if not mq.TLO.Me.SpellReady(rankName)() or Util.isDeadOrGone(myID) then goto next_dps end
            end
        end

        -- Drop attack for self/MA targeted casts when not the MA
        if (tType == 'me' or tType == 'ma') and mq.TLO.Me.Combat() and not state.session.iAmMA then
            mq.cmd('/attack off')
            local t = os.clock() + 0.5
            while os.clock() < t and mq.TLO.Me.Combat() do mq.delay(50) end
        end

        -- Cast and handle result
        local result = Cast.castWhat(spellName, castTargetID, 'dps')
        utils.debug('cast', 'combatCast [%d] %s -> %s', i, spellName, result or 'nil')

        -- Restore melee if we dropped attack for a self/MA spell
        if state.combat.meleeOn and not mq.TLO.Me.Combat()
                and not Avoid.noMelee(state.combat.myTargetID)
                and mq.TLO.Target.ID() == state.combat.myTargetID then
            mq.cmd('/squelch /attack on')
        end

        if result == 'CAST_COND_FAILED' then goto next_dps end
        if result == 'tcnc' then return 'tcnc' end

        state.dps.lastCast = spellName
        mq.doevents()

        if result == 'CAST_SUCCESS' then
            local castTType = mq.TLO.Spell(spellName).TargetType() or ''
            if castTType == 'Self' or castTType:find('Group') then
                printf('** %s on >> %s <<', spellName, mq.TLO.Me.CleanName() or '')
            elseif (mq.TLO.Spawn('id ' .. myID).ID() or 0) ~= 0 then
                printf('** %s on >> %s <<', spellName,
                    mq.TLO.Spawn('id ' .. castTargetID).CleanName() or '')
            end
            if not isCmd then
                state.combat.slotTimers[i] = slotExpiry(spellName, tType, daMod)
            end
            -- Feign-death sequence (mac:1783-1788; Step 13.3)
            -- tType 'feign' casts an FD ability on self, waits for aggro to drop, then stands.
            if tType == 'feign' then
                local fdClasses = { BST=true, MNK=true, NEC=true, SHD=true }
                if fdClasses[mq.TLO.Me.Class.ShortName() or ''] then
                    -- Wait up to 3s for feign state (mac: /delay 30 Me.State==FEIGN)
                    mq.delay(3000, function()
                        return mq.TLO.Me.Feigning() or (mq.TLO.Me.Dead() or false)
                    end)
                    if not (mq.TLO.Me.Dead() or false) then
                        -- Override slot timer to 60s: mob needs time to re-path (mac: FDTimer${i} 60s)
                        state.combat.slotTimers[i] = os.clock() + 60
                        -- Wait up to 10s for feign to break naturally (mac: /delay 10s Me.State!=FEIGN)
                        mq.delay(10000, function()
                            return not mq.TLO.Me.Feigning() or (mq.TLO.Me.Dead() or false)
                        end)
                        -- Stand if still feigning and able (mac:1788)
                        if mq.TLO.Me.Feigning() and not mq.TLO.Me.Sitting() then
                            mq.cmd('/stand')
                        end
                    end
                end
            end
        elseif result == 'CAST_RESISTED' then
            printf('** %s - RESISTED', mq.TLO.Spawn('id ' .. castTargetID).CleanName() or '')
            if tType == 'once' or tType == 'maonce' then    -- mac:1842
                state.combat.slotTimers[i] = os.clock() + 300
            end
        elseif result == 'CAST_TAKEHOLD' then
            -- Something on the target blocks it: wait as if it had landed (mac:1845)
            printf('** %s on >> %s << - DID NOT TAKE HOLD', spellName,
                mq.TLO.Spawn('id ' .. castTargetID).CleanName() or '')
            if not isCmd then
                state.combat.slotTimers[i] = slotExpiry(spellName, tType, daMod)
            end
        elseif result == 'CAST_IMMUNE' then
            -- Remember per mob so the rotation stops re-casting it every gem refresh.
            -- Not in the .mac, which only handles IMMUNE for debuffs/mez.
            if not isCmd and (tType == '' or tType == 'mob' or tType == 'target') then
                local immune = state.combat.dpsImmune[castTargetID] or {}
                immune[spellName] = true
                state.combat.dpsImmune[castTargetID] = immune
            end
            printf('** %s - IMMUNE to %s, skipping it on this mob',
                mq.TLO.Spawn('id ' .. castTargetID).CleanName() or '', spellName)
        elseif result == 'CAST_INTERRUPTED' or result == 'CAST_CANCELLED'
                or result == 'CAST_FIZZLE' then
            -- Interrupted/fizzled/cancelled casts do NOT start the gem's recast timer,
            -- so the SpellReady gate above stays open and the rotation would re-cast this
            -- same slot on every pass (begin->interrupt spam). Apply a short backoff so
            -- the rotation moves on instead of hammering a spell that can't complete.
            if not isCmd then
                state.combat.slotTimers[i] = os.clock() + (state.combat.dpsInterval or 2)
            end
        end

        -- After-cast target-switch check (mac:1860-1867; Step 13.4)
        -- Re-query the group assist target; if MA switched mobs mid-rotation, update and restart.
        if state.combat.targetSwitchingOn then
            local newID = mq.TLO.Me.GroupAssistTarget.ID() or 0
            if (newID ~= 0 and newID ~= myID) or myID == 0 then
                if newID ~= 0 then
                    state.combat.myTargetID   = newID
                    state.combat.myTargetName = mq.TLO.Spawn('id ' .. newID).CleanName() or ''
                end
                if state.session.iAmMA then
                    return          -- MA: outer fight loop restarts combatCast from slot 1
                elseif state.combat.meleeOn and not mq.TLO.Me.Combat() then
                    return 'tcnc'   -- non-MA: out of combat, signal restart (mac:1865-1867)
                end
            end
        end

      end
        ::next_dps::
        -- Bottom of each entry: weave if still in the global cooldown, or if nothing
        -- was woven for this entry yet (mac:1870-1872).
        if hasWeave() and (mq.TLO.Me.SpellInCooldown() or not weaveCheck) then
            Cast.castWeave(state.combat.myTargetID)
        end
        weaveCheck = false
    end

    mashButtons()
end

-- ─── Burn sequence (mac:11770) ────────────────────────────────────────────────
-- NOTE: debuffCast / Cast.doDebuffStuff moved to modules/cc/debuff.lua (M14.3)

function Dps.doBurn()
    -- Guards (mac:11771-11773)
    if mq.TLO.Me.Hovering() then return end
    if state.movement.returnToCamp
       and (mq.TLO.Zone.ID() or 0) ~= state.movement.campZone then return end
    if not state.combat.burnOn then
        printf('Leaving Burn. Burn is turned Off.')
        return
    end

    -- Announce on first activation (mac:11782 BroadCast r): to DanNet peers when
    -- connected, else a local echo (Comms.announce).
    if not state.combat.burnActive then
        require('modules.control.comms').announce('BURN ACTIVATED => Autobots Transform <=', 'r')
    end

    -- Tribute (mac:11783-11787)
    if state.combat.useTribute and not mq.TLO.Me.TributeActive() then
        mq.cmd('/squelch /tribute personal on')
        mq.cmd('/squelch /trophy personal on')
        state.timers.tribute = os.clock() + 590
    end

    -- Bard: burn songs first; switching sets later would drop the AAs queued below (#438)
    if state.session.iAmABard and _bard then _bard.doBardStuff(true) end

    -- Iterate burn array (mac:11788-11825)
    for i, entry in ipairs(state.combat.burnArray) do
        if mq.TLO.Me.Hovering() then break end

        local spellName, targetType, condNo = Config.parseBurnEntry(entry)

        spellName = Config.expandName(spellName)
        if spellName:lower() == 'null' or spellName == '' then goto next_burn end

        -- Resolve target ID (mac:11799-11812); Mob, abort, and anything else → current target
        local tType = targetType:lower()
        local burnTargetID
        if tType == 'me' then
            burnTargetID = mq.TLO.Me.ID() or 0
        elseif tType == 'ma' then
            burnTargetID = mq.TLO.Spawn('=' .. state.session.mainAssist).ID() or 0
        elseif tType == 'pet' then
            burnTargetID = mq.TLO.Me.Pet.ID() or 0
        else
            burnTargetID = state.combat.myTargetID
        end

        -- castWhat evaluates condNo and returns CAST_COND_FAILED when it's false
        local result = Cast.castWhat(spellName, burnTargetID, 'burn', condNo)

        if result == 'CAST_SUCCESS' then
            printf('Casting >> BURN%d:%s', i, spellName)
            if not state.session.iAmABard then
                local deadline = os.clock() + 10
                while os.clock() < deadline
                      and (mq.TLO.Me.Casting.ID() or 0) ~= 0
                      and mq.TLO.Window('CastingWindow').Open() do
                    mq.delay(50)
                end
            end
        end

        ::next_burn::
    end

    state.combat.burnActive = true
end

function Dps.checkTribute()
    local t = state.timers.tribute or 0
    if t == 0 then return end
    local active = mq.TLO.Me.TributeActive()
    if os.clock() >= t then
        state.timers.tribute = 0
        if active then
            mq.cmd('/squelch /tribute personal off')
            mq.cmd('/squelch /trophy personal off')
        end
    elseif not active and os.clock() >= t - 580 then
        -- It ended early; one turned on by hand later isn't ours to turn off. The first
        -- 10 seconds don't count, so the tribute has time to start.
        state.timers.tribute = 0
    end
end

return Dps
