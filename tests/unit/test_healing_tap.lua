-- tests/unit/test_healing_tap.lua
-- 'tap' heal entries are cast on the fight target when my own HP is low (mac:6604),
-- and DPS casts aren't cancelled for a hurt MA when I'm the MA (mac:3267) or have
-- only taps. A tank used to skip its taps and cancel the DPS ones below 70% HP.
local M = {}

function M.run(TH, MockMQ)
    TH.setSuite('test_healing_tap')

    -- ---- Heals list ----
    local RealConfig = require('modules.core.config')
    package.loaded['modules.core.config'] = {
        parseCondArray = RealConfig.parseCondArray,
        get = function(_, _, default) return default end,
    }
    package.loaded['modules.healing'] = nil
    local Heal = require('modules.healing')

    MockMQ.set('TLO.Me.Class.ShortName', 'SHD')
    local state = {
        session = { mainAssist = 'Me', iAmMA = true },
        combat  = { aggroTargetID = '7', xTSlot = 1, xSlotTotal = 20, myTargetID = 7, combatStart = true },
        cast    = { castReturn = '' },
        pull    = { pulled = false },
        heal    = {},
    }
    local casts, results = {}, {}
    local cast = {
        castWhat = function(spell, id, from)
            casts[#casts + 1] = spell .. '>' .. id .. ':' .. from
            return results[spell] or 'CAST_SUCCESS'
        end,
    }
    Heal.init(state, { debug = function() end }, cast, {}, {}, {})
    local h = state.heal

    local mobType, mobDist, duration = 'NPC', 10, 0
    MockMQ.set('TLO.Me.ID', 1)
    MockMQ.set('TLO.Me.CleanName', 'Me')
    MockMQ.set('TLO.Spawn', function(q)
        local id = tonumber(tostring(q):match('id (%d+)')) or 1
        return {
            ID       = function() return id end,
            Type     = function() return id == 7 and mobType or 'PC' end,
            Distance = function() return id == 7 and mobDist or 0 end,
            Class    = { ShortName = function() return 'SHD' end },
        }
    end)
    MockMQ.set('TLO.Spell', function()
        return {
            Range = function() return 200 end, AERange = function() return 0 end,
            TargetType = function() return 'LifeTap' end,
            MyDuration = { TotalSeconds = function() return duration end },
        }
    end)

    h.healsOn, h.singleHealPoint, h.autoRezOn = 4, 85, 0
    h.healsArray = {
        { name = 'Big Tap|50|tap', condNo = 0 },
        { name = 'Small Tap|85|Tap', condNo = 0 },
    }
    local function check(hp)
        casts = {}
        MockMQ.set('TLO.Me.PctHPs', hp)
        Heal.checkHealth('test')
        return table.concat(casts, ' ')
    end

    TH.assert_eq(check(80), 'Small Tap>7:SingleHeal', '80%: the 85% tap is cast on the mob')
    TH.assert_eq(check(40), 'Big Tap>7:SingleHeal', '40%: the first tap that covers it, and only that one')
    TH.assert_eq(check(90), '', '90%: no tap')
    results['Big Tap'] = 'CAST_RECOVER'
    TH.assert_eq(check(40), 'Big Tap>7:SingleHeal Small Tap>7:SingleHeal', 'a tap that is not ready: the next one is tried')
    results['Big Tap'] = nil

    -- An AE tap that would wake a mezzed mob (#444): the next entry is tried
    local MezList = require('modules.cc.mezlist')
    local realWake = MezList.wouldWake
    ---@diagnostic disable-next-line: duplicate-set-field
    MezList.wouldWake = function(spell, id) return spell == 'Big Tap' and id == 7 end
    TH.assert_eq(check(40), 'Small Tap>7:SingleHeal', 'a tap that would wake a mezzed mob: the next one')
    MezList.wouldWake = realWake

    state.combat.combatStart = false
    TH.assert_eq(check(40), '', 'not fighting: no tap')
    state.combat.combatStart = true
    state.pull.pulled = true
    TH.assert_eq(check(40), '', 'bringing a pull back: no tap')
    state.pull.pulled = false
    mobType = 'Corpse'
    TH.assert_eq(check(40), '', 'mob dead: no tap')
    mobType, mobDist = 'NPC', 250
    TH.assert_eq(check(40), '', 'mob out of range: no tap')
    mobDist = 10

    duration = 30
    check(80)
    TH.assert_eq(check(80), '', 'a tap with a duration is not recast while it runs')

    package.loaded['modules.healing'] = nil
    package.loaded['modules.core.config']  = nil

    -- ---- cancelling DPS casts for a hurt MA ----
    package.loaded['modules.cast'] = nil
    local Cast = require('modules.cast')
    local cs = {
        session = { mainAssist = 'Tank', iAmMA = false },
        cast    = {}, buffs = {},
        heal    = { healsOn = 1, singleHealPointMA = 85, groupHealArray = {},
                    healsArray = { { name = 'Remedy|85', condNo = 0 } } },
    }
    Cast.init(cs, { debug = function() end })
    local maHP = 50
    MockMQ.set('TLO.Spawn', function() return { PctHPs = function() return maHP end, Dead = function() end, Hovering = function() end } end)

    TH.assert_true(Cast.maNeedsHeal(), 'MA at 50% and I have a heal: cancel DPS')
    maHP = 75
    TH.assert_false(Cast.maNeedsHeal(), 'MA at 75%: keep casting')
    maHP = 50
    cs.session.iAmMA = true
    TH.assert_false(Cast.maNeedsHeal(), "I'm the MA: my own casts aren't cancelled")
    cs.session.iAmMA = false
    cs.heal.healsArray = { { name = 'Small Tap|85|tap', condNo = 0 } }
    TH.assert_false(Cast.maNeedsHeal(), "only taps: they can't heal the MA")

    package.loaded['modules.cast'] = nil
end

return M
