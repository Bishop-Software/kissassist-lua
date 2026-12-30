-- tests/live.lua
-- What the unit tests' mock can't show (#471, #476). A script of its own, next to a
-- running kissassist. Run it out of combat before a release, from a git checkout:
--   /lua run kissassist-lua/tests/live
-- It sends /kactl commands and reads ${KissAssist}, the config and the INI files; it
-- can't see kissassist's State. A config chosen with the 'ini' argument isn't found.
--   commands     MacroQuest runs /kactl, and its parser reads the ${KissAssist} members
--   aliases      the mac's aliases are in MacroQuest.ini (MacCommands on); the
--                delete-list and KissTell ones are gone, /ktdismount stays
--   title        the window title matches WinTitleText
--   lookups      Origin AA, CastingWindow and the Companion's Discipline rank resolve
--   pet hold     with a pet and PetHoldOn, the hold command really puts it on hold
--   zone lists   /kactl list burn|ignore add then remove a made-up name: the zone's
--                KissAssist_Info.ini key follows. (Not the pull list: a failed run would
--                leave the zone pulling only the made-up name. A list that had no key
--                is left as 'null'.)
local mq = require('mq')

-- MQ2Lua only searches this script's own folder and lua/, so add the repo root.
local root = debug.getinfo(1, 'S').source:match('^@(.*)[/\\]tests[/\\][^/\\]*$')
if root then package.path = root .. '/?.lua;' .. package.path end

local TH      = require('tests.test_helpers')
local Aliases = require('modules.control.aliases')
local Startup = require('modules.control.startup')
local Config  = require('modules.core.config')
local Utils   = require('modules.core.utils')

local D     = 500  -- ms to let a command take effect
local DUMMY = 'zz KaTest Mob'

local function ka(member) return mq.parse('${KissAssist.' .. member .. '}') end
local function send(...) mq.cmdf(...) ; mq.delay(D) end
local function skip(what) printf('\ay[SKIP]\ax %s', what) end

-- The character's saved config and the default State, as kissassist finds them.
local function loadConfig()
    local state = require('modules.core.state')
    Config.resolveIniName(state)
    local file = state.session.iniFileName:gsub('%.ini$', '') .. '.lua'
    local ok, cfg = pcall(dofile, mq.configDir .. '/kissassist-lua/' .. file)
    return ok and type(cfg) == 'table' and cfg or nil, state
end

-- ── commands and the ${KissAssist} TLO ──────────────────────────────────────
-- Leaves kissassist paused: its main loop keeps running next to this script, and
-- would attack the NPC given to /kactl target.
local function commands()
    send('/kactl pause off')
    TH.assert_eq(ka('Paused'), 'FALSE', '${KissAssist.Paused} FALSE')
    TH.assert_eq(mq.parse('${KissAssist}'), 'Running', '${KissAssist} Running')
    send('/kactl pause on')
    TH.assert_eq(ka('Paused'), 'TRUE', '/kactl pause on: ${KissAssist.Paused} TRUE')
    TH.assert_eq(ka('State'), 'Paused', '${KissAssist.State} Paused')

    send('/kactl hold on')
    TH.assert_eq(ka('Hold'), 'TRUE', '/kactl hold on: ${KissAssist.Hold} TRUE')
    send('/kactl hold off')
    TH.assert_eq(ka('Hold'), 'FALSE', '/kactl hold off: ${KissAssist.Hold} FALSE')

    local mode = ka('Mode')
    TH.assert_true(mode == 'manual' or mode == 'camp' or mode == 'chase', '${KissAssist.Mode}: ' .. mode)

    if ka('Paused') == 'TRUE' then
        local npcID = mq.TLO.NearestSpawn('npc').ID() or 0
        if npcID > 0 then
            send('/kactl target %d', npcID)
            TH.assert_eq(ka('Target'), tostring(npcID), '/kactl target <nearest NPC>')
        end
        send('/kactl target %d', mq.TLO.Me.ID())
        TH.assert_true(ka('LastResult'):find('not an NPC', 1, true) ~= nil, '/kactl target <myself>: refused')
        send('/kactl target clear')
        TH.assert_eq(ka('Target'), '0', '/kactl target clear')
    end

    -- These print live values. An error inside a bind doesn't reach mq.cmd, so
    -- LastResult has to go from an error to ok.
    for _, cmd in ipairs({ '/kactl check', '/kactl info zone', '/kactl info aggro' }) do
        mq.cmd('/kactl info') ; mq.delay(1000, function() return ka('LastResult') ~= 'ok' end)
        TH.assert_true(ka('LastResult') ~= 'ok', cmd .. ': LastResult starts as an error')
        mq.cmd(cmd) ; mq.delay(10000, function() return ka('LastResult') == 'ok' end)
        TH.assert_eq(ka('LastResult'), 'ok', cmd .. ' finishes')
    end
end

-- ── #317 / #324: aliases ────────────────────────────────────────────────────
local function aliases(cfg)
    if tostring((cfg.General or {}).MacCommands or '0') ~= '1' then
        return skip('aliases: MacCommands is off')
    end
    local f = io.open(mq.configDir .. '/MacroQuest.ini', 'r')
    TH.assert_not_nil(f, 'aliases: MacroQuest.ini readable')
    if not f then return end
    local current = Aliases.parse(f:read('*a'))
    f:close()
    local missing, wrong, leftover = {}, {}, {}
    for _, a in ipairs(Aliases.LIST) do
        local have = current[a[1]:lower()]
        if not have then
            missing[#missing + 1] = a[1]
        elseif have:lower() ~= a[2]:lower() then
            wrong[#wrong + 1] = a[1] .. ' = ' .. have
        end
    end
    for _, name in ipairs(Aliases.DELETES) do
        if current[name:lower()] then leftover[#leftover + 1] = name end
    end
    TH.assert_eq(table.concat(missing, ', '), '', 'aliases: every mac alias exists')
    TH.assert_eq(table.concat(wrong, '; '), '', 'aliases: every alias has the mac\'s text')
    TH.assert_eq(table.concat(leftover, ', '), '', 'aliases: delete list is gone')
    TH.assert_eq(current['/ktdismount'], '/echo KTDismount', 'aliases: /ktdismount kept')
end

-- ── #319: window title ──────────────────────────────────────────────────────
local function title(cfg, state)
    local text = state.misc.winTitleText  -- the default; [StartupCommands] can change it
    local sc = cfg.StartupCommands or {}
    for i = 1, math.min(tonumber(sc.CommandSize) or 0, #(sc.Command or {})) do
        local a = Startup.parse(sc.Command[i])
        if a.kind == 'title' then
            if a.condNo > 0 then return skip('title: WinTitleText has a condition') end
            text = a.text
        end
    end
    if text == '' or text:lower() == 'null' then return skip('title: WinTitleText is off') end
    TH.assert_eq(mq.TLO.EverQuest.WinTitle(), mq.parse(text), 'title: window title = parsed WinTitleText')
end

-- ── #327 / #328: lookups kissassist needs, and pet hold ─────────────────────
local function lookups()
    TH.assert_type(mq.TLO.Window('CastingWindow').Open(), 'boolean', 'CastingWindow lookup works')
    TH.assert_true((mq.TLO.Me.AltAbility('Origin').ID() or 0) > 0, 'Origin AA found by name')
    TH.assert_type(mq.TLO.Me.AltAbility("Companion's Discipline").Rank(), 'number',
        'Companion\'s Discipline rank readable')
end

local function petHold(cfg)
    if (mq.TLO.Me.Pet.ID() or 0) == 0 or (tonumber((cfg.Pet or {}).PetHoldOn) or 1) == 0 then
        return skip('pet hold: no pet, or PetHoldOn is off')
    end
    local cmd = Utils.petHoldCommand()
    send('%s', cmd)
    local onHold = cmd == '/pet ghold on' and mq.TLO.Pet.GHold() or mq.TLO.Pet.Hold()
    TH.assert_true(onHold == true, 'pet hold: ' .. cmd)
end

-- ── #347: zone lists ────────────────────────────────────────────────────────
local LISTS = { burn = 'MobsToBurn', ignore = 'MobsToIgnore' }

local function listed(key, state)
    local raw = Utils.zoneIniGet(state.session.infoFileName, Utils.zoneKey(), key)
    return tostring(raw or ''):lower():find(DUMMY:lower(), 1, true) ~= nil
end

local function zoneLists(state)
    for list, key in pairs(LISTS) do
        send('/kactl list %s add %s', list, DUMMY)
        TH.assert_true(listed(key, state), list .. ': add writes ' .. key)
        send('/kactl list %s remove %s', list, DUMMY)
        TH.assert_false(listed(key, state), list .. ': remove rewrites ' .. key)
    end
end

-- ── run ─────────────────────────────────────────────────────────────────────
-- Lua.Script first: MacroQuest ends a script that has read ${KissAssist} when
-- kissassist stops, which is fine here.
if mq.TLO.Lua.Script('kissassist-lua').Status() ~= 'RUNNING' or mq.parse('${KissAssist}') == 'NULL' then
    printf('\arStart kissassist first, then run this again.')
    return
end
if mq.TLO.Me.CombatState() == 'COMBAT' or (mq.TLO.SpawnCount('xtarhater')() or 0) > 0 then
    printf('\arYou are in combat. Run this again after the fight.')
    return
end

TH.setSuite('live')
local cfg, state = loadConfig()
local wasPaused, wasHold, wasTarget = ka('Paused') == 'TRUE', ka('Hold') == 'TRUE', tonumber(ka('Target')) or 0

local function step(name, fn, ...)
    local ok, err = pcall(fn, ...)
    if not ok then TH.recordError('live: ' .. name, tostring(err)) end
end
step('commands', commands)
if cfg then
    step('aliases', aliases, cfg)
    step('title', title, cfg, state)
    step('pet hold', petHold, cfg)
else
    skip('aliases, title and pet hold: no saved config found for this character')
end
step('lookups', lookups)
step('zone lists', zoneLists, state)

-- Put everything back, also after an error above. The pause goes last.
for list, key in pairs(LISTS) do
    if listed(key, state) then send('/kactl list %s remove %s', list, DUMMY) end
end
send('/kactl target clear')
if wasTarget > 0 then send('/kactl target %d', wasTarget) end
send('/kactl hold %s', wasHold and 'on' or 'off')
send('/kactl pause %s', wasPaused and 'on' or 'off')

TH.printSummary()
