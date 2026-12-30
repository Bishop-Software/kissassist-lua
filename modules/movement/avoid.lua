-- modules/movement/avoid.lua — keep away from mobs that kill on contact (#420). Not in the mac.
--
-- Two ways to run from a mob:
--   AvoidOn       a mob on this zone's avoid list (AvoidMobs in KissAssist_Info.ini)
--                 comes within AvoidDistance. Runs until it is releaseDistance() away,
--                 then goes back to normal.
--   /kactl evade  one mob, by hand. Until 'evade off' or the mob dies the character
--                 keeps that distance: no melee, camp return or chase, casting allowed.
--
-- tick() never blocks: each call checks the distances and, when running, sends the
-- next move. It is called from the main loop, each fight() tick, the cast waits and
-- the walk loops, since all of those can hold the main loop for a long time. While it
-- returns true the caller must stop what it is doing.
local mq     = require('mq')
local Config = require('modules.core.config')
local Utils  = require('modules.core.utils')

local Avoid = { clock = os.clock }  -- clock: replaced by the tests

local _state
local _goal          -- { x, y, expires }: the spot being run to
local _lastX, _lastY -- position at the last re-plan, to notice being stuck
local _shift = 0     -- how many candidate spots to skip after being stuck
local _home          -- { x, y }: the fight, as last seen by anchor(), else where the run started
local _ranAt         -- when we last ran
local _melee = false -- MQ2Melee was turned off for the run

local REPLAN_SECS = 1    -- re-aim this often while running
local STUCK_DIST  = 3    -- moved less than this since the last re-plan: try another way
local HOME_SECS   = 60   -- a run this soon after the last one is still the same fight
local SHARP_TURN  = 60   -- degrees; not while a mob is close
local MAX_SCAN    = 40   -- nearest NPCs looked at per check
local REJOIN_SCAN = 100  -- the same, over the wider area between us and the fight
local ANGLES = { 0, 30, -30, 60, -60, 90, -90, 120, -120, 150, -150, 180 }

function Avoid.init(state)
    _state = state
    Avoid.loadSettings()
    Avoid.loadZoneList()
end

-- [General] AvoidOn and AvoidDistance from the config into State.
function Avoid.loadSettings()
    local a = _state.avoid
    a.on       = Config.get('General', 'AvoidOn', '0') == '1'
    a.distance = tonumber(Config.get('General', 'AvoidDistance', '40')) or 40
end

-- This zone's AvoidMobs list. Called at startup and after zoning, which also ends
-- a /kactl evade: its spawn ID means nothing in another zone.
function Avoid.loadZoneList()
    local s = _state.session
    Avoid.setList(Utils.zoneIniGet(s.infoFileName, s.zoneName, 'AvoidMobs') or '')
    _state.avoid.evadeID = 0
    _home, _ranAt = nil, nil
end

local function key(name)
    return (tostring(name or ''):gsub('^#', '')):lower()
end

function Avoid.setList(raw)
    local a = _state.avoid
    local entries = Utils.splitList(raw)
    a.listRaw = #entries > 0 and table.concat(entries, ',') or 'null'
    a.names = {}
    for _, e in ipairs(entries) do a.names[key(e)] = true end
end

-- ─── Pure helpers ─────────────────────────────────────────────────────────────

-- How far the mob has to be before running stops. Wider than the trigger so the
-- character doesn't stop and start at the edge.
function Avoid.releaseDistance(trigger)
    return math.max(trigger * 1.5, trigger + 20)
end

-- Spots `step` away from me, best first: straight away from the mobs, then turning
-- further to each side. mobs = { { x, y }, ... }; nearer ones count for more.
function Avoid.spots(meX, meY, mobs, step)
    local ax, ay = 0, 0
    for _, m in ipairs(mobs) do
        local dx, dy = meX - m.x, meY - m.y
        local d2 = math.max(dx * dx + dy * dy, 1)
        ax, ay = ax + dx / d2, ay + dy / d2
    end
    -- On top of us (or evenly surrounded): every direction is as good.
    local base = (math.abs(ax) + math.abs(ay)) > 0.0001 and math.atan2(ay, ax) or 0
    local out = {}
    for _, deg in ipairs(ANGLES) do
        local r = base + math.rad(deg)
        out[#out + 1] = { x = meX + math.cos(r) * step, y = meY + math.sin(r) * step, deg = math.abs(deg) }
    end
    return out
end

-- Reorder spots to stay near the fight: a mob that follows is led round it, not off
-- across the zone. ring is how far from home to circle: near enough to rejoin, far
-- enough not to lead the mob through the group. Closest to the ring first (to the
-- nearest 10; then the one more straight away). Spots within ring of a mob come after
-- those, as do sharp turns while a mob is close: it would cut the corner. Turning more
-- than 90 degrees goes back past the mob, so those are always last. mobs = { { x, y,
-- dist }, ... }.
function Avoid.nearHome(spots, home, ring, mobs)
    local groups = { {}, {}, {} }
    for i, p in ipairs(spots) do
        local d = math.sqrt((p.x - home.x)^2 + (p.y - home.y)^2)
        p.off, p.order = math.floor(math.abs(d - ring) / 10 + 0.5), i
        local group = (p.deg or 0) > 90 and 3 or 1
        for _, m in ipairs(group == 1 and mobs or {}) do
            if math.sqrt((p.x - m.x)^2 + (p.y - m.y)^2) < ring
               or ((p.deg or 0) > SHARP_TURN and (m.dist or ring) < ring * 0.75) then
                group = 2
            end
        end
        table.insert(groups[group], p)
    end
    local out = {}
    for g, group in ipairs(groups) do
        if g < 3 then
            table.sort(group, function(a, b)
                if a.off ~= b.off then return a.off < b.off end
                return a.order < b.order
            end)
        end
        for _, p in ipairs(group) do out[#out + 1] = p end
    end
    return out
end

-- The first reachable spot, starting after `shift` of them (wraps around).
function Avoid.pick(spots, reachable, shift)
    for i = 0, #spots - 1 do
        local spot = spots[(i + (shift or 0)) % #spots + 1]
        if reachable(spot) then return spot end
    end
end

-- ─── Reading the game ─────────────────────────────────────────────────────────

local function isLiveSpawn(sp)
    return (sp.ID() or 0) ~= 0 and (sp.Type() or ''):lower() ~= 'corpse'
end

local function distanceTo(sp)
    return sp.Distance3D() or sp.Distance() or 999
end

local function threat(sp, trigger)
    return { id = sp.ID(), name = sp.CleanName() or '?', x = sp.X() or 0, y = sp.Y() or 0,
             dist = distanceTo(sp), trigger = trigger }
end

-- The mobs to keep away from that are within their release distance.
local function findThreats()
    local a, out = _state.avoid, {}
    if a.evadeID ~= 0 then
        local sp = mq.TLO.Spawn('id ' .. a.evadeID)
        if isLiveSpawn(sp) then
            local t = threat(sp, a.evadeDist)
            if t.dist < Avoid.releaseDistance(t.trigger) then out[1] = t end
        else
            printf('\agEvade: the mob is gone.')
            Avoid.evadeOff()
        end
    end
    if a.on and next(a.names) then
        local trigger = math.max(a.distance, 5)
        local release = Avoid.releaseDistance(trigger)
        local search  = string.format('npc radius %d', math.ceil(release))
        for i = 1, MAX_SCAN do
            local sp = mq.TLO.NearestSpawn(i, search)
            local id = sp.ID() or 0
            if id == 0 then break end
            if id ~= a.evadeID and a.names[key(sp.CleanName())] and isLiveSpawn(sp) then
                local t = threat(sp, trigger)
                if t.dist < release then out[#out + 1] = t end
            end
        end
    end
    return out
end

-- The middle of the fight, to stay near: camp when returning to it, else the main
-- assist (when it's someone else in this zone). nil when neither can be seen.
local function anchor()
    local mv, s = _state.movement, _state.session
    if mv.returnToCamp and (mv.campX ~= 0 or mv.campY ~= 0) and mq.TLO.Zone.ID() == mv.campZone then
        return { x = mv.campX, y = mv.campY }
    end
    if not s.iAmMA and (s.mainAssist or '') ~= '' then
        local ma = mq.TLO.Spawn('=' .. s.mainAssist)
        if isLiveSpawn(ma) then return { x = ma.X() or 0, y = ma.Y() or 0 } end
    end
end

local function here() return { x = mq.TLO.Me.X() or 0, y = mq.TLO.Me.Y() or 0 } end

-- ─── Moving ───────────────────────────────────────────────────────────────────

local function stopMoving()
    if mq.TLO.Navigation.Active() then mq.cmd('/squelch /nav stop') end
    if mq.TLO.MoveTo.Moving() then mq.cmd('/squelch /moveto off') end
end

local function start(t)
    local a, c = _state.avoid, _state.combat
    a.running = true
    -- An evade keeps its own. So does a mob that follows: it makes us run again and
    -- again, and starting over from here each time would drift off across the zone.
    if not _home or (a.evadeID == 0 and Avoid.clock() - (_ranAt or -HOME_SECS) >= HOME_SECS) then
        _home = here()
    end
    _goal, _lastX, _lastY, _shift = nil, nil, nil, 0
    printf('\arAvoiding \at%s\ar (%d away): running.', t.name, math.floor(t.dist))
    if c.useMQ2Melee then
        mq.cmd('/squelch /melee off')
        _melee = true
    end
    mq.cmd('/squelch /attack off')
    if mq.TLO.Me.AutoFire() then mq.cmd('/squelch /autofire') end
    if mq.TLO.Stick.Active() then mq.cmd('/squelch /stick off') end
    if (mq.TLO.AdvPath.State() or 0) ~= 0 then mq.cmd('/squelch /play off') end
    stopMoving()
    c.attacking = false  -- so the fight engages again afterwards
end

local function stop(msg)
    _state.avoid.running = false
    _goal = nil
    stopMoving()
    if _melee then
        _melee = false
        -- Resuming from a pause or backoff turns it back on itself.
        if not _state.session.paused and not _state.dps.paused then mq.cmd('/squelch /melee on') end
    end
    if msg then printf('\ag%s', msg) end
end

local function run(threats)
    local me = mq.TLO.Me
    if me.Stunned() then return end
    -- A bard sings on the move; anyone else has to drop the cast.
    if not _state.session.iAmABard and (me.Casting.ID() or 0) ~= 0 then mq.cmd('/stopcast') end
    if me.Feigning() or (me.Sitting() and (me.Mount.ID() or 0) == 0) then mq.cmd('/stand') end

    local useNav = mq.TLO.Navigation.MeshLoaded() == true
    local moving = mq.TLO.Navigation.Active() or mq.TLO.MoveTo.Moving()
    local now    = Avoid.clock()
    _ranAt = now
    _home  = anchor() or _home  -- remembered in case the main assist dies
    if _goal and moving and now < _goal.expires then return end
    -- Just sent: give the move a moment to start before calling it stuck.
    if _goal and now < _goal.sent + 0.25 then return end

    local x, y, z = me.X() or 0, me.Y() or 0, me.Z() or 0
    if _lastX and math.sqrt((x - _lastX)^2 + (y - _lastY)^2) < STUCK_DIST then
        _shift = _shift + 1
    else
        _shift = 0
    end
    _lastX, _lastY = x, y

    local step, ring = 40, 0
    for _, t in ipairs(threats) do
        ring = math.max(ring, t.trigger)
        step = math.max(step, Avoid.releaseDistance(t.trigger) - t.dist + 15)
    end
    local spots = Avoid.nearHome(Avoid.spots(x, y, threats, step), _home or here(), ring, threats)
    local spot = Avoid.pick(spots, function(p)
        if useNav then
            -- A path much longer than the straight line goes round a wall,
            -- quite possibly past the mob.
            local len = mq.TLO.Navigation.PathLength(string.format('locxyz %.1f %.1f %.1f', p.x, p.y, z))() or -1
            return len > 0 and len < step * 2
        end
        return mq.TLO.LineOfSight(string.format('%.1f,%.1f,%.1f:%.1f,%.1f,%.1f', y, x, z, p.y, p.x, z))() == true
    end, _shift)
    _goal = { sent = now, expires = now + REPLAN_SECS }
    if not spot then return end  -- boxed in: look again shortly
    if useNav then
        mq.cmdf('/squelch /nav locxyz %.1f %.1f %.1f log=off', spot.x, spot.y, z)
    else
        mq.cmdf('/squelch /moveto loc %.1f %.1f', spot.y, spot.x)
    end
end

-- ─── API ──────────────────────────────────────────────────────────────────────

-- Check and, if needed, move. True while running from a mob. Pause, hold, death
-- and hovering stop it. Safe before init (tests that don't wire it).
function Avoid.tick()
    if not _state then return false end
    local a, s = _state.avoid, _state.session
    if not a.running and a.evadeID == 0 and not a.on then return false end
    if s.paused or s.hold or s.iAmDead or mq.TLO.Me.Hovering() then
        if a.running then stop() end
        return false
    end

    -- Whatever turned attack on, it doesn't stay on for a mob to keep away from.
    if mq.TLO.Me.Combat() and Avoid.noMelee(mq.TLO.Target.ID() or 0) then
        mq.cmd('/squelch /attack off')
        if mq.TLO.Stick.Active() then mq.cmd('/squelch /stick off') end
    end

    local threats = findThreats()
    if not a.running then
        for _, t in ipairs(threats) do
            if t.dist < t.trigger then
                start(t)
                break
            end
        end
    elseif #threats == 0 then
        stop('Clear of it: done running.')
    end
    if a.running then run(threats) end
    return a.running
end

function Avoid.running() return _state ~= nil and _state.avoid.running == true end

-- No walking of our own (camp return, chase, stick): running, or keeping a distance.
function Avoid.noMove()
    return Avoid.tick() or (_state ~= nil and _state.avoid.evadeID ~= 0)
end

-- True when the mob with this ID is on the avoid list (and AvoidOn is on).
function Avoid.isAvoided(id)
    if not _state or not _state.avoid.on or (id or 0) == 0 or not next(_state.avoid.names) then return false end
    return _state.avoid.names[key(mq.TLO.Spawn('id ' .. id).CleanName())] == true
end

-- Don't melee or stick to this mob.
function Avoid.noMelee(id)
    if not _state then return false end
    return _state.avoid.running or _state.avoid.evadeID ~= 0 or Avoid.isAvoided(id)
end

-- Is a listed mob so close to this one that walking up to it would make us run again?
-- Uses the release distance, not the trigger: at the trigger we'd run straight away.
local function listedNear(mob)
    local a = _state.avoid
    if not a.on or not next(a.names) then return false end
    local within = Avoid.releaseDistance(math.max(a.distance, 5))
    local mx, my = mob.X() or 0, mob.Y() or 0
    local search = string.format('npc radius %d', math.ceil(distanceTo(mob) + within))
    for i = 1, REJOIN_SCAN do
        local sp = mq.TLO.NearestSpawn(i, search)
        if (sp.ID() or 0) == 0 then break end
        if a.names[key(sp.CleanName())] and isLiveSpawn(sp)
           and math.sqrt(((sp.X() or 0) - mx)^2 + ((sp.Y() or 0) - my)^2) < within then
            return true
        end
    end
    return false
end

local function ranLately()
    return _state ~= nil and _ranAt ~= nil and Avoid.clock() - _ranAt < HOME_SECS
end

-- True when a run in the last minute may have left us out of range of this mob, so
-- the fight should walk back to it. Not while running or evading, nor while a
-- listed mob is near it.
function Avoid.canRejoin(id)
    if not ranLately() or _state.avoid.running or _state.avoid.evadeID ~= 0 then return false end
    local mob = mq.TLO.Spawn('id ' .. id)
    return isLiveSpawn(mob) and not Avoid.isAvoided(id) and not listedNear(mob)
end

-- True for a minute after a run while a listed mob is near this one: wait for it to
-- move off before walking up, instead of running in and straight out again.
function Avoid.waitClear(id)
    if not ranLately() then return false end
    local mob = mq.TLO.Spawn('id ' .. id)
    return isLiveSpawn(mob) and listedNear(mob)
end

-- /kactl evade on|<id> [distance]. Starts on the next tick.
function Avoid.evade(id, dist)
    local a = _state.avoid
    a.evadeID   = id
    a.evadeDist = dist or a.distance
    _home       = here()
    _state.combat.attacking = false
    mq.cmd('/squelch /attack off')
    if mq.TLO.Stick.Active() then mq.cmd('/squelch /stick off') end
end

function Avoid.evadeOff()
    _state.avoid.evadeID = 0
    _state.combat.attacking = false
    _state.avoid.restart = true
end

-- True once after an evade ends: a fight() still going has to start over to
-- engage (attack, stick) again.
function Avoid.takeRestart()
    if not _state or not _state.avoid.restart then return false end
    _state.avoid.restart = false
    return true
end

return Avoid
