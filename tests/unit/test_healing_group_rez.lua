-- tests/unit/test_healing_group_rez.lua
-- Sub RezCheck's main assist, self and group passes (mac:6834-6973) and RezWithCheck
-- (mac:6799): who is rezzed, in what order, with which spell, and how often (#488).
-- The out-of-combat pass is in test_healing_ooc_rez.
local M = {}

function M.run(TH, MockMQ)
    TH.setSuite('test_healing_group_rez')
    local eq = TH.assert_eq
    package.loaded['modules.core.config'] = { get = function(_, _, default) return default end }
    package.loaded['modules.healing'] = nil
    local Heal = require('modules.healing')

    local state, casts, said, corpses, group, notReady, targetID, result, haters, conds
    local cast = { castWhat = function(spell, id, from)
        casts[#casts + 1] = string.format('%s@%d:%s', spell, id, from)
        state.cast.castReturn = result
    end }
    local comms = { announce = function(msg) said[#said + 1] = msg end }
    local realCmdf = MockMQ.cmdf
    -- /tar selects a corpse that exists
    MockMQ.cmdf = function(fmt, ...)
        realCmdf(fmt, ...)
        local id = tonumber(string.format(fmt, ...):match('/tar id (%d+)'))
        if id then for _, c in pairs(corpses) do if c.id == id and not c.untargetable then targetID = id end end end
    end

    -- A healer in a group with a tank (the MA) and two others. corpses: name -> { id, dist }
    local function setup(rezzes)
        MockMQ.reset()
        casts, said, corpses, notReady, conds = {}, {}, {}, {}, {}
        targetID, haters, result = 0, 0, 'CAST_SUCCESS'
        group = { 'Tank', 'Pal', 'Buddy' }
        MockMQ.set('TLO.Me.Class.ShortName', 'CLR')
        MockMQ.set('TLO.Me.CleanName', 'Me')
        MockMQ.set('TLO.Spell', function(name)
            return { TargetType = function() return 'Single' end, Range = function() return 100 end,
                     RankName = function() return name end }
        end)
        MockMQ.set('TLO.Me.SpellReady', function(name) return function() return not notReady[name] end end)
        for _, k in ipairs({ 'AltAbilityReady', 'ItemReady' }) do
            MockMQ.set('TLO.Me.' .. k, function() return function() return false end end)
        end
        MockMQ.set('TLO.SpawnCount', function() return function() return haters end end)
        local function byID(id)
            for _, c in pairs(corpses) do if c.id == id then return c end end
        end
        MockMQ.set('TLO.Spawn', function(q)
            local c = byID(tonumber(q:match('^id (%d+)')))
                or corpses[q:match('^pccorpse (%S+)') or q:match('^(%S+) pccorpse')]
            return { ID = function() return c and c.id or 0 end, Distance = function() return c and c.dist end }
        end)
        MockMQ.set('TLO.Target.ID', function() return targetID end)
        MockMQ.set('TLO.Target.Distance', function() local c = byID(targetID); return c and c.dist end)
        MockMQ.set('TLO.Group.Member', function(i)
            return { CleanName = function() return group[i] end,
                     OtherZone = function() return corpses[group[i]] and corpses[group[i]].otherZone or false end }
        end)
        state = {
            session  = { mainAssist = 'Tank' },
            combat   = { aggroTargetID = '', combatStart = false, xTSlot = 1, meleeDistance = 30 },
            cast     = { castReturn = '' }, misc = { dmz = false }, movement = { campRadius = 60 },
            heal     = {
                healsArray = {}, groupHealArray = {}, groupHealTimers = {}, autoRezArray = {}, curesArray = {},
                singleHealPoint = 0, singleHealPointMA = 0, singleHealPointRange = 0,
                oocRezTimers = {}, battleRezTimers = {}, corpseRezCheck = 'null',
            },
        }
        Heal.init(state, { debug = function() end }, cast, { eval = function(n) return conds[n] == true end }, {}, comms)
        local h = state.heal
        h.autoRezOn, h.autoRezAll, h.rezGuildFellowship, h.xTarHeal, h.rezMeLast = 1, false, false, 0, false
        h.autoRezArray = {}
        for i, r in ipairs(rezzes or { 'Rez|0|rez' }) do
            h.autoRezArray[i] = { name = r, condNo = tonumber(r:match('|[Cc]ond(%d+)')) or 0 }
        end
    end
    local function run() casts = {}; Heal.rezCheck(); return table.concat(casts, ' ') end
    -- Seconds left on a timer, to the nearest 10
    local function left(t) return t and math.floor((t - os.clock()) / 10 + 0.5) * 10 end

    -- 1. Order: MA, yourself, then the group; the MA only once
    setup()
    corpses.Tank, corpses.Me = { id = 1, dist = 20 }, { id = 2, dist = 20 }
    corpses.Pal, corpses.Buddy = { id = 3, dist = 20 }, { id = 4, dist = 20 }
    eq(run(), 'Rez@1:RezCheck Rez@2:RezCheck Rez@3:RezCheckG Rez@4:RezCheckG', 'MA, self, group')
    eq(table.concat(said, ' / '), 'REZZING MA =>> Tank <<= / REZZING ME =>> Me <<= / REZZED =>> Pal <<= / REZZED =>> Buddy <<=',
        'announced')
    eq(run(), '', 'not again while the timers run')
    eq(left(state.heal.oocRezTimers[1]), 60, 'MA: 1 minute')
    eq(left(state.heal.battleRezTimers[2]), 60, 'group, no fight: 1 minute')
    setup()
    corpses.Me, corpses.Pal, state.heal.rezMeLast = { id = 2, dist = 20 }, { id = 3, dist = 20 }, true
    eq(run(), 'Rez@3:RezCheckG Rez@2:RezCheck', 'RezMeLast: the group first')

    -- 2. In a fight: a battle rez, every 3 minutes
    setup(); corpses.Pal, state.combat.combatStart = { id = 3, dist = 20 }, true
    eq(run(), 'Rez@3:RezCheckG', 'battle rez')
    eq(said[1], 'BATTLE REZZED =>> Pal <<=', 'announced as a battle rez')
    eq(left(state.heal.battleRezTimers[2]), 180, 'battle rez: 3 minutes')

    -- 3. A failed rez: wait a minute, say nothing
    setup(); corpses.Pal, result = { id = 3, dist = 20 }, 'CAST_INTERRUPTED'
    run()
    eq(#said, 0, 'failed rez: not announced')
    eq(run(), '', 'failed rez: not retried at once')
    eq(left(state.heal.battleRezTimers[2]), 60, 'failed rez: 1 minute')

    -- 4. Distance: too far, or outside the camp radius (dragged closer with /corpse)
    setup(); corpses.Pal = { id = 3, dist = 120 }
    eq(run(), '', 'over 100 away: not rezzed')
    setup(); corpses.Pal = { id = 3, dist = 80 }
    eq(run(), 'Rez@3:RezCheckG', '80 away: rezzed')
    TH.assert_true(MockMQ.cmdCalled('/corpse'), 'and pulled closer first')
    setup(); corpses.Pal = { id = 3, dist = 20 }; run()
    TH.assert_false(MockMQ.cmdCalled('/corpse'), 'inside the camp radius: not pulled')
    setup(); corpses.Pal, corpses.Tank = { id = 3, dist = 20, untargetable = true }, { id = 1, dist = 20, untargetable = true }
    eq(run(), '', "a corpse that can't be targeted: no cast")

    -- 5. "Call of" rezzes are for members in another zone (mac:6920); 6 minutes
    setup({ 'Call of the Wild|0|rez' }); corpses.Pal = { id = 3, dist = 20 }
    eq(run(), '', 'Call of the Wild: not for a member in this zone')
    corpses.Pal.otherZone = true
    eq(run(), 'Call of the Wild@3:RezCheckG', 'Call of the Wild: member in another zone')
    eq(left(state.heal.battleRezTimers[2]), 360, 'Call of the Wild: 6 minutes')

    -- 6. Which rez (RezWithCheck): in combat, out of combat, ready, condition
    local list = { 'Quiet|0|rezooc', 'Battle|0|rezcombat', 'Any|0|rez' }
    setup(list); corpses.Pal = { id = 3, dist = 20 }
    eq(run(), 'Quiet@3:RezCheckG', 'no fight: the rezooc one')
    setup(list); corpses.Pal, state.combat.combatStart = { id = 3, dist = 20 }, true
    eq(run(), 'Battle@3:RezCheckG', 'fight: the rezcombat one')
    setup(list); corpses.Pal, haters = { id = 3, dist = 20 }, 1
    eq(run(), 'Battle@3:RezCheckG', 'a mob on XTarget nearby counts as a fight')
    setup(list); corpses.Pal, notReady.Quiet = { id = 3, dist = 20 }, true
    eq(run(), 'Any@3:RezCheckG', 'not ready: the next one')
    setup({ 'A|0|rez|Cond5', 'B|0|rez' }); corpses.Pal = { id = 3, dist = 20 }
    eq(run(), 'B@3:RezCheckG', 'condition false: the next one')
    setup({ 'A|0|heal', 'B|0|rez' }); corpses.Pal = { id = 3, dist = 20 }
    eq(run(), '', 'an unknown rez tag ends the list (mac:6807)')

    -- 7. When nothing is rezzed at all
    local function blocked(label, change)
        setup(); corpses.Pal = { id = 3, dist = 20 }
        change()
        eq(run(), '', label)
    end
    blocked('AutoRezOn=0', function() state.heal.autoRezOn = 0 end)
    blocked('AutoRezOn=2 with aggro', function() state.heal.autoRezOn, state.combat.aggroTargetID = 2, '77' end)
    blocked('hovering', function() MockMQ.set('TLO.Me.Hovering', true) end)
    blocked('invisible with no aggro', function() MockMQ.set('TLO.Me.Invis', true) end)
    blocked('in a no-combat zone', function() state.misc.dmz = true end)
    setup(); corpses.Pal, state.misc.dmz = { id = 3, dist = 20 }, true
    MockMQ.set('TLO.Me.InInstance', true)
    eq(run(), 'Rez@3:RezCheckG', 'in an instance of a no-combat zone: rezzes')
    setup(); corpses.Pal, state.heal.autoRezOn = { id = 3, dist = 20 }, 2
    eq(run(), 'Rez@3:RezCheckG', 'AutoRezOn=2 without aggro: rezzes')

    MockMQ.cmdf = realCmdf
end

return M
