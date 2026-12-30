-- tests/unit/test_bard_med.lua
-- A bard meds (mac:3917-3926): Heal.doWeMed doesn't wait on a bard's song as
-- it does on a cast, stops the medley and sits; Bard.doBardStuff leaves the
-- OOC medley off while medding and starts it again once the med is done.
-- With a MedMedley set (mac TwistMed, #387) it sings instead: one song seated,
-- two or more standing.
local M = {}

local function clearCalls(MockMQ)
    local calls = MockMQ.calls()
    for i = #calls, 1, -1 do calls[i] = nil end
end

local function stubConfig()
    local RealConfig = require('modules.core.config')
    package.loaded['modules.core.config'] = {
        parseCondArray = RealConfig.parseCondArray,
        get = function(_, _, default) return default end,
        findMQCharIni = function() return nil, nil end,
    }
end

local function healPart(TH, MockMQ)
    MockMQ.reset()
    stubConfig()
    local stops = 0
    local sing, ends = nil, 0  -- singMed's answer; endMed calls
    package.loaded['modules.bard'] = {
        stopMedley = function() stops = stops + 1 end,
        singMed    = function() return sing end,
        endMed     = function() ends = ends + 1 end,
    }
    package.loaded['modules.healing'] = nil
    local Heal = require('modules.healing')

    MockMQ.set('TLO.Me.Class.ShortName', 'BRD')
    local state = {
        session = { mainAssist = '', iAmABard = true, role = 'assist' },
        combat  = { aggroTargetID = '', xTSlot = 1, xSlotTotal = 20 },
        cast    = { castReturn = '' },
        pet     = { on = false },
        pull    = { pauseHold = false },
        bard    = {},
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

    -- Med set of two or more songs: stays standing, medley not stopped.
    local function restart(how)
        clearCalls(MockMQ)
        h.medding, h.medHP, h.medInterrupted = false, false, false
        mana, sitting, sing, stops, ends = 10, false, how, 0, 0
    end
    restart('stand')
    Heal.doWeMed()
    mana = 50
    Heal.doWeMed()
    TH.assert_true(h.medding, 'med set: medding')
    TH.assert_false(MockMQ.cmdCalled('/sit'), 'med set: stays standing')
    TH.assert_eq(stops, 0, 'med set: medley not stopped')
    mana = 100
    Heal.doWeMed()
    TH.assert_eq(ends, 1, 'med set at MedStop: songs ended')

    -- One-song set: sits, song not stopped.
    restart('sit')
    Heal.doWeMed()
    TH.assert_true(MockMQ.cmdCalled('/sit'), 'one med song: sits')
    TH.assert_eq(stops, 0, 'one med song: not stopped')

    -- A mob ends the med and its songs.
    state.combat.aggroTargetID = '55'
    Heal.doWeMed()
    TH.assert_false(h.medding, 'mob mid-med: med ended')
    TH.assert_eq(ends, 1, 'mob mid-med: songs ended')
    state.combat.aggroTargetID = ''

    -- An HP med never sings.
    restart('stand')
    mana, h.medding, h.medHP = 100, true, true
    MockMQ.set('TLO.Me.PctHPs', 40)
    Heal.doWeMed()
    TH.assert_true(MockMQ.cmdCalled('/sit'), 'HP med: sits even with a med set')
    MockMQ.set('TLO.Me.PctHPs', 100)
    restart(nil)
    stops = 2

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
    package.loaded['modules.core.config']  = nil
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
    package.loaded['modules.core.config'] = nil
end

-- Bard.singMed / endMed and doBardStuff with a med set.
local function singPart(TH, MockMQ)
    MockMQ.reset()
    stubConfig()
    package.loaded['modules.bard'] = nil
    local Bard = require('modules.bard')

    local active, set, casting, sitting, invis = true, 'ooc', 0, false, false
    local GEMS = { [3] = { name = 'Chorus of Mana Rk. II', id = 777 } }
    MockMQ.set('TLO.Plugin', function() return function() return 'MQ2Medley' end end)
    MockMQ.set('TLO.Medley.Active', function() return active end)
    MockMQ.set('TLO.Medley.Medley', function() return set end)
    MockMQ.set('TLO.Me.BardSongPlaying', function() return active or casting ~= 0 end)
    MockMQ.set('TLO.Me.Casting.ID', function() return casting end)
    MockMQ.set('TLO.Me.Sitting', function() return sitting end)
    MockMQ.set('TLO.Me.Invis', function() return invis end)
    MockMQ.set('TLO.Me.NumGems', 13)
    MockMQ.set('TLO.Me.SpellReady', function() return function() return true end end)
    MockMQ.set('TLO.Me.Gem', function(i)
        local g = GEMS[i]
        return setmetatable({ ID = function() return g and g.id end },
            { __call = function() return g and g.name end })
    end)
    MockMQ.set('TLO.Window', function() return { Open = function() return false end } end)

    local state = {
        session = { iAmABard = true },
        combat  = { combatStart = false, aggroTargetID = '' },
        heal    = { medding = true, gwWatchID = 0 },
        pull    = { pauseHold = false },
        bard    = {},
    }
    Bard.init(state, { debug = function() end })
    local b = state.bard
    b.twistOn = true
    TH.assert_eq(b.medMedley, 'med', 'MedMedley defaults to med')

    -- No med set.
    TH.assert_nil(Bard.singMed(), 'no med set: nothing to sing')
    b.medSongs = { { name = '' } }
    TH.assert_nil(Bard.singMed(), 'only a blank UI row: nothing to sing')

    -- Two songs: switch from the OOC set, standing.
    b.medSongs = { { name = 'Song A' }, { name = 'Song B' } }
    sitting = true
    TH.assert_eq(Bard.singMed(), 'stand', 'two songs: stand')
    TH.assert_true(MockMQ.cmdCalled('/medley med'), 'two songs: med set started')
    TH.assert_true(MockMQ.cmdCalled('/stand'), 'two songs: stands up to sing')
    set, sitting = 'med', false
    clearCalls(MockMQ)
    Bard.singMed()
    TH.assert_eq(#MockMQ.calls(), 0, 'two songs, playing: left alone')

    -- doBardStuff leaves it alone, even with both medley modes off.
    b.twistOn = false
    Bard.doBardStuff()
    TH.assert_eq(#MockMQ.calls(), 0, 'medding with TwistOn off: med set keeps playing')
    b.twistOn = true

    -- Held seated, invisible, stopped by hand or in a fight: no med songs.
    state.pull.pauseHold = true
    TH.assert_nil(Bard.singMed(), 'PullPause rest: seated, no med set')
    TH.assert_true(MockMQ.cmdCalled('/medley stop'), 'PullPause rest: med set stopped')
    state.pull.pauseHold = false
    invis = true
    TH.assert_nil(Bard.singMed(), 'invisible: no med songs')
    invis = false
    b.manualStop = true
    TH.assert_nil(Bard.singMed(), 'Stop button: no med songs')
    b.manualStop = false
    state.combat.combatStart = true
    TH.assert_nil(Bard.singMed(), 'in a fight: no med songs')
    state.combat.combatStart = false

    -- Med over: doBardStuff goes back to the OOC medley.
    Bard.singMed()
    state.heal.medding = false
    clearCalls(MockMQ)
    Bard.doBardStuff()
    TH.assert_false(b.medPlaying, 'med over: med songs ended')
    TH.assert_true(MockMQ.cmdCalled('/medley ooc'), 'med over: OOC medley starts')

    -- One song: /cast its gem (rank left off), then sit; no recast while it plays.
    state.heal.medding = true
    active, set, casting, sitting = false, 'ooc', 0, true
    b.medSongs = { { name = 'Chorus of Mana' } }
    clearCalls(MockMQ)
    TH.assert_eq(Bard.singMed(), 'sit', 'one song: sit')
    TH.assert_true(MockMQ.cmdCalled('/cast 3'), 'one song: cast from its gem')
    TH.assert_true(MockMQ.cmdCalled('/stand'), 'one song: stands to cast')
    casting = 777
    clearCalls(MockMQ)
    Bard.singMed()
    Bard.doBardStuff()
    TH.assert_eq(#MockMQ.calls(), 0, 'one song, playing: left alone')

    -- The song stopped: recast, but not on every pass.
    casting = 0
    Bard.singMed()
    TH.assert_false(MockMQ.cmdCalled('/cast 3'), 'one song stopped: waits before a retry')
    MockMQ.setTime(10000)
    Bard.singMed()
    TH.assert_true(MockMQ.cmdCalled('/cast 3'), 'one song stopped: recast')

    -- Not memorized: med without it.
    b.medSongs = { { name = 'Unknown Song' } }
    TH.assert_nil(Bard.singMed(), 'one song not memorized: nothing to sing')

    package.loaded['modules.bard']   = nil
    package.loaded['modules.core.config'] = nil
end

function M.run(TH, MockMQ)
    TH.setSuite('test_bard_med')
    healPart(TH, MockMQ)
    bardPart(TH, MockMQ)
    singPart(TH, MockMQ)
end

return M
