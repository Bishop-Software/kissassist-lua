-- tests/unit/test_mash.lua
-- |mash DPS entries: a ready disc fires on non-bards, by its base name or its full rank.
-- Me.CombatAbilityTimer reads "0" for a ready disc, which is true in Lua, so it can't be
-- used as a "no timer" check the way the mac does (mac:1998).
---@diagnostic disable: duplicate-set-field
local M = {}

function M.run(TH, MockMQ)
    TH.setSuite('test_mash')
    MockMQ.reset()

    local Utils = require('modules.core.utils')
    local Cast  = require('modules.cast')
    local mq    = require('mq')
    local state = {
        cast    = {},
        session = { role = 'tank' },
        combat  = { dpsOn = true, myTargetID = 42, dpsArray = {} },
        dps     = {},
        arrays  = { mashArray = {} },
    }
    Cast.init(state, Utils)
    Cast.setCond({ eval = function(n) return n ~= 5 end })   -- Cond5 is false

    local function callable(v) return function() return v end end
    local IDS = { ['Grisly Blade Rk. II'] = 7302, ['Repudiate Rk. II'] = 7602 }

    -- env = { ready = {[ranked disc]=true}, aa = {[name]=true}, endurance = n, build = n }
    -- Runs one pass with these mash entries; returns the /disc and /alt act commands sent.
    local function mash(entries, env)
        MockMQ.reset()
        local ready = env.ready or {}
        MockMQ.set('TLO.Me.State', 'STAND')
        MockMQ.set('TLO.Me.CurrentEndurance', env.endurance or 5000)
        MockMQ.set('TLO.MacroQuest.Build', env.build or 1)
        MockMQ.set('TLO.Target.ID', 42)
        MockMQ.set('TLO.Target.Type', 'NPC')
        MockMQ.set('TLO.FindItem', function() return { ID = callable(0) } end)
        MockMQ.set('TLO.Me.AltAbility', function(n)
            return { ID = callable((env.aa or {})[n] and 825 or 0), Type = callable(1) }
        end)
        MockMQ.set('TLO.Me.AltAbilityReady', function(n) return callable((env.aa or {})[n] == true) end)
        MockMQ.set('TLO.Me.Book', function() return callable(nil) end)
        MockMQ.set('TLO.Me.Gem', function() return callable(nil) end)
        MockMQ.set('TLO.Me.Skill', function() return callable(0) end)
        MockMQ.set('TLO.Me.CombatAbility', function(n)
            return setmetatable({ ID = callable(IDS[n] or 0) }, { __call = function() return IDS[n] and n or nil end })
        end)
        MockMQ.set('TLO.Me.CombatAbilityTimer', function(n) return callable(IDS[n] and '0' or nil) end)
        MockMQ.set('TLO.Me.CombatAbilityReady', function(n) return callable(ready[n] == true) end)
        MockMQ.set('TLO.Spell', function(n)
            return {
                RankName      = callable(IDS[n] and n or (IDS[n .. ' Rk. II'] and n .. ' Rk. II' or n)),
                EnduranceCost = callable(560),
            }
        end)

        for expr, v in pairs(env.vars or {}) do MockMQ.set('parse:' .. expr, v) end

        state.arrays.mashArray = entries
        local sent, realCmd, realCmdf = {}, mq.cmd, mq.cmdf
        local function note(c) if c:find('/disc', 1, true) or c:find('/alt act', 1, true) then sent[#sent + 1] = c end end
        mq.cmd  = function(c) note(c) end
        mq.cmdf = function(f, ...) note(f:format(...)) end
        local ok, err = pcall(Cast.combatCast)
        mq.cmd, mq.cmdf = realCmd, realCmdf
        TH.assert_true(ok, 'pass runs without an error' .. (ok and '' or ': ' .. tostring(err)))
        return sent
    end

    local bothReady = { ['Grisly Blade Rk. II'] = true, ['Repudiate Rk. II'] = true }

    local sent = mash({ 'Grisly Blade Rk. II|99' }, { ready = bothReady })
    TH.assert_eq(sent[1], '/squelch /disc 7302', 'full rank name: fires although the timer reads "0"')

    sent = mash({ 'Repudiate|99', 'Grisly Blade|99' }, { ready = bothReady })
    TH.assert_eq(sent[1], '/squelch /disc 7602', 'base name: fires the owned rank')
    TH.assert_eq(sent[2], '/squelch /disc 7302', 'the next mash disc fires in the same pass')

    sent = mash({ 'Repudiate|99', 'Grisly Blade|99' }, { ready = { ['Grisly Blade Rk. II'] = true } })
    TH.assert_eq(#sent, 1, 'a disc on cooldown is skipped')
    TH.assert_eq(sent[1], '/squelch /disc 7302', 'and the ready one still fires')

    sent = mash({ 'Grisly Blade|99' }, { ready = bothReady, endurance = 100 })
    TH.assert_eq(#sent, 0, 'not enough endurance: skipped')

    sent = mash({ 'Grisly Blade|99|cond5' }, { ready = bothReady })
    TH.assert_eq(#sent, 0, 'false condition: skipped')

    sent = mash({ 'Unknown Disc|99' }, { ready = bothReady })
    TH.assert_eq(#sent, 0, 'a disc the character does not have: nothing sent')

    sent = mash({ 'Vicious Bite of Chaos|99', 'Grisly Blade|99' },
        { ready = bothReady, aa = { ['Vicious Bite of Chaos'] = true } })
    TH.assert_eq(sent[1], '/squelch /alt act 825', 'a mash AA still fires')
    TH.assert_eq(sent[2], '/squelch /disc 7302', 'and the disc after it')

    sent = mash({ 'Grisly Blade|99' }, { ready = bothReady, build = 4 })
    TH.assert_eq(sent[1], '/squelch /disc "Grisly Blade Rk. II"', 'emu: /disc by the ranked name')

    -- a ${...} name is looked up; an empty slot (NULL) doesn't hold up the entries after it
    sent = mash({ '${InvSlot[Charm].Item.Name}|99', '${InvSlot[Chest].Item.Name}|99' },
        { ready = bothReady, vars = { ['${InvSlot[Charm].Item.Name}'] = 'NULL', ['${InvSlot[Chest].Item.Name}'] = 'Grisly Blade' } })
    TH.assert_eq(sent[1], '/squelch /disc 7302', '${...} name looked up, one that is NULL skipped')
end

return M
