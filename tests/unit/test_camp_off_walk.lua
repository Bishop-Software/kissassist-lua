-- tests/unit/test_camp_off_walk.lua
-- #370: turning ReturnToCamp off stops a walk back to camp already under way
-- (the mac's never re-checks). A forced return (forceFlag 1: the puller after
-- a pull, checkForCombat, summon corpse) keeps walking. Covers the pure
-- Movement.campOffStopsWalk, the non-puller nav walk back and the puller's.
local M = {}

-- A walk back from 0,0 to a camp at 100,100 (about 141 away), same zone.
-- Movement.init loads the [General] movement settings from the config
-- defaults, so the camp is set up after it.
local function setup(Movement, role, returnToCamp)
    local state = {
        session  = { role = role, paused = false, hold = false, iAmDead = false },
        combat   = { forcedTargetID = 0, aggroTargetID = '', combatStart = false },
        movement = {},
        pull     = { moveUse = 'nav', maxRadius = 500, pulled = false },
        heal     = { medding = false },
    }
    Movement.init(state)
    local mv = state.movement
    mv.returnToCamp = returnToCamp
    mv.campX, mv.campY, mv.campZ, mv.campZone = 100, 100, 0, 1
    mv.campRadius, mv.campRadiusExceed = 30, 0
    mv.scatterOn, mv.faceMobOn, mv.lookForward = false, 1, 0
    return state
end

local function setWorld(MockMQ, navActive)
    MockMQ.set('TLO.Me.X', 0)
    MockMQ.set('TLO.Me.Y', 0)
    MockMQ.set('TLO.Zone.ID', 1)
    MockMQ.set('TLO.Navigation.Active', navActive)
end

function M.run(TH, MockMQ)
    TH.setSuite('test_camp_off_walk')
    MockMQ.reset()

    local savedCfg = package.loaded['modules.core.config']
    package.loaded['modules.core.config'] = { get = function(_, _, d) return d end }
    package.loaded['modules.movement'] = nil
    local Movement = require('modules.movement')
    local savedDelay = MockMQ.delay

    -- ── the rule ────────────────────────────────────────────────────────────
    TH.assert_true(Movement.campOffStopsWalk(false, 0), 'camp off, not forced: stop')
    TH.assert_true(Movement.campOffStopsWalk(false, nil), 'camp off, no flag given: stop')
    TH.assert_false(Movement.campOffStopsWalk(false, 1), 'camp off, forced return: keep walking')
    TH.assert_false(Movement.campOffStopsWalk(true, 0), 'camp on: keep walking')

    -- ── non-puller nav walk back: camp off mid-walk stops it ────────────────
    MockMQ.reset()
    local state = setup(Movement, 'assist', true)
    setWorld(MockMQ, true)
    -- ReturnToCamp goes off once the walk has started (a command run while it waits)
    ---@diagnostic disable-next-line: duplicate-set-field
    MockMQ.delay = function() state.movement.returnToCamp = false end
    Movement.doWeMove(0, 'test')
    TH.assert_true(MockMQ.cmdMatched('^/squelch /nav locxyz'), 'non-puller: the walk back started')
    TH.assert_true(MockMQ.cmdCalled('/squelch /nav stop'), 'non-puller: camp off stops the nav')
    TH.assert_false(MockMQ.cmdMatched('^/squelch /moveto loc'), 'non-puller: no final moveto approach')

    -- ── forced return: camp off doesn't stop it ─────────────────────────────
    MockMQ.reset()
    state = setup(Movement, 'assist', false)
    local navLeft = 3
    setWorld(MockMQ, function() navLeft = navLeft - 1; return navLeft > 0 end)
    ---@diagnostic disable-next-line: duplicate-set-field
    MockMQ.delay = function() end
    Movement.doWeMove(1, 'test')
    TH.assert_true(MockMQ.cmdMatched('^/squelch /nav locxyz'), 'forced: the walk back started with camp off')
    TH.assert_false(MockMQ.cmdCalled('/squelch /nav stop'), 'forced: the nav is not stopped')
    TH.assert_true(MockMQ.cmdMatched('^/squelch /moveto loc'), 'forced: walks on to the final approach')

    -- ── camp stays on: the walk back finishes as before ─────────────────────
    MockMQ.reset()
    state = setup(Movement, 'assist', true)
    navLeft = 3
    setWorld(MockMQ, function() navLeft = navLeft - 1; return navLeft > 0 end)
    Movement.doWeMove(0, 'test')
    TH.assert_false(MockMQ.cmdCalled('/squelch /nav stop'), 'camp on: the nav is not stopped')
    TH.assert_true(MockMQ.cmdMatched('^/squelch /moveto loc'), 'camp on: walks on to the final approach')

    -- ── puller nav walk back: camp off mid-walk stops it ────────────────────
    MockMQ.reset()
    state = setup(Movement, 'pullertank', true)
    setWorld(MockMQ, true)
    ---@diagnostic disable-next-line: duplicate-set-field
    MockMQ.delay = function() state.movement.returnToCamp = false end
    Movement.doWeMove(0, 'test')
    TH.assert_true(MockMQ.cmdMatched('^/squelch /nav locxyz'), 'puller: the walk back started')
    TH.assert_true(MockMQ.cmdCalled('/squelch /nav stop'), 'puller: camp off stops the nav')
    TH.assert_false(MockMQ.cmdMatched('^/squelch /moveto loc'), 'puller: no final moveto approach')

    MockMQ.delay = savedDelay
    package.loaded['modules.core.config'] = savedCfg
    package.loaded['modules.movement'] = nil
end

return M
