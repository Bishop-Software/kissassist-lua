-- tests/unit/test_recorder.lua
-- Flight recorder: debug messages are kept while their category is off, every
-- command is kept with the line that sent it, and a dump writes them in order.
---@diagnostic disable: duplicate-set-field, need-check-nil, undefined-field
local M = {}

local function countMatching(lines, pattern)
    local n = 0
    for _, l in ipairs(lines) do if l:find(pattern) then n = n + 1 end end
    return n
end

function M.run(TH, MockMQ)
    TH.setSuite('test_recorder')
    local Recorder = require('modules.core.recorder')
    local Utils    = require('modules.core.utils')
    local realNow, realOpen = Recorder.now, Recorder.open
    local now = 1000000
    Recorder.now = function() return now end
    Recorder.reset()

    -- Utils.debug feeds it with the category off
    Utils.debug('buffs', 'row %d is %s', 3, 'ready')
    local lines = Recorder.lines()
    TH.assert_eq(#lines, 1, 'debug off: message kept')
    TH.assert_true(lines[1]:find('buffs%s+row 3 is ready') ~= nil, 'line has the category and formatted text')

    -- A bad format or argument must not raise: these were never formatted before
    TH.assert_true(pcall(Utils.debug, 'buffs', 'mana %d', nil), 'nil for %d does not raise')
    TH.assert_true(pcall(Utils.debug, 'buffs', 'at 100% now'), 'stray % does not raise')
    TH.assert_eq(countMatching(Recorder.lines(), 'mana %%d | nil'), 1, 'bad format: raw text and arguments kept')

    -- Repeats: alternating per-pass messages are counted, a later one is a new entry
    Recorder.reset()
    for _ = 1, 5 do
        Recorder.debug('bard', 'one')
        Recorder.debug('bard', 'two')
        now = now + 1
    end
    lines = Recorder.lines()
    TH.assert_eq(#lines, 2, 'alternating repeats share two entries')
    TH.assert_true(lines[1]:find('one  %(x5 until ') ~= nil, 'repeat count shown')
    now = now + 60
    Recorder.debug('bard', 'one')
    TH.assert_eq(#Recorder.lines(), 3, 'the same message a minute later is a new entry')

    -- Full ring: oldest dropped, other categories untouched
    Recorder.reset()
    Recorder.debug('mez', 'quiet')
    for i = 1, Recorder.SIZE + 10 do Recorder.debug('pull', 'msg ' .. i .. '.') end
    lines = Recorder.lines()
    TH.assert_eq(#lines, Recorder.SIZE + 1, 'a full category keeps its newest entries')
    TH.assert_eq(countMatching(lines, 'msg 10%.'), 0, 'oldest dropped')
    TH.assert_eq(countMatching(lines, 'msg 11%.'), 1, 'next one kept')
    TH.assert_true(lines[1]:find('quiet') ~= nil, 'a quiet category is not pushed out')

    -- Commands: order kept, only back-to-back repeats counted
    Recorder.reset()
    for _, c in ipairs({ '/medley ooc', '/medley med', '/medley ooc', '/stick off', '/stick off' }) do
        Recorder.command(c, 'a.lua:1')
    end
    lines = Recorder.lines()
    TH.assert_eq(#lines, 4, 'commands: alternating ones stay separate')
    TH.assert_true(lines[4]:find('/stick off  %(x2 until ') ~= nil, 'commands: back-to-back repeat counted')

    -- install: recorded with the sending line, and still sent
    Recorder.reset()
    local sent = {}
    local fakeMq = {
        cmd  = function(...) sent[#sent + 1] = table.concat({ ... }, ' ') end,
        cmdf = function(...) sent[#sent + 1] = string.format(...) end,
    }
    Recorder.install(fakeMq)
    Recorder.install(fakeMq)
    fakeMq.cmd('/target', 'id 5')
    fakeMq.cmdf('/medley %s', 'med')
    lines = Recorder.lines()
    TH.assert_eq(sent[1], '/target id 5', 'mq.cmd still sends')
    TH.assert_eq(sent[2], '/medley med', 'mq.cmdf still sends')
    TH.assert_eq(#sent, 2, 'each command sent once')
    TH.assert_eq(#lines, 2, 'each command recorded once, also after a second install')
    TH.assert_true(lines[1]:find('/target id 5  <%- test_recorder%.lua:%d+') ~= nil, 'mq.cmd: sending line recorded')
    TH.assert_true(lines[2]:find('/medley med  <%- test_recorder%.lua:%d+') ~= nil, 'mq.cmdf: sending line recorded')

    -- dump
    local path, body = nil, {}
    Recorder.open = function(p)
        path = p
        return { write = function(_, ...) for _, s in ipairs({ ... }) do body[#body + 1] = s end end, close = function() end }
    end
    MockMQ.set('TLO.Me.CleanName', "Some`one")
    local st = { session = { role = 'assist', mainAssist = 'x', iAmDead = false }, combat = {}, heal = {} }
    local fake = { luaDir = 'C:\\MQ\\lua\\', TLO = MockMQ.TLO }
    local ret, count = Recorder.dumpState(fake, st, '1.0', 'testing')
    TH.assert_eq(ret, path, 'dump returns the path')
    TH.assert_eq(count, 2, 'dump returns the line count')
    TH.assert_true(path:find('^C:\\MQ/logs/kissassist_Someone_%d+%-%d+%.log$') ~= nil, 'dump goes to the logs folder, name cleaned')
    MockMQ.set('TLO.Me.CleanName', "Someone's corpse")
    Recorder.dumpState(fake, st, '1.0', 'testing')
    TH.assert_true(path:find('/logs/kissassist_Someone_%d', 1) ~= nil, 'dump while hovering: real name in the file name')
    MockMQ.set('TLO.Me.CleanName', 'Someone')
    body = {}
    Recorder.dumpState(fake, st, '1.0', 'testing')
    local text = table.concat(body)
    TH.assert_true(text:find('Reason: testing', 1, true) ~= nil, 'dump header has the reason')
    TH.assert_true((text:find('/target id 5', 1, true) or 0) < (text:find('/medley med', 1, true) or 0), 'dump keeps the order')

    Recorder.open = function() return nil, 'no folder' end
    local bad, why = Recorder.dumpState(fake, st, '1.0', 'testing')
    TH.assert_nil(bad, 'failed open: no path')
    TH.assert_eq(why, 'no folder', 'failed open: reason returned')

    Recorder.now, Recorder.open = realNow, realOpen
    Recorder.reset()
end

return M
