-- tests/unit/test_cast_disc_fired.lua
-- castDisc reports CAST_SUCCESS only when the disc went on cooldown. It used to
-- report success whenever it sent /disc (as the mac's CastDisc does), so an
-- offensive disc in a |managroup entry, fired at a friendly target, stayed
-- ready and printed "Casting X on Y for Mana." on every buff pass.
local M = {}

function M.run(TH, MockMQ)
    TH.setSuite('test_cast_disc_fired')

    package.loaded['modules.cast'] = nil
    local Cast = require('modules.cast')

    local DISC = 'Reflexive Rebuttal Rk. II'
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
                RecastTime     = { TotalSeconds = function() return 0.2 end },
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

    package.loaded['modules.cast'] = nil
end

return M
