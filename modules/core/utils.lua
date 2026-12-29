local Utils = {}

local mq      = require('mq')
local Config  = require('modules.core.config')
local Recorder = require('modules.core.recorder')
local VERSION = Config.VERSION

-- Internal debug flags. Wired to State.debug in Step 1.5 via Utils.init().
local _flags = {
    general   = false, all       = false,
    buffs     = false, cast      = false,
    chainpull = false, combat    = false,
    heals     = false, logging   = false,
    mez       = false, move      = false,
    pet       = false, pull      = false,
    rk        = false, time      = false,
    bard      = false, charm     = false,
    comms     = false, debuff    = false,
    merc      = false,
}

-- MQ color codes mirror the .mac DEBUGX macros (\at=teal \ar=red \am=magenta etc.)
local _prefix = {
    general   = '\atDEBUG',     all       = '\atDEBUG',
    buffs     = '\awBUFFS',     cast      = '\atCAST',
    combat    = '\arCOMBAT',    heals     = '\amHEALS',
    move      = '\ayMOVE',      mez       = '\ayMEZ',
    pet       = '\aoPET',       pull      = '\ayPULL',
    chainpull = '\ayPULL',      time      = '\atDEBUGTIME',
    rk        = '\atRK',        logging   = '\atLOG',
    bard      = '\amBARD',      charm     = '\ayCHARM',
    comms     = '\atCOMMS',     debuff    = '\aoDEBUFF',
    merc      = '\agMERC',
}

local _state

function Utils.init(state)
    _state = state
    _flags = state.debug
end

-- Mob ID the current pull has drawn aggro from, or 0. Mirrors the .mac's
-- /noparse PullAggroTargetID (mac:16247), so it is recomputed on every call:
--   not chain pulling: whatever sits in the first Auto Hater XTarget slot.
--   chain pulling: MyTargetID once XTarget slot 1 holds the pull target, holds
--   a different mob than when the pull started (BeginMobID), or slot 2 is in use.
function Utils.pullAggroID()
    if not _state then return 0 end
    local c = _state.combat
    if (c.xTSlot or 0) == 0 then return 0 end
    local xt1 = mq.TLO.Me.XTarget(c.xTSlot).ID() or 0
    if (_state.pull.chainPull or 0) == 0 then return xt1 end
    if xt1 == 0 then return 0 end
    local myTarget = tonumber(c.myTargetID) or 0
    local beginID  = tonumber(_state.pull.beginMobID) or 0
    local xt2      = (c.xTSlot2 or 0) > 0 and (mq.TLO.Me.XTarget(c.xTSlot2).ID() or 0) or 0
    if xt1 == myTarget or xt1 ~= beginID or xt2 > 0 then return myTarget end
    return 0
end

function Utils.setFlag(cat, val)
    if _flags[cat] ~= nil then _flags[cat] = val end
end

function Utils.setAll(val)
    for k in pairs(_flags) do _flags[k] = val end
end

-- Prints when the category is on. Always kept by the flight recorder.
function Utils.debug(cat, msg, ...)
    Recorder.debug(cat, msg, ...)
    if not (_flags[cat] or _flags.all) then return end
    local prefix = _prefix[cat] or '\atDEBUG'
    printf('%s-%s \aw%s', prefix, VERSION, string.format(msg, ...))
end

-- Replacements for .mac timer variables. Timers are stored as os.clock() expiry timestamps.
function Utils.timerExpired(t) return os.clock() >= t end

-- Section name for this zone in KissAssist_Info.ini, matching the mac so lists are
-- shared with .mac characters (mac:219-224, 11126-11130): the long zone name, or
-- the short name when the long one has a comma or apostrophe, plus _I in instances.
function Utils.zoneKey()
    local short = mq.TLO.Zone.ShortName() or ''
    local long  = mq.TLO.Zone.Name() or ''
    local key   = long
    if long == '' or long:find(',', 1, true) or long:find("'", 1, true) then key = short end
    if mq.TLO.Me.InInstance() then key = key .. '_I' end
    return key
end

