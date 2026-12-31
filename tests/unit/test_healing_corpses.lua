-- tests/unit/test_healing_corpses.lua
-- Sub RecoverCorpses (mac:15331-15465) and GrabCorpse (mac:15467): SHD/NEC corpse
-- summoning with coffins, and dragging your own corpse (#488).
local M = {}

function M.run(TH, MockMQ)
    TH.setSuite('test_healing_corpses')
    local eq = TH.assert_eq
    package.loaded['modules.core.config'] = { get = function(_, _, default) return default end }
    package.loaded['modules.healing'] = nil
    local Heal = require('modules.healing')

    local state, casts, said, moves, corpses, group, coffins, spells, ready, result
    local cast = { castWhat = function(spell, id, from)
        casts[#casts + 1] = string.format('%s@%d:%s', spell, id, from)
        if coffins < 2 then return 'CAST_COMPONENTS' end
        if result == 'CAST_SUCCESS' then  -- the corpse arrives and two coffins are used
            coffins = coffins - 2
            for name, m in pairs(group) do if m.id == id then corpses[name] = 5 end end
        end
        return result
    end }
    local comms = { announce = function(msg) said[#said + 1] = msg end }
    local movement = {
        doWeMove  = function(_, from) moves[#moves + 1] = 'move:' .. from end,
        doWeChase = function(_, from) moves[#moves + 1] = 'chase:' .. from; ready = true end,
    }

    -- corpses: owner -> distance. group: name -> member, 'Me' included
    local function setup(class)
        MockMQ.reset()
        casts, said, moves, corpses, ready = {}, {}, {}, {}, true
        coffins, result = 10, 'CAST_SUCCESS'
        spells = { ["Reaper's Decree"] = true, ["Death's Proclamation"] = true }
        group = { Me = { id = 10, level = 120 }, Pal = { id = 20, level = 90, slot = 1, dist = 30 } }
        MockMQ.set('TLO.Me.Class.ShortName', class or 'SHD')
        MockMQ.set('TLO.Me.CleanName', 'Me')
        MockMQ.set('TLO.Me.ID', 10)
        MockMQ.set('TLO.Me.Level', 120)
        MockMQ.set('TLO.FindItemCount', function() return function() return coffins end end)
        MockMQ.set('TLO.Me.AltAbilityReady', function() return function() return spells['Summon Remains'] end end)
        MockMQ.set('TLO.Me.Spell', function(n) return { ID = function() return spells[n] and 1 or nil end } end)
        MockMQ.set('TLO.Me.Gem', function() return function() return nil end end)
        MockMQ.set('TLO.Me.SpellReady', function() return function() return ready end end)
        MockMQ.set('TLO.Spell', function() return { TargetType = function() return 'Single' end,
                                                    Range = function() return 100 end } end)
        MockMQ.set('TLO.Math.Distance', function() return function() return state.campDist end end)
        MockMQ.set('TLO.SpawnCount', function(q)
            return function()
                if q == 'pccorpse group' then return next(corpses) and 1 or 0 end
                local d = corpses[q:match('^pccorpse (%S+)') or q:match('^(%S+) pccorpse')]
                return d and d <= (tonumber(q:match('radius (%d+)')) or 1e9) and 1 or 0
            end
        end)
        MockMQ.set('TLO.NearestSpawn', function(q)
            local d = corpses[q:match(',(%S+) pccorpse')]
            return { ID = function() return d and 1 or 0 end, Distance3D = function() return d end }
        end)
        MockMQ.set('TLO.Spawn', function(q)
            local id = tonumber(q:match('%d+'))
            return { CleanName = function() for n, m in pairs(group) do if m.id == id then return n end end end }
        end)
        MockMQ.set('TLO.Group.Member', function(i)
            local name, m
            for n, v in pairs(group) do if v.slot == i then name, m = n, v end end
            m = m or {}
            return { ID = function() return m.id end, CleanName = function() return name end,
                     Level = function() return m.level end, Distance3D = function() return m.dist end,
                     OtherZone = function() return m.otherZone or false end,
                     Type = function() return m.dead and 'Corpse' or 'PC' end }
        end)
        state = {
            campDist = 0, session = { mainAssist = '' }, combat = { aggroTargetID = '' }, cast = {}, misc = {},
            movement = { campX = 0, campY = 0, campRadius = 50 },
            heal = { healsArray = {}, groupHealArray = {}, groupHealTimers = {}, autoRezArray = {}, curesArray = {},
                     singleHealPoint = 0, singleHealPointMA = 0, singleHealPointRange = 0 },
        }
        Heal.init(state, { debug = function() end }, cast, {}, movement, comms)
        state.heal.corpsRecoveryOn = 1
    end
    local function run(...) local ok = Heal.recoverCorpses(...); return table.concat(casts, ' '), ok end

    -- 1. Your own far corpse first, then a groupmate's, each with a spell for its level
    setup(); corpses.Me, corpses.Pal = 400, 400
    local got, ok = run()
    eq(got, "Death's Proclamation@10:summoncorpse-nomem Death's Proclamation@20:summoncorpse-nomem", 'yours, then the group')
    eq(ok, true, 'reports that it summoned')
    eq(said[2], "Summoned Corpse for: Pal Using: Death's Proclamation", 'announced')
    setup(); corpses.Me, corpses.Pal = 400, 400
    eq((run('me')), "Death's Proclamation@10:summoncorpse-nomem", "'me': only yours")
    setup(); corpses.Me = 150
    got, ok = run()
    eq(got, '', 'a corpse within 150 is left where it is')
    eq(ok, false, 'and it reports nothing summoned')
    eq((run('me', 89)), "Death's Proclamation@10:summoncorpse-nomem", 'a shorter distance can be given')

    -- 2. Spell choice (mac:15383-15424)
    setup(); corpses.Pal, spells = 400, { ["Reaper's Decree"] = true }
    eq((run()), "Reaper's Decree@20:summoncorpse-nomem", 'level 90 member: the level 95 spell works')
    setup(); corpses.Me, spells = 400, { ["Reaper's Decree"] = true }
    eq((run()), '', 'level 120: the level 95 spell is too low')
    setup(); corpses.Me, spells['Summon Remains'] = 400, true
    eq((run()), 'Summon Remains@10:summoncorpse-nomem', 'the AA is used first')
    setup(); corpses.Me, spells['Summon Remains'], coffins = 400, true, 3
    eq((run()), "Death's Proclamation@10:summoncorpse-nomem", 'the AA needs more than 3 coffins')
    setup(); corpses.Me, corpses.Pal, coffins = 400, 400, 2
    eq((run()), "Death's Proclamation@10:summoncorpse-nomem", 'out of coffins: no try at the next corpse')

    -- 3. Group members who can't be helped now
    for label, change in pairs({ ['in another zone'] = { otherZone = true }, ['dead'] = { dead = true },
                                 ['over 100 away'] = { dist = 101 } }) do
        setup(); corpses.Pal = 400
        for k, v in pairs(change) do group.Pal[k] = v end
        eq((run()), '', 'member ' .. label .. ': skipped')
    end

    -- 4. A failed cast ends the pass
    setup(); corpses.Me, result = 400, 'CAST_FIZZLE'
    got, ok = run()
    eq(got, "Death's Proclamation@10:summoncorpse-nomem", 'one try')
    eq(ok, false, 'nothing summoned')

    -- 5. Back to camp first, and keep chasing while the spell isn't ready
    setup(); corpses.Me, state.campDist, state.movement.returnToCamp = 400, 40, true
    run()
    eq(moves[1], 'move:summoncorpse', 'returns to camp before summoning')
    setup(); corpses.Me, ready, state.session.chaseAssist = 400, false, true
    MockMQ.set('TLO.Me.Gem', function() return function() return 3 end end)
    eq((run()), "Death's Proclamation@10:summoncorpse-nomem", 'cast once the spell is ready')
    eq(moves[1], 'chase:summoncorpse', 'chasing goes on during the wait')

    -- 6. When it doesn't run
    local function blocked(label, class, change)
        setup(class); corpses.Me = 400
        change()
        eq((run()), '', label)
    end
    blocked('other classes', 'CLR', function() end)
    blocked('with aggro', 'SHD', function() state.combat.aggroTargetID = '77' end)
    blocked('invisible', 'NEC', function() MockMQ.set('TLO.Me.Invis', true) end)
    blocked('fewer than 2 coffins', 'SHD', function() coffins = 1 end)
    eq(state.heal.corpsRecoveryOn, 2, 'and recovery is switched off until there are more')
    blocked('rogues', 'ROG', function() end)
    eq(state.heal.corpsRecoveryOn, 2, 'rogues: switched off')

    -- 7. GrabCorpse
    setup(); Heal.grabCorpse(1)
    eq(#MockMQ.calls(), 0, 'no corpse: nothing')
    setup(); corpses.Me = 40; Heal.grabCorpse(1)
    TH.assert_true(MockMQ.cmdCalled('/corpsedrag'), 'a corpse within 89 is dragged')
    eq(#casts, 0, 'without summoning it')
    setup(); corpses.Me = 120; Heal.grabCorpse(1)
    eq(#casts, 1, 'beyond 89: summoned first')
    eq(state.misc.dragCorpse, true, 'then dragged')
    setup(); corpses.Me, state.heal.corpsRecoveryOn = 120, 2; Heal.grabCorpse(1)
    eq(#casts + #MockMQ.calls(), 0, 'beyond 89 with recovery off: left alone')
    setup(); state.campDist = 200; Heal.grabCorpse(2)
    TH.assert_true(MockMQ.cmdCalled('/corpsedrag'), 'found on the way, outside camp: dragged')
    setup(); state.campDist = 20; Heal.grabCorpse(2)
    eq(#MockMQ.calls(), 0, 'inside camp: left there')
end

return M
