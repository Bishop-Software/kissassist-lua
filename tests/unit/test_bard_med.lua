-- tests/unit/test_bard_med.lua
-- A bard meds (mac:3917-3926): Heal.doWeMed doesn't wait on a bard's song as
-- it does on a cast, stops the medley and sits; Bard.doBardStuff leaves the
-- OOC medley off while medding and starts it again once the med is done.
local M = {}

local function stubConfig()
    local RealConfig = require('modules.config')
    package.loaded['modules.config'] = {
        parseCondArray = RealConfig.parseCondArray,
        get = function(_, _, default) return default end,
        findMQCharIni = function() return nil, nil end,
    }
end

local function healPart(TH, MockMQ)
    MockMQ.reset()
    stubConfig()
    local stops = 0
    package.loaded['modules.bard'] = { stopMedley = function() stops = stops + 1 end }
    package.loaded['modules.healing'] = nil
    local Heal = require('modules.healing')

    MockMQ.set('TLO.Me.Class.ShortName', 'BRD')
    local state = {
        session = { mainAssist = '', iAmABard = true, role = 'assist' },
        combat  = { aggroTargetID = '', xTSlot = 1, xSlotTotal = 20 },
        cast    = { castReturn = '' },
        pet     = { on = false },
        pull    = { pauseHold = false },
        heal = {
            healsArray = {}, groupHealArray = {}, groupHealTimers = {},
            autoRezOn = 0, autoRezArray = {}, curesArray = {},
            singleHealPoint = 0, singleHealPointMA = 0, singleHealPointRange = 0,
        },
    }
    Heal.init(state, { debug = function() end }, {}, {}, {}, {})
    local h = state.heal
    TH.assert_eq(h.medStat, 'Mana', 'bard meds on mana')

    -- An OOC song is playing: Casting.ID set and the casting window open.
    local mana, sitting = 10, false
    MockMQ.set('TLO.Me.PctMana', function() return mana end)
    MockMQ.set('TLO.Me.PctHPs', 100)
    MockMQ.set('TLO.Me.Sitting', function() return sitting end)
    MockMQ.set('TLO.Me.BardSongPlaying', true)
    MockMQ.set('TLO.Me.Casting.ID', 1234)
    MockMQ.set('TLO.Window', function() return { Open = function() return true end } end)

    Heal.doWeMed()
    TH.assert_true(h.medding, 'bard singing below MedStart: medding')
    TH.assert_eq(stops, 1, 'bard: medley stopped before sitting')
    TH.assert_true(MockMQ.cmdCalled('/sit'), 'bard: sits to med')

    -- A song starts again mid-med (stood up by it): stop it and sit again.
    mana = 50
    Heal.doWeMed()
    TH.assert_true(h.medding, 'bard under MedStop: still medding')
    TH.assert_eq(stops, 2, 'bard: a song started mid-med is stopped again')

    -- Seated and quiet: nothing to stop.
    sitting = true
    MockMQ.set('TLO.Me.BardSongPlaying', false)
    MockMQ.set('TLO.Me.Casting.ID', 0)
    MockMQ.set('TLO.Window', function() return { Open = function() return false end } end)
    Heal.doWeMed()
    TH.assert_eq(stops, 2, 'bard seated, no song: medley left alone')

    -- At MedStop: done medding, stands.
    mana = 100
    Heal.doWeMed()
    TH.assert_false(h.medding, 'bard at MedStop: done medding')
    TH.assert_true(MockMQ.cmdCalled('/stand'), 'bard at MedStop: stands')

    -- A non-bard mid-cast still waits for the cast (no med started).
    h.medding = false
    state.session.iAmABard = false
    mana, sitting = 10, false
    MockMQ.set('TLO.Me.BardSongPlaying', true)
    MockMQ.set('TLO.Me.Casting.ID', 1234)
    Heal.doWeMed()
    TH.assert_false(h.medding, 'non-bard casting: waits, no med')
    TH.assert_eq(stops, 2, 'non-bard: medley untouched')

    package.loaded['modules.healing'] = nil
    package.loaded['modules.bard']    = nil
    package.loaded['modules.config']  = nil
end

local function bardPart(TH, MockMQ)
    MockMQ.reset()
    stubConfig()
    package.loaded['modules.bard'] = nil
    local Bard = require('modules.bard')

    local active = false
    MockMQ.set('TLO.Plugin', function() return function() return 'MQ2Medley' end end)
    MockMQ.set('TLO.Medley.Active', function() return active end)
    MockMQ.set('TLO.Medley.Medley', '')
    MockMQ.set('TLO.Me.BardSongPlaying', false)
    MockMQ.set('TLO.Me.Casting.ID', 0)
    MockMQ.set('TLO.Me.Invis', false)

    local state = {
        session = { iAmABard = true },
        combat  = { combatStart = false, aggroTargetID = '' },
        heal    = { medding = true },
        bard    = {},
    }
    Bard.init(state, { debug = function() end })
    state.bard.twistOn = true  -- OOC medley on

    Bard.doBardStuff()
    TH.assert_false(MockMQ.cmdCalled('/medley ooc'), 'medding: OOC medley not started')
    TH.assert_false(state.bard.twisting, 'medding: not twisting')

    state.heal.medding = false
    Bard.doBardStuff()
    TH.assert_true(MockMQ.cmdCalled('/medley ooc'), 'med done: OOC medley starts again')
    TH.assert_true(state.bard.twisting, 'med done: twisting')

    package.loaded['modules.bard']   = nil
    package.loaded['modules.config'] = nil
end

function M.run(TH, MockMQ)
    TH.setSuite('test_bard_med')
    healPart(TH, MockMQ)
    bardPart(TH, MockMQ)
end

return M
