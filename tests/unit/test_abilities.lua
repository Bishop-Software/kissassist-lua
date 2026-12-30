-- tests/unit/test_abilities.lua
-- modules/combat/abilities.lua: which mobs start a named burn (BurnAllNamed 1 / 2
-- and the zone's burn list), the druid / wizard group escape, rogue auto-hide,
-- and the AE list's check for mobs that aren't on XTarget.
local M = {}

function M.run(TH, MockMQ)
    TH.setSuite('test_abilities')
    local Util      = require('modules.combat.util')
    local Abilities = require('modules.combat.abilities')

    local burns, casts, s
    local results = {}  -- castWhat's result by spell; CAST_SUCCESS when not set
    local cast = {
        doBurn   = function() burns = burns + 1 end,
        castWhat = function(name, _, _, condNo)
            casts[#casts + 1] = name .. ((condNo or 0) > 0 and '|cond' .. condNo or '')
            return results[name] or 'CAST_SUCCESS'
        end,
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

    -- ── aeCheck: the count of mobs an AE would hit ───────────────────────────────
    -- Like MQ, the mock only applies loc and radius when written "loc X Y radius R";
    -- with a comma ("loc X,Y") it counts the whole zone.
    local vars = {}  -- ${...} expression -> what it parses to
    local function ae(o)
        reset()
        for expr, v in pairs(vars) do MockMQ.set('parse:' .. expr, v) end
        s.combat.aeOn, s.combat.aeRadius, s.combat.aggroTargetID = true, 75, '100'
        Abilities.init(s, { debug = function() end }, cast, nil, nil, { mobRadar = function() end })
        local Config  = require('modules.core.config')
        local realGet = Config.get
        ---@diagnostic disable-next-line: duplicate-set-field
        Config.get = function(_, k, d)
            if k == 'AE' then return o.list or { 'Explosion|2|' .. (o.target or 'Mob') } end
            if k == 'AESize' then return tostring(o.list and #o.list or 1) end
            return d
        end
        MockMQ.set('TLO.Spawn', function()
            return { ID = function() return 100 end, X = function() return 10.5 end,
                     Y = function() return -20 end, CleanName = function() return 'Mob' end }
        end)
        MockMQ.set('TLO.Spell', function() return { AERange = function() return 50 end } end)
        MockMQ.set('TLO.SpawnCount', function(search)
            local x, y, r = search:match('loc (%-?[%d.]+) (%-?[%d.]+) radius (%d+)')
            local n = 0
            for _, m in ipairs(o.mobs) do
                local near = not x or math.sqrt((m[1] - x)^2 + (m[2] - y)^2) <= tonumber(r)
                if near and (m[3] or not search:find('xtarhater', 1, true)) then n = n + 1 end
            end
            return function() return n end
        end)
        local ok, err = pcall(Abilities.aeCheck)
        Config.get = realGet
        if not ok then error(err, 0) end
        return casts[1]
    end
    -- mobs: { x, y, on XTarget }
    local far = { 900, 900, false }
    TH.assert_eq(ae({ mobs = { { 10, -20, true }, { 20, -30, true }, far } }), 'Explosion',
        'AE: every mob in range is on XTarget, others far away in the zone: cast')
    TH.assert_nil(ae({ mobs = { { 10, -20, true }, { 20, -30, true }, { 30, -20, false } } }),
        'AE: a mob in range is not on XTarget: not cast')
    TH.assert_eq(ae({ target = 'Single', mobs = { { 10, -20, true }, { 20, -30, true }, { 30, -20, false } } }),
        'Explosion', 'AE with target Single: cast without the check')
    TH.assert_nil(ae({ mobs = { { 10, -20, true }, far } }), 'AE: fewer mobs than the entry asks for: not cast')

    -- An entry that can't be cast now doesn't hold up the ones after it
    local two = { { 10, -20, true }, { 20, -30, true } }
    local function tried(list, res, mobs)
        results = res
        ae({ list = list, mobs = mobs or two })
        results = {}
        return table.concat(casts, ' ')
    end
    local list = { 'Spite|2|Mob', 'Hatred|2|Mob', 'Third|2|Mob' }
    TH.assert_eq(tried(list, {}), 'Spite', 'AE list: one cast per tick')
    vars = { ['${InvSlot[Charm].Item.Name}'] = 'NULL', ['${InvSlot[Chest].Item.Name}'] = 'Worn Robe' }
    TH.assert_eq(tried({ '${InvSlot[Charm].Item.Name}|2|Mob', '${InvSlot[Chest].Item.Name}|2|Mob' }, {}), 'Worn Robe',
        'AE list: ${...} name looked up, one that is NULL skipped')
    vars = {}
    for _, r in ipairs({ 'CAST_RECOVER', 'CAST_COND_FAILED', 'CAST_NEEDMANA', 'CAST_NOT_FOUND', 'CAST_NO_RESULT' }) do
        TH.assert_eq(tried(list, { Spite = r }), 'Spite Hatred', 'AE list: ' .. r .. ': the next entry is tried')
    end
    for _, r in ipairs({ 'CAST_INTERRUPTED', 'CAST_RESISTED', 'CAST_CANCELLED', 'CAST_CASTING' }) do
        TH.assert_eq(tried(list, { Spite = r }), 'Spite', 'AE list: ' .. r .. ': waits for the next tick')
    end
    local zoned = { 'Spite|2|Mob', 'Spite|2|Single|Cond20' }
    TH.assert_eq(tried(zoned, {}, { two[1], two[2], { 30, -20, false } }), 'Spite|cond20',
        'AE list: Mob entry blocked by an extra mob: the Single entry with a condition is tried')
end

return M
