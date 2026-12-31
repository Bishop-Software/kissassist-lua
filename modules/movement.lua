local mq     = require('mq')
local Config = require('modules.core.config')
local Avoid  = require('modules.movement.avoid')
local Util   = require('modules.combat.util')

local Movement = {}
local _state
local _pull  -- set by Pull.init via Movement.setPull (Pull is wired after Movement)

function Movement.setPull(pull) _pull = pull end

-- StickHow 'auto' by role (CheckRoles, mac:8659-8743). Roles not listed get '0'.
local AUTO_STICK = {
    assist = 'snaproll', offtank = 'snaproll', puller = 'snaproll',
    tank = 'snaproll front moveback', pullertank = 'snaproll front moveback',
    hunter = 'moveback',
}

-- Work out movement.stickHow, what the stick code passes to /stick, from the
-- INI's StickHow (movement.dStickHow, what the UI edits). Mac behavior:
--   - with MQ2Melee, MQ2Melee does the sticking: '0' (mac:16362)
--   - otherwise '0' or empty means 'auto' (mac:16366, 16373)
--   - 'auto' becomes the role's stick from AUTO_STICK (mac:8659-8743)
--   - 'auto' or 'null' left over becomes '0', a plain stick (mac:8840)
-- Anything else ('behind', 'snaproll', 'I', ...) is used as written.
function Movement.resolveStickHow()
    local mv = _state.movement
    local v  = tostring(mv.dStickHow or '0'):match('^%s*(.-)%s*$')
    if _state.combat and _state.combat.useMQ2Melee then
        v = '0'
    else
        if v == '0' or v == '' then v = 'auto' end
        if v:lower() == 'auto' then v = AUTO_STICK[_state.session.role or ''] or '0' end
        if v:lower() == 'null' then v = '0' end
    end
    mv.stickHow = v
    return v
end

local function dist2D(y1, x1, y2, x2)
    return math.sqrt((y1 - y2)^2 + (x1 - x2)^2)
end

