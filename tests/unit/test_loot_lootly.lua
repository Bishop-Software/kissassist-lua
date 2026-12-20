-- tests/unit/test_loot_lootly.lua
-- #391: the Lootly bridge in modules/loot.lua. Starts Lootly with LootOn, pauses
-- it in combat, sends a command only when the setting changes and only while
-- the script is running, sends the setting again after Lootly restarts, and
-- leaves it on when kissassist stops.
local M = {}

function M.run(TH, MockMQ)
    TH.setSuite('test_loot_lootly')
    MockMQ.reset()
    local Loot = require('modules.loot')

    local installed, running = true, false
    Loot.isInstalled = function() return installed end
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
end

return M
