-- bard.lua — Bard module: MQ2Medley context switching.
-- Step 8.5: scaffold + INI wiring.
-- Step 8.6: Bard.doBardStuff (MQ2Medley translation of DoBardStuff mac:6229-6331).

local mq     = require('mq')
local Config = require('modules.config')

local Bard = {}
local _state, _utils
-- Assigned in Bard.init() after MQ2Medley plugin is confirmed loaded.
---@diagnostic disable-next-line: undefined-field
local Medley

-- ---------------------------------------------------------------------------
-- Local helpers
-- ---------------------------------------------------------------------------

-- Stop the active medley (or any queued song) and wait for any song to cease.
-- Replaces Sub CastBardCheck (mac:6050-6060) and inline /stopsong patterns.
local function stopMedley()
    if Medley.Active() or mq.TLO.Me.BardSongPlaying() then
        mq.cmd('/medley stop')
        mq.delay(500, function() return not (mq.TLO.Me.BardSongPlaying() or false) end)
    end
end

-- ---------------------------------------------------------------------------
-- Init
-- ---------------------------------------------------------------------------

function Bard.init(state, utils, _cast)  -- cast: unused, kept for the init.lua call
    _state = state
    _utils = utils

    if not _state.session.iAmABard then return end

    if not mq.TLO.Plugin('MQ2Medley')() then
        printf('\ayKissAssist: loading missing bard plugin \awMQ2Medley')
        mq.cmd('/plugin MQ2Medley load')
        mq.delay(500)
        if not mq.TLO.Plugin('MQ2Medley')() then
            printf('\arKissAssist: MQ2Medley failed to load — bard medley switching will not function')
        end
    end
    ---@diagnostic disable-next-line: undefined-field
    Medley = mq.TLO.Medley

    -- Medley on/off toggles (sections match config layout)
    _state.bard.twistOn      = Config.get('General', 'TwistOn',      '0') == '1'
    _state.bard.meleeTwistOn = tonumber(Config.get('Melee',   'MeleeTwistOn', '0')) or 0
    _state.bard.twistHold    = Config.get('General', 'TwistHold',    '0') == '1'
    _state.bard.pullTwistOn  = Config.get('Pull',    'PullTwistOn',  '0') == '1'

    -- MQ2Medley set names (Lua port addition; not in original .mac which used MQ2Twist)
    _state.bard.oocMedley    = Config.get('General', 'OOCMedley',    'ooc')
    _state.bard.meleeMedley  = Config.get('General', 'MeleeMedley',  'melee')
    _state.bard.burnMedley   = Config.get('General', 'BurnMedley',   'burn')
    _state.bard.gomMedley    = Config.get('General', 'GoMMedley',    'gomSong')

    -- Locate the MQ2 char INI and read all four medley song lists into State.
    local mqIniPath, mqIniFile = Config.findMQCharIni()
    _state.bard.mqIniPath = mqIniPath
    _state.bard.mqIniFile = mqIniFile
    if mqIniPath then
        -- Reverse-lookup: find which condNNN slot holds this expression (or return '').
        local function exprToCondRef(expr)
            if not expr or expr == '' or expr == '1' then return '' end
            local exprs = _state.cond and _state.cond.expressions or {}
            for n, e in ipairs(exprs) do
                if e == expr then return string.format('cond%d', n) end
            end
            return ''  -- unknown expression: treat as no-condition in UI
        end

        local function readSongs(setName)
            local songs = {}
            local i = 1
            while true do
                local raw = mq.TLO.Ini(mqIniFile, 'MQ2Medley-' .. setName, 'song' .. i)()
                if not raw then break end
                -- Parse name^duration^condition (all three parts optional)
                local name, dur, cond = raw:match('^([^^]*)%^([^^]*)%^(.-)$')
                if name then
                    songs[i] = { name = name, dur = dur, cond = exprToCondRef(cond) }
                else
                    songs[i] = { name = raw, dur = '', cond = '' }
                end
                i = i + 1
            end
            return songs
        end
        _state.bard.oocSongs   = readSongs(_state.bard.oocMedley)
        _state.bard.meleeSongs = readSongs(_state.bard.meleeMedley)
        _state.bard.burnSongs  = readSongs(_state.bard.burnMedley)
        _state.bard.gomSongs   = readSongs(_state.bard.gomMedley)
    else
        printf('\ayKissAssist: \awMQ2 char INI not found — song set editor will be unavailable')
    end

    -- Read MQ2Medley quiet state from the MQ char INI ([MQ2Medley] Quiet=1).
    if mqIniFile then
        local quietVal = mq.TLO.Ini(mqIniFile, 'MQ2Medley', 'Quiet')()
        _state.bard.medleyQuiet = (quietVal == '1' or quietVal == 'true')
    end

    -- Expose saveSongSet through State so ui.lua can call it without a direct import.
    _state.bard.saveSongSet = Bard.saveSongSet

    _utils.debug('bard', 'Bard.init: twistOn=%s meleeTwistOn=%d meleeMedley=%s',
        tostring(_state.bard.twistOn), _state.bard.meleeTwistOn, _state.bard.meleeMedley)