-- Soft pause (#353): camp returns and chasing stop while paused, unless
-- MoveWhilePaused is on. Hold (/kactl hold, #364) stops them too, including a
-- walk back to camp already under way (the mac's never re-checks: mac:3521-3546).
-- So does running from a mob or /kactl evade (#420).
local function moveBlocked()
    local s = _state.session
    return (s.paused == true and not s.moveWhilePaused) or s.hold == true or Avoid.noMove()
end

-- A live forced target (/kactl target, #364): no walk back to camp until it's
-- dead or cleared, or the box would leave the fight it was sent to.
local function forcedTargetAlive()
    local id = (_state.combat and _state.combat.forcedTargetID) or 0
    if id == 0 then return false end
    local sp = mq.TLO.Spawn('id ' .. id)
    return (sp.ID() or 0) ~= 0 and (sp.Type() or ''):lower() ~= 'corpse'
end

-- Dead, hovering or paused: leave a movement loop.
local function mustStop()
    return _state.session.iAmDead or mq.TLO.Me.Hovering() or moveBlocked()
end

-- Pure. A walk back to camp that wasn't forced stops once ReturnToCamp goes
-- off (/kactl mode manual, /camphere off, a chase, /stayhere on the others),
-- so a script's own nav isn't fought by one already under way (#370; the mac
-- never re-checks: mac:3377, 3521-3546). A forced return (forceFlag 1: the
-- puller after a pull, checkForCombat, summon corpse) keeps walking. Break Camp
-- clears the camp spot, which stops both kinds (see campGone in doWeMove).
function Movement.campOffStopsWalk(returnToCamp, forceFlag)
    return not returnToCamp and (forceFlag or 0) == 0
end

local function isPullerRole(role)
    return role == 'puller' or role == 'pullertank' or role == 'pullerpettank'
end

local function isPullerOrHunterRole(role)
    return role == 'puller'  or role == 'pullertank'     or role == 'pullerpettank'
        or role == 'hunter' or role == 'hunterpettank'
end

function Movement.init(state, _utils)  -- utils: unused, kept for the init.lua call
    _state = state
    -- Heading to face after returning to camp; reset whenever camp is set (mac:16680)
    _state.movement.lookForward = mq.TLO.Me.Heading.DegreesCCW() or 0

    -- One-time MQ2MoveUtils global settings (mac:16390-16398).
    -- usefleeing on: stick pursues mobs that run away.
    -- feign on: stick breaks when feign death is detected.
    mq.cmd('/stick set autosave off')
    mq.cmd('/stick set verbflags 0')
    mq.cmd('/stick set breakonkb on')
    mq.cmd('/stick set breakonmouse off')
    mq.cmd('/stick set breakonwarp on')
    mq.cmd('/stick set usefleeing on')
    mq.cmd('/stick set delaystrafe on')
    mq.cmd('/stick set feign on')

    Movement.loadSettings()
end

-- The camp, chase and stick settings from the config into State.
function Movement.loadSettings()
    -- [General] camp and movement settings
    _state.movement.returnToCamp     = Config.get('General', 'ReturnToCamp',     '0') == '1'
    _state.movement.campRadius       = tonumber(Config.get('General', 'CampRadius',       '30')) or 30
    _state.movement.campRadiusExceed = tonumber(Config.get('General', 'CampRadiusExceed', '400')) or 400
    -- ChaseAssist is 0/1/2 in the mac: 1 stops chasing during fights, 2 keeps chasing
    -- (mac:14560, 3680). The value becomes chaseOnValue, which doWeChase checks.
    local chaseVal = tonumber(Config.get('General', 'ChaseAssist', '0')) or 0
    _state.session.chaseAssist       = chaseVal > 0
    _state.movement.chaseOnValue     = chaseVal > 0 and chaseVal or 1
    _state.movement.chaseDistance    = tonumber(Config.get('General', 'ChaseDistance',    '25')) or 25
    -- The mac chases the main assist by default (mac:346); WhoToChase overrides it.
    local whoToChase = Config.get('General', 'WhoToChase', '') or ''
    if whoToChase == '' then whoToChase = _state.session.mainAssist or '' end
    _state.movement.whoToChase       = whoToChase
    _state.movement.dontMoveMe       = Config.get('General', 'DontMoveMe',       '0') == '1'
    _state.movement.stayPut          = Config.get('General', 'StayPut',          '0') == '1'
    _state.movement.stickDist        = tonumber(Config.get('General', 'StickDist',        '13')) or 13
    _state.movement.stickDistUW      = tonumber(Config.get('General', 'StickDistUW',      '10')) or 10
    _state.movement.dStickHow        = Config.get('Melee',   'StickHow',         'snaproll') or 'snaproll'
    _state.movement.navPathHelper    = Config.get('General', 'NavPathHelper',    '1') ~= '0'
    _state.movement.locDelayCheckUW  = Config.get('General', 'LocDelayCheckUW',  '0') == '1'
    _state.movement.faceMobOn        = tonumber(Config.get('Melee', 'FaceMobOn', '1')) or 1
    _state.movement.scatterOn        = Config.get('General', 'ScatterOn',        '0') == '1'
    _state.movement.scatterDistance  = tonumber(Config.get('General', 'ScatterDistance',  '20')) or 20

    -- [Pull] movement-related pull settings
    -- pull.moveUse (nav/los/advpath) is chosen by Pull.pickMoveUse.
    _state.pull.waypointZRange = tonumber(Config.get('Pull', 'MaxZRange', '50')) or 50

    mq.cmdf('/stick set breakdist %d', _state.movement.campRadiusExceed)  -- mac:16394
end

-- True when the main loop may start a walk to camp: ReturnToCamp on and no fight.
-- mac:386 gates this on Me.CombatState (lingers while any mob is aggroed/engaged);
-- combatStart alone flips false the instant a kill lands via combatReset, even
-- while other mobs are still aggroed at camp, so also require no live aggro mob
-- to avoid yo-yo'ing back to camp between kills mid-fight.
-- In manual nothing refreshes mobCount or aggroTargetID (/kactl target still sets
-- it), so they're ignored: doWeMove goes by Me.CombatState there.
function Movement.readyForCamp()
    local c = _state.combat
    if not _state.movement.returnToCamp or c.combatStart then return false end
    if _state.session.role == 'manual' then return true end
    return c.mobCount == 0 and (c.aggroTargetID == '' or c.aggroTargetID == 0)
end

-- Port of DoWeMove (kissassist.mac:3342-3663). Called through Movement.doWeMove.
-- forceFlag=1: move back to camp even when stayPut/ReturnToCamp is off.
local function walkToCamp(forceFlag)
    local mv   = _state.movement
    local role = _state.session.role

    if not mv.returnToCamp and (forceFlag or 0) == 0 then return end
    -- Break Camp zeroes the camp spot, and it can run from any doevents or delay below.
    local function campGone() return mv.campX == 0 and mv.campY == 0 end
    -- Leave the walk back: dead, hovering, paused, holding, camp cleared, or (not
    -- forced) ReturnToCamp turned off since it started (#370).
    local function campOff()
        return campGone() or Movement.campOffStopsWalk(mv.returnToCamp, forceFlag)
    end
    local function stopWalk() return mustStop() or campOff() end
    local function walkBlocked() return moveBlocked() or campOff() end
    if campGone() then return end
    if moveBlocked() then return end
    if forcedTargetAlive() then return end
    -- A manual character fights without CombatStart or MobCount, so the callers' own
    -- checks never see its fight: go by the game's combat state, like mac:386.
    if role == 'manual' and (forceFlag or 0) == 0 and mq.TLO.Me.CombatState() == 'COMBAT' then return end

    mq.doevents()
    if campOff() then return end

    local dist = dist2D(mv.campY, mv.campX, mq.TLO.Me.Y(), mq.TLO.Me.X())

    -- Leash: if dragged far beyond CampRadiusExceed (e.g. CoH), disable ReturnToCamp
    if mv.campRadiusExceed > 0 and dist > mv.campRadiusExceed
       and not (role == 'hunter' or role == 'hunterpettank')
       and mv.returnToCamp and mq.TLO.Zone.ID() == mv.campZone then
        mv.returnToCamp = false
        printf('\ayLeashing exceeded %d, turning off ReturnToCamp.', mv.campRadiusExceed)
        return
    end

    if dist <= 12 or mq.TLO.Zone.ID() ~= mv.campZone then return end

    -- Stand up from feign when safe to do so
    if mq.TLO.Me.Feigning() then
        if _state.timers.aggroOff > os.clock() then
            Util.waitAggroOff()
        else
            mq.doevents(); mq.delay(100)
            if mq.TLO.Me.Feigning() then mq.cmd('/stand') end
        end
    end

    -- Puller already in camp radius: pull from here, no movement needed
    if isPullerRole(role) and dist <= mv.campRadius
       and (forceFlag or 0) == 0 and not _state.heal.medding then
        return
    end

    mv.walkingToCamp = true
    local timeout = os.clock() + 30

    -- Puller/hunter roles: use configured nav mode for longer returns
    if isPullerOrHunterRole(role) and dist > 15 then

        if _state.pull.moveUse == 'nav' and dist > mv.campRadius then
            -- MQ2Nav path back to camp (mac:3395-3490)
            local stuckCount = 0
            local nextReturnCheck = 0
            local x1, y1 = math.floor(mq.TLO.Me.X()), math.floor(mq.TLO.Me.Y())
            while true do
                mq.doevents()
                if stopWalk() then
                    if mq.TLO.Navigation.Active() then mq.cmd('/squelch /nav stop') end
                    return
                end
                if not mq.TLO.Me.Mount.ID() and mq.TLO.Me.Sitting() then mq.cmd('/stand') end
                mq.cmdf('/squelch /nav locxyz %f %f %f log=off', mv.campX, mv.campY, mv.campZ)

                while true do
                    mq.delay(50)
                    if mq.TLO.Me.Hovering() or walkBlocked() then break end
                    local cx = math.floor(mq.TLO.Me.X())
                    local cy = math.floor(mq.TLO.Me.Y())
                    if mq.TLO.Me.Stunned() then
                        while mq.TLO.Me.Stunned() do mq.delay(20) end
                        break
                    elseif not mq.TLO.Me.Feigning() then
                        if cx == x1 and cy == y1 then
                            stuckCount = stuckCount + 1
                            if stuckCount >= 3 then
                                if mq.TLO.Navigation.Active() then mq.cmd('/squelch /nav stop') end
                                Movement.stuck()
                                stuckCount = 0
                                break
                            end
                        else
                            stuckCount = 0
                        end
                        x1, y1 = cx, cy
                    end
                    local d = dist2D(mv.campY, mv.campX, mq.TLO.Me.Y(), mq.TLO.Me.X())
                    -- PullOnReturn: after a failed pull, look for another mob on the
                    -- way back (mac:3446-3455). The mac checks every half second.
                    if mv.checkOnReturn and _pull and not _state.pull.pulled
                       and not _state.session.paused  -- MoveWhilePaused: walk back, don't pull
                       and d < _state.pull.maxRadius * 0.9 and os.clock() >= nextReturnCheck then
                        nextReturnCheck = os.clock() + 0.5
                        if _pull.findMobToPull(0, 1, 0) > 0 then
                            _state.combat.myTargetID = 0
                            if mq.TLO.Navigation.Active() then mq.cmd('/squelch /nav stop') end
                            return
                        end
                    end
                    if not mq.TLO.Navigation.Active() or d <= mv.campRadius then break end
                    if os.clock() > timeout then break end
                end

                local d2 = dist2D(mv.campY, mv.campX, mq.TLO.Me.Y(), mq.TLO.Me.X())
                if d2 < 16 or not mq.TLO.Navigation.Active() or os.clock() > timeout then break end
            end

        elseif _state.pull.moveUse == 'advpath' and _state.pull.pathWpCount > 0 then
            -- MQ2AdvPath: replay pull path in reverse (mac:3492-3520)
            mq.cmdf('/squelch /play %s reverse nodoor smart', _state.session.pullPath)
            while true do
                mq.doevents()
                if stopWalk() then
                    if mq.TLO.AdvPath.State() then mq.cmd('/squelch /play off') end
                    return
                end
                mq.delay(50)
                local wpCurrent = mq.TLO.AdvPath.NextWaypoint() or 0
                if mq.TLO.AdvPath.State() == 0 or wpCurrent < 2 then break end
                if os.clock() > timeout then break end
            end
            if mq.TLO.AdvPath.State() then mq.cmd('/play off') end
        end

    elseif _state.pull.moveUse == 'nav' then
        -- Non-puller MQ2Nav return to camp (mac:3521-3546)
        mq.doevents()
        if stopWalk() then
            if mq.TLO.Navigation.Active() then mq.cmd('/squelch /nav stop') end
            return
        end
        if not mq.TLO.Me.Mount.ID() and mq.TLO.Me.Sitting() then mq.cmd('/stand') end
        mq.cmdf('/squelch /nav locxyz %f %f %f log=off', mv.campX, mv.campY, mv.campZ)
        while true do
            if stopWalk() then
                if mq.TLO.Navigation.Active() then mq.cmd('/squelch /nav stop') end
                return
            end
            if not mq.TLO.Navigation.Active() then break end
            if dist2D(mv.campY, mv.campX, mq.TLO.Me.Y(), mq.TLO.Me.X()) <= mv.campRadius then break end
            if os.clock() > timeout then break end
            mq.delay(50)
        end
    end

    -- MQ2MoveUtils moveto: final approach for all roles and nav modes (mac:3547-3658)
    if not mq.TLO.Me.FeetWet() then mq.cmd('/look 0') end
    mq.cmd('/moveto dist 10')

    -- Scatter: randomize return point so toons don't always stack on the same spot
    local campYRandom, campXRandom
    if mv.scatterOn then
        local sd = math.random(5, 12)
        campYRandom = mv.campY + (math.random(2) == 1 and -sd or sd)
        campXRandom = mv.campX + (math.random(2) == 1 and -sd or sd)
    else
        campYRandom = mv.campY
        campXRandom = mv.campX
    end

    local myDist  = dist2D(campYRandom, campXRandom, mq.TLO.Me.Y(), mq.TLO.Me.X()) - 4
    local lcExp   = 0       -- os.clock() expiry for stuck-detection loc checks
    local dToggle = false   -- alternates underwater zigzag direction
    local _y0     = mv.campY - 20
    local _y1     = mv.campY + 20

    while true do
        if stopWalk() then
            mq.cmd('/squelch /moveto off')
            return
        end
        if not mq.TLO.Me.Mount.ID() and mq.TLO.Me.Sitting()
           and dist2D(mv.campY, mv.campX, mq.TLO.Me.Y(), mq.TLO.Me.X()) >= 16 then
            mq.cmd('/stand')
        end

        if not (mq.TLO.Me.Moving() or mq.TLO.MoveTo.Moving()) then
            -- Not moving: issue the moveto command
            if mq.TLO.Me.FeetWet() then
                mq.cmdf('/face loc %f,%f,%f', campYRandom, campXRandom, mv.campZ)
                mq.cmd('/moveto set useback off')
                mq.cmdf('/squelch /moveto loc %f %f %f mdist 15', campYRandom, campXRandom, mv.campZ)
            else
                mq.cmd('/moveto set useback on')
                mq.cmdf('/squelch /moveto loc %f %f %f', campYRandom, campXRandom, mv.campZ)
            end
        elseif os.clock() >= lcExp then
            -- Periodic loc check: detect if stuck or snared
            local dc = dist2D(campYRandom, campXRandom, mq.TLO.Me.Y(), mq.TLO.Me.X())
            if dc > myDist then
                -- Stuck underwater: zigzag to break free
                if mq.TLO.Me.FeetWet() then
                    if mq.TLO.MoveTo.Moving() then mq.cmd('/squelch /moveto off'); mq.delay(50) end
                    local zigY = dToggle and _y1 or _y0
                    mq.cmdf('/face loc %f,%f,%f', zigY, campXRandom, mv.campZ)
                    mq.delay(50)
                    mq.cmdf('/squelch /moveto loc %f %f %f mdist 5', zigY, campXRandom, mv.campZ)
                    dToggle = not dToggle
                end
            else
                mq.cmdf('/face loc %f,%f,%f', campYRandom, campXRandom, mv.campZ)
            end
            myDist = dist2D(campYRandom, campXRandom, mq.TLO.Me.Y(), mq.TLO.Me.X()) - 4
            lcExp  = (mv.locDelayCheckUW and mq.TLO.Me.FeetWet()) and (os.clock() + 0.25) or 0
        end

        mq.delay(100)
        local dc2 = dist2D(campYRandom, campXRandom, mq.TLO.Me.Y(), mq.TLO.Me.X())
        if (not mq.TLO.MoveTo.Moving() and not mq.TLO.Me.Moving()) or os.clock() > timeout then break end
        if not mq.TLO.MoveTo.Moving() or dc2 < 16 then break end
    end

    -- Underwater: extra approach toward randomized point if still not close enough
    if mq.TLO.Me.FeetWet()
       and dist2D(campYRandom, campXRandom, mq.TLO.Me.Y(), mq.TLO.Me.X()) >= 15 then
        mq.cmdf('/face loc %f,%f,%f', campYRandom, campXRandom, mv.campZ)
        mq.cmdf('/squelch /moveto loc %f %f %f mdist 15', campYRandom, campXRandom, mv.campZ)
        local uwExp = os.clock() + 20
        while dist2D(campYRandom, campXRandom, mq.TLO.Me.Y(), mq.TLO.Me.X()) > 15
              and os.clock() < uwExp and not walkBlocked() do
            mq.delay(50)
        end
        if mq.TLO.MoveTo.Moving() then mq.cmd('/squelch /moveto off') end
    end

    -- Stopped during the underwater approach: no settle, face or second moveto
    if walkBlocked() then return end

    -- Settle, face, restore pitch
    mq.delay(200, function() return not mq.TLO.Me.Moving() end)
    if ((mv.faceMobOn or 0) ~= 0 and _state.combat.aggroTargetID == '' and not _state.combat.combatStart)
       or not isPullerRole(role) then
        mq.cmdf('/face heading %d', math.floor(mv.lookForward or 0))
    end
    if not mq.TLO.Me.FeetWet() then mq.cmd('/look 0') end

    -- Outer underwater catch-all: approach with exact camp coords (mac:3649-3657)
    if mq.TLO.Me.FeetWet()
       and dist2D(mv.campY, mv.campX, mq.TLO.Me.Y(), mq.TLO.Me.X()) >= 15 then
        mq.cmdf('/face loc %f,%f,%f', mv.campY, mv.campX, mv.campZ)
        mq.cmdf('/squelch /moveto loc %f %f %f mdist 15', mv.campY, mv.campX, mv.campZ)
        local uwExp2 = os.clock() + 30
        while dist2D(mv.campY, mv.campX, mq.TLO.Me.Y(), mq.TLO.Me.X()) > 15
              and os.clock() < uwExp2 and not walkBlocked() do
            mq.delay(50)
        end
        if mq.TLO.MoveTo.Moving() then mq.cmd('/squelch /moveto off') end
    end
end

function Movement.doWeMove(forceFlag, _sentFrom)  -- sentFrom: caller tag, unused (mac debug only)
    walkToCamp(forceFlag)
    _state.movement.walkingToCamp = false
end

local _chaseFailSaid = -math.huge  -- when "Chase failed" was last printed

-- Port of DoWeChase (kissassist.mac:3663-3813).
-- Follows WhoToChase using nav mesh (if loaded) or moveto/stick.
function Movement.doWeChase()
    local mv   = _state.movement
    local role = _state.session.role

    if not _state.session.chaseAssist then return end
    if moveBlocked() then return end
    local chaseSpawn = mq.TLO.Spawn('=' .. mv.whoToChase)
    if mq.TLO.Me.Hovering() or (chaseSpawn.ID() or 0) == 0 then return end

    local chaseDistance = mv.chaseDistance or 25  -- mac ChaseDistance
    local meshLoaded    = _state.pull.moveUse == 'nav' and (mq.TLO.Navigation.MeshLoaded() or false)

    -- Send pet to follow us while we chase
    if (mq.TLO.Me.Pet.ID() or 0) > 0
       and mq.TLO.Me.Pet.Stance() ~= 'FOLLOW' then
        mq.cmd('/pet follow')
    end

    -- Not getting anywhere (rooted, stuck) for this long: back to the main loop (DWCTimer,
    -- mac:3719). Starts again whenever we have moved.
    local giveUp = os.clock() + 5

    while _state.session.chaseAssist do
        -- Stop chasing during combat if non-puller and not MA and target nearby
        if _state.movement.chaseOnValue == 1 then
            local spawnDist = (chaseSpawn.Distance() or 999)
            if (mq.TLO.SpawnCount('npc xtarhater')() or 0) > 0
               and not isPullerRole(role)
               and not _state.session.iAmMA
               and spawnDist < mv.campRadius then
                if mq.TLO.Stick.Active() then
                    mq.cmd('/squelch /stick off')
                    mq.cmd('/squelch /moveto off')
                end
                if meshLoaded and mq.TLO.Navigation.Active() then
                    mq.cmd('/squelch /nav stop')
                end
                break
            end
        end

        mq.doevents()
        if moveBlocked() then break end  -- /kactl pause already stopped stick/nav/moveto

        -- Leash: disable ChaseAssist if target drifted too far
        local spawnID = chaseSpawn.ID() or 0
        if spawnID == 0 then break end
        local spawnDist = chaseSpawn.Distance() or 999
        local spawnDistZ = chaseSpawn.DistanceZ() or 0
        if not meshLoaded and _state.timers.justZoned <= os.clock() then
            if mv.campRadiusExceed > 0
               and (spawnDist > mv.campRadiusExceed or spawnDistZ > 100) then
                _state.session.chaseAssist = false
                printf('\ayChaseAssist distance exceeded: Turning off ChaseAssist.')
                break
            end
        end

        if spawnDist > chaseDistance then
            -- Target is farther than chaseDistance — move toward them
            if not mq.TLO.Me.Mount.ID() and mq.TLO.Me.Sitting() then mq.cmd('/stand') end
            local chaseFailed = 0

            while true do
                if moveBlocked() then break end
                spawnID = chaseSpawn.ID() or 0
                if spawnID == 0 then break end
                if meshLoaded then
                    if not mq.TLO.Navigation.Active() then
                        if mq.TLO.Navigation.PathExists('id ' .. spawnID)() then
                            mq.cmdf('/squelch /nav id %d dist=%d log=off', spawnID, chaseDistance)
                        elseif chaseSpawn.LineOfSight() then
                            mq.cmdf('/squelch /moveto id %d uw mdist %d', spawnID, chaseDistance)
                        else
                            chaseFailed = 1
                        end
                    end
                else
                    if chaseSpawn.LineOfSight() then
                        mq.cmdf('/squelch /moveto id %d uw mdist %d', spawnID, chaseDistance)
                    else
                        chaseFailed = 2
                    end
                end

                if os.clock() > giveUp then return end
                if chaseFailed > 0 then
                    -- Chasing stays on: the next pass of the main loop tries again (mac:3737-3748)
                    if os.clock() - _chaseFailSaid > 30 then
                        _chaseFailSaid = os.clock()
                        if chaseFailed == 2 then
                            printf('\ayChase failed: %s not in LOS and no nav mesh. Trying again.', mv.whoToChase)
                        else
                            printf('\ayChase failed: no nav path to %s. Trying again.', mv.whoToChase)
                        end
                    end
                    return
                end

                mq.delay(50)
                if not mq.TLO.Me.Moving() then
                    local d = chaseSpawn.Distance() or 999
                    if d <= chaseDistance then break end
                end
                while mq.TLO.Me.Moving() and not moveBlocked() do
                    mq.delay(50)
                    giveUp = os.clock() + 5
                end
                if moveBlocked() then break end
                local d2 = chaseSpawn.Distance() or 999
                if d2 > chaseDistance and chaseSpawn.LineOfSight() then
                    mq.cmdf('/moveto id %d uw mdist %d', spawnID, chaseDistance)
                else
                    break
                end
            end

        elseif not mq.TLO.Stick.Active() and not meshLoaded then
            -- Within chaseDistance but not sticking — start stick
            local uwFlag = mq.TLO.Me.FeetWet() and ' uw' or ''
            local spawnType = chaseSpawn.Type() or ''
            local stickID   = spawnID

            -- For pets/mercs, resolve to the controlling PC's ID. The mac targets them
            -- first; /stick id doesn't need that.
            if spawnType == 'Pet' then
                local masterName = chaseSpawn.Master() or ''
                local master = mq.TLO.Spawn('=' .. masterName)
                if (master.ID() or 0) > 0 then stickID = master.ID() end
            elseif spawnType == 'Mercenary' then
                local ownerName = chaseSpawn.Owner() or ''
                local owner = mq.TLO.Spawn('=' .. ownerName)
                if (owner.ID() or 0) > 0 then stickID = owner.ID() end
            end
            mq.cmdf('/squelch /stick %d id %d loose%s', chaseDistance, stickID, uwFlag)
            mq.delay(100)
            while mq.TLO.Me.Moving() and not moveBlocked() do mq.delay(100) end
        end

        if not mq.TLO.Me.Moving() and not (chaseSpawn.Moving() or false) then break end
        if (chaseSpawn.Distance() or 999) <= chaseDistance then break end
    end
end

-- Port of Stuck (kissassist.mac:3817-3832).
-- Back up then strafe randomly to break out of geometry.
function Movement.stuck()
    if _state.session.iAmDead then return end
    mq.cmd('/keypress back hold')
    mq.delay(100)
    mq.cmd('/keypress back')
    local dir = math.random(2) == 1 and 'STRAFE_LEFT' or 'STRAFE_RIGHT'
    mq.cmdf('/keypress %s hold', dir)
    mq.delay(100)
    mq.cmdf('/keypress %s', dir)
end

-- Port of ZAxisCheck (kissassist.mac:12224-12235).
-- If levitation is pushing us above camp Z, press down to descend.
-- Returns true if Z-axis gap to camp exceeds campRadius+10 (guard for doWeMove).
function Movement.zAxisCheck()
    local mv = _state.movement
    if _state.session.hold then return false end  -- no movement while holding (#364)
    local dz = mq.TLO.Me.Z() - mv.campZ  -- positive = above camp
    if not mq.TLO.Me.FeetWet() and dz >= 3.1 then
        mq.cmd('/keypress CMD_MOVE_DOWN hold')
        mq.delay(100, function() return (mq.TLO.Me.Z() - mv.campZ) <= 3.1 end)
        mq.cmd('/keypress CMD_MOVE_DOWN')
    end
    return math.abs(dz) > (mv.campRadius + 10)
end

-- Port of CheckStick (kissassist.mac:1879-1969).
-- Closes melee gap, issues /attack on, and sticks to myTargetID.
-- flag=0: use MaxRangeTo distance; flag=1: stick without distance (TargetOfTarget guard).
-- useAttack=1: issue /attack on if not already in combat.
function Movement.checkStick(flag, useAttack)
    local mv   = _state.movement
    local comb = _state.combat
    local sess = _state.session

    -- Hold (/kactl hold, #364): attack, but no gap-close and no stick.
    local hold = sess.hold == true

    -- When chasing or not anchored, use MA position as the camp reference
    local refY, refX = mv.campY, mv.campX
    if sess.chaseAssist or not mv.returnToCamp then
        local ma = mq.TLO.Spawn('=' .. sess.mainAssist)
        if (ma.ID() or 0) > 0 then
            refY = ma.Y() or refY
            refX = ma.X() or refX
        end
    end

    local myID = comb.myTargetID
    if myID == 0 or sess.paused then return end  -- soft pause (#353)
    if Avoid.tick() or Avoid.noMelee(myID) then return end  -- keep away (#420)
    local mob  = mq.TLO.Spawn('id ' .. myID)
    local maDist = comb.meleeDistance
    local cr     = mv.campRadius

    -- Gap-close and stick. The mac (mac:1894) only did this in camp mode when
    -- MeleeDistance > CampRadius, so with e.g. MeleeDistance=20 / CampRadius=40 a
    -- melee character never moved to a mob inside camp. We always close the gap;
    -- the "mob too far from camp" guard below is what keeps us leashed to camp.
    if not hold then
        local mobY = mob.Y() or 0
        local mobX = mob.X() or 0

        -- "Mob too far from camp" guard only applies in camp mode
        if mv.returnToCamp and dist2D(refY, refX, mobY, mobX) > math.max(maDist, cr) then
            local ma    = mq.TLO.Spawn('=' .. sess.mainAssist)
            local maY   = ma.Y() or 0
            local maX   = ma.X() or 0
            if dist2D(refY, refX, maY, maX) > math.max(maDist, cr) then return end
            if dist2D(mobY, mobX, maY, maX) > cr then return end
        end

        -- Close to melee range if mob is farther than MaxRangeTo
        local maxRange = mob.MaxRangeTo() or 0
        local _dist    = math.max(1, maxRange - 2)
        if maxRange > 0 and maxRange < (mob.Distance() or 999) then
            if _state.pull.moveUse == 'nav' then
                local navExp = os.clock() + 30
                while os.clock() < navExp do
                    if sess.paused then break end
                    if Avoid.tick() then return end
                    -- Died or vanished on the way: nothing to walk to or attack.
                    -- Looked up again each time; not in the mac, whose limit is 3s.
                    local now = mq.TLO.Spawn('id ' .. myID)
                    if (now.ID() or 0) == 0 or (now.Type() or ''):lower() == 'corpse' then
                        if mq.TLO.Navigation.Active() then mq.cmd('/squelch /nav stop') end
                        return
                    end
                    if not mq.TLO.Navigation.Active() then
                        mq.cmdf('/squelch /nav id %d dist=%d log=off', myID, _dist)
                    end
                    if (mob.MaxRangeTo() or 0) >= (mob.Distance() or 999) then break end
                    mq.delay(50)
                end
                if mq.TLO.Navigation.Active() then mq.cmd('/nav stop') end
            end
            if mob.LineOfSight() then
                mq.cmdf('/moveto id %d dist %d', myID, _dist)
            end
        end
    end

    -- Attack: enable auto-attack if not already in combat
    if (useAttack or 0) ~= 0 then
        -- Holding: plain /attack on, since /killthis would have MQ2Melee stick.
        if comb.useMQ2Melee and not hold then
            mq.cmd('/squelch /killthis')  -- mac:1925-1927
            return
        end
        if not mq.TLO.Me.Combat() and (mq.TLO.Target.ID() or 0) ~= 0 then
            -- Me.State() is upper-case ("STAND"/"MOUNT")
            local st = (mq.TLO.Me.State() or ''):upper()
            if st == 'STAND' or st == 'MOUNT' then
                mq.cmd('/squelch /attack on')
            end
        end
    end

    if hold then return end

    -- Stick to target (the mac's MeleeDistance > CampRadius gate is dropped; see above)
    local stickHow = mv.stickHow or mv.dStickHow  -- resolved by Movement.resolveStickHow
    if stickHow == 'I' then return end

    local maxRange = mob.MaxRangeTo() or maDist
    local uw       = mq.TLO.Me.FeetWet() and ' uw' or ''

    if stickHow ~= '0' then
        -- Directional stick modifier (d=behind, mp=moveback)
        if (flag or 0) == 0 then
            mq.cmdf('/stick %d id %d %s%s', maxRange - 3, myID, stickHow, uw)
        elseif (flag or 0) == 1 then
            if (mq.TLO.Target.ID() or 0) ~= 0
               and (mq.TLO.Me.TargetOfTarget.ID() or 0) ~= mq.TLO.Me.ID() then
                mq.cmdf('/stick id %d %s%s', myID, stickHow, uw)
            end
        end
    else
        -- Plain stick (no directional modifier)
        if (flag or 0) == 0 then
            mq.cmdf('/stick %d id %d%s', maxRange, myID, uw)
        elseif (flag or 0) == 1 then
            if (mq.TLO.Target.ID() or 0) ~= 0
               and (mq.TLO.Me.TargetOfTarget.ID() or 0) ~= mq.TLO.Me.ID() then
                mq.cmdf('/stick id %d%s', myID, uw)
            end
        end
    end
end

return Movement
