-- combat/fight.lua — the combat loop for the current target (Sub Combat, kissassist.mac:1036):
-- pre-engage guards, first engage, the inner per-tick loop (mez, burn, AE, GoM, aggro,
-- heals, DPS rotation, re-engage, target switching) and the above-AssistAt block.

local mq        = require('mq')
local Util      = require('modules.combat.util')
local Abilities = require('modules.combat.abilities')
local Avoid     = require('modules.movement.avoid')

local Fight = {}
local _state, _utils, _cast, _heal, _movement, _bard, _mez, _debuff, _buffs, _comms, _merc
local Combat  -- modules/combat.lua facade; used for calls back into targeting/lifecycle

local dist2D        = Util.dist2D
local isDeadOrGone  = Util.isDeadOrGone
local targetAndWait = Util.targetAndWait
local distFromCamp  = Util.distFromCamp
local getMASpawn    = Util.getMASpawn

local beforeAttack = Abilities.beforeAttack
local combatPet    = Abilities.combatPet
local namedWatch   = Abilities.namedWatch
local groupEscape  = Abilities.groupEscape
local aeCheck      = Abilities.aeCheck
local checkGoM     = Abilities.checkGoM

function Fight.init(state, utils, cast, heal, movement, bard, mez, debuff, buffs, comms, merc, combat)
    _state    = state
    _utils    = utils
    _cast     = cast
    _heal     = heal
    _movement = movement
    _bard     = bard
    _mez      = mez
    _debuff   = debuff
    _buffs    = buffs
    _comms    = comms
    _merc     = merc
    Combat    = combat
end

-- ─── Phase helpers for fight() ─────────────────────────────────────────────────
-- The per-tick phases return a loop-control status that fight() acts on:
-- BREAK ends the combat loop, CONTINUE restarts it from the top, nil carries on.
local BREAK, CONTINUE = 'break', 'continue'

-- Guards before engaging (mac:1037-1053). Returns false to skip this fight pass.
local function preEngageOk(myID, role)
    if myID == 0 or (mq.TLO.Target.ID() or 0) == 0 then return false end
    if _state.misc.dmz and not mq.TLO.Me.InInstance() then return false end

    -- LOS check; hunter roles bypass it (mac:1042-1043)
    local isHunter = role == 'hunter' or role == 'hunterpettank'
    if not mq.TLO.Target.LineOfSight() and not isHunter then return false end

    if _state.dps.paused then return false end

    -- Mezzed target: non-MA won't attack below assistAt% to avoid breaking mez (mac:1047-1053)
    if mq.TLO.Target.Mezzed.ID() then
        if (getMASpawn().ID() or 0) ~= 0
           and not _state.session.iAmMA then
            local pct = mq.TLO.Spawn('id ' .. myID).PctHPs() or 100
            if pct <= _state.combat.assistAt then
                mq.delay(500)
                return false
            end
        end
    end

    -- Puller: don't engage while actively pulling and outside camp radius (mac:1039)
    local isPuller = role == 'puller' or role == 'pullertank' or role == 'pullerpettank'
    if isPuller and _state.pull.pulling then
        local campDist = distFromCamp(mq.TLO.Me.Y() or 0, mq.TLO.Me.X() or 0)
        if campDist >= _state.movement.campRadius then return false end
    end
    return true
end

-- CombatRadius: MaxRangeTo+5 if it exceeds MeleeDistance (mac:1056)
local function getCombatRadius(myID)
    local sp = mq.TLO.Spawn('id ' .. myID)
    local maxRange     = sp and sp.MaxRangeTo() or 0
    local combatRadius = _state.combat.meleeDistance
    if maxRange > combatRadius then combatRadius = maxRange + 5 end
    return combatRadius
end