end

-- ---------------------------------------------------------------------------
-- Bard.doBardStuff — MQ2Medley context switching.
-- Semantic translation of DoBardStuff (mac:6229-6331).
-- MQ2Twist TLOs (Twist, TwistWhat, MeleeTwistWhat) are replaced with
-- MQ2Medley equivalents: Medley.Active(), Medley.Medley(), /medley <set>.
-- The Continuous/non-Continuous MeleeTwistWhat distinction collapses into a
-- single /medley <meleeMedley> call since MQ2Medley manages the songs itself.
-- ---------------------------------------------------------------------------

function Bard.doBardStuff()
    local s = _state

    -- Class guard (mac:6230)
    if not s.session.iAmABard then return end

    -- Both medley modes disabled (mac:6231): stop any lingering medley and exit
    if not s.bard.twistOn and s.bard.meleeTwistOn == 0 then
        stopMedley()
        return
    end

    -- Medley not running: reset runtime tracking state (mac:6232-6236)
    if not Medley.Active() then
        s.bard.twisting    = false
        s.bard.dpsTwisting = false
        if mq.TLO.Me.BardSongPlaying() and (mq.TLO.Me.Casting.ID() or 0) > 0
           and not mq.TLO.Window('CastingWindow').Open() then
            mq.cmd('/stopsong')
        end
    end

    -- Invis/hold path (mac:6248-6253): CastBardCheck stops the active twist so
    -- songs don't break invis. MQ2Medley runs autonomously once started, so the
    -- equivalent here is to stop it outright rather than leave it running.
    if mq.TLO.Me.Invis() or s.bard.twistHold then
        if Medley.Active() then
            stopMedley()
            s.bard.twisting    = false
            s.bard.dpsTwisting = false
        end
        if s.bard.gomActive then
            mq.cmdf('/medley queue %s', s.bard.gomMedley)
            s.bard.gomActive = false
        end
        return
    end

    _utils.debug('bard', 'doBardStuff: active=%s meleeTwistOn=%d dpsTwisting=%s combatStart=%s twisting=%s',
        tostring(Medley.Active()), s.bard.meleeTwistOn,
        tostring(s.bard.dpsTwisting), tostring(s.combat.combatStart), tostring(s.bard.twisting))

    local aggroID = tonumber(s.combat.aggroTargetID) or 0

    -- Combat path (mac:6256-6302): switch to melee medley set when in combat or
    -- when meleeTwistOn==2 with an aggro target (pre-combat aggro mode).
    if s.combat.combatStart or (s.bard.meleeTwistOn == 2 and aggroID > 0) then
        s.bard.manualStop = false  -- combat overrides manual stop
        if s.bard.meleeTwistOn ~= 0 and not s.bard.dpsTwisting then
            local activeSet = Medley.Medley() or ''
            if not Medley.Active() or activeSet ~= s.bard.meleeMedley then
                stopMedley()
                mq.cmdf('/medley %s', s.bard.meleeMedley)
                mq.delay(500, function() return Medley.Active() or false end)
            end
            s.bard.dpsTwisting = true
            s.bard.twisting    = false
        end

    -- OOC path (mac:6303-6329): switch to OOC medley set when out of combat.
    elseif not s.combat.combatStart then
        if s.bard.manualStop then return end
        -- Medding: Heal.doWeMed stopped the medley to sit; leave it off until
        -- MedStop, as the mac's DoWeMed loop does (mac:3917-3926).
        if s.heal and s.heal.medding then
            s.bard.twisting = false
            return
        end
        if s.bard.twistOn and not s.bard.twisting then
            local activeSet = Medley.Medley() or ''
            -- Start if wrong set OR correct set but medley not running.
            if not Medley.Active() or activeSet ~= s.bard.oocMedley then
                stopMedley()
                mq.cmdf('/medley %s', s.bard.oocMedley)
                mq.delay(500, function() return Medley.Active() or false end)
            end
            s.bard.dpsTwisting = false
            s.bard.twisting    = true
        elseif not s.bard.twistOn then
            stopMedley()
        end
    end

    -- GoM one-shot: queue the GoM song set on top of whichever medley is running.
    -- The proc only counts in combat (events.lua onGoMOn), so this must also run
    -- on the combat path, not just out of combat.
    if s.bard.gomActive then
        mq.cmdf('/medley queue %s', s.bard.gomMedley)
        s.bard.gomActive = false
    end

    _utils.debug('bard', 'doBardStuff: done dpsTwisting=%s twisting=%s',
        tostring(s.bard.dpsTwisting), tostring(s.bard.twisting))
end

-- ---------------------------------------------------------------------------
-- Public helpers used by cast.lua and pull.lua (Step 8.7)
-- ---------------------------------------------------------------------------

-- Expose stopMedley so pull.lua can call Bard.stopMedley() directly.
Bard.stopMedley = stopMedley

