-- tests/unit/test_charm.lua
-- Tests for the Charm module: Charm.init (iAmACharmClass flag, INI defaults),
-- Charm.resetFight (array/timer clear + petId preservation), Charm.check (which mob
-- is charmed) and Charm.cast results.
-- Requires mock injection (useMock=true) because charm.lua calls mq.TLO.*.
---@diagnostic disable: cast-local-type, duplicate-set-field
local M = {}

-- Build a minimal state table that satisfies every field charm.lua touches.
local function makeState(overrides)
    local arr = {}
    for i = 1, 50 do arr[i] = {0, 0, 'NULL'} end
    local s = {
        session = {
            iAmACharmClass = false,
            iAmABard       = false,
            infoFileName   = 'KissAssist_Info.ini',
        },
        combat  = { xTSlot = 0 },
        misc    = { dmz = false },
        arrays  = { charmArray = arr },
        charm   = {
            on          = false,
            radius      = 50,
            minLevel    = 5,
            maxLevel    = 0,
            spell       = '',
            keep        = false,
            petId       = 0,
            petZone     = '',
            immuneList  = '',
            aaImmune    = false,
            immuneIds   = '',
            mobCount    = 0,
            mobAECount  = 0,
            aeClosest   = 0,
            mobDone     = false,
            slotTimers  = {},
            cmTimers    = {},
            count       = {},
        },
    }
    if overrides then
        for k, v in pairs(overrides) do s[k] = v end
    end
    return s
end

