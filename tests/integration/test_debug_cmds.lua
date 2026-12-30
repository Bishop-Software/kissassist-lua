-- tests/integration/test_debug_cmds.lua
-- Integration tests for /debug, /kactl debug, /kactl check and /kactl info.
-- Covers test plan section S2.1.x.
--
-- Run in-game while kissassist is running: /kactl test debug_cmds
local M = {}

local D = 50  -- ms delay after each mq.cmd() to let the deferred bind execute

function M.run(mq, State, TH)
    TH.setSuite('test_debug_cmds')

    -- Snapshot original debug state so we restore it afterward.
    local origGeneral = State.debug.general
    local origCombat  = State.debug.combat
    local origAll     = State.debug.all

    -- /debug with no area: the mac command only (MacCommands on, #455)
    State.debug.general, State.debug.combat = false, false
    if require('modules.control.binds').isBound('/debug') then
        -- /debug on → sets general flag only (asOnOff path; field='general', onoff=true)
        mq.cmd('/debug on') ; mq.delay(D)
        TH.assert_true(State.debug.general,  '/debug on → debug.general=true')
        TH.assert_false(State.debug.combat,  '/debug on → debug.combat unchanged (false)')

        -- /debug off → clears general flag
        mq.cmd('/debug off') ; mq.delay(D)
        TH.assert_false(State.debug.general, '/debug off → debug.general=false')
    end

    -- /kactl debug combat on → category-specific enable
    mq.cmd('/kactl debug combat on') ; mq.delay(D)
    TH.assert_true(State.debug.combat,   '/kactl debug combat on → debug.combat=true')
    TH.assert_false(State.debug.general, '/kactl debug combat on → debug.general unchanged')

    -- /kactl debug combat off → category-specific disable
    mq.cmd('/kactl debug combat off') ; mq.delay(D)
    TH.assert_false(State.debug.combat,  '/kactl debug combat off → debug.combat=false')

    -- /kactl debug all on → all non-logging flags set to true
    mq.cmd('/kactl debug all on') ; mq.delay(D)
    TH.assert_true(State.debug.all,      '/kactl debug all on → debug.all=true')
    TH.assert_true(State.debug.general,  '/kactl debug all on → debug.general=true')
    TH.assert_true(State.debug.combat,   '/kactl debug all on → debug.combat=true')
    TH.assert_true(State.debug.heals,    '/kactl debug all on → debug.heals=true')
    TH.assert_false(State.debug.logging, '/kactl debug all on → debug.logging unchanged')

    -- /kactl debug all off → all non-logging flags cleared
    mq.cmd('/kactl debug all off') ; mq.delay(D)
    TH.assert_false(State.debug.all,     '/kactl debug all off → debug.all=false')
    TH.assert_false(State.debug.general, '/kactl debug all off → debug.general=false')
    TH.assert_false(State.debug.combat,  '/kactl debug all off → debug.combat=false')

    -- /kactl check and /kactl info finish: LastResult goes from an error to ok. (An error
    -- inside a bind doesn't reach mq.cmd, so wrapping the command in pcall shows nothing.)
    local function finishes(cmd)
        local last = mq.TLO.KissAssist.LastResult
        mq.cmd('/kactl info') ; mq.delay(1000, function() return last() ~= 'ok' end)
        TH.assert_true(last() ~= 'ok', cmd .. ': LastResult starts as an error')
        mq.cmd(cmd) ; mq.delay(10000, function() return last() == 'ok' end)
        TH.assert_eq(last(), 'ok', cmd .. ' finishes')
    end
    finishes('/kactl check')
    finishes('/kactl info zone')
    finishes('/kactl info aggro')

    -- Restore original state
    State.debug.general = origGeneral
    State.debug.combat  = origCombat
    State.debug.all     = origAll
end

return M