-- Issue a /medley queue cast.
-- doInterrupt=true: adds -interrupt so MQ2Medley stops the current song immediately.
-- doWait=true: polls Medley.TTQE until 0 (ability fired) or 30s timeout — use for
--   urgent casts (mez, heal) where the caller must know the cast completed.
-- doWait=false (default): fire-and-forget — returns immediately, MQ2Medley fires the
--   ability at the next natural song slot. Use for DPS rotation.
function Bard.queueCast(name, doInterrupt, doWait, targetID)
    -- /medley queue "<song/item/aa>" [-targetid|<id>] [-interrupt] (see cmd-medley.md).
    -- Queuing interleaves the cast into the song rotation with no stop/reload gap.
    local cmd = string.format('/medley queue "%s"', name)
    if targetID and targetID > 0 then
        cmd = cmd .. string.format(' -targetid|%d', targetID)
    end
    if doInterrupt then cmd = cmd .. ' -interrupt' end
    mq.cmd(cmd)
    if not doWait then return 'CAST_SUCCESS' end
    local timeout = os.clock() + 30
    while os.clock() < timeout do
        mq.delay(100)
        if (Medley.TTQE() or 0) == 0 then return 'CAST_SUCCESS' end
    end
    return 'CAST_TIMEOUT'
end

local _medleyWasPaused = false

-- Pause the active medley before an item/AA/disc cast; stop is the only real pause MQ2Medley
-- supports. /medley stop halts the rotation but the song already mid-cast keeps going, leaving
-- Me.Casting.ID set — which silently blocks a following /useitem or /cast. Mirror CastBardCheck
-- (mac:3048-3052): /stopsong once, then wait up to 3s for the cast to clear. Sending it every
-- pulse spammed "You can't use that command while casting..." whenever the medley was part way
-- through a queued clicky or AA, which /stopsong can't cut short; that cast just runs out.
function Bard.pauseMedley()
    if Medley.Active() then
        mq.cmd('/medley stop')
        _medleyWasPaused = true
    end
    -- Clear any in-progress song cast so the caller's ability isn't blocked.
    local timeout = os.clock() + 3
    local stopped = false
    while (mq.TLO.Me.BardSongPlaying() or (mq.TLO.Me.Casting.ID() or 0) ~= 0)
            and os.clock() < timeout do
        if not stopped and (mq.TLO.Me.Casting.ID() or 0) ~= 0 then
            mq.cmd('/stopsong')
            stopped = true
        end
        mq.delay(50)
    end
end

-- Resume a stopped medley after an item/AA cast — only if we actually stopped it.
function Bard.resumeMedley()
    if _medleyWasPaused then
        mq.cmd('/medley start')
        _medleyWasPaused = false
    end
end

-- Persist a song list to a [MQ2Medley-<setName>] section in the MQ2 char INI
-- and reload MQ2Medley so changes take effect immediately.
-- Rewrites the section line-by-line so excess old song keys are removed cleanly.
function Bard.saveSongSet(setName, songs)
    local path = _state and _state.bard.mqIniPath
    if not path then
        printf('\arKissAssist: cannot save song set — MQ2 char INI not found')
        return
    end

    local f = io.open(path, 'r')
    if not f then
        printf('\arKissAssist: cannot read MQ2 char INI')
        return
    end
    local lines = {}
    for line in f:lines() do lines[#lines + 1] = line end
    f:close()

    local target = '[MQ2Medley-' .. setName .. ']'
    local result = {}
    local i = 1
    local found = false

    -- Resolve a condNNN reference to its actual MQ2 expression for the MQ2Medley INI.
    local function resolveCondRef(ref)
        local n = tonumber((ref or ''):lower():match('cond(%d+)'))
        if not n then return '' end
        local exprs = _state.cond and _state.cond.expressions or {}
        return exprs[n] or ''
    end

    local function serializeSong(song)
        local name = type(song) == 'table' and (song.name or '') or tostring(song or '')
        local dur  = type(song) == 'table' and (song.dur  or '') or ''
        local cond = resolveCondRef(type(song) == 'table' and (song.cond or '') or '')
        if dur == '' and cond == '' then return name end
        return string.format('%s^%s^%s', name, dur, cond)
    end

    while i <= #lines do
        if lines[i] == target then
            found = true
            result[#result + 1] = target
            for j, song in ipairs(songs) do
                result[#result + 1] = string.format('song%d=%s', j, serializeSong(song))
            end
            -- Skip the old song keys that follow.
            i = i + 1
            while i <= #lines and lines[i]:match('^song%d+=') do
                i = i + 1
            end
        else
            result[#result + 1] = lines[i]
            i = i + 1
        end
    end

    if not found then
        result[#result + 1] = ''
        result[#result + 1] = target
        for j, song in ipairs(songs) do
            result[#result + 1] = string.format('song%d=%s', j, serializeSong(song))
        end
    end

    local fw = io.open(path, 'w')
    if not fw then
        printf('\arKissAssist: cannot write MQ2 char INI')
        return
    end
    fw:write(table.concat(result, '\n'))
    fw:close()

    mq.cmd('/medley reload')
end

return Bard