-- Forced target (/kactl target, #364): move to it before engaging, since it may
-- be anywhere. Melee closes to melee range with line of sight; a caster (or
-- AutoFire) only moves until it has line of sight. Not while holding. Stops after
-- CLOSE_IN_SECS, or on pause, backoff, hold, death, or when the target dies or
-- stops being the forced one.
local CLOSE_IN_SECS = 30
local function closeInOnForced(myID)
    if _state.session.hold then return end
    local c = _state.combat
    local function mob() return mq.TLO.Spawn('id ' .. myID) end
    local melee = c.meleeOn and c.autoFireOn ~= 1 and not Avoid.isAvoided(myID)
    local reach = math.floor(mob().MaxRangeTo() or c.meleeDistance or 15)
    local function inPosition()
        if not mob().LineOfSight() then return false end
        return not melee or (mob().Distance3D() or 999) <= reach
    end
    if inPosition() then return end
    local function mustStop()
        local s = _state.session
        return s.paused or s.hold or s.iAmDead or _state.dps.paused
            or (c.forcedTargetID or 0) ~= myID or isDeadOrGone(myID)
            or Avoid.noMove()  -- keep away (#420)
    end
    if mustStop() then return end

    printf('wMoving to forced target t%sw (%d away).', mob().CleanName() or '?',
        math.floor(mob().Distance3D() or 0))
    if mq.TLO.Stick.Active() then mq.cmd('/squelch /stick off') end
    local distFrom = math.max(reach - 2, 1)
    local useNav   = mq.TLO.Navigation.MeshLoaded() == true
    local deadline = os.clock() + CLOSE_IN_SECS
    while os.clock() < deadline and not mustStop() and not inPosition() do
        if useNav then
            if not mq.TLO.Navigation.Active() then
                mq.cmdf('/squelch /nav id %d dist=%d los=on log=off', myID, distFrom)
            end
        elseif not mq.TLO.MoveTo.Moving() then
            mq.cmdf('/squelch /moveto id %d dist %d', myID, distFrom)
        end
        mq.delay(250)
    end
    if Avoid.running() then return end  -- the move under way is the run
    if useNav then
        if mq.TLO.Navigation.Active() then mq.cmd('/squelch /nav stop') end
    elseif mq.TLO.MoveTo.Moving() then
        mq.cmd('/squelch /moveto off')
    end
end

-- Range condition: mob in melee range, or MA and target both in camp (mac:1080).
-- A forced target (/kactl target, #364) always counts as in range. So does the mob the
-- main assist is fighting after we ran from an avoided one (#420): the run can end
-- outside melee range, and without a camp nothing else brings us back. A melee
-- character that would have to walk up waits while the avoided mob is near the target.
-- Returns inRange, the mob's HP% and its spawn type.
local function rangeCheck(myID, combatRadius)
    local sp = mq.TLO.Spawn('id ' .. myID)
    local mobPct  = sp and sp.PctHPs() or 100
    local mobDist = sp and sp.Distance()  or 999
    local spType  = sp and sp.Type()      or ''

    local maSpawn  = getMASpawn()
    local maY, maX = (maSpawn and maSpawn.Y() or 0), (maSpawn and maSpawn.X() or 0)
    local tgtY = sp and sp.Y() or 0
    local tgtX = sp and sp.X() or 0
    local campToMA = distFromCamp(maY, maX)
    local maToTgt  = dist2D(maY, maX, tgtY, tgtX)
    local cr       = _state.movement.campRadius
    local inRange  = mobDist < combatRadius
                  or (campToMA <= cr and maToTgt <= cr)
                  or myID == (_state.combat.forcedTargetID or 0)
                  or (not _state.session.iAmMA and not _state.movement.returnToCamp
                      and (maSpawn and maSpawn.ID() or 0) ~= 0 and maToTgt < combatRadius
                      and Avoid.canRejoin(myID))
    local c = _state.combat
    if inRange and c.meleeOn and c.autoFireOn ~= 1 and not _state.session.iAmMA
       and myID ~= (c.forcedTargetID or 0)
       and mobDist > (sp and sp.MaxRangeTo() or 0) and Avoid.waitClear(myID) then
        inRange = false
    end
    return inRange, mobPct, spType
end

-- CombatStart announce + first attack (mac:1081-1127).
local function firstEngage(myID, role)
    local sp
    -- CombatStart: announce first attack (mac:1081-1093)
    if not _state.combat.combatStart then
        _utils.debug('combat', 'fight: CombatStart set, Attacking=%s', tostring(_state.combat.attacking))
        _state.merc.assisting        = 0  -- reset so merc re-assists this fight (mac:1084)
        _state.combat.combatStart    = true
        Combat.combatStarted()  -- pause the looter now, not after the fight (#391)
        local tgtName = mq.TLO.Spawn('id ' .. myID).CleanName() or '?'
        mq.cmd('/echo  ATTACKING -> ' .. tgtName .. ' <-')
        if _bard then _bard.doBardStuff() end
        -- Tank-announce on first engage (mac:1088-1089)
        if role == 'tank' or role == 'pullertank' or role == 'hunter' then
            if _comms then
                _comms.announce(string.format('TANKING-> %s <- ID:%d', tgtName, myID))
            end
        elseif role == 'pettank' or role == 'pullerpettank' or role == 'hunterpettank' then
            local petName = mq.TLO.Me.Pet.CleanName() or 'Pet'
            if _comms then
                _comms.announce(string.format('%s is TANKING-> %s <- ID:%d', petName, tgtName, myID))
            end
        end
        -- Hunter: close gap before combat announce (mac:1112 context)
        if (role == 'hunter' or role == 'hunterpettank')
           and not _state.combat.useMQ2Melee and _movement then
            _movement.checkStick(0, 0)
        end
    end

    -- Face the mob once on engage, not every tick: the mac does it before its
    -- fight loop (mac:1094). Facing every tick fought a snaproll/behind stick
    -- and spun the character. Skipped when MQ2Melee handles facing.
    local faceMob = _state.movement.faceMobOn or 0
    if faceMob > 0 and not _state.combat.useMQ2Melee then
        local meState = mq.TLO.Me.State() or ''
        if meState == 'STAND' or (mq.TLO.Me.Mount.ID() or 0) ~= 0 then
            local faceMode = (faceMob == 2) and 'nolook' or 'fast nolook'
            local fsp = mq.TLO.Spawn('id ' .. myID)
            mq.cmdf('/squelch /face %s loc %f,%f', faceMode, fsp.Y() or 0, fsp.X() or 0)
        end
    end

    -- Look level when not underwater (mac:1095)
    if not mq.TLO.Me.FeetWet() then mq.cmd('/squelch /look 0') end

    -- Merc re-assist on target change (mac:1144)
    if _merc then _merc.check() end

    -- Initiate attack (mac:1097-1127)
    if not _state.combat.attacking then
        if _state.combat.meleeOn then
            -- Bards: Casting.ID stays non-zero while songs play (same gate as cast.lua:201).
            if not _state.session.iAmABard
                    and ((mq.TLO.Me.Casting.ID() or 0) ~= 0
                         or mq.TLO.Window('CastingWindow').Open()) then
                return
            end
            _state.combat.attacking = true
            if mq.TLO.Me.Sitting() then mq.cmd('/stand') end
            if _state.combat.autoFireOn ~= 1 then
                -- Normal melee first engage (mac:1101-1114)
                local isTankLike = role == 'tank' or role == 'pullertank' or role == 'hunter'
                if isTankLike and (mq.TLO.Me.Skill('Taunt')() or 0) > 0
                   and mq.TLO.Me.AbilityReady('Taunt')() then
                    mq.cmd('/doability Taunt')
                end
                if not mq.TLO.Me.Combat() and _state.arrays.beforeArray[1] ~= 'null' then
                    beforeAttack(myID, 1)
                end
                if _state.pet.combatOn and (mq.TLO.Me.Pet.ID() or 0) ~= 0 then
                    sp = mq.TLO.Spawn('id ' .. myID)
                    if (sp and sp.PctHPs() or 100) <= _state.pet.assistAt
                       and not mq.TLO.Pet.Combat() then
                        combatPet()
                    end
                end
                if _movement then _movement.checkStick(0, 1) end
                if _movement then _movement.zAxisCheck() end
            else
                -- AutoFireOn==1: ranged only — BeforeAttack, no melee stick (mac:1116)
                if not mq.TLO.Me.Combat() and _state.arrays.beforeArray[1] ~= 'null' then
                    beforeAttack(myID, 1)
                end
            end
        else
            -- MeleeOn off: pet-only combat (mac:1119-1127)
            if mq.TLO.Stick.Active() then mq.cmd('/squelch /stick off') end
            if _state.pet.combatOn and (mq.TLO.Me.Pet.ID() or 0) ~= 0 then
                sp = mq.TLO.Spawn('id ' .. myID)
                if (sp and sp.PctHPs() or 100) <= _state.pet.assistAt
                   and not mq.TLO.Pet.Combat() then
                    combatPet()
                    _state.combat.attacking = true
                end
            end
        end
    end
end

-- Start of each combat-loop tick (mac:1132-1177): events, death/manual-target exits,
-- mez, cast gate, facing, burn, merc, AE, GoM, offtank promote, re-stick, bard, aggro,
-- heals, named watch, group escape. Returns BREAK, CONTINUE or nil.
local function tickPreamble(myID, fromWhere)
    -- Drain all pending events before each iteration (mac:1135-1138)
    repeat
        _state.combat.eventFlag = false
        mq.doevents()
    until not _state.combat.eventFlag

    if _state.terminate then return BREAK end
    -- Soft pause (#353): /kactl pause already stopped attack/stick and reset combat.
    if _state.session.paused then return BREAK end

    -- Died mid-fight (or now hovering as a corpse): stop the loop so we
    -- don't spam casts/attacks while dead ("too distracted to cast").
    if _state.session.iAmDead or mq.TLO.Me.Hovering() then
        Combat.combatReset(0, fromWhere .. '_died')
        return BREAK
    end

    -- Running from a mob (#420): the main loop takes over until clear of it. The
    -- next fight() engages again.
    if Avoid.tick() or Avoid.takeRestart() then return BREAK end

    -- Event_GotHit's response, which the mac runs inside the /doevents above (mac:11054)
    require('modules.movement.gothit').respond()
    -- Event_CantSee: move back into line of sight and re-stick (mac:10820)
    require('modules.movement.cantsee').respond()

    -- Manual target mode: if player switches in-game target to a different
    -- NPC mid-fight, break out so checkForCombat picks up the new target.
    if _state.combat.manualTargetMode then
        local liveID   = mq.TLO.Target.ID() or 0
        local liveType = (mq.TLO.Target.Type() or ''):lower()
        if liveID ~= 0 and liveID ~= myID
           and liveType ~= 'corpse' and liveType ~= 'pc' then
            _state.combat.myTargetID = liveID
            return BREAK
        end
    end

    -- Forced target set or changed mid-fight (/kactl target, #364): break out so
    -- checkForCombat starts on it.
    local forced = _state.combat.forcedTargetID or 0
    if forced ~= 0 and forced ~= myID and not isDeadOrGone(forced) then
        _state.combat.myTargetID = forced
        return BREAK
    end

    -- Mez/AE-mez runs before the casting gate so bards (always "casting"
    -- via MQ2Medley) are not permanently blocked from mezzing.
    if _mez then _mez.check('Combat') end
    if _mez then _mez.aeCheck() end

    -- Pause all commands while player or script is casting.
    -- Bards: Casting.ID stays non-zero while songs play — skip gate for bards.
    if not _state.session.iAmABard
            and ((mq.TLO.Me.Casting.ID() or 0) ~= 0
                 or mq.TLO.Window('CastingWindow').Open()) then
        mq.delay(50)
        return CONTINUE
    end

    -- Burn if flagged (mac:1139-1141)
    if _state.combat.burnOn and _state.combat.burnID ~= 0 then
        if _cast.doBurn then _cast.doBurn() end
        _state.combat.burnID = 0
    end

    -- Merc re-assist during the fight, not just on engage (mac:1605). Ranged
    -- assists that skip the melee-engage merc call still get checked here.
    if _merc then _merc.check() end

    -- AE rotation: threshold-triggered AE/multi-target spells (mac:12473-12560)
    aeCheck()

    -- GoM: cast free spell on Gift of Mana proc (mac:11497-11580)
    checkGoM()

    -- Offtank auto-promote: MA is gone, assume MA role (mac:1143)
    if _state.session.role == 'offtank'
       and (getMASpawn().ID() or 0) == 0 then
        mq.cmd('/kactl ma ' .. (mq.TLO.Me.CleanName() or '') .. ' tank group')
    end
    -- Re-stick if mob moved beyond MaxRangeTo and stick dropped (mac:1150); MQ2Melee repositions itself
    if not _state.combat.useMQ2Melee and _movement and _state.combat.meleeOn then
        local _mob = mq.TLO.Spawn('id ' .. myID)
        if _mob and (_mob.Distance() or 0) > (_mob.MaxRangeTo() or 999)
           and not mq.TLO.Stick.Active() then
            _movement.checkStick(0, 1)
        end
    end
    if _bard then _bard.doBardStuff() end
    -- AggroCheck (mac:1165)
    if _state.combat.aggroOn and _cast and _cast.castWhat then
        Combat.aggroCheck()
    end

    -- CheckCures / CheckHealth (mac:1166-1167)
    if _heal then
        _heal.checkCures()
        _heal.checkHealth('Combat')
    end

    -- NamedWatch: trigger burn on named mob in range (mac:1177, mac:12884)
    if not _state.combat.namedCheck then namedWatch(false) end

    -- GroupEscape: evac if MA dies mid-combat (mac:1589 CheckBeforeCast)
    groupEscape()
    return nil
end

-- DPS pass. The normal path (mac:1178-1200) runs early in each tick; a
-- chain-pulling puller skips it and runs the same DPS later, after the chain
-- pull check (mac:1260-1272, chainPath = true).
-- Debuffs and CombatCast can change the target, so this returns (status, myID).
local function dpsPass(myID, role, fromWhere, chainPath)
    local chainPuller = role == 'puller' and _state.pull.chainPull ~= 0
    if chainPuller ~= (chainPath == true) then return nil, myID end

    -- Dead/paused: exit combat (mac:1185-1187)
    if not chainPath and (isDeadOrGone(myID) or _state.dps.paused or _state.session.paused) then
        Combat.combatReset(0, fromWhere .. '_inner')
        return BREAK, myID
    end

    if _state.combat.dpsOn then
        -- Make visible if pure caster with no aggro timer (mac:1190)
        if not _state.combat.meleeOn
           and (_state.timers.aggroOff or 0) == 0
           and mq.TLO.Me.Invis() then
            mq.cmd('/makemevisible')
        end
        -- DoDebuffStuff: apply debuff-all DPS slots to target + nearby haters (mac:1179)
        if (_state.debuff.on or 0) > 0 and _debuff then
            _debuff.check(_state.combat.myTargetID)
            myID = _state.combat.myTargetID
            if myID == 0 then
                Combat.combatReset(0, fromWhere .. '_afterDebuff')
                return BREAK, myID
            end
        end
        -- CombatCast (mac:1191)
        if _cast.combatCast then
            local ccResult = _cast.combatCast()
            myID = _state.combat.myTargetID
            if myID == 0 then
                Combat.combatReset(0, fromWhere .. '_afterCast')
                return BREAK, myID
            end
            -- tcnc = this cast no combat: restart loop iteration (mac:1196)
            if ccResult == 'tcnc' then return CONTINUE, myID end
        end
    end
    -- With DPSOn off the mac calls MashButtons here, but MashButtons returns at once
    -- when DPSOn is 0 (mac:1974), so there's nothing to port.
    return nil, myID
end

-- Target still alive: melee re-attack / autofire re-engage, and pet engage (mac:1217-1253).
local function reEngage(myID, combatRadius)
    -- Melee re-attack or autofire re-engage (mac:1218-1248)
    if _state.combat.autoFireOn ~= 1 then
        if _state.combat.attacking and _state.combat.meleeOn then
            -- Uses the live Target like the mac: after mezzing an add (still at
            -- 100%) this stays false, so we don't swing at the mob we just mezzed.
            local tgtPct  = mq.TLO.Target.PctHPs() or 100
            local tgtDist = mq.TLO.Target.Distance() or 999
            if tgtPct <= _state.combat.assistAt and tgtDist < combatRadius then
                -- Re-target if we drifted (mac:1222-1224)
                if not _state.combat.targetSwitchingOn
                   and not _state.combat.manualTargetMode
                   and (mq.TLO.Target.ID() or 0) ~= myID then
                    targetAndWait(myID, 500)
                end
                -- Re-engage, or keep the stick (mac:1225-1230)
                if _movement then
                    if not mq.TLO.Me.Combat() then
                        if mq.TLO.Me.Sitting() then mq.cmd('/stand') end
                        _movement.checkStick(0, 1)
                    elseif not _state.combat.useMQ2Melee and not mq.TLO.Stick.Active() then
                        _movement.checkStick(1, 0)
                    end
                end
            elseif not mq.TLO.Me.Combat() and _state.session.iAmMA
                   and not Avoid.noMelee(myID)
                   and not _state.combat.useMQ2Melee
                   and (mq.TLO.Target.ID() or 0) ~= 0 then
                -- MA only: keep attack on while standing (mac:1231-1237)
                local meState = (mq.TLO.Me.State() or ''):upper()
                if meState == 'STAND' or meState == 'MOUNT' then
                    mq.cmd('/squelch /attack on')
                end
            end
        end
    elseif _state.combat.autoFireOn == 1 then
        -- AutoFireOn==1: re-enable autofire if toggled off (mac:1241-1248)
        if _state.combat.combatStart and not mq.TLO.Me.AutoFire() then
            local tgtMezzed = (mq.TLO.Target.Mezzed.ID() or 0)
            if (mq.TLO.Target.ID() or 0) == myID and tgtMezzed == 0 then
                if mq.TLO.Me.Sitting() then mq.cmd('/stand') end
                mq.cmd('/autofire')
            end
        end
    end
    -- Pet engagement each iteration (mac:1249-1253)
    if _state.pet.combatOn and (mq.TLO.Me.Pet.ID() or 0) ~= 0 then
        local sp = mq.TLO.Spawn('id ' .. myID)
        if (sp and sp.PctHPs() or 100) <= _state.pet.assistAt
           and not mq.TLO.Pet.Combat() then
            combatPet()
        end
    end
end

-- Target dead or gone (mac:1278-1309). Every path ends the loop or restarts it on the
-- next target, so this always returns BREAK or CONTINUE (plus the possibly-new myID).
local function onTargetGone(myID, fromWhere)
    Util.forcedTarget()  -- clears a forced target that has died (#364)
    if _state.dps.paused or not _state.combat.targetSwitchingOn then
        Combat.combatReset(0, fromWhere .. '_targetGone')
        return BREAK, myID
    end
    -- TargetSwitching: MA acquires next target (mac:1283-1308)
    if _state.session.iAmMA then
        local curTgt = mq.TLO.Target.ID() or 0
        if curTgt ~= 0 and curTgt ~= myID then
            _state.combat.lastTargetID = myID
            _state.combat.myTargetID   = 0
            Combat.combatTargetCheck(1)
            myID = _state.combat.myTargetID
            if myID == 0 then
                _state.combat.myTargetID = _state.combat.lastTargetID
                Combat.combatReset(0, fromWhere .. '_noNextTarget')
                return BREAK, myID
            end
            return CONTINUE, myID
        else
            Combat.combatReset(0, fromWhere .. '_maNoTarget')
            return BREAK, myID
        end
    else
        Combat.combatReset(0, fromWhere .. '_noTarget')
        return BREAK, myID
    end
end

-- Mob in camp but above assistAt% (mac:1316-1331).
local function outOfRangeBlock(myID)
    -- Burn check
    if _state.combat.burnOn and _state.combat.burnID ~= 0 then
        if _cast.doBurn then _cast.doBurn(_state.combat.burnID) end
        _state.combat.burnID = 0
    end
    -- Sync target
    if _state.combat.dpsOn or _state.combat.meleeOn or _state.pet.on then
        Combat.combatTargetCheck(1)
        myID = _state.combat.myTargetID
    end
    -- Pet / mez (mac:1322-1329). The mac runs MezCheck on both branches, so
    -- mez no longer depends on having a pet.
    if _mez then _mez.check('Combat') end
    if _state.pet.on and _state.pet.combatOn and myID ~= 0 then
        local sp = mq.TLO.Spawn('id ' .. myID)
        if (sp and sp.PctHPs() or 100) <= _state.pet.assistAt
           and not mq.TLO.Pet.Combat() then
            combatPet()
        end
    end
    -- MeleeTwistOn==2 DoBardStuff (mac:1327) is MQ2Twist-only; not ported.
    -- DebuffAllOn==2: debuff adds even when not at melee range (mac:1328)
    if (_state.debuff.on or 0) == 2 and _state.combat.myTargetID ~= 0
       and (_state.combat.aggroTargetID or '') ~= '' and _debuff then
        _debuff.check(_state.combat.myTargetID)
    end
    -- BeforeAttack condCheck=2: fire only |cond entries (mac:1330)
    if not mq.TLO.Me.Combat() and _state.arrays.beforeArray[1] ~= 'null' then
        beforeAttack(myID, 2)
    end
end

-- Mirrors Sub Combat (kissassist.mac:1036).
-- Executes the melee/spell combat loop for the current myTargetID until the mob dies.
-- Called from checkForCombat once a target has been acquired.
local function fight(fromWhere)
    mq.doevents()
    if Avoid.tick() then return end  -- running from a mob (#420)

    local myID = _state.combat.myTargetID
    local role = _state.session.role
    if myID ~= 0 and myID == (_state.combat.forcedTargetID or 0) and not _state.dps.paused then
        closeInOnForced(myID)
    end
    if not preEngageOk(myID, role) then return end

    local combatRadius = getCombatRadius(myID)
    local spamTankWait = true  -- "Tank to far from camp" once per fight (mac:1057)

    -- CheckCures/CheckHealth run in tickPreamble and after dpsPass. DPS meter: won't do.

    -- Mez runs before the engage block (BeforeAttack/melee/discs) so a fresh pull
    -- doesn't wake adds before they can be locked down (mac:1069-1071).
    if _mez and _state.mez.on ~= 0 then _mez.check(fromWhere) end
    if _mez then _mez.aeCheck() end

    -- Initial pet engagement check (mac:1078)
    local sp = mq.TLO.Spawn('id ' .. myID)
    if (sp and sp.PctHPs() or 100) <= _state.pet.assistAt
       and (sp and sp.Distance3D() or 999) < _state.pet.attackRange then
        combatPet()
    end

    local inRange, mobPct, spType = rangeCheck(myID, combatRadius)

    -- ─── Main engage block: not corpse, HP ≤ assistAt (MA always engages), in range ──
    if spType:lower() ~= 'corpse'
       and (_state.session.iAmMA or mobPct <= _state.combat.assistAt)
       and inRange then

        firstEngage(myID, role)

        -- Enable mez-mob scan for tank roles (mac:1131)
        if role == 'tank' or role == 'pullertank'
           or role == 'pettank' or role == 'pullerpettank' then
            _state.mez.mobFlag = true
        end

        -- ─── Inner combat while loop (mac:1132-1315) ─────────────────────────
        while true do
            local status = tickPreamble(myID, fromWhere)
            if status == BREAK then break end
            if status == CONTINUE then goto continue_fight end

            status, myID = dpsPass(myID, role, fromWhere)
            if status == BREAK then break end
            if status == CONTINUE then goto continue_fight end

            -- WriteDebuffs + second cure/heal check (mac:1200-1215)
            if _heal then
                _heal.writeDebuffs()
                _heal.checkCures()
                _heal.checkHealth('Combat2')
            end

            -- Paused by a bind during the casts above (#353)
            if _state.session.paused or Avoid.running() then break end

            -- Sync target state (mac:1216)
            Combat.combatTargetCheck(1)
            myID = _state.combat.myTargetID

            -- Re-engage if target alive and in range (mac:1217-1253)
            sp = mq.TLO.Spawn('id ' .. (myID ~= 0 and myID or 0))
            if myID ~= 0 and (sp and sp.Type() or ''):lower() ~= 'corpse'
               and not _state.dps.paused then
                reEngage(myID, combatRadius)
                -- Chain pulling puller: hand off to the next pull, else DPS (mac:1254-1272)
                if role == 'puller' and _state.pull.chainPull ~= 0 then
                    local r = require('modules.pull').chainPullNextMob(spamTankWait)
                    if r == 1 then return end
                    if r == 'W' then spamTankWait = false end
                    status, myID = dpsPass(myID, role, fromWhere, true)
                    if status == BREAK then break end
                    if status == CONTINUE then goto continue_fight end
                end
            else
                status, myID = onTargetGone(myID, fromWhere)
                if status == BREAK then break end
                goto continue_fight
            end

            -- FeignAggroCheck: exit loop if still feigning after this iteration (mac:1310-1314)
            if mq.TLO.Me.Feigning() or mq.TLO.Me.Invis() then
                Combat.feignAggroCheck()
                mq.delay(250)
                if mq.TLO.Me.Feigning() or mq.TLO.Me.Invis() then break end
            end

            ::continue_fight::
        end

    -- ─── Out-of-HP-range block: mob in camp but above assistAt% (mac:1316-1331) ──
    elseif inRange then
        outOfRangeBlock(myID)
    end

    -- Mana item cast after rotation (mac:1213 CastMana combat)
    if _buffs and _state.buffs.buffsOn and not _state.session.paused then _buffs.castMana() end

    _utils.debug('combat', 'fight: done from=%s', tostring(fromWhere))
end

Fight.fight           = fight
Fight.closeInOnForced = closeInOnForced
Fight.rangeCheck      = rangeCheck

return Fight
