-- cc/mezlist.lua — which mobs are mezzed, so AEs don't wake them (#444). Not in the mac.
--
-- A character can't see mez on a mob it hasn't targeted, but the mezzer knows. It shares
-- each mob it mezzes (MEZZED: spawn ID and seconds left) over the actor mailbox; every
-- character keeps the list, and the AE list and tap heals ask wouldWake() before casting.
local mq = require('mq')

local MezList = {}

local _state, _utils, _comms
local _mezzed = {}  -- [spawnID] = { untilMs, zone }

-- Added to the spell's radius: mobs shift while an AE is being cast.
local MARGIN = 5
local DEFAULT_RADIUS = 50  -- the spell has no AE range to read

function MezList.init(state, utils, comms)
    _state, _utils, _comms = state, utils, comms
    _mezzed = {}
end

local function note(id, seconds)
    if id == 0 then return end
    if seconds <= 0 then _mezzed[id] = nil return end
    _mezzed[id] = { untilMs = mq.gettime() + seconds * 1000, zone = mq.TLO.Zone.ID() or 0 }
end

-- The mezzer: my mez is on this mob for this long (0: it isn't mezzed any more).
function MezList.share(id, seconds)
    if not _state then return end
    id, seconds = tonumber(id) or 0, tonumber(seconds) or 0
    if id == 0 or (seconds <= 0 and not _mezzed[id]) then return end
    note(id, seconds)
    if _comms and _comms.broadcast then
        _comms.broadcast('MEZZED', { spawnID = id, seconds = seconds, zone = mq.TLO.Zone.ID() or 0 })
    end
end

-- A MEZZED message. Spawn IDs only mean the same mob in the same zone.
function MezList.receive(data)
    if not _state or (tonumber(data.zone) or -1) ~= (mq.TLO.Zone.ID() or 0) then return end
    note(tonumber(data.spawnID) or 0, tonumber(data.seconds) or 0)
end

-- The listed mob with this ID if it's still there, alive and mezzed, else nil (and it
-- comes off the list).
local function mezzedSpawn(id, now, zone)
    local e = _mezzed[id]
    if e.untilMs > now and e.zone == zone then
        local sp = mq.TLO.Spawn('id ' .. id)
        if (sp.ID() or 0) ~= 0 and (sp.Type() or ''):lower() ~= 'corpse' then return sp end
    end
    _mezzed[id] = nil
end

-- "X has been awakened by Y" gives only a name. With one listed mob of that name it's
-- that one; with more, all stay listed until the mezzer has looked at them again.
function MezList.broke(name)
    if not _state then return end
    name = tostring(name or ''):lower()
    local now, zone, found = mq.gettime(), mq.TLO.Zone.ID() or 0, nil
    for id in pairs(_mezzed) do
        local sp = mezzedSpawn(id, now, zone)
        if sp and (sp.CleanName() or ''):lower() == name then
            if found then return end
            found = id
        end
    end
    if found then _mezzed[found] = nil end
end

-- How many mezzed mobs are within radius of x, y, and the ID of one. The mob I'm
-- fighting doesn't count: my own hits wake it anyway.
function MezList.near(x, y, radius)
    if not _state or not next(_mezzed) then return 0 end
    local now, zone = mq.gettime(), mq.TLO.Zone.ID() or 0
    local myTarget  = _state.combat.myTargetID or 0
    local n, first  = 0, nil
    for id in pairs(_mezzed) do
        local sp = mezzedSpawn(id, now, zone)
        if sp and id ~= myTarget then
            local dx, dy = (sp.X() or 0) - x, (sp.Y() or 0) - y
            if math.sqrt(dx * dx + dy * dy) <= radius then n, first = n + 1, id end
        end
    end
    return n, first
end

-- Where an area spell hits: 'me' or 'target', and its radius. nil when it isn't one
-- that hurts mobs around it. name: a spell, AA or item click.
local FROM_ME     = { ['pb ae'] = true, ['directional ae'] = true, ['beam'] = true, ['caster pb npc'] = true }
local FROM_TARGET = { ['targeted ae'] = true, ['targeted ae tap'] = true, ['ae undead'] = true, ['ae summoned'] = true }

local function areaOf(name)
    local sp = mq.TLO.Spell(name)
    if not sp.ID() then sp = mq.TLO.Me.AltAbility(name).Spell end
    if not sp.ID() then sp = mq.TLO.FindItem('=' .. name).Clicky.Spell end
    if not sp.ID() or sp.Beneficial() then return nil end
    local kind = (sp.TargetType() or ''):lower()
    local from = (FROM_ME[kind] and 'me') or (FROM_TARGET[kind] and 'target') or nil
    if not from then return nil end
    local radius = tonumber(sp.AERange()) or 0
    -- Cones and beams reach out to the spell's range
    if kind == 'directional ae' or kind == 'beam' then
        radius = math.max(radius, tonumber(sp.Range()) or 0)
    end
    return from, radius > 0 and radius or DEFAULT_RADIUS
end

-- True when casting this on targetID would hit a mezzed mob (and AESkipMezzed is on).
function MezList.wouldWake(name, targetID)
    if not _state or not _state.combat.aeSkipMezzed or not next(_mezzed) then return false end
    local from, radius = areaOf(name)
    if not from then return false end
    local center = from == 'me' and mq.TLO.Me or mq.TLO.Spawn('id ' .. tostring(targetID))
    local n, id = MezList.near(center.X() or 0, center.Y() or 0, radius + MARGIN)
    if n == 0 then return false end
    _utils.debug('combat', 'AE hold: %s would wake %d mezzed mob(s), one is ID %d', name, n, id)
    return true
end

return MezList
