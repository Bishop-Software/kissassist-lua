-- tests/unit/test_abilities.lua
-- modules/combat/abilities.lua: which mobs start a named burn (BurnAllNamed 1 / 2
-- and the zone's burn list), the druid / wizard group escape, and rogue auto-hide.
local M = {}

function M.run(TH, MockMQ)
    TH.setSuite('test_abilities')
    local Util      = require('modules.combat.util')
    local Abilities = require('modules.combat.abilities')

    local burns, casts, s
    local cast = {
        doBurn   = function() burns = burns + 1 end,
        castWhat = function(name) casts[#casts + 1] = name; return 'CAST_SUCCESS' end,
    }
    local function reset()
        MockMQ.reset()
        burns, casts = 0, {}
        s = {
            session = { useSpawnMaster = false, mainAssist = 'Tank', groupEscapeOn = 1, iAmARogue = true },
            combat  = { burnAllNamed = 1, myTargetID = 100, myTargetName = '', meleeDistance = 75,
                        namedWatchList = {}, namedCheck = false, aggroTargetID = '' },
            misc    = { autoHide = true },
        }
        Util.init(s)
        Abilities.init(s, { debug = function() end }, cast, nil, nil, {})
    end

    -- ── namedWatch: my target ────────────────────────────────────────────────────
    local mob
    local function named(mode, isNamed, list, dist)
        reset()
        s.combat.burnAllNamed, s.combat.namedWatchList = mode, list or {}
        mob = { Named = function() return isNamed end, CleanName = function() return 'Big Boss' end,
                Distance = function() return dist or 10 end, ID = function() return 100 end }
        setmetatable(mob, { __call = function() return 'Big Boss' end })
        MockMQ.set('TLO.Spawn', function() return mob end)
        Abilities.namedWatch(false)
        return burns
    end
    TH.assert_eq(named(0, true), 0, 'BurnAllNamed 0: a named does not burn')
    TH.assert_eq(named(1, true), 1, 'BurnAllNamed 1: a named burns')
    TH.assert_true(s.combat.namedCheck, 'BurnAllNamed 1: the named is remembered')
    TH.assert_true(MockMQ.cmdCalled('/echo *** Mob:(Big Boss) is a NAMED!'), 'BurnAllNamed 1: announced')
    TH.assert_eq(named(1, false), 0, 'BurnAllNamed 1: an ordinary mob does not burn')
    TH.assert_eq(named(1, false, { 'big boss' }), 1, 'BurnAllNamed 1: an ordinary mob on the burn list burns')
    TH.assert_eq(named(2, true), 0, 'BurnAllNamed 2: a named not on the list does not burn')
    TH.assert_eq(named(2, true, { 'someone else' }), 0, 'BurnAllNamed 2: another name on the list does not count')
    TH.assert_eq(named(2, true, { 'big boss' }), 1, 'BurnAllNamed 2: a named on the list burns')
    TH.assert_eq(named(1, true, nil, 200), 0, 'a named out of melee distance does not burn yet')
    reset()
    s.combat.myTargetID = 0
    Abilities.namedWatch(false)
    TH.assert_eq(burns, 0, 'no target: no burn')

    -- UseSpawnMaster: alert list 5 decides, not the game's named flag
    local function spawnMaster(isNamed, onList)
        reset()
        s.session.useSpawnMaster = true
        setmetatable(mob, { __call = function() return 'x' end })
        mob.Named = function() return isNamed end
        MockMQ.set('TLO.Spawn', function() return mob end)
        MockMQ.set('TLO.SpawnCount', function(search)
            return function() return (onList and search == 'id 100 alert 5') and 1 or 0 end
        end)
        return Abilities.isSpawnNamed(100)
    end
    TH.assert_true(spawnMaster(false, true), 'UseSpawnMaster: a listed mob is named')
    TH.assert_false(spawnMaster(true, false), 'UseSpawnMaster: an unlisted mob is not')
    TH.assert_false(Abilities.isSpawnNamed(0), 'no spawn: not named')

    -- ── namedWatch: healers look at the XTarget haters ─────────────────────────────
    local function healerNamed(mode, list)
        reset()
        s.combat.burnAllNamed, s.combat.namedWatchList, s.combat.myTargetID = mode, list or {}, 0
        MockMQ.set('TLO.SpawnCount', function(search)
            return function() return search == 'xtarhater named radius 75' and 1 or 0 end
        end)
        MockMQ.set('TLO.Spawn', function() return mob end)
        Abilities.namedWatch(true)
        return burns
    end
    TH.assert_eq(healerNamed(1), 1, 'healer: a named on XTarget burns')
    TH.assert_eq(s.combat.myTargetID, 0, 'healer: the target is cleared again after the burn')
    TH.assert_eq(healerNamed(2), 0, 'healer, BurnAllNamed 2: a named not on the list does not burn')
    TH.assert_eq(healerNamed(2, { 'big boss' }), 1, 'healer, BurnAllNamed 2: a named on the list burns')

    -- ── groupEscape ───────────────────────────────────────────────────────────────
    -- o: class, ma ('alive' / 'corpse' / 'gone'), exodus, book, raid, state, on
    local function escape(o)
        reset()
        s.session.groupEscapeOn = o.on or 1
        MockMQ.set('TLO.Me.Class.ShortName', o.class)
        MockMQ.set('TLO.Me.CombatState', o.state or 'COMBAT')
        MockMQ.set('TLO.Raid.Members', o.raid or 0)
        MockMQ.set('TLO.Me.ID', 7)
        MockMQ.set('TLO.Me.AltAbilityReady', function() return function() return o.exodus end end)
        MockMQ.set('TLO.Me.Book', function(name) return function() return name == o.book and 1 or nil end end)
        MockMQ.set('TLO.Spawn', function()
            return { ID = function() return o.ma == 'gone' and 0 or 50 end,
                     Type = function() return o.ma == 'corpse' and 'Corpse' or 'PC' end }
        end)
        Abilities.groupEscape()
        return casts[1]
    end
    TH.assert_eq(escape({ class = 'DRU', ma = 'corpse', exodus = true }), 'Exodus', 'druid, main assist dead: Exodus')
    TH.assert_true(MockMQ.cmdCalled('/removebuff "Divine Barrier"'), 'druid: Divine Barrier is removed first')
    TH.assert_eq(escape({ class = 'DRU', ma = 'gone', exodus = false, book = 'Succor' }), 'Succor',
        'druid, Exodus not ready: Succor')
    TH.assert_eq(escape({ class = 'WIZ', ma = 'corpse', exodus = true }), 'Exodus', 'wizard, main assist dead: Exodus')
    TH.assert_eq(escape({ class = 'WIZ', ma = 'corpse', exodus = false, book = 'Evacuate' }), 'Evacuate',
        'wizard, Exodus not ready: Evacuate')
    TH.assert_nil(escape({ class = 'DRU', ma = 'alive', exodus = true }), 'main assist alive: no escape')
    TH.assert_nil(escape({ class = 'DRU', ma = 'corpse', exodus = true, raid = 12 }), 'in a raid: no escape')
    TH.assert_nil(escape({ class = 'DRU', ma = 'corpse', exodus = true, on = 0 }), 'GroupEscapeOn 0: no escape')
    TH.assert_nil(escape({ class = 'DRU', ma = 'corpse', exodus = true, state = 'ACTIVE' }), 'no fight: no escape')
    TH.assert_nil(escape({ class = 'CLR', ma = 'corpse', exodus = true }), 'other classes: no escape')

    -- ── rogueHide ─────────────────────────────────────────────────────────────────
    local function hide(o)
        reset()
        s.session.iAmARogue = o.rogue ~= false
        s.misc.autoHide     = o.auto ~= false
        MockMQ.set('TLO.Me.Hovering', o.hovering or false)
        MockMQ.set('TLO.Me.Combat', o.combat or false)
        MockMQ.set('TLO.Me.AbilityReady', function(name) return function() return name ~= o.notReady end end)
        Abilities.rogueHide()
        return table.concat(MockMQ.calls(), ' ')
    end
    TH.assert_eq(hide({}), '/doability hide /doability sneak', 'rogue out of combat: hides and sneaks')
    TH.assert_eq(hide({ notReady = 'hide' }), '', 'hide not ready: nothing')
    TH.assert_eq(hide({ notReady = 'sneak' }), '', 'sneak not ready: nothing')
    TH.assert_eq(hide({ combat = true }), '', 'attacking: nothing')
    TH.assert_eq(hide({ hovering = true }), '', 'dead and hovering: nothing')
    TH.assert_eq(hide({ auto = false }), '', 'AutoHide off: nothing')
    TH.assert_eq(hide({ rogue = false }), '', 'not a rogue: nothing')
end

return M
