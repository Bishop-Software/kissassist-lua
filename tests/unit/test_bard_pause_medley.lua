-- tests/unit/test_bard_pause_medley.lua
-- Bard.pauseMedley sends /stopsong once and then waits for the cast to clear
-- (mac:3048-3052 CastBardCheck). It used to resend it every pulse, which spammed
-- "You can't use that command while casting..." while the medley was casting a
-- queued clicky or AA that /stopsong can't cut short.
---@diagnostic disable: duplicate-set-field
local M = {}

function M.run(TH, MockMQ)
    TH.setSuite('test_bard_pause_medley')

    package.loaded['modules.core.config'] = {
        get = function(_, _, default) return default end,
        findMQCharIni = function() return nil, nil end,
    }
    package.loaded['modules.bard'] = nil
    local Bard = require('modules.bard')

    -- Fake clock: each mq.delay advances it by the delay asked for.
    local realClock, realDelay = os.clock, MockMQ.delay
    local now = 0
    os.clock = function() return now end -- luacheck: ignore 122
    MockMQ.delay = function(ms) now = now + (ms or 0) / 1000 end

    local function stopsongs()
        local n = 0
        for _, c in ipairs(MockMQ.calls()) do
            if c == '/stopsong' then n = n + 1 end
        end
        return n
    end

    local function setup(active)
        MockMQ.reset()
        now = 0
        MockMQ.set('TLO.Plugin', function() return function() return true end end)
        MockMQ.set('TLO.Medley.Active', active)
        Bard.init({ session = { iAmABard = true }, bard = {} }, { debug = function() end })
    end

    local ok, err = pcall(function()
        -- 1. A cast /stopsong can't end (a queued clicky): one /stopsong, then
        --    wait it out, giving up after 3s.
        setup(true)
        MockMQ.set('TLO.Me.BardSongPlaying', false)
        MockMQ.set('TLO.Me.Casting.ID', 1234)
        Bard.pauseMedley()
        TH.assert_true(MockMQ.cmdCalled('/medley stop'), 'stuck cast: medley stopped')
        TH.assert_eq(stopsongs(), 1, 'stuck cast: /stopsong sent once, not every pulse')
        TH.assert_true(now >= 3 and now < 3.2, 'stuck cast: gives up after about 3s')

        -- 2. A song that stops on /stopsong: one /stopsong, returns once clear.
        setup(true)
        local casting = true
        MockMQ.set('TLO.Me.BardSongPlaying', function() return casting end)
        MockMQ.set('TLO.Me.Casting.ID', function() return casting and 99 or 0 end)
        local realCmd = MockMQ.cmd
        MockMQ.cmd = function(s)
            realCmd(s)
            if s == '/stopsong' then casting = false end
        end
        Bard.pauseMedley()
        MockMQ.cmd = realCmd
        TH.assert_eq(stopsongs(), 1, 'song: one /stopsong')
        TH.assert_true(now < 0.2, 'song: returns as soon as the cast clears')

        -- 3. Nothing casting: no /stopsong, no wait.
        setup(false)
        MockMQ.set('TLO.Me.BardSongPlaying', false)
        MockMQ.set('TLO.Me.Casting.ID', 0)
        Bard.pauseMedley()
        TH.assert_eq(stopsongs(), 0, 'idle: no /stopsong')
        TH.assert_false(MockMQ.cmdCalled('/medley stop'), 'idle, medley off: not stopped')
        TH.assert_eq(now, 0, 'idle: no wait')

        -- 4. Paused: doBardStuff starts nothing. A pause mid-fight stops the songs,
        --    but the main-loop pass it lands in used to start the ooc medley again.
        local function songStarted(paused)
            MockMQ.reset()
            MockMQ.set('TLO.Plugin', function() return function() return true end end)
            MockMQ.set('TLO.Medley.Active', false)
            local state = { session = { iAmABard = true, paused = paused }, combat = { combatStart = false },
                            bard = {}, heal = {} }
            Bard.init(state, { debug = function() end })
            local st = state.bard
            st.twistOn, st.meleeTwistOn, st.twisting, st.dpsTwisting = true, 1, false, false
            Bard.doBardStuff()
            return MockMQ.cmdMatched('^/medley')
        end
        TH.assert_true(songStarted(false), 'not paused: the ooc medley starts')
        TH.assert_false(songStarted(true), 'paused: no medley')

        -- 5. Paused during an item cast: the songs stopped for it stay stopped, and
        --    aren't started by a later cast either.
        local function castThenResume(pauseMidCast)
            MockMQ.reset()
            MockMQ.set('TLO.Plugin', function() return function() return true end end)
            MockMQ.set('TLO.Medley.Active', true)
            MockMQ.set('TLO.Me.BardSongPlaying', false)
            MockMQ.set('TLO.Me.Casting.ID', 0)
            local state = { session = { iAmABard = true, paused = false }, bard = {} }
            Bard.init(state, { debug = function() end })
            Bard.pauseMedley()
            state.session.paused = pauseMidCast
            Bard.resumeMedley()
            local started = MockMQ.cmdCalled('/medley start')
            state.session.paused = false
            Bard.resumeMedley()
            return started, MockMQ.cmdCalled('/medley start')
        end
        TH.assert_true((castThenResume(false)), 'cast done, not paused: songs start again')
        local during, later = castThenResume(true)
        TH.assert_false(during, 'cast done while paused: songs stay off')
        TH.assert_false(later, 'a later cast does not start them: doBardStuff picks the set')
    end)

    os.clock = realClock -- luacheck: ignore 122
    MockMQ.delay = realDelay
    if not ok then error(err, 0) end
end

return M