local function makeUtils()
    return {
        debug = function() end,
        -- Charm reads its zone lists through Utils.zoneIniGet (PR #249); read
        -- through the mocked TLO.Ini like the real helper's first lookup.
        zoneIniGet = function(file, zone, key)
            local v = require('mq').TLO.Ini(file, zone, key)()
            if v == nil or v == '' then return nil end
            return v
        end,
    }
end

-- Minimal no-op stubs for cast/pet/bard/comms.
local function makeStubs()
    local noop = {}
    return noop, noop, noop, noop
end

-- Set standard TLO mocks needed by every Charm.init call.
-- mq.TLO.Ini(file, section, key, default)() must return a callable result.
local function setupInitMocks(MockMQ, class, zone)
    MockMQ.reset()
    MockMQ.set('TLO.Me.Class.ShortName', class or 'ENC')
    MockMQ.set('TLO.Zone.ShortName',     zone  or 'testzone')
    -- TLO.Ini is called as: mq.TLO.Ini(file, section, key, default)()
    -- The first () invokes the proxy with args → must return something callable.
    MockMQ.set('TLO.Ini', function() return function() return 'NULL' end end)
end

function M.run(TH, MockMQ)
    local Charm = require('modules.cc.charm')

    TH.setSuite('test_charm')

    -- -----------------------------------------------------------------------
    -- Suite 1: iAmACharmClass flag set by Charm.init
    -- -----------------------------------------------------------------------

    local charmClasses = {'ENC', 'DRU', 'NEC', 'BRD'}
    for _, cls in ipairs(charmClasses) do
        setupInitMocks(MockMQ, cls)
        local state = makeState()
        local utils = makeUtils()
        local cast, pet, bard, comms = makeStubs()
        Charm.init(state, utils, cast, pet, bard, comms)
        TH.assert_true(state.session.iAmACharmClass,
            'iAmACharmClass=true for class=' .. cls)
    end

    local nonCharmClasses = {'WAR', 'PAL', 'RNG', 'ROG', 'SHD', 'CLR', 'SHM', 'MNK', 'MAG', 'WIZ'}
    for _, cls in ipairs(nonCharmClasses) do
        setupInitMocks(MockMQ, cls)
        local state = makeState()
        local utils = makeUtils()
        local cast, pet, bard, comms = makeStubs()
        Charm.init(state, utils, cast, pet, bard, comms)
        TH.assert_false(state.session.iAmACharmClass,
            'iAmACharmClass=false for class=' .. cls)
    end

    -- -----------------------------------------------------------------------
    -- Suite 2: INI defaults applied by Charm.init (Config not loaded → all defaults)
    -- -----------------------------------------------------------------------

    setupInitMocks(MockMQ, 'ENC', 'myzone')
    local state2 = makeState()
    local cast2, pet2, bard2, comms2 = makeStubs()
    Charm.init(state2, makeUtils(), cast2, pet2, bard2, comms2)

    TH.assert_false(state2.charm.on,       'charm.on default = false')
    TH.assert_eq(state2.charm.spell,    '', 'charm.spell default = ""')
    TH.assert_eq(state2.charm.minLevel,  5, 'charm.minLevel default = 5')
    TH.assert_eq(state2.charm.maxLevel,  0, 'charm.maxLevel default = 0')
    TH.assert_eq(state2.charm.radius,   50, 'charm.radius default = 50')
    TH.assert_false(state2.charm.keep,     'charm.keep default = false')
    TH.assert_eq(state2.charm.immuneList,'','charm.immuneList default = ""')

    -- Slot timer tables initialised to 0 for all 30 slots
    for i = 1, 30 do
        TH.assert_eq(state2.charm.slotTimers[i], 0,
            'slotTimers[' .. i .. '] init = 0')
        TH.assert_eq(state2.charm.count[i], 0,
            'count[' .. i .. '] init = 0')
    end

    -- -----------------------------------------------------------------------
    -- Suite 3: Charm.resetFight — clears array and timers, preserves petId/petZone
    -- -----------------------------------------------------------------------

    setupInitMocks(MockMQ, 'ENC')
    local state3 = makeState()
    local cast3, pet3, bard3, comms3 = makeStubs()
    Charm.init(state3, makeUtils(), cast3, pet3, bard3, comms3)

    -- Dirty the state
    local arr3 = state3.arrays.charmArray
    arr3[1][1] = 9001; arr3[1][2] = 55; arr3[1][3] = 'Goblin'
    arr3[5][1] = 9002; arr3[5][2] = 40; arr3[5][3] = 'Orc'
    state3.charm.slotTimers[1] = 9999
    state3.charm.slotTimers[5] = 8888
    state3.charm.count[1]      = 3
    state3.charm.mobCount      = 7
    state3.charm.mobAECount    = 4
    state3.charm.aeClosest     = 9002
    state3.charm.mobDone       = true
    -- Set petId/petZone — should survive reset
    state3.charm.petId   = 12345
    state3.charm.petZone = 'crushbone'

    Charm.resetFight()

    -- Array entries cleared
    TH.assert_eq(arr3[1][1], 0,      'resetFight: arr[1].id cleared')
    TH.assert_eq(arr3[1][2], 0,      'resetFight: arr[1].level cleared')
    TH.assert_eq(arr3[1][3], 'NULL', 'resetFight: arr[1].name cleared')
    TH.assert_eq(arr3[5][1], 0,      'resetFight: arr[5].id cleared')
    TH.assert_eq(arr3[5][3], 'NULL', 'resetFight: arr[5].name cleared')

    -- Timers and counts reset
    TH.assert_eq(state3.charm.slotTimers[1], 0, 'resetFight: slotTimers[1] = 0')
    TH.assert_eq(state3.charm.slotTimers[5], 0, 'resetFight: slotTimers[5] = 0')
    TH.assert_eq(state3.charm.count[1],      0, 'resetFight: count[1] = 0')

    -- Mob counts reset
    TH.assert_eq(state3.charm.mobCount,   0,    'resetFight: mobCount = 0')
    TH.assert_eq(state3.charm.mobAECount, 0,    'resetFight: mobAECount = 0')
    TH.assert_eq(state3.charm.aeClosest,  0,    'resetFight: aeClosest = 0')
    TH.assert_false(state3.charm.mobDone,       'resetFight: mobDone = false')

    -- petId and petZone preserved for CharmKeep recharm
    TH.assert_eq(state3.charm.petId,   12345,        'resetFight: petId preserved')
    TH.assert_eq(state3.charm.petZone, 'crushbone',  'resetFight: petZone preserved')

    -- -----------------------------------------------------------------------
    -- Suite 4: resetFight no-op when _state not set (called before init)
    -- -----------------------------------------------------------------------

    -- Evict charm from cache so it has a fresh _state=nil
    package.loaded['modules.cc.charm'] = nil
    local Charm2 = require('modules.cc.charm')
    local ok = pcall(function() Charm2.resetFight() end)
    TH.assert_true(ok, 'resetFight before init: no error (early return)')
    package.loaded['modules.cc.charm'] = nil  -- evict so caller re-requires Charm

    -- -----------------------------------------------------------------------
    -- Suite 5: Charm.check picks the mob: level range, body type, immune lists,
    -- slot timer, CharmKeep, mana, and the class / on-off / pet gates.
    -- -----------------------------------------------------------------------
    local Charm5 = require('modules.cc.charm')
    local st5, tried
    -- o: class, level, body, plus charm fields to override in o.charm
    local function check(o)
        setupInitMocks(MockMQ, o.class or 'ENC', 'myzone')
        st5 = makeState()
        st5.session.iAmABard = o.class == 'BRD'
        st5.combat.myTargetID = 0
        Charm5.init(st5, makeUtils(), {}, {}, {}, { announce = function() end })
        st5.charm.on, st5.charm.spell = true, 'Charm Spell'
        for k, v in pairs(o.charm or {}) do st5.charm[k] = v end
        st5.arrays.charmArray[1] = { 700, o.level or 50, 'a wolf' }
        local yes = function() return function() return true end end
        MockMQ.set('TLO.Me.SpellReady', yes)
        MockMQ.set('TLO.Me.Gem', yes)
        MockMQ.set('TLO.Me.AltAbility', function() return function() return nil end end)
        MockMQ.set('TLO.Me.AltAbilityReady', function() return function() return false end end)
        MockMQ.set('TLO.Me.CurrentMana', o.mana or 1000)
        MockMQ.set('TLO.Me.Pet.ID', o.pet or 0)
        MockMQ.set('TLO.Me.XTarget', function() return nil end)
        MockMQ.set('TLO.Spell', function() return { Mana = function() return 100 end } end)
        MockMQ.set('TLO.SpawnCount', function() return function() return 0 end end)
        MockMQ.set('TLO.Spawn', function()
            return { ID = function() return 700 end, Type = function() return o.type or 'NPC' end,
                     Body = { Name = function() return o.body or 'Humanoid' end },
                     LineOfSight = function() return true end, Distance = function() return 10 end }
        end)
        tried = 0
        Charm5.cast = function() tried = tried + 1 end
        Charm5.check('test')
        return tried
    end
    TH.assert_eq(check({}), 1, 'enchanter: any body type is charmed')
    TH.assert_eq(check({ class = 'WAR' }), 0, 'not a charm class: nothing')
    TH.assert_eq(check({ charm = { on = false } }), 0, 'CharmOn 0: nothing')
    TH.assert_eq(check({ pet = 42 }), 0, 'has a pet: nothing')
    TH.assert_eq(check({ class = 'DRU', body = 'Animal' }), 1, 'druid: an animal is charmed')
    TH.assert_eq(check({ class = 'DRU' }), 0, 'druid: anything else is skipped')
    TH.assert_eq(check({ class = 'NEC', body = 'Undead' }), 1, 'necromancer: an undead is charmed')
    TH.assert_eq(check({ class = 'NEC' }), 0, 'necromancer: anything else is skipped')
    TH.assert_eq(check({ class = 'BRD' }), 1, 'bard: charmed')
    TH.assert_true(MockMQ.cmdCalled('/squelch /attack off'), 'bard: attack goes off before the charm')
    local range = { minLevel = 40, maxLevel = 60 }
    TH.assert_eq(check({ level = 39, charm = range }), 0, 'below CharmMinLevel: skipped')
    TH.assert_eq(check({ level = 40, charm = range }), 1, 'at CharmMinLevel: charmed')
    TH.assert_eq(check({ level = 60, charm = range }), 1, 'at CharmMaxLevel: charmed')
    TH.assert_eq(check({ level = 61, charm = range }), 0, 'above CharmMaxLevel: skipped')
    TH.assert_eq(check({ level = 120, charm = { maxLevel = 0 } }), 1, 'CharmMaxLevel 0: no upper limit')
    TH.assert_eq(check({ charm = { immuneList = 'a bear, A Wolf' } }), 0, "on the zone's immune list: skipped")
    TH.assert_eq(check({ charm = { immuneList = 'a wolf pup' } }), 1, 'a longer name on the list does not count')
    TH.assert_eq(check({ charm = { immuneIds = '|700' } }), 0, 'immune by ID this session: skipped')
    TH.assert_eq(check({ charm = { immuneIds = '|7001|700' } }), 0, 'immune by ID, second on the list: skipped')
    TH.assert_eq(check({ charm = { immuneIds = '|7001' } }), 1, 'another immune ID starting with the same digits does not count')
    TH.assert_eq(check({ mana = 99 }), 0, 'not enough mana: skipped')
    TH.assert_eq(check({ type = 'Corpse' }), 0, 'dead: skipped')
    TH.assert_eq(st5.arrays.charmArray[1][1], 0, 'dead: its slot is cleared')
    TH.assert_eq(check({ charm = { slotTimers = { os.clock() + 30 } } }), 0, 'charmed a moment ago: not charmed again yet')
    TH.assert_eq(check({ charm = { keep = true, petId = 700, petZone = 'myzone' } }), 1, 'CharmKeep: the kept pet is charmed')
    TH.assert_eq(check({ charm = { keep = true, petId = 701, petZone = 'myzone' } }), 0, 'CharmKeep: another mob is not')
    TH.assert_eq(check({ charm = { keep = true, petId = 700, petZone = 'elsewhere' } }), 0, 'CharmKeep: nothing in another zone')

    -- -----------------------------------------------------------------------
    -- Suite 6: Charm.cast results (#390). A CAST_SUCCESS only counts when the
    -- mob became our pet; resisted / immune results are handled.
    -- -----------------------------------------------------------------------
    package.loaded['modules.cc.charm'] = nil
    local Charm6 = require('modules.cc.charm')
    local MOB = 700
    local st6 = makeState()
    local said, results, casts = {}, {}, 0
    local cast6  = { castWhat = function()
        casts = casts + 1
        return table.remove(results, 1) or 'CAST_SUCCESS'
    end }
    local comms6 = { announce = function(msg) said[#said + 1] = msg end }
    setupInitMocks(MockMQ, 'BRD')
    Charm6.init(st6, makeUtils(), cast6, {}, {}, comms6)
    st6.charm.spell = 'Charm Song'

    local petID = 0  -- what Me.Pet.ID() returns; a function of casts when set below
    local function cseed()
        MockMQ.reset()
        said, results, casts = {}, {}, 0
        st6.charm.count[1], st6.charm.slotTimers[1], st6.charm.immuneIds = 0, 0, ''
        MockMQ.set('TLO.Me.Combat', false)
        MockMQ.set('TLO.Target.ID', MOB)
        MockMQ.set('TLO.Target.BuffsPopulated', true)
        MockMQ.set('TLO.Target.Buff', function() return function() return nil end end)
        MockMQ.set('TLO.Target.CleanName', 'a wolf')
        MockMQ.set('TLO.Spell', function() return { Duration = { TotalSeconds = function() return 60 end } } end)
        MockMQ.set('TLO.Me.Pet.ID', function() return type(petID) == 'function' and petID() or petID end)
    end
    local function saidHas(text)
        for _, m in ipairs(said) do if m:find(text, 1, true) then return true end end
        return false
    end

    -- Landed: the mob is our pet.
    cseed()
    petID = MOB
    Charm6.cast(MOB, 1)
    TH.assert_true(saidHas('JUST CHARMED'), 'charm landed (mob is our pet): JUST CHARMED')
    TH.assert_eq(st6.charm.count[1], 1, 'charm landed: count 1')
    TH.assert_near(st6.charm.slotTimers[1] - os.clock(), 54, 1, 'charm landed: charm again at 90% of the 60 s duration')
    TH.assert_eq(casts, 1, 'charm landed: cast once')

    -- CAST_SUCCESS but the mob never became our pet: a resist, retried once.
    cseed()
    petID = 0
    Charm6.cast(MOB, 1)
    TH.assert_false(saidHas('JUST CHARMED'), 'success without pet: no JUST CHARMED')
    TH.assert_true(saidHas('CHARM Resisted'), 'success without pet: CHARM Resisted')
    TH.assert_eq(st6.charm.slotTimers[1], 0, 'success without pet: no slot timer')
    TH.assert_eq(casts, 2, 'success without pet: retried once')

    -- No pet after the first cast, pet after the retry.
    cseed()
    petID = function() return casts >= 2 and MOB or 0 end
    Charm6.cast(MOB, 1)
    TH.assert_true(saidHas('CHARM Resisted') and saidHas('JUST CHARMED'), 'first missed, retry landed: resisted then JUST CHARMED')
    TH.assert_true(st6.charm.slotTimers[1] > 0, 'retry landed: slot timer set')

    -- A real resist then immune (the bard's result now reaches Charm.cast).
    cseed()
    petID = 0
    results = { 'CAST_RESISTED', 'CAST_IMMUNE' }
    Charm6.cast(MOB, 1)
    TH.assert_true(saidHas('CHARM Resisted') and saidHas('CHARM IMMUNE'), 'resisted then immune: both announced')
    TH.assert_true(st6.charm.immuneIds:find('|700', 1, true) ~= nil, 'immune: mob added to the charm immune IDs')
    TH.assert_false(saidHas('JUST CHARMED'), 'resisted then immune: no JUST CHARMED')

    package.loaded['modules.cc.charm'] = nil
end

return M
