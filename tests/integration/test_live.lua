-- tests/integration/test_live.lua
-- What the unit tests' mock can't show (#471). Run it out of combat before a release,
-- while kissassist is running: /kactl test live
--   commands     MacroQuest runs /kactl, and its parser reads the ${KissAssist} members
--   aliases      the mac's aliases are in MacroQuest.ini (MacCommands on); the
--                delete-list and KissTell ones are gone, /ktdismount stays
--   title        the window title matches WinTitleText
--   stuck gems   CheckStuckGems leaves a normal client alone; the Origin AA and
--                CastingWindow lookups resolve
--   pet hold     the command follows the live Companion's Discipline rank; with a pet
--                and PetHoldOn, it really puts the pet on hold
--   zone lists   /kactl list burn|ignore add then remove a made-up name: the zone's
--                KissAssist_Info.ini key and the live list follow. (Not the pull list:
--                a failed run would leave the zone pulling only the made-up name. A
--                list that had no key is left as 'null'.)
local M = {}

local D = 500  -- ms to let a command take effect

local function readMQIni(mq)
    local f = io.open(mq.configDir .. '/MacroQuest.ini', 'r')
    if not f then return nil end
    local text = f:read('*a')
    f:close()
    return text
end

function M.run(mq, State, TH)
    TH.setSuite('test_live')
    local Aliases = require('modules.control.aliases')
    local Binds   = require('modules.control.binds')
    local Startup = require('modules.control.startup')
    local Cast    = require('modules.cast')
    local Utils   = require('modules.core.utils')

    -- ── commands and the ${KissAssist} TLO ──────────────────────────────────
    local last = mq.TLO.KissAssist.LastResult
    local origPaused, origHold = State.session.paused, State.session.hold
    mq.cmd('/kactl pause on') ; mq.delay(D)
    TH.assert_true(State.session.paused, '/kactl pause on')
    TH.assert_eq(mq.parse('${KissAssist.Paused}'), 'TRUE', '${KissAssist.Paused} TRUE')
    TH.assert_eq(mq.parse('${KissAssist.State}'), 'Paused', '${KissAssist.State} Paused')
    mq.cmd('/kactl pause off') ; mq.delay(D)
    TH.assert_eq(mq.parse('${KissAssist.Paused}'), 'FALSE', '${KissAssist.Paused} FALSE')
    TH.assert_eq(mq.parse('${KissAssist}'), 'Running', '${KissAssist} Running')
    if origPaused then mq.cmd('/kactl pause on') ; mq.delay(D) end
    mq.cmd('/kactl hold on') ; mq.delay(D)
    TH.assert_eq(mq.parse('${KissAssist.Hold}'), 'TRUE', '${KissAssist.Hold} TRUE')
    mq.cmd(origHold and '/kactl hold on' or '/kactl hold off') ; mq.delay(D)
    TH.assert_eq(mq.TLO.KissAssist.Mode(), require('modules.control').mode(), '${KissAssist.Mode}')

    -- The main loop doesn't run during the test, so it never engages the target.
    local c = State.combat
    local origForced, origMine, origAggro = c.forcedTargetID, c.myTargetID, c.aggroTargetID
    local npcID = mq.TLO.NearestSpawn('npc').ID() or 0
    if npcID > 0 then
        mq.cmdf('/kactl target %d', npcID) ; mq.delay(D)
        TH.assert_eq(mq.parse('${KissAssist.Target}'), tostring(npcID), '/kactl target <nearest NPC>')
    end
    mq.cmdf('/kactl target %d', mq.TLO.Me.ID()) ; mq.delay(D)
    TH.assert_true((last() or ''):find('not an NPC', 1, true) ~= nil, '/kactl target <myself>: refused')
    mq.cmd('/kactl target clear') ; mq.delay(D)
    TH.assert_eq(mq.parse('${KissAssist.Target}'), '0', '/kactl target clear')
    c.forcedTargetID, c.myTargetID, c.aggroTargetID = origForced, origMine, origAggro

    -- These print live values. An error inside a bind doesn't reach mq.cmd, so
    -- LastResult has to go from an error to ok.
    for _, cmd in ipairs({ '/kactl check', '/kactl info zone', '/kactl info aggro' }) do
        mq.cmd('/kactl info') ; mq.delay(1000, function() return last() ~= 'ok' end)
        TH.assert_true(last() ~= 'ok', cmd .. ': LastResult starts as an error')
        mq.cmd(cmd) ; mq.delay(10000, function() return last() == 'ok' end)
        TH.assert_eq(last(), 'ok', cmd .. ' finishes')
    end

    -- ── #317 / #324: aliases ────────────────────────────────────────────────
    if Binds.isBound('/togglevariable') then  -- MacCommands on (#455)
        local text = readMQIni(mq)
        TH.assert_not_nil(text, 'aliases: MacroQuest.ini readable')
        local current = Aliases.parse(text)
        local missing, wrong = {}, {}
        for _, a in ipairs(Aliases.LIST) do
            local name, target = a[1], a[2]
            if not Binds.isBound(name) then
                local have = current[name:lower()]
                if not have then
                    missing[#missing + 1] = name
                elseif have:lower() ~= target:lower() then
                    wrong[#wrong + 1] = name .. ' = ' .. have
                end
            end
        end
        TH.assert_eq(#missing, 0, 'aliases: every mac alias exists (missing: ' .. table.concat(missing, ', ') .. ')')
        TH.assert_eq(#wrong, 0, 'aliases: every alias has the mac\'s text (' .. table.concat(wrong, '; ') .. ')')
        local leftover = {}
        for _, name in ipairs(Aliases.DELETES) do
            if current[name:lower()] then leftover[#leftover + 1] = name end
        end
        TH.assert_eq(#leftover, 0, 'aliases: delete list is gone (left: ' .. table.concat(leftover, ', ') .. ')')
        TH.assert_nil(current['/kthail'], 'aliases: /kthail deleted (KissTell won\'t do)')
        TH.assert_eq(current['/ktdismount'], '/echo KTDismount', 'aliases: /ktdismount kept')
        TH.assert_eq(current['/peton'], '/togglevariable PetOn', 'aliases: /peton is the mac alias')
    end

    -- ── #319: window title ──────────────────────────────────────────────────
    local wt = State.misc.winTitleText
    if wt and wt ~= '' and wt:lower() ~= 'null' then
        TH.assert_true(Startup.setWinTitle(), 'title: setWinTitle sets a title')
        mq.delay(D)
        TH.assert_eq(mq.TLO.EverQuest.WinTitle(), mq.parse(wt), 'title: window title = parsed WinTitleText')
    else
        TH.assert_false(Startup.setWinTitle(), 'title: WinTitleText null -> title left alone')
    end

    -- ── #327: CheckStuckGems ────────────────────────────────────────────────
    TH.assert_type(mq.TLO.Window('CastingWindow').Open(), 'boolean', 'stuck gems: CastingWindow lookup works')
    TH.assert_true((mq.TLO.Me.AltAbility('Origin').ID() or 0) > 0, 'stuck gems: Origin AA found by name')
    if (mq.TLO.Me.Casting.ID() or 0) == 0 then
        TH.assert_false(Cast.checkStuckGems(), 'stuck gems: not casting -> nothing done')
    end

    -- ── #328: pet hold type and stopMoving ──────────────────────────────────
    local rank = mq.TLO.Me.AltAbility("Companion's Discipline").Rank()
    TH.assert_type(rank, 'number', 'pet hold: Companion\'s Discipline rank readable')
    local expect = (rank or 0) > 1 and '/pet ghold on' or '/pet hold on'
    TH.assert_eq(Utils.petHoldCommand(), expect, 'pet hold: command follows the live rank')

    if not mq.TLO.Me.Moving() then
        local t0 = os.clock()
        Cast.stopMoving()
        TH.assert_true(os.clock() - t0 < 1, 'stopMoving: returns at once when not moving')
    end

    if (mq.TLO.Me.Pet.ID() or 0) ~= 0 and (State.pet.holdOn or 0) ~= 0 then
        mq.cmd(Utils.petHoldCommand())
        mq.delay(D)
        local onHold = (rank or 0) > 1 and mq.TLO.Pet.GHold() or mq.TLO.Pet.Hold()
        TH.assert_true(onHold == true, 'pet hold: pet is on ' .. ((rank or 0) > 1 and 'ghold' or 'hold'))
    end

    -- ── #347: zone lists ────────────────────────────────────────────────────
    local file, zone = State.session.infoFileName, State.session.zoneName
    TH.assert_true(file ~= '' and zone ~= '', 'zone lists: Info INI and zone section known')
    if file ~= '' and zone ~= '' then
        local DUMMY = 'zz KaTest Mob'
        local function has(raw) return tostring(raw or ''):lower():find(DUMMY:lower(), 1, true) ~= nil end
        local lists = {
            { 'burn',   'MobsToBurn',   function() return State.combat.burnListRaw end },
            { 'ignore', 'MobsToIgnore', function() return State.pull.mobsToIgnore end },
        }
        for _, l in ipairs(lists) do
            local list, key, live = l[1], l[2], l[3]
            mq.cmdf('/kactl list %s add %s', list, DUMMY) ; mq.delay(D)
            TH.assert_true(has(Utils.zoneIniGet(file, zone, key)), list .. ': add writes ' .. key)
            TH.assert_true(has(live()), list .. ': add updates the live list')
            mq.cmdf('/kactl list %s remove %s', list, DUMMY) ; mq.delay(D)
            TH.assert_false(has(Utils.zoneIniGet(file, zone, key)), list .. ': remove rewrites ' .. key)
            TH.assert_false(has(live()), list .. ': remove updates the live list')
        end
    end
end

return M
