-- tests/unit/test_mezlist.lua
-- The shared list of mezzed mobs (#444): the mezzer sends MEZZED, the others hold AEs
-- that would hit one. Seen in game: a SHD's point-blank AE woke the bard's mezzed add
-- five times in two minutes.
---@diagnostic disable: duplicate-set-field
local M = {}

function M.run(TH, MockMQ)
    TH.setSuite('test_mezlist')
    local MezList = require('modules.cc.mezlist')

    local spawns, sent, state
    local SPELLS = {
        ['PB']     = { type = 'PB AE', ae = 30 },
        ['TAE']    = { type = 'Targeted AE', ae = 30 },
        ['Cone']   = { type = 'Directional AE', ae = 0, range = 60 },
        ['NoSize'] = { type = 'PB AE', ae = 0 },
        ['Nuke']   = { type = 'Single', ae = 0 },
        ['Tap']    = { type = 'LifeTap', ae = 0 },
        ['Ward']   = { type = 'PB AE', ae = 30, good = true },
    }
    local function spell(s)
        local function f(v) return function() return v end end
        return { ID = f(s and 1 or nil), Beneficial = f(s and s.good or false), TargetType = f(s and s.type),
                 AERange = f(s and s.ae), Range = f(s and s.range or 0) }
    end
    -- Me at 0,0. Mob 1 is the one I fight, at 100,0; mob 2 is the add.
    local function setup(addX, addY)
        MockMQ.reset()
        MockMQ.setTime(1000)
        spawns = { [1] = { 100, 0, 'a guard' }, [2] = { addX or 10, addY or 0, 'a fisher' } }
        MockMQ.set('TLO.Zone.ID', 50)
        MockMQ.set('TLO.Me.X', 0)
        MockMQ.set('TLO.Me.Y', 0)
        MockMQ.set('TLO.Spell', function(n) return spell(SPELLS[n]) end)
        MockMQ.set('TLO.Me.AltAbility', function(n) return { Spell = spell(n == 'AA AE' and SPELLS.PB or nil) } end)
        MockMQ.set('TLO.FindItem', function(n) return { Clicky = { Spell = spell(n == '=Bomb' and SPELLS.PB or nil) } } end)
        MockMQ.set('TLO.Spawn', function(q)
            local id = tonumber(tostring(q):match('id (%d+)'))
            local s = spawns[id]
            return { ID = function() return s and id or 0 end, X = function() return s and s[1] end,
                     Y = function() return s and s[2] end, CleanName = function() return s and s[3] end,
                     Type = function() return s and (s.dead and 'Corpse' or 'NPC') end }
        end)
        sent = {}
        state = { combat = { myTargetID = 1, aeSkipMezzed = true } }
        MezList.init(state, { debug = function() end },
            { broadcast = function(t, d) sent[#sent + 1] = { t = t, d = d } end })
    end
    local function mezzed(id, secs, zone)
        MezList.receive({ spawnID = id, seconds = secs or 18, zone = zone or 50 })
    end
    local function wakes(name) return MezList.wouldWake(name, 1) end

    -- ── Which spells would hit the add ──────────────────────────────────────
    setup()
    TH.assert_false(wakes('PB'), 'nothing mezzed: cast')
    mezzed(2)
    TH.assert_true(wakes('PB'), 'point-blank AE, add 10 from me: held')
    TH.assert_false(wakes('TAE'), 'targeted AE, add 90 from the target: cast')
    TH.assert_true(wakes('AA AE'), 'an AA is looked up')
    TH.assert_true(wakes('Bomb'), 'an item click is looked up')
    TH.assert_true(wakes('NoSize'), 'no AE range to read: 50 is used')
    TH.assert_false(wakes('Nuke'), 'single target: cast')
    TH.assert_false(wakes('Tap'), 'single-target tap: cast')
    TH.assert_false(wakes('Ward'), 'beneficial: cast')
    TH.assert_false(wakes('Unknown'), 'unknown name: cast')
    state.combat.aeSkipMezzed = false
    TH.assert_false(wakes('PB'), 'AESkipMezzed off: cast')

    setup(95, 0)
    mezzed(2)
    TH.assert_false(wakes('PB'), 'point-blank AE, add 95 from me: cast')
    TH.assert_true(wakes('TAE'), 'targeted AE, add 5 from the target: held')
    setup(55, 0)
    mezzed(2)
    TH.assert_true(wakes('Cone'), 'cone: reaches out to its range')
    setup(33, 0)
    mezzed(2)
    TH.assert_true(wakes('PB'), 'just outside the radius: held, mobs move')
    setup(36, 0)
    mezzed(2)
    TH.assert_false(wakes('PB'), 'clear of the radius: cast')

    -- ── When a mob comes off the list ───────────────────────────────────────
    setup()
    mezzed(2, 18)
    MockMQ.setTime(1000 + 17000)
    TH.assert_true(wakes('PB'), 'mez still running: held')
    MockMQ.setTime(1000 + 18000)
    TH.assert_false(wakes('PB'), 'mez over: cast')
    setup()
    mezzed(2)
    spawns[2].dead = true
    TH.assert_false(wakes('PB'), 'dead: cast')
    setup()
    mezzed(2)
    mezzed(2, 0)
    TH.assert_false(wakes('PB'), 'the mezzer says it is awake: cast')
    setup()
    mezzed(2, 18, 51)
    TH.assert_false(wakes('PB'), 'a mezzer in another zone: ignored')
    setup()
    mezzed(2)
    MockMQ.set('TLO.Zone.ID', 51)
    TH.assert_false(wakes('PB'), 'after zoning: forgotten')
    setup()
    mezzed(1)
    MockMQ.set('TLO.Me.X', 100)
    TH.assert_false(wakes('PB'), 'the mob I fight does not count')

    -- ── "has been awakened by": a name, not an ID ───────────────────────────
    setup()
    mezzed(2)
    MezList.broke('A fisher')
    TH.assert_false(wakes('PB'), 'broke: off the list, whatever the case')
    setup()
    mezzed(2)
    MezList.broke('A guard')
    TH.assert_true(wakes('PB'), 'another mob woke: still held')
    setup()
    spawns[3] = { 12, 0, 'a fisher' }
    mezzed(2)
    mezzed(3)
    MezList.broke('A fisher')
    TH.assert_eq((MezList.near(0, 0, 50)), 2, 'two with that name: both stay until the mezzer checks')
    mezzed(3, 0)
    TH.assert_eq((MezList.near(0, 0, 50)), 1, 'the mezzer clears the one that woke')

    -- ── The mezzer's side ───────────────────────────────────────────────────
    setup()
    MezList.share(2, 18)
    TH.assert_eq(#sent, 1, 'share: one message')
    TH.assert_eq(sent[1].t, 'MEZZED', 'share: MEZZED')
    TH.assert_eq(sent[1].d.spawnID .. '/' .. sent[1].d.seconds .. '/' .. sent[1].d.zone, '2/18/50',
        'share: spawn ID, seconds and zone')
    TH.assert_true(wakes('PB'), 'share: my own AEs are held too')
    MezList.share(2, 0)
    TH.assert_eq(sent[2].d.seconds, 0, 'share 0: tells the others it is awake')
    MezList.share(2, 0)
    TH.assert_eq(#sent, 2, 'share 0 for a mob not on the list: nothing sent')

    -- ── Mez sends it: landed, still mezzed, and awake again ──────────────────
    package.loaded['modules.cc.mez'] = nil
    local Mez = require('modules.cc.mez')
    require('modules.core.config')._setCfg({})
    setup()
    local left, result = 0, 'CAST_SUCCESS'
    MockMQ.set('TLO.Target.ID', 2)
    MockMQ.set('TLO.Target.Mezzed.Name', function() return left > 0 and 'Slumber' or nil end)
    MockMQ.set('TLO.Target.BuffDuration', function() return { TotalSeconds = function() return left end } end)
    MockMQ.set('TLO.Me.Class.ShortName', 'BRD')
    MockMQ.set('TLO.Spell', function() return { MyDuration = { TotalSeconds = function() return 18 end } } end)
    local st = { session = { zoneName = 'z', infoFileName = 'i' }, timers = {},
                 mez = { immuneIDs = '', immuneList = '', immuneNotified = {} } }
    Mez.init(st, { debug = function() end, zoneIniGet = function() return nil end },
        { castWhat = function() return result end }, nil, { announce = function() end })
    st.mez.spell = 'Slumber'  -- init reads it from the config
    Mez._mezMobs(2, 1)
    TH.assert_eq(#sent == 1 and sent[1].d.seconds, 18, 'mez landed: shared for its full duration')
    left = 9
    Mez._mezMobs(2, 1)
    TH.assert_eq(#sent == 2 and sent[2].d.seconds, 9, 'still mezzed: shared with the time left')
    left, result = 0, 'CAST_INTERRUPTED'
    Mez._mezMobs(2, 1)
    TH.assert_eq(#sent == 3 and sent[3].d.seconds, 0, 'awake and not re-mezzed: the others are told')

    -- ── The AE list ──────────────────────────────────────────────────────────
    package.loaded['modules.combat.abilities'] = nil
    local Abilities = require('modules.combat.abilities')
    local Config = require('modules.core.config')
    local realGet = Config.get
    local function ae(entry, haters)
        setup()
        mezzed(2)
        state.combat.aeOn, state.combat.aeRadius, state.combat.aggroTargetID = true, 75, '1'
        MockMQ.set('TLO.SpawnCount', function() return function() return haters end end)
        local cast
        Abilities.init(state, { debug = function() end },
            { castWhat = function(s) cast = s; return 'CAST_SUCCESS' end }, nil, nil, { mobRadar = function() end })
        Config.get = function(_, k, d)
            if k == 'AE' then return { entry } elseif k == 'AESize' then return '1' end
            return d
        end
        local ok, err = pcall(Abilities.aeCheck)
        Config.get = realGet
        if not ok then error(err, 0) end
        return cast
    end
    TH.assert_nil(ae('PB|1|Mob', 2), 'AE list: held next to a mezzed mob')
    TH.assert_nil(ae('PB|1|Single', 2), 'AE list: Single entries too')
    TH.assert_eq(ae('TAE|1|Mob', 2), 'TAE', 'AE list: one that misses the mezzed mob is cast')
    TH.assert_nil(ae('TAE|2|Mob', 2), 'AE list: a mezzed mob is not counted')
    TH.assert_eq(ae('TAE|2|Mob', 3), 'TAE', 'AE list: two awake mobs meet a count of 2')

    -- ── The break message reaches the list, mezzer or not ────────────────────
    local mq = require('mq')
    local realEvent, handlers = mq.event, {}
    mq.event = function(name, _, cb) handlers[name] = cb end
    package.loaded['modules.control.events'] = nil
    local Events = require('modules.control.events')
    setup()
    Events.register({ combat = {}, mez = { on = 0 } }, { debug = function() end }, {}, {}, nil)
    mq.event = realEvent
    mezzed(2)
    for name, cb in pairs(handlers) do
        if name:find('MezBroke') then cb(nil, 'A fisher', 'Someone') end
    end
    TH.assert_false(wakes('PB'), 'MezBroke event: off the list, also on a character that does not mez')

    package.loaded['modules.control.events'] = nil
    package.loaded['modules.cc.mez'] = nil
    package.loaded['modules.combat.abilities'] = nil
    package.loaded['modules.cc.mezlist'] = nil
end

return M
