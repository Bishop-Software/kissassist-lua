-- tests/unit/test_debuff_attack.lua
-- Debuffing an extra mob drops melee first, but only when a debuff is about to be
-- cast on it. The mac (7687) drops it for every extra mob in range, so attack went
-- off and on each pass for as long as a second mob was up.
local M = {}

function M.run(TH, MockMQ)
    TH.setSuite('test_debuff_attack')

    local mq     = require('mq')
    local Config = require('modules.core.config')
    package.loaded['modules.cc.debuff'] = nil
    local Debuff = require('modules.cc.debuff')

    local KILL, ADD = 400, 500
    local st = {
        session = { iAmMA = false, iAmABard = false }, misc = {}, dps = {}, mez = { on = 0 },
        debuff  = { timers = {}, lists = {} },
        combat  = { myTargetID = KILL, meleeOn = true, attacking = true, xSlotTotal = 2, meleeDistance = 75 },
    }

    MockMQ.reset()
    Config._setCfg({ Debuff = { DebuffOn = '1', DebuffSize = '1', Debuff = { 'Slow' } } })

    local steps, moveTarget, ready = {}, true, true
    Debuff.init(st, { debug = function() end }, {
        castWhat = function(_, id)
            steps[#steps + 1] = 'cast ' .. id
            if moveTarget then MockMQ.set('TLO.Target.ID', id) end
            return 'CAST_SUCCESS'
        end,
    }, nil, nil, nil)

    -- Attack and target commands change what the TLOs report.
    local realCmd = mq.cmd
    mq.cmd = function(c)
        realCmd(c)
        if c == '/attack off' then
            steps[#steps + 1] = 'off'
            MockMQ.set('TLO.Me.Combat', false)
        elseif c == '/squelch /attack on' then
            steps[#steps + 1] = 'on'
            MockMQ.set('TLO.Me.Combat', true)
        elseif c:find('^/target id') then
            steps[#steps + 1] = 'target'
            MockMQ.set('TLO.Target.ID', tonumber(c:match('%d+')))
        end
    end

    local function seed()
        MockMQ.reset()
        steps, moveTarget, ready = {}, true, true
        Debuff.resetFight()
        MockMQ.set('TLO.Window', function() return { Open = function() return false end } end)
        MockMQ.set('TLO.Me.Combat', true)
        MockMQ.set('TLO.Target.ID', KILL)
        MockMQ.set('TLO.Me.XTarget', function(j)
            return {
                ID         = function() return ({ KILL, ADD })[j] end,
                TargetType = function() return 'Auto Hater' end,
            }
        end)
        MockMQ.set('TLO.Spawn', function(q)
            local id = tonumber(tostring(q):match('id (%d+)'))
            return {
                ID          = function() return id end,
                Type        = function() return 'NPC' end,
                Distance    = function() return 10 end,
                LineOfSight = function() return true end,
                CleanName   = function() return 'a mob' end,
            }
        end)
        MockMQ.set('TLO.Spell', function(n)
            return {
                Range    = function() return 100 end,
                AERange  = function() return 0 end,
                RankName = function() return n end,
                Duration = { TotalSeconds = function() return 60 end },
            }
        end)
        MockMQ.set('TLO.Me.SpellReady', function() return function() return ready end end)
        local no = function() return function() return false end end
        MockMQ.set('TLO.Me.AltAbilityReady', no)
        MockMQ.set('TLO.Me.CombatAbilityReady', no)
        MockMQ.set('TLO.Me.ItemReady', no)
        MockMQ.set('TLO.FindItem', function() return { ID = function() return 0 end } end)
        MockMQ.set('TLO.Me.AltAbility', function() return { ID = function() return 0 end } end)
    end
    local function run()
        steps = {}
        Debuff.check(KILL)
        return table.concat(steps, ',')
    end

    -- Both mobs need the debuff: melee drops only for the add, then resumes on the kill target.
    seed()
    TH.assert_eq(run(), 'cast 400,off,cast 500,target,on', 'add due: attack off for its cast, back on the kill target')

    -- Both have it: nothing to cast, attack is left alone.
    TH.assert_eq(run(), '', 'both debuffed: attack not touched')

    -- Due but not ready: nothing is cast either.
    seed()
    st.debuff.timers, st.debuff.lists = { os.clock() + 60 }, { '|400' }
    ready = false
    TH.assert_eq(run(), '', 'add due, debuff not ready: attack not touched')

    -- A debuffed mob whose ID starts with the add's (5001 / 500) doesn't count as the add.
    seed()
    st.debuff.timers, st.debuff.lists = { os.clock() + 60 }, { '|400|5001' }
    TH.assert_eq(run(), 'off,cast 500,target,on', 'add due, a longer ID on the list: the add is still debuffed')

    -- A cast that never moved the target still gets attack back.
    seed()
    st.debuff.timers, st.debuff.lists = { os.clock() + 60 }, { '|400' }
    moveTarget = false
    TH.assert_eq(run(), 'off,cast 500,on', 'target never moved: attack back on')

    -- Not in melee before: attack isn't turned on by a cast that kept the target.
    seed()
    st.debuff.timers, st.debuff.lists = { os.clock() + 60 }, { '|400' }
    moveTarget = false
    MockMQ.set('TLO.Me.Combat', false)
    TH.assert_eq(run(), 'cast 500', 'not attacking: attack left off')

    mq.cmd = realCmd
    package.loaded['modules.cc.debuff'] = nil
end

return M
