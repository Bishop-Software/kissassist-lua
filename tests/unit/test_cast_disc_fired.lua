-- tests/unit/test_cast_disc_fired.lua
-- castDisc reports CAST_SUCCESS only when the disc went on cooldown. It used to
-- report success whenever it sent /disc (as the mac's CastDisc does), so an
-- offensive disc in a |managroup entry, fired at a friendly target, stayed
-- ready and printed "Casting X on Y for Mana." on every buff pass.
local M = {}

function M.run(TH, MockMQ)
    TH.setSuite('test_cast_disc_fired')

    TH.unload('modules.cast')
    local Cast = require('modules.cast')

    local DISC = 'Reflexive Rebuttal Rk. II'
    local recast = 0.2
    local firesOnDisc  -- true: /disc puts it on cooldown; false: it stays ready
    local function seed(fires)
        MockMQ.reset()
        firesOnDisc = fires
        MockMQ.set('TLO.Me.CombatAbility', function()
            return setmetatable({ ID = function() return 6 end }, { __call = function() return DISC end })
        end)
        -- Ready until a /disc lands, when the disc fires; always ready when it doesn't.
        MockMQ.set('TLO.Me.CombatAbilityReady', function()
            return function() return not (firesOnDisc and MockMQ.cmdMatched('^/disc')) end
        end)
        MockMQ.set('TLO.Spell', function()
            return {
                TargetType     = function() return 'Single' end,
                Duration       = { TotalSeconds = function() return 0 end },
                DurationWindow = function() return false end,
                RecastTime     = { TotalSeconds = function() return recast end },
                MyCastTime     = function() return 0 end,
            }
        end)
    end

    local state = { session = { iAmABard = true }, cast = {}, buffs = {} }
    Cast.init(state, { debug = function() end })
    local calls = {}
    Cast.setBard({
        pauseMedley  = function() calls[#calls + 1] = 'pause' end,
        resumeMedley = function() calls[#calls + 1] = 'resume' end,
    })

    -- Bard, the disc fires.
    seed(true)
    calls = {}
    TH.assert_eq(Cast.castDisc(DISC, 'Regenother'), 'CAST_SUCCESS', 'bard: disc fired -> CAST_SUCCESS')
    TH.assert_true(MockMQ.cmdCalled('/disc 6'), 'bard: /disc by ID')
    TH.assert_eq(table.concat(calls, ','), 'pause,resume', 'bard: medley paused and resumed')

    -- Bard, the disc stays ready (offensive disc on a friendly).
    seed(false)
    calls = {}
    TH.assert_eq(Cast.castDisc(DISC, 'Regenother'), 'CAST_NO_RESULT', 'bard: still ready -> CAST_NO_RESULT')
    TH.assert_eq(table.concat(calls, ','), 'pause,resume', 'bard: medley still resumed')

    -- Bard, on cooldown: unchanged, no /disc and CAST_SUCCESS.
    seed(true)
    MockMQ.set('TLO.Me.CombatAbilityReady', function() return function() return false end end)
    calls = {}
    TH.assert_eq(Cast.castDisc(DISC, 'Regenother'), 'CAST_SUCCESS', 'bard: on cooldown -> CAST_SUCCESS (unchanged)')
    TH.assert_false(MockMQ.cmdMatched('^/disc'), 'bard: on cooldown -> no /disc')
    TH.assert_eq(#calls, 0, 'bard: on cooldown -> medley untouched')

    -- Not a bard, the disc fires.
    state.session.iAmABard = false
    seed(true)
    TH.assert_eq(Cast.castDisc(DISC, 'Regenother'), 'CAST_SUCCESS', 'non-bard: disc fired -> CAST_SUCCESS')

    -- Not a bard, the disc stays ready through the retries (0.2 s here).
    seed(false)
    TH.assert_eq(Cast.castDisc(DISC, 'Regenother'), 'CAST_NO_RESULT', 'non-bard: still ready -> CAST_NO_RESULT')
    TH.assert_true(MockMQ.cmdCalled('/disc 6'), 'non-bard: /disc was tried')

    -- Another disc is running: the game says so, and the disc isn't tried again.
    local Events = require('modules.control.events')
    local mq = require('mq')
    local realEvent, realDrain, realClock, onInUse = mq.event, Events.doCastEvents, os.clock, nil
    mq.event = function(_, pattern, cb)
        if pattern == 'You are already using a discipline!' then onInUse = cb end
    end
    Events.register(state, { debug = function() end }, {}, {}, nil)
    mq.event = realEvent
    TH.assert_not_nil(onInUse, 'in use: handler registered')
    local now, refuse = 0, true
    recast = 450
    local function tries()
        local n = 0
        for _, c in ipairs(MockMQ.calls()) do if c:find('^/disc') then n = n + 1 end end
        return n
    end
    local answered = 0
    ---@diagnostic disable-next-line: duplicate-set-field
    Events.doCastEvents = function()
        if refuse and onInUse and tries() > answered then answered = tries(); onInUse() end
    end
    os.clock = function() now = now + 0.05; return now end  -- luacheck: ignore 122
    seed(false)
    state.cast.discInUse = true  -- left over from an earlier disc
    TH.assert_eq(Cast.castDisc(DISC, 'dps'), 'CAST_NO_RESULT', 'in use: CAST_NO_RESULT')
    TH.assert_eq(tries(), 1, 'in use: tried once')
    TH.assert_true(now < 1, 'in use: no waiting for the retries')

    -- An old refusal doesn't stop the next disc.
    refuse = false
    seed(true)
    state.cast.discInUse = true
    TH.assert_eq(Cast.castDisc(DISC, 'dps'), 'CAST_SUCCESS', 'after a refusal: the next disc fires')
    os.clock = realClock  -- luacheck: ignore 122
    Events.doCastEvents = realDrain

    TH.unload('modules.cast')
end

return M
