-- tests/unit/test_files.lua
-- Listing files without a command prompt (modules/core/files.lua), 'dir' when that can't
-- be used, and finding the character's MQ2 INI with it (Config.findMQCharIni).
---@diagnostic disable: duplicate-set-field
local M = {}

function M.run(TH, MockMQ)
    TH.setSuite('test_files')
    MockMQ.reset()
    local Files  = require('modules.core.files')
    local Config = require('modules.core.config')
    local eq = TH.assert_eq
    local realNative, realDir, realPopen = Files.native, Files.dir, io.popen

    -- ── Windows answers: no command prompt ────────────────────────────────────────
    local asked, prompts = nil, 0
    rawset(io, 'popen', function() prompts = prompts + 1 end)
    Files.native = function(path) asked = path; return { 'a.ini', 'b.ini' } end
    eq(table.concat(Files.list('C:/mq/config', '*.ini'), ' '), 'a.ini b.ini', 'the names from Windows')
    eq(asked, 'C:\\mq\\config\\*.ini', 'the path has backslashes')
    Files.native = function() return {} end
    eq(#Files.list('C:/mq', '*.ini'), 0, 'nothing found')
    eq(prompts, 0, 'no command prompt, also when nothing is found')

    -- ── Not available: dir ────────────────────────────────────────────────────────
    local command, closed
    Files.native = function() return nil end
    rawset(io, 'popen', function(cmd)
        command = cmd
        local lines, i = { 'a.ini\r', '', ' b c.ini ' }, 0
        return { lines = function() return function() i = i + 1; return lines[i] end end,
                 close = function() closed = true end }
    end)
    eq(table.concat(Files.list('C:/mq', '*.ini'), '|'), 'a.ini|b c.ini', 'dir: names trimmed, empty lines skipped')
    eq(command, 'dir /b "C:\\mq\\*.ini" 2>nul', 'dir: the command')
    TH.assert_true(closed, 'dir: closed')
    rawset(io, 'popen', function() return nil end)
    eq(#Files.list('C:/mq', '*.ini'), 0, 'dir can\'t start: no names')
    rawset(io, 'popen', realPopen)
    Files.native = realNative

    -- ── The real call, where it exists (not on GitHub, which runs Linux) ──────────
    -- Another script's own definition of the same Windows function must not matter.
    local hasFfi, ffi = pcall(require, 'ffi')
    if hasFfi then pcall(ffi.cdef, 'int FindFirstFileA(int wrong);') end
    local onWindows = hasFfi and ffi.os == 'Windows'
    local here = package.searchpath('tests.unit.test_files', package.path)
    local folder = here and here:gsub('\\', '/'):match('^(.*)/')
    if folder and onWindows then
        TH.assert_true(Files.native(folder:gsub('/', '\\') .. '\\*') ~= nil, 'real folder: Windows answers')
        eq(table.concat(Files.native(folder:gsub('/', '\\') .. '\\test_files.l*'), ' '), 'test_files.lua', 'real folder: the match only')
        TH.assert_true(#Files.native(folder:gsub('/', '\\') .. '\\test_*.lua') > 50, 'real folder: every match')
        eq(#Files.native(folder:gsub('/', '\\') .. '\\none_*.lua'), 0, 'real folder: no match')
        eq(#Files.native('Z:\\no such folder\\*'), 0, 'no such folder: no names')
    end

    -- ── The character's MQ2 INI ───────────────────────────────────────────────────
    local oldDir = MockMQ.configDir
    MockMQ.configDir = 'Z:/none'
    local pattern
    local found = { 'KissAssist_Bob.ini', 'srv_Bob.ini', 'zzz_Bob.ini' }
    Files.list = function(_, p) pattern = p; return found end
    MockMQ.set('TLO.Me.CleanName', 'Bob')
    local path, file = Config.findMQCharIni()
    eq(pattern, '*_Bob.ini', 'looks for this character')
    eq(path, 'Z:/none/srv_Bob.ini', 'path of the first that isn\'t a KissAssist file')
    eq(file, 'srv_Bob.ini', 'its name')
    found = { 'KissAssist_Bob.ini' }
    TH.assert_nil(Config.findMQCharIni(), 'only a KissAssist file: nil')

    MockMQ.configDir = oldDir
    Files.native, Files.dir = realNative, realDir
    MockMQ.reset()
end

return M
