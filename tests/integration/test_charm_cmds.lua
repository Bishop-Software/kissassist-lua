-- tests/integration/test_charm_cmds.lua
-- Integration tests for the charm system at runtime.
-- Run in-game while kissassist is running: /kactl test charm_cmds
-- The run is started by the main loop, so /kactl commands take effect here.
local M = {}

local D = 50  -- ms after each mq.cmd() for the deferred bind to run

function M.run(mq, State, TH)
    TH.setSuite('test_charm_cmds')

    -- -----------------------------------------------------------------------
    -- Charm state sub-table exists and is accessible on the live instance
    -- -----------------------------------------------------------------------

    TH.assert_eq(type(State.charm),            'table',   'State.charm sub-table exists')
    TH.assert_eq(type(State.charm.on),         'boolean', 'charm.on is boolean')
    TH.assert_eq(type(State.charm.keep),       'boolean', 'charm.keep is boolean')
    TH.assert_eq(type(State.charm.petId),      'number',  'charm.petId is number')
    TH.assert_eq(type(State.charm.petZone),    'string',  'charm.petZone is string')
    TH.assert_eq(type(State.charm.slotTimers), 'table',   'charm.slotTimers is table')
    TH.assert_eq(type(State.charm.immuneList), 'string',  'charm.immuneList is string')

    -- charmArray: 50 slots, each initialised to {0, 0, 'NULL'}
    TH.assert_eq(type(State.arrays.charmArray), 'table', 'charmArray exists')
    TH.assert_eq(#State.arrays.charmArray, 50, 'charmArray has 50 slots')
    TH.assert_eq(State.arrays.charmArray[1][1], 0,      'charmArray[1].id = 0 (init)')
    TH.assert_eq(State.arrays.charmArray[1][3], 'NULL', 'charmArray[1].name = NULL (init)')

    -- iAmACharmClass matches the character's actual class
    local cls = (mq.TLO.Me.Class.ShortName() or ''):upper()
    local charmClasses = { DRU = true, ENC = true, NEC = true, BRD = true }
    local expected = charmClasses[cls] == true
    TH.assert_eq(State.session.iAmACharmClass, expected,
        'iAmACharmClass correct for class=' .. cls)

    -- -----------------------------------------------------------------------
    -- /kactl charm on|off and keep on|off (not saved); refused on other classes
    -- -----------------------------------------------------------------------
    local last = mq.TLO.KissAssist.LastResult
    local origOn, origKeep = State.charm.on, State.charm.keep

    if expected then
        for _, v in ipairs({ { 'charm', 'on' }, { 'charm keep', 'keep' } }) do
            local orig = State.charm[v[2]]
            mq.cmdf('/kactl %s %s', v[1], orig and 'off' or 'on') ; mq.delay(D)
            TH.assert_eq(State.charm[v[2]], not orig, '/kactl ' .. v[1] .. ' changes it')
            mq.cmdf('/kactl %s %s', v[1], orig and 'on' or 'off') ; mq.delay(D)
            TH.assert_eq(State.charm[v[2]], orig, '/kactl ' .. v[1] .. ' changes it back')
        end
    else
        mq.cmd('/kactl charm on') ; mq.delay(D)
        TH.assert_true((last() or ''):find('^error:') ~= nil, '/kactl charm on: refused, not a charm class')
        TH.assert_eq(State.charm.on, origOn, '/kactl charm on: nothing changed')
    end
    State.charm.on, State.charm.keep = origOn, origKeep

    -- -----------------------------------------------------------------------
    -- /kactl charm reset forgets the kept charm pet
    -- -----------------------------------------------------------------------
    local origPetId, origPetZone = State.charm.petId, State.charm.petZone
    State.charm.petId, State.charm.petZone = 99999, 'crushbone'
    mq.cmd('/kactl charm reset') ; mq.delay(D)
    TH.assert_eq(State.charm.petId,   0,  '/kactl charm reset: petId cleared')
    TH.assert_eq(State.charm.petZone, '', '/kactl charm reset: petZone cleared')
    State.charm.petId, State.charm.petZone = origPetId, origPetZone
end

return M
