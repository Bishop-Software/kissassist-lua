-- tests/unit/test_camp_cleared_walk.lua
-- Break Camp clears the camp spot to 0,0,0. It runs from mq.doevents(), which doWeMove
-- calls itself, so the spot can go after a walk has checked for it. No walk, forced or
-- not, may head for 0,0,0. Also: "too far away" never starts a walk to camp, and a
-- manual character isn't walked back while the game says it's in combat.
---@diagnostic disable: duplicate-set-field
local M = {}

-- A camp at 100,100 with the character at 300,300, same zone.
local function setup(Movement, MockMQ, role, returnToCamp)
    MockMQ.reset()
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
    mv.campX, mv.campY, mv.campZ, mv.campZone = 100, 100, 5, 1
    mv.campRadius, mv.campRadiusExceed = 30, 0
    mv.scatterOn, mv.faceMobOn, mv.lookForward = false, 1, 0
    MockMQ.set('TLO.Me.X', 300)
    MockMQ.set('TLO.Me.Y', 300)
    MockMQ.set('TLO.Zone.ID', 1)
    MockMQ.set('TLO.Me.CombatState', 'ACTIVE')
    -- The nav ends by itself after a while, so a walk that isn't stopped fails the test
    -- instead of running until its 30 s timeout.
    local navLeft = 40
    MockMQ.set('TLO.Navigation.Active', function() navLeft = navLeft - 1; return navLeft > 0 end)
    return state
end

-- What Break Camp does (Control.setMode manual clear): off, and the spot zeroed.
local function breakCamp(state)
    local mv = state.movement
    mv.returnToCamp = false
    mv.campX, mv.campY, mv.campZ = 0, 0, 0
end