-- The mac's LoadIni writes a help sentence as each zone list's default value
-- (mac:14886, 14922-14924), e.g. 'List up to 25 mobs. Use full names i.e. a green
-- snake,a blue tiger,a wide eye ooze or NULL'. Its commas would make fake
-- entries ('a blue tiger', and 'Helias' on MobsToBurn). The mac treats a list
-- holding it as empty (Find[null], mac:8254, 12905, 14944; 'all for all',
-- 14941). Here the sentence is dropped and any names added after it are kept.
-- Other values are returned unchanged.
function Utils.stripListPlaceholder(raw)
    if type(raw) ~= 'string' or raw:sub(1, 10):lower() ~= 'list up to' then return raw end
    local lraw = raw:lower()
    local _, last = lraw:find('or all for all mobs', 1, true)
    if not last then _, last = lraw:find('or null', 1, true) end
    if not last then return raw end
    return (raw:sub(last + 1):gsub('^[%s,]+', ''))
end

-- The keys the mac seeds with its help sentence, and the value an empty one gets.
-- The mac's LoadIni only writes its default when the key is missing, so a key
-- holding NULL / all keeps the sentence from coming back.
local PLACEHOLDER_KEYS = {
    { 'MobsToPull', 'all' }, { 'MobsToIgnore', 'NULL' }, { 'MezImmune', 'NULL' }, { 'MobsToBurn', 'NULL' },
}

-- Rewrite this zone's lists that hold the mac's help sentence: the names added
-- after it, or NULL / all. Called at startup and after zoning, before the lists
-- load. read(key) and run(cmd) are injectable for tests. Returns how many keys
-- were rewritten.
function Utils.cleanZoneListPlaceholders(infoFile, zoneKey, read, run)
    if not infoFile or infoFile == '' or not zoneKey or zoneKey == '' then return 0 end
    read = read or function(key) return mq.TLO.Ini(infoFile, zoneKey, key)() end
    run  = run or mq.cmd
    local n = 0
    for _, k in ipairs(PLACEHOLDER_KEYS) do
        local key, empty = k[1], k[2]
        local v = read(key)
        local clean = Utils.stripListPlaceholder(v)
        if v and clean ~= v then
            run(string.format('/ini "%s" "%s" "%s" "%s"', infoFile, zoneKey, key, clean ~= '' and clean or empty))
            n = n + 1
        end
    end
    return n
end

-- Read a zone list (MobsToPull, MobsToIgnore, MobsToBurn, CharmImmune, ...) from
-- KissAssist_Info.ini. Uses the mac-style section first, then falls back to the
-- short-name section that older Lua builds wrote to, so those lists aren't lost.
-- The mac's help sentence is dropped (stripListPlaceholder), which can leave ''.
-- Returns nil when neither section has the key.
function Utils.zoneIniGet(infoFile, zoneKey, key)
    if not infoFile or infoFile == '' or not zoneKey or zoneKey == '' then return nil end
    local v = mq.TLO.Ini(infoFile, zoneKey, key)()
    if v ~= nil and v ~= '' then return Utils.stripListPlaceholder(v) end
    local legacy = (mq.TLO.Zone.ShortName() or '') .. (mq.TLO.Me.InInstance() and '_I' or '')
    if legacy ~= '' and legacy ~= zoneKey then
        v = mq.TLO.Ini(infoFile, legacy, key)()
        if v ~= nil and v ~= '' then return Utils.stripListPlaceholder(v) end
    end
    return nil
end

-- Zone lists (MobsToPull, MobsToIgnore, MezImmune, MobsToBurn, CharmImmune) are
-- comma lists in KissAssist_Info.ini. An entry is matched ignoring case,
-- surrounding spaces and MobsToPull's ':' pull-first mark (#347).
local function listKey(s)
    return (tostring(s or ''):gsub(':', '')):match('^%s*(.-)%s*$'):lower()
end

