-- tests/unit/test_healing_cures.lua
-- Sub CheckCures (mac:12596-12785) and WriteDebuffs (mac:12569): who gets cured, with
-- which spell, and when nothing is cast (#488).
---@diagnostic disable: duplicate-set-field
local M = {}

function M.run(TH, MockMQ)
    TH.setSuite('test_healing_cures')
    local eq = TH.assert_eq
    package.loaded['modules.core.config'] = { get = function(_, _, default) return default end }
    package.loaded['modules.healing'] = nil
    local Heal = require('modules.healing')

    local ME, PAL, OUTSIDER = 10, 20, 30
    local state, casts, said, sent, healChecks, spawns, group, mine, ini, notReady, result, conds

    local cast = { castWhat = function(spell, id, from)
        casts[#casts + 1] = string.format('%s@%d:%s', spell, id, from)
        state.cast.castReturn = result
    end }
    local comms = {
        announce  = function(msg) said[#said + 1] = msg end,
        broadcast = function(kind, t) sent[#sent + 1] = kind .. ':' .. tostring(t.total) end,
    }
    local cond = { eval = function(n) return conds[n] == true end }

    -- A fresh healer with a groupmate and an outsider nearby. nobody has a debuff.
    local function setup(cures)
        MockMQ.reset()
        casts, said, sent, healChecks = {}, {}, {}, 0
        mine, ini, notReady, conds = {}, {}, {}, {}
        result = 'CAST_SUCCESS'
        spawns = {
            [ME]       = { name = 'Me',       type = 'PC', dist = 0 },
            [PAL]      = { name = 'Pal',      type = 'PC', dist = 40 },
            [OUTSIDER] = { name = 'Outsider', type = 'PC', dist = 40 },
        }
        group = { [0] = ME, [1] = PAL }
        MockMQ.set('TLO.Me.Class.ShortName', 'CLR')
        MockMQ.set('TLO.Me.ID', ME)
        for _, d in ipairs({ 'Poisoned', 'Diseased', 'Cursed', 'Corrupted', 'Mezzed' }) do
            MockMQ.set('TLO.Me.' .. d .. '.ID', function() return mine[d] end)
        end
        MockMQ.set('TLO.Me.Song', function(name) return { ID = function() return mine[name] end } end)
        MockMQ.set('TLO.Me.SpellReady', function(name) return function() return not notReady[name] end end)
        for _, k in ipairs({ 'AltAbilityReady', 'CombatAbilityReady', 'ItemReady' }) do
            MockMQ.set('TLO.Me.' .. k, function() return function() return false end end)
        end
        MockMQ.set('TLO.Spell', function(name)
            return { RankName   = function() return name end,
                     Range      = function() return 100 end,
                     TargetType = function() return name:find('^Group') and 'Group v1' or 'Single' end }
        end)
        MockMQ.set('TLO.Spawn', function(q)
            local s = spawns[tonumber(q:match('%d+'))] or {}
            return { Type = function() return s.type end, Distance = function() return s.dist end,
                     CleanName = function() return s.name end }
        end)
        MockMQ.set('TLO.Group.Members', function() return #group end)
        MockMQ.set('TLO.Group.Member', function(i) return { ID = function() return group[i] end } end)
        MockMQ.set('TLO.Ini', function(_, section)
            return function()
                if section then return ini[tonumber(section)] end
                local ids = {}
                for id in pairs(ini) do ids[#ids + 1] = id end
                table.sort(ids)
                return table.concat(ids, '|')
            end
        end)

        state = {
            session  = { mainAssist = '', buffFileName = 'KissAssist_Buffs.ini' },
            combat   = { aggroTargetID = '' }, cast = { castReturn = '' }, misc = {}, movement = {},
            mez      = { broke = true },
            heal     = {
                healsArray = {}, groupHealArray = {}, groupHealTimers = {}, autoRezArray = {}, curesArray = {},
                singleHealPoint = 0, singleHealPointMA = 0, singleHealPointRange = 0, groupDebuffs = {},
            },
        }
        Heal.init(state, { debug = function() end }, cast, cond, {}, comms)
        Heal.checkHealth = function() healChecks = healChecks + 1 end
        state.heal.curesOn, state.heal.healsOn = 1, 0
        state.heal.curesArray = {}
        for i, c in ipairs(cures) do
            state.heal.curesArray[i] = { name = c, condNo = tonumber(c:match('|[Cc]ond(%d+)')) or 0 }
        end
    end
    local function run() Heal.checkCures(); return table.concat(casts, ' ') end

    -- 1. Yourself: the cure for the debuff you have, each type (mac:12729-12744)
    for _, c in ipairs({ { 'Poisoned', 'poison' }, { 'Diseased', 'disease' }, { 'Cursed', 'curse' },
                         { 'Restless Curse', 'curse' }, { 'Corrupted', 'corruption' }, { 'Mezzed', 'mezzed' } }) do
        setup({ 'A|poison', 'B|disease', 'C|curse', 'D|corruption', 'E|mezzed' })
        mine[c[1]] = 500
        local want = ({ poison = 'A', disease = 'B', curse = 'C', corruption = 'D', mezzed = 'E' })[c[2]]
        eq(run(), want .. '@10:Cure', c[1] .. ': cast the ' .. c[2] .. ' cure')
    end
    setup({ 'A|poison', 'Any' })
    eq(run(), '', 'no debuff: nothing cast')
    eq(state.mez.broke, false, 'the MezBroke flag is cleared')
    setup({ 'Any' }); mine.Cursed = 500
    eq(run(), 'Any@10:Cure', 'a cure with no type is for any debuff')
    eq(said[1], 'CURING: >> Me << with Any', 'announced')

    -- 2. Others: over actors, or from a .mac box's KissAssist_Buffs.ini
    setup({ 'A|poison', 'B|disease' })
    state.heal.groupDebuffs['20'] = { poison = 0, disease = 7 }
    eq(run(), 'B@20:Cure', 'actor debuffs: the disease cure on the groupmate')
    setup({ 'A|poison', 'C|curse' })
    ini[PAL] = '9|0|0|9|0|0'
    eq(run(), 'C@20:Cure', 'INI debuffs: total|poison|disease|curse|corruption|mezzed')
    setup({ 'A|poison' })
    ini[PAL] = '9|9|0|0|0|0'
    state.heal.groupDebuffs['20'] = { poison = 0 }
    eq(run(), '', 'actor debuffs win over an old INI entry')
    setup({ 'A|poison' }); ini[PAL] = ''
    eq(run(), '', 'an empty INI entry: nothing cast')

    -- 3. Scope 'me' (mac:12665-12686)
    for _, c in ipairs({ 'A|me', 'A|poison|me' }) do
        setup({ c }); ini[PAL] = '9|9|0|0|0|0'
        eq(run(), '', c .. ': not on others')
        setup({ c }); mine.Poisoned = 9
        eq(run(), 'A@10:Cure', c .. ': on yourself')
    end

    -- 4. Who is skipped
    setup({ 'A' }); ini[PAL] = '9|9|0|0|0|0'; spawns[PAL].dist = 101
    eq(run(), '', 'more than 100 away')
    setup({ 'A' }); ini[PAL] = '9|9|0|0|0|0'; spawns[PAL].type = 'Corpse'
    eq(run(), '', 'dead')
    setup({ 'A' }); ini[PAL] = '9|9|0|0|0|0'; spawns[PAL] = nil
    eq(run(), '', 'not in the zone')
    setup({ 'A' }); ini[PAL], ini[OUTSIDER] = '9|9|0|0|0|0', '9|9|0|0|0|0'
    eq(run(), 'A@20:Cure A@30:Cure', 'CuresOn=1: everyone nearby')
    setup({ 'A' }); ini[PAL], ini[OUTSIDER] = '9|9|0|0|0|0', '9|9|0|0|0|0'
    state.heal.curesOn = 3
    eq(run(), 'A@20:Cure', 'CuresOn=3: only the group')
    setup({ 'A' }); mine.Poisoned = 9; group = {}
    state.heal.curesOn = 3
    eq(run(), 'A@10:Cure', 'CuresOn=3 without a group: yourself')
    setup({ 'A' }); ini[PAL], mine.Poisoned = '9|9|0|0|0|0', 9
    state.heal.curesOn = 2
    eq(run(), 'A@10:Cure', 'CuresOn=2: only yourself')
    setup({ 'Group Cure' }); ini[PAL], ini[OUTSIDER] = '9|9|0|0|0|0', '9|9|0|0|0|0'
    eq(run(), 'Group Cure@20:Cure', 'a group cure is not cast on an outsider (mac:12746)')

    -- 5. Which cure: ready and with its condition true
    setup({ 'A', 'B' }); mine.Poisoned = 9; notReady.A = true
    eq(run(), 'B@10:Cure', 'a cure that is not ready is skipped')
    setup({ 'A|poison|Cond4', 'NULL', 'B' }); mine.Poisoned = 9
    eq(run(), 'B@10:Cure', 'a false condition and an empty entry are skipped')
    setup({ 'A|poison|Cond4' }); mine.Poisoned = 9; conds[4] = true
    eq(run(), 'A@10:Cure', 'a true condition')

    -- 6. A cure that fails isn't announced; one that lands re-checks heals (mac:12761)
    setup({ 'A' }); mine.Poisoned = 9; result = 'CAST_INTERRUPTED'; state.heal.healsOn = 1
    run()
    eq(#said, 0, 'failed cure: no announcement')
    eq(healChecks, 0, 'failed cure: no heal check')
    setup({ 'A' }); mine.Poisoned = 9; state.heal.healsOn = 1
    run()
    eq(healChecks, 1, 'heals are checked after a cure')

    -- 7. When cures don't run at all
    local function blocked(label, change)
        setup({ 'A' }); mine.Poisoned = 9
        change()
        eq(run(), '', label)
    end
    blocked('CuresOn=0', function() state.heal.curesOn = 0 end)
    blocked('while casting', function() MockMQ.set('TLO.Me.Casting.ID', 5) end)
    blocked('invisible with no aggro', function() MockMQ.set('TLO.Me.Invis', true) end)
    blocked('medding in combat', function() state.heal.medding, state.heal.medCombat = true, true end)
    setup({ 'A' }); mine.Poisoned = 9
    MockMQ.set('TLO.Me.Invis', true); state.combat.aggroTargetID = '77'
    eq(run(), 'A@10:Cure', 'invisible but fighting: cures')

    -- 8. WriteDebuffs: told once when a debuff lands, once when it's gone
    setup({})
    mine.Poisoned, mine['Restless Curse'] = 3, 4
    Heal.writeDebuffs(); Heal.writeDebuffs()
    eq(table.concat(sent, ' '), 'DEBUFFS:7', 'sent once')
    eq(MockMQ.calls()[1], '/ini "KissAssist_Buffs.ini" "10" Debuffs "7|3|0|4|0|0"', 'and written for .mac boxes')
    mine = {}
    Heal.writeDebuffs(); Heal.writeDebuffs()
    eq(table.concat(sent, ' '), 'DEBUFFS:7 DEBUFFS:0', 'cleared once')
    -- a self-cure that lands clears it right away (mac:12768)
    setup({ 'A' }); mine.Poisoned = 9; Heal.writeDebuffs()
    local realCast = cast.castWhat
    cast.castWhat = function(...) realCast(...); mine = {} end
    run()
    cast.castWhat = realCast
    eq(sent[2], 'DEBUFFS:0', 'after a self-cure the others are told it is gone')
end

return M
