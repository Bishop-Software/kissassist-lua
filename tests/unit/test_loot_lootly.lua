-- tests/unit/test_loot_lootly.lua
-- #391: the Lootly bridge in modules/loot.lua. Starts Lootly with LootOn, pauses
-- it in combat, sends a command only when the setting changes and only while
-- the script is running, sends the setting again after Lootly restarts, and
-- leaves it on when kissassist stops. LootWith picks the looter: lootly by
-- default, any case; an unknown name turns loot off with one warning. A live
-- LootWith switch stops the old looter if kissassist started it (#403), else
-- hands it back and warns that it is still running.
local M = {}

function M.run(TH, MockMQ)
    TH.setSuite('test_loot_lootly')
    MockMQ.reset()
    local Loot = require('modules.loot')

    local installed, running = true, false
    ---@diagnostic disable-next-line: duplicate-set-field
    Loot.isInstalled = function() return installed end
    ---@diagnostic disable-next-line: duplicate-set-field
    Loot.isRunning   = function() return running end

    local state
    local function fresh(lootOn)
        MockMQ.reset()
        installed, running = true, false
        state = { loot = { on = lootOn }, combat = { combatStart = false } }
        Loot.init(state)
    end
    local function cmds() return MockMQ.calls() end
    local function count() return #MockMQ.calls() end

    -- ── starting Lootly ──────────────────────────────────────────────────────
    fresh(1)
    Loot.tick()
    TH.assert_true(MockMQ.cmdCalled('/lua run lootly'), 'start: LootOn=1, not running -> /lua run lootly')
    Loot.tick()
    TH.assert_eq(count(), 1, 'start: not sent again while it is still starting (or exited)')

    fresh(1)
    installed = false
    Loot.tick()
    TH.assert_eq(count(), 0, 'not installed: nothing sent')

    fresh(0)
    Loot.tick()
    TH.assert_eq(count(), 0, 'LootOn=0: Lootly is not started')
    running = true
    Loot.tick()
    TH.assert_eq(count(), 0, 'LootOn=0 all session: a Lootly run by hand is left alone')

    -- ── combat pause ─────────────────────────────────────────────────────────
    fresh(1)
    running = true
    Loot.tick()
    TH.assert_eq(cmds()[1], '/squelch /lootly on', 'running: current setting sent once')
    Loot.tick()
    TH.assert_eq(count(), 1, 'running: the same setting is not sent twice')
    state.combat.combatStart = true
    Loot.tick()
    TH.assert_eq(cmds()[2], '/squelch /lootly off', 'combat starts -> /lootly off')
    Loot.tick()
    TH.assert_eq(count(), 2, 'in combat: off not sent twice')
    state.combat.combatStart = false
    Loot.tick()
    TH.assert_eq(cmds()[3], '/squelch /lootly on', 'combat ends -> /lootly on')

    -- ── not running: no commands ─────────────────────────────────────────────
    fresh(1)
    running = true
    Loot.tick()
    running = false  -- stopped by hand, crashed, or exited without MQ2DanNet
    state.combat.combatStart = true
    Loot.tick()
    TH.assert_eq(count(), 1, 'stopped: no /lootly command and not started again')
    TH.assert_false(MockMQ.cmdMatched('lootly off'), 'stopped: off not sent')

    -- ── LootOn toggle ────────────────────────────────────────────────────────
    fresh(1)
    running = true
    Loot.tick()
    state.loot.on = 0
    Loot.tick()
    TH.assert_eq(cmds()[2], '/squelch /lootly off', 'LootOn turned off -> /lootly off')
    TH.assert_false(MockMQ.cmdMatched('/lua stop'), 'LootOn off: script is not stopped')
    state.loot.on = 1
    Loot.tick()
    TH.assert_eq(cmds()[3], '/squelch /lootly on', 'LootOn turned back on -> /lootly on')

    fresh(1)
    Loot.tick()            -- /lua run lootly, which exits (no MQ2DanNet)
    state.loot.on = 0
    Loot.tick()
    state.loot.on = 1
    Loot.tick()
    TH.assert_eq(cmds()[2], '/lua run lootly', 'LootOn turned on again -> one more start attempt')

    -- ── Lootly restarted mid-fight ───────────────────────────────────────────
    fresh(1)
    running = true
    state.combat.combatStart = true
    Loot.tick()
    TH.assert_eq(cmds()[1], '/squelch /lootly off', 'restart: off sent in combat')
    running = false
    Loot.tick()
    running = true         -- restarted: Lootly is switched on again
    Loot.tick()
    TH.assert_eq(cmds()[2], '/squelch /lootly off', 'restart in combat: off sent again')

    -- ── shutdown ─────────────────────────────────────────────────────────────
    fresh(1)
    running = true
    state.combat.combatStart = true
    Loot.tick()
    Loot.shutdown()
    TH.assert_eq(cmds()[2], '/squelch /lootly on', 'shutdown while paused -> /lootly on')

    fresh(1)
    running = true
    Loot.tick()
    Loot.shutdown()
    TH.assert_eq(count(), 1, 'shutdown while on: nothing more sent')

    fresh(1)
    running = true
    state.combat.combatStart = true
    Loot.tick()
    running = false
    Loot.shutdown()
    TH.assert_eq(count(), 1, 'shutdown with Lootly gone: nothing sent')

    fresh(0)
    running = true
    Loot.shutdown()
    TH.assert_eq(count(), 0, 'shutdown, LootOn never on: nothing sent')

    -- ── fight() hook ─────────────────────────────────────────────────────────
    local Combat = require('modules.combat')
    fresh(1)
    running = true
    Loot.tick()
    Combat.setLoot(Loot)
    state.combat.combatStart = true
    Combat.combatStarted()
    TH.assert_eq(cmds()[2], '/squelch /lootly off', 'Combat.combatStarted pauses Lootly')
    Combat.setLoot(nil)

    -- ── LootWith ─────────────────────────────────────────────────────────────
    local realPrintf = printf
    local printed = {}
    printf = function(fmt, ...) printed[#printed + 1] = string.format(fmt, ...) end  -- luacheck: ignore 121

    MockMQ.reset()
    installed, running = true, false
    state = { loot = { on = 1 }, combat = { combatStart = false } }
    Loot.init(state, 'LOOTLY')
    TH.assert_eq(Loot.providerName(), 'Lootly', 'LootWith=LOOTLY: case ignored')
    Loot.tick()
    TH.assert_true(MockMQ.cmdCalled('/lua run lootly'), 'LootWith=LOOTLY: Lootly started')
    TH.assert_eq(#printed, 0, 'LootWith=LOOTLY: no warning')

    MockMQ.reset()
    Loot.init(state, 'nosuchlooter')
    TH.assert_eq(#printed, 1, 'unknown LootWith: one warning')
    TH.assert_true((printed[1] or ''):find('nosuchlooter', 1, true) ~= nil, 'unknown LootWith: warning names it')
    TH.assert_eq(Loot.providerName(), nil, 'unknown LootWith: no provider')
    running = true
    Loot.tick()
    state.combat.combatStart = true
    Loot.tick()
    Loot.shutdown()
    TH.assert_eq(count(), 0, 'unknown LootWith: nothing sent')

    printf = realPrintf  -- luacheck: ignore 121

    -- ── MQ2LootManager (plugin provider) ─────────────────────────────────────
    MockMQ.reset()
    installed, running = true, false
    state = { loot = { on = 1 }, combat = { combatStart = false } }
    Loot.init(state, 'MQ2LootManager')
    TH.assert_eq(Loot.providerName(), 'MQ2LootManager', 'LootWith=MQ2LootManager selects it')
    Loot.tick()
    TH.assert_eq(cmds()[1], '/squelch /plugin MQ2LootManager load', 'LootManager: not loaded -> /plugin load')
    running = true
    Loot.tick()
    TH.assert_eq(cmds()[2], '/squelch /lootmanager pause off', 'LootManager: loaded -> unpaused')
    state.combat.combatStart = true
    Loot.tick()
    TH.assert_eq(cmds()[3], '/squelch /lootmanager pause on', 'LootManager: combat -> paused')
    Loot.shutdown()
    TH.assert_eq(cmds()[4], '/squelch /lootmanager pause off', 'LootManager: shutdown while paused -> unpaused')

    -- ── live switch (LootWith from the GUI or /kactl set) ────────────────────
    printed = {}
    printf = function(fmt, ...) printed[#printed + 1] = string.format(fmt, ...) end  -- luacheck: ignore 121

    -- started by hand (already running when LootOn turned on): handed back, warned
    fresh(1)
    running = true
    state.combat.combatStart = true
    Loot.tick()
    TH.assert_eq(cmds()[1], '/squelch /lootly off', 'switch: Lootly paused in the fight')
    TH.assert_eq(Loot.setProvider('bogus'), nil, 'switch: unknown name -> nil')
    TH.assert_eq(Loot.providerKey(), 'lootly', 'switch: unknown name keeps the looter')
    TH.assert_eq(Loot.setProvider('lootly'), 'lootly', 'switch: same looter -> its key')
    TH.assert_eq(count(), 1, 'switch: unknown or same name sends nothing')
    TH.assert_eq(Loot.setProvider('MQ2LootManager'), 'mq2lootmanager', 'switch: returns the new key')
    TH.assert_eq(cmds()[2], '/squelch /lootly on', 'switch by hand: old looter handed back (resumed)')
    TH.assert_false(MockMQ.cmdMatched('/lua stop'), 'switch by hand: old looter not stopped')
    TH.assert_eq(#printed, 1, 'switch by hand: one warning')
    TH.assert_true((printed[1] or ''):find('Lootly', 1, true) ~= nil, 'switch by hand: warning names the old looter')
    TH.assert_eq(Loot.providerName(), 'MQ2LootManager', 'switch: new looter selected')
    Loot.tick()
    TH.assert_eq(cmds()[3], '/squelch /lootmanager pause on', 'switch: new looter gets the current setting')

    -- started by kissassist: stopped, not resumed, no warning (#403)
    printed = {}
    fresh(1)
    Loot.tick()            -- /lua run lootly
    running = true
    state.combat.combatStart = true
    Loot.tick()            -- /lootly off
    Loot.setProvider('mq2lootmanager')
    TH.assert_eq(cmds()[3], '/lua stop lootly', 'switch ours: old Lootly stopped')
    TH.assert_eq(count(), 3, 'switch ours: not resumed before stopping')
    TH.assert_eq(#printed, 0, 'switch ours: no warning')

    fresh(1)
    Loot.init(state, 'mq2lootmanager')
    Loot.tick()            -- /plugin load
    running = true
    Loot.tick()            -- pause off
    Loot.setProvider('lootly')
    TH.assert_eq(cmds()[3], '/squelch /plugin MQ2LootManager unload', 'switch ours: old plugin unloaded')

    -- ours, but it stopped since: nothing to stop
    fresh(1)
    Loot.tick()
    running = true
    Loot.tick()
    running = false
    Loot.tick()
    Loot.setProvider('mq2lootmanager')
    TH.assert_eq(count(), 2, 'switch, ours but gone: nothing sent')
    TH.assert_eq(#printed, 0, 'switch, ours but gone: no warning')

    -- ours stopped, then run again by hand: now the user's
    fresh(1)
    Loot.tick()
    running = true
    Loot.tick()
    running = false
    Loot.tick()
    running = true         -- restarted by hand
    Loot.tick()
    Loot.setProvider('mq2lootmanager')
    TH.assert_false(MockMQ.cmdMatched('/lua stop'), 'switch, restarted by hand: not stopped')
    TH.assert_eq(#printed, 1, 'switch, restarted by hand: warned')

    -- LootOn never on: a looter run by hand is not touched, only warned about
    printed = {}
    fresh(0)
    running = true
    Loot.tick()
    Loot.setProvider('mq2lootmanager')
    TH.assert_eq(count(), 0, 'switch, LootOn never on: nothing sent')
    TH.assert_eq(#printed, 1, 'switch, LootOn never on: warned')

    printf = realPrintf  -- luacheck: ignore 121

    fresh(1)
    running = false
    Loot.tick()
    Loot.setProvider('mq2lootmanager')
    Loot.tick()
    TH.assert_eq(cmds()[2], '/squelch /plugin MQ2LootManager load', 'switch: new looter started with LootOn on')

    -- ── status and lists (GUI) ───────────────────────────────────────────────
    fresh(1)
    running = true
    Loot.tick()
    local status = Loot.status()
    TH.assert_true(status ~= nil, 'status: set with a looter selected')
    local st = status or {}
    TH.assert_true(st.installed and st.running and st.managed, 'status: installed, running, managed')
    TH.assert_eq(st.sent, 'on', 'status: sent on')
    local keys = Loot.providerKeys()
    TH.assert_eq(table.concat(keys, ','), 'lootly,mq2lootmanager', 'providerKeys: sorted')
    TH.assert_eq(Loot.providerName('mq2lootmanager'), 'MQ2LootManager', 'providerName(key)')
    TH.assert_true(Loot.providerDesc('lootly') ~= '', 'providerDesc: set')

    -- the plugin checks themselves (Loot.isInstalled/isRunning are stubbed above)
    local LM = require('modules.loot.mq2lootmanager')
    MockMQ.reset()
    local asked
    MockMQ.set('TLO.Plugin', function(name)
        asked = name
        return { IsLoaded = function() return true end }
    end)
    TH.assert_true(LM.isRunning(), 'plugin isRunning: Plugin(...).IsLoaded() true')
    TH.assert_eq(asked, 'MQ2LootManager', 'plugin isRunning: asks for the right plugin')
    MockMQ.set('TLO.Plugin', function() return { IsLoaded = function() return false end } end)
    TH.assert_false(LM.isRunning(), 'plugin isRunning: not loaded')
    MockMQ.set('TLO.MacroQuest.Path', function() return function() return nil end end)
    TH.assert_false(LM.isInstalled(), 'plugin isInstalled: no plugins path -> false')
end

return M