-- The trimmed entries of a zone list, as written; {} for '', 'null' and 'all'.
-- Splits on ',' and on '|', which the pull lists also accept (pull/util.lua
-- inNameList); a list rewritten by listRemove / listSetFirst uses ','.
function Utils.splitList(raw)
    local out = {}
    raw = tostring(raw or '')
    local lraw = raw:lower()
    if lraw == '' or lraw == 'null' or lraw == 'all' then return out end
    for entry in raw:gmatch('[^,|]+') do
        entry = entry:match('^%s*(.-)%s*$')
        if entry ~= '' then out[#out + 1] = entry end
    end
    return out
end

-- Remove name from a zone list. The other entries are kept as written (MezImmune
-- '*' wildcards, ':' marks). Returns the new list, emptyValue when nothing is
-- left ('all' for MobsToPull, 'null' for the others), and whether name was found.
function Utils.listRemove(raw, name, emptyValue)
    local key = listKey(name)
    local kept, found = {}, false
    for _, entry in ipairs(Utils.splitList(raw)) do
        if key ~= '' and listKey(entry) == key then
            found = true
        else
            kept[#kept + 1] = entry
        end
    end
    if not found then return raw, false end
    return #kept > 0 and table.concat(kept, ',') or emptyValue, true
end

-- Set or clear MobsToPull's ':' pull-first mark on name's entry. Returns the new
-- list and whether name was found.
function Utils.listSetFirst(raw, name, on)
    local key = listKey(name)
    local out, found = {}, false
    for _, entry in ipairs(Utils.splitList(raw)) do
        if key ~= '' and listKey(entry) == key then
            found = true
            entry = (entry:gsub(':', '')):match('^%s*(.-)%s*$')
            if on then entry = ':' .. entry end
        end
        out[#out + 1] = entry
    end
    if not found then return raw, false end
    return table.concat(out, ','), true
end

function Utils.setTimer(seconds) return os.clock() + seconds end

-- The pet hold command for this character (mac:14828-14834): /pet ghold (greater
-- hold) with Companion's Discipline rank 2+, else /pet hold. With no rank the mac
-- sends "/pet  on" (empty hold type); /pet hold is used instead.
-- rank: optional, for tests; defaults to the live AA rank.
function Utils.petHoldCommand(rank)
    rank = rank or mq.TLO.Me.AltAbility("Companion's Discipline").Rank() or 0
    return rank > 1 and '/pet ghold on' or '/pet hold on'
end

-- True when petName is myName's familiar. EQ names it "Name`s familiar" with a
-- backtick, as the mac matches (mac:5235, 8490); an apostrophe is accepted too.
-- Case-insensitive, like the mac's .Equal[].
function Utils.isFamiliarName(petName, myName)
    if not petName or petName == '' or not myName or myName == '' then return false end
    local p, n = petName:lower(), myName:lower()
    return p == n .. '`s familiar' or p == n .. "'s familiar"
end

-- Resolve a spell or disc name to the rank the character owns, checking the
-- spellbook and combat abilities. Handles INI entries like 'Foo|Aura' where only
-- 'Foo Rk. II' is in the book, and 'Night's Calming|End|25' where the disc is
-- owned at a rank (Me.CombatAbility/CombatAbilityReady need the exact ranked name).
-- Returns name unchanged for AAs, items, or names already at base rank.
function Utils.resolveSpellRank(name)
    local me = mq.TLO.Me
    local function owned(n)
        return (me.Book(n)() or 0) ~= 0 or me.CombatAbility(n)() ~= nil
    end
    if owned(name) then return name end
    for _, suffix in ipairs({ ' Rk. II', ' Rk. III' }) do
        if owned(name .. suffix) then return name .. suffix end
    end
    return name
end

-- Spellbook slot of a spell written with or without its rank, nil when it isn't in the
-- book. Me.Book needs the exact ranked name, so a config entry of 'Spirit of Siver'
-- isn't found by it when the character has 'Spirit of Siver Rk. III'.
function Utils.bookSlot(name)
    local slot = mq.TLO.Me.Book(Utils.resolveSpellRank(name))()
    return slot ~= 0 and slot or nil
end

-- Resolve a castWhat name to the rank the character owns. Unlike resolveSpellRank,
-- this also matches a memorized gem and a combat ability: discs are not in the
-- spellbook, and Me.CombatAbility needs the exact ranked name, so a config entry
-- of 'Fyrthek Mantle' must become 'Fyrthek Mantle Rk. II' to be found.
-- Returns name unchanged for AAs, items, skills, or anything not owned.
function Utils.resolveCastRank(name)
    local me = mq.TLO.Me
    local function owned(n)
        return (me.Book(n)() or 0) ~= 0
            or me.Gem(n)() ~= nil
            or me.CombatAbility(n)() ~= nil
    end
    if owned(name) then return name end
    for _, suffix in ipairs({ ' Rk. II', ' Rk. III' }) do
        if owned(name .. suffix) then return name .. suffix end
    end
    return name
end

return Utils