function M.run(TH, MockMQ)
    TH.setSuite('test_camp_cleared_walk')
    MockMQ.reset()

    local savedCfg = package.loaded['modules.core.config']
    package.loaded['modules.core.config'] = { get = function(_, _, d) return d end }
    package.loaded['modules.movement'] = nil
    local Movement = require('modules.movement')
    local savedDelay, savedEvents = MockMQ.delay, MockMQ.doevents
    local ZERO = '0%.000000 0%.000000'

    -- ── Break Camp waiting when a walk starts: no walk at all ───────────────
    for _, role in ipairs({ 'manual', 'tank', 'pullertank' }) do
        for _, force in ipairs({ 0, 1 }) do
            local state = setup(Movement, MockMQ, role, true)
            MockMQ.delay = function() end
            MockMQ.doevents = function() breakCamp(state) end
            Movement.doWeMove(force, 'test')
            local tag = role .. ' force=' .. force
            TH.assert_false(MockMQ.cmdMatched('^/squelch /nav locxyz'), tag .. ': break camp first: no nav')
            TH.assert_false(MockMQ.cmdMatched('^/squelch /moveto loc'), tag .. ': break camp first: no moveto')
        end
    end

    -- ── Break Camp mid-walk stops it, even a forced one ─────────────────────
    for _, role in ipairs({ 'tank', 'pullertank' }) do
        local state = setup(Movement, MockMQ, role, true)
        MockMQ.doevents = function() end
        MockMQ.delay = function() breakCamp(state) end
        Movement.doWeMove(1, 'test')
        TH.assert_true(MockMQ.cmdMatched('^/squelch /nav locxyz 100'), role .. ': forced walk to camp started')
        TH.assert_true(MockMQ.cmdCalled('/squelch /nav stop'), role .. ': break camp stops a forced walk')
        TH.assert_false(MockMQ.cmdMatched(ZERO), role .. ': nothing heads for 0,0')
        TH.assert_false(MockMQ.cmdMatched('^/squelch /moveto loc'), role .. ': no final approach')
    end

    -- ── manual: no walk back while the game says combat ─────────────────────
    MockMQ.doevents = function() end
    local navLeft
    local function navRuns() navLeft = navLeft - 1; return navLeft > 0 end
    local function walks(role, combatState, force)
        setup(Movement, MockMQ, role, true)
        navLeft = 3
        MockMQ.set('TLO.Navigation.Active', navRuns)
        MockMQ.set('TLO.Me.CombatState', combatState)
        MockMQ.delay = function() end
        Movement.doWeMove(force, 'test')
        return MockMQ.cmdMatched('^/squelch /nav locxyz')
    end
    TH.assert_false(walks('manual', 'COMBAT', 0), 'manual in combat: not walked back')
    TH.assert_true(walks('manual', 'COOLDOWN', 0), 'manual after a fight: walked back')
    TH.assert_true(walks('manual', 'ACTIVE', 0), 'manual out of combat: walked back')
    TH.assert_true(walks('assist', 'COMBAT', 0), 'other roles: unchanged (their own combat checks apply)')

    -- ── When the main loop may start the walk ───────────────────────────────
    local function ready(role, change)
        local state = setup(Movement, MockMQ, role, true)
        state.combat.mobCount = 0
        for k, v in pairs(change or {}) do state.combat[k] = v end
        return Movement.readyForCamp()
    end
    for _, role in ipairs({ 'manual', 'assist' }) do
        TH.assert_true(ready(role), role .. ': no fight: may walk back')
        TH.assert_true(ready(role, { aggroTargetID = 0 }), role .. ': aggro target 0 counts as none')
        TH.assert_false(ready(role, { combatStart = true }), role .. ': fighting: stays')
    end
    TH.assert_false(ready('assist', { mobCount = 1 }), 'assist: mob in camp: stays')
    TH.assert_false(ready('assist', { aggroTargetID = '77' }), 'assist: aggro target: stays')
    TH.assert_true(ready('manual', { mobCount = 1 }), 'manual: an old mob count does not hold it')
    TH.assert_true(ready('manual', { aggroTargetID = '77' }), 'manual: an old /kactl target does not hold it')
    setup(Movement, MockMQ, 'manual', false)
    TH.assert_false(Movement.readyForCamp(), 'ReturnToCamp off: stays')

    -- ── walkingToCamp (the status line's RETURNING) is on only during a walk ─
    for _, role in ipairs({ 'manual', 'pullertank' }) do
        local state = setup(Movement, MockMQ, role, true)
        local seen = false
        MockMQ.delay = function() seen = seen or state.movement.walkingToCamp end
        Movement.doWeMove(0, 'test')
        TH.assert_true(seen, role .. ': walkingToCamp on during the walk')
        TH.assert_false(state.movement.walkingToCamp, role .. ': off once the walk ends')

        state = setup(Movement, MockMQ, role, true)
        MockMQ.delay = function() breakCamp(state) end
        Movement.doWeMove(0, 'test')
        TH.assert_false(state.movement.walkingToCamp, role .. ': off when Break Camp stops the walk')
    end
    MockMQ.delay = function() end
    local held = setup(Movement, MockMQ, 'manual', true)
    held.session.hold = true
    Movement.doWeMove(0, 'test')
    TH.assert_false(held.movement.walkingToCamp, 'on hold, away from camp: not walking')

    -- ── "too far away" doesn't start a walk to camp (the mac's doesn't) ─────
    MockMQ.reset()
    MockMQ.delay, MockMQ.doevents = savedDelay, savedEvents
    local mq = require('mq')
    local Events = require('modules.control.events')
    local realEvent, handlers = mq.event, {}
    mq.event = function(name, _, cb) handlers[name] = cb end
    local est = {
        session  = { role = 'manual' }, combat = { combatStart = false },
        movement = { dontMoveMe = true }, pull = {},
    }
    local walked = 0
    Events.register(est, { debug = function() end }, { doWeMove = function() walked = walked + 1 end }, {}, nil)
    mq.event = realEvent
    local tooFar = 0
    for name, cb in pairs(handlers) do
        if name:find('TooFar') then tooFar = tooFar + 1; cb() end
    end
    TH.assert_true(tooFar > 0, 'too far: the event is registered')
    TH.assert_eq(walked, 0, 'too far: no walk to camp')
    TH.assert_true(est.pull.tooFar, 'too far: still noted for the puller')

    package.loaded['modules.core.config'] = savedCfg
    package.loaded['modules.movement'] = nil
end

return M
