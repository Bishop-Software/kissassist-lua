-- modules/core/recorder.lua
-- Flight recorder: keeps recent debug messages and every slash command kissassist
-- sends in memory, so a one-off problem can be looked at after it happened. Nothing
-- goes to disk until a dump (/kactl debug dump, or a main loop error).
--
-- Lua addition, no .mac equivalent. Utils.debug feeds it with every category,
-- printed or not; Recorder.install wraps mq.cmd / mq.cmdf.
local Helpers = require('modules.core.helpers')

local Recorder = {}

-- Entries kept per category. Each has its own ring, so a chatty category can't push
-- out a quiet one or the commands.
Recorder.SIZE     = 400
Recorder.CMD_SIZE = 1000
-- A debug message repeated within this many seconds is counted on its first entry:
-- some are sent on every pass of the main loop.
local REPEAT_SECS = 2

Recorder.now  = os.time  -- replaced in tests
Recorder.open = io.open  -- replaced in tests

local _rings = {}
local _seq   = 0

local function ring(cat, size)
    local r = _rings[cat]
    if not r then
        r = { size = size, pos = 0, entries = {}, byText = {} }
        _rings[cat] = r
    end
    return r
end

local function add(r, cat, text, src, now)
    _seq  = _seq + 1
    r.pos = r.pos % r.size + 1
    local old = r.entries[r.pos]
    if old and r.byText[old.text] == old then r.byText[old.text] = nil end
    local e = { seq = _seq, cat = cat, text = text, src = src, first = now, last = now, n = 1 }
    r.entries[r.pos] = e
    r.byText[text]   = e
end

-- string.format, but a bad format or argument gives the raw text instead of an
-- error: messages of categories that are off were never formatted before.
local function safeFormat(msg, ...)
    local ok, text = pcall(string.format, msg, ...)
    if ok then return text end
    local parts = { tostring(msg) }
    for i = 1, select('#', ...) do parts[#parts + 1] = tostring((select(i, ...))) end
    return table.concat(parts, ' | ')
end

function Recorder.debug(cat, msg, ...)
    local text = safeFormat(msg, ...)
    local now  = Recorder.now()
    local r    = ring(cat, Recorder.SIZE)
    local e    = r.byText[text]
    if e and now - e.last <= REPEAT_SECS then
        e.n, e.last = e.n + 1, now
        return
    end
    add(r, cat, text, nil, now)
end

-- Commands keep their order: only the same command from the same place twice in a
-- row is counted together.
function Recorder.command(text, src)
    local now = Recorder.now()
    local r   = ring('cmd', Recorder.CMD_SIZE)
    local e   = r.entries[r.pos]
    if e and e.text == text and e.src == src then
        e.n, e.last = e.n + 1, now
        return
    end
    add(r, 'cmd', text, src, now)
end

-- 'bard.lua:22 < init.lua:387': the line that sent the command and its caller.
-- level counts from the function calling this one, as in debug.getinfo.
local function callSite(level)
    local parts = {}
    for l = level + 1, level + 2 do
        local info = debug.getinfo(l, 'Sl')
        if info and info.currentline > 0 then
            parts[#parts + 1] = string.format('%s:%d', info.short_src:match('[^/\\]+$') or info.short_src, info.currentline)
        end
    end
    return table.concat(parts, ' < ')
end

-- Record every command sent through this mq table. Modules call mq.cmd at run time
-- (none keep a local copy), so replacing the two functions covers all of them.
function Recorder.install(mq)
    if Recorder.installed == mq then return end
    Recorder.installed = mq
    local realCmd, realCmdf = mq.cmd, mq.cmdf
    mq.cmd = function(...)
        local text = tostring((...))
        for i = 2, select('#', ...) do text = text .. ' ' .. tostring((select(i, ...))) end
        Recorder.command(text, callSite(2))
        return realCmd(...)
    end
    mq.cmdf = function(...)
        Recorder.command(safeFormat(...), callSite(2))
        return realCmdf(...)
    end
end

-- Everything recorded, oldest first, one line per entry.
function Recorder.lines()
    local all = {}
    for _, r in pairs(_rings) do
        for _, e in pairs(r.entries) do all[#all + 1] = e end
    end
    table.sort(all, function(a, b) return a.seq < b.seq end)
    local out = {}
    for i, e in ipairs(all) do
        local text = e.text:gsub('\a%-?%a', '')  -- MQ color codes
        local line = string.format('%s %-9s %s', os.date('%H:%M:%S', e.first), e.cat, text)
        if e.n > 1 then line = line .. string.format('  (x%d until %s)', e.n, os.date('%H:%M:%S', e.last)) end
        if e.src and e.src ~= '' then line = line .. '  <- ' .. e.src end
        out[i] = line
    end
    return out
end

-- Write everything recorded to logs/kissassist_<name>_<time>.log. header is a list
-- of lines for the top of the file. Returns the path, or nil and the reason.
function Recorder.dump(luaDir, name, header)
    local root = tostring(luaDir):gsub('[/\\]+$', ''):gsub('[/\\][^/\\]+$', '')
    local path = string.format('%s/logs/kissassist_%s_%s.log', root,
        tostring(name):gsub('[^%w_-]', ''), os.date('%Y%m%d-%H%M%S', Recorder.now()))
    local f, err = Recorder.open(path, 'w')
    if not f then return nil, tostring(err) end
    for _, line in ipairs(header or {}) do f:write(line, '\n') end
    f:write('\n')
    local lines = Recorder.lines()
    for _, line in ipairs(lines) do f:write(line, '\n') end
    f:close()
    return path, #lines
end

-- The dump both callers use: reason goes on top with who, where and the main state.
function Recorder.dumpState(mq, state, version, reason)
    local me, s = mq.TLO.Me, state
    return Recorder.dump(mq.luaDir, Helpers.ownName(me.CleanName()) or 'unknown', {
        string.format('KissAssist %s, %s', version, os.date('%Y-%m-%d %H:%M:%S', Recorder.now())),
        string.format('Reason: %s', reason),
        string.format('Class: %s  Role: %s  MA: %s  Zone: %s', tostring(me.Class.ShortName()),
            tostring(s.session.role), tostring(s.session.mainAssist), tostring(mq.TLO.Zone.ShortName())),
        string.format('HP: %s%%  Mana: %s%%  Combat: %s  Medding: %s  Dead: %s', tostring(me.PctHPs()),
            tostring(me.PctMana()), tostring(s.combat.combatStart), tostring(s.heal.medding), tostring(s.session.iAmDead)),
    })
end

function Recorder.reset()
    _rings, _seq = {}, 0
end

return Recorder
