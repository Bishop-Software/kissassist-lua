-- tests/unit/test_mez_announce.lua
-- Mez results are announced to the group through Comms.announce, as the mac's
-- BroadCast g (#389): MEZZING / ReMEZZING before the cast, JUST (RE)MEZZED when
-- it lands, MEZ Resisted, MEZ Debuffed, MEZ Immune, and the AE mez lines
-- (mac:7452, 7471-7479, 7514-7543, 8222).
local M = {}

function M.run(TH, MockMQ)
    TH.setSuite('test_mez_announce')

    local Config = require('modules.core.config')
    package.loaded['modules.cc.mez'] = nil
    local Mez = require('modules.cc.mez')
    MockMQ.reset()
    Config._setCfg({})

    local ADD, OTHER = 500, 501
    local SPELL = 'Slumber of the Diabolist'
    local st = {
        session = { zoneName = 'Lavastorm', infoFileName = 'KissAssist_Info.ini' },
        mez     = { immuneIDs = '', immuneList = '', aaImmune = false, immuneNotified = {} },
        timers  = {},
    }
    local msgs, results, casts = {}, {}, 0
    local comms = { announce = function(msg, color) msgs[#msgs + 1] = (color or '?') .. ' ' .. msg end }
    Mez.init(st, { debug = function() end, zoneIniGet = function() return nil end,
        bookSlot = require('modules.core.utils').bookSlot }, {
        castWhat = function()
            casts = casts + 1
            return table.remove(results, 1) or 'CAST_SUCCESS'
        end,
        bardOffMezTarget = function() end,
    }, nil, comms)

    local mezLeft = 0  -- seconds of our mez on the mob before the cast (0 = not mezzed)
    local function seed(class)
        MockMQ.reset()
        msgs, results, casts = {}, {}, 0
        st.timers.mezTimer1 = 0
        st.mez.spell = SPELL
        st.session.iAmABard = class == 'BRD'
        MockMQ.setTime(100000)
        MockMQ.set('TLO.Me.Class.ShortName', class or 'BRD')
        MockMQ.set('TLO.Target.ID', ADD)
        MockMQ.set('TLO.Target.Mezzed.Name', function() return mezLeft > 0 and SPELL .. ' Rk. II' or nil end)
        MockMQ.set('TLO.Target.BuffDuration', function() return { TotalSeconds = function() return mezLeft end } end)
        MockMQ.set('TLO.Spell', function()
            return { Duration   = setmetatable({ TotalSeconds = function() return 18 end },
                                               { __call = function() return 3 end }),
                     MyDuration = { TotalSeconds = function() return 18 end } }
        end)
        MockMQ.set('TLO.Spawn', function() return { CleanName = function() return 'an add' end } end)
        MockMQ.set('TLO.Me.Invis', false)
        MockMQ.set('TLO.Me.Combat', false)
    end
    local function said() return table.concat(msgs, ' | ') end

    -- ── A new mob: MEZZING, then JUST MEZZED ────────────────────────────────
    seed('BRD')
    mezLeft = 0
    Mez._mezMobs(ADD, 1)
    TH.assert_eq(said(), 'w MEZZING-> an add <- ID:500 | g JUST MEZZED -> ' .. SPELL .. ' on an add:500',
        'landed: MEZZING then JUST MEZZED')

    -- The same mob in the slot again: ReMEZZING, JUST REMEZZED.
    seed('BRD')
    Mez._mezMobs(ADD, 1)
    TH.assert_eq(said(), 'w ReMEZZING-> an add <- ID:500 | g JUST REMEZZED -> ' .. SPELL .. ' on an add:500',
        're-mez of the same mob: ReMEZZING then JUST REMEZZED')

    -- A different mob in that slot: MEZZING again.
    seed('BRD')
    Mez._mezMobs(OTHER, 1)
    TH.assert_eq(msgs[1], 'w MEZZING-> an add <- ID:501', 'new mob in the slot: MEZZING, not ReMEZZING')

    -- ── Resisted, then landed on the retry ──────────────────────────────────
    st.mez.mezCount = {}
    seed('BRD')
    results = { 'CAST_RESISTED', 'CAST_SUCCESS' }
    Mez._mezMobs(ADD, 1)
    TH.assert_eq(said(), 'w MEZZING-> an add <- ID:500 | y MEZ Resisted -> an add <- ID:500 | g JUST MEZZED -> '
        .. SPELL .. ' on an add:500', 'resisted then landed: MEZZING, MEZ Resisted, JUST MEZZED')

    -- Resisted twice: one MEZ Resisted (the mac announces only the one with a retry left).
    st.mez.mezCount = {}
    seed('BRD')
    results = { 'CAST_RESISTED', 'CAST_RESISTED' }
    Mez._mezMobs(ADD, 1)
    TH.assert_eq(said(), 'w MEZZING-> an add <- ID:500 | y MEZ Resisted -> an add <- ID:500',
        'resisted twice: MEZZING and one MEZ Resisted, no landed line')
    TH.assert_eq(casts, 2, 'resisted twice: cast twice')

    -- Reported resisted, but our mez is on the mob: counts as landed.
    st.mez.mezCount = {}
    seed('BRD')
    results = { 'CAST_RESISTED' }
    MockMQ.set('TLO.Target.Mezzed.Name', function() return casts > 0 and SPELL or nil end)
    MockMQ.set('TLO.Target.BuffDuration', function() return { TotalSeconds = function() return casts > 0 and 18 or 0 end } end)
    Mez._mezMobs(ADD, 1)
    TH.assert_eq(said(), 'w MEZZING-> an add <- ID:500 | g JUST MEZZED -> ' .. SPELL .. ' on an add:500',
        'resisted but mezzed: JUST MEZZED, no MEZ Resisted')

    -- ── Immune: MEZ Immune ... Skipping., once per mob ──────────────────────
    st.mez.mezCount = {}
    seed('BRD')
    results = { 'CAST_IMMUNE' }
    Mez._mezMobs(ADD, 1)
    TH.assert_eq(said(), 'w MEZZING-> an add <- ID:500 | r MEZ Immune -> an add <- ID:500 Skipping.',
        'immune: MEZ Immune ... Skipping.')
    seed('BRD')
    results = { 'CAST_IMMUNE' }
    Mez._mezMobs(ADD, 1)
    TH.assert_eq(#msgs, 1, 'immune again: already on the skip list, not announced twice')
    st.mez.immuneIDs = ''

    -- ── Already mezzed: nothing cast, nothing announced; the next mez is a re-mez ──
    st.mez.mezCount = {}
    seed('BRD')
    mezLeft = 12
    Mez._mezMobs(ADD, 1)
    TH.assert_eq(#msgs, 0, 'already mezzed: no announcement')
    TH.assert_eq(casts, 0, 'already mezzed: no cast')
    seed('BRD')
    mezLeft = 0
    Mez._mezMobs(ADD, 1)
    TH.assert_eq(msgs[1], 'w ReMEZZING-> an add <- ID:500', 'after an already-mezzed skip: ReMEZZING (mac:7509)')

    -- ── Necro: MEZZING, but no JUST MEZZED (mac:7592) ───────────────────────
    st.mez.mezCount = {}
    seed('NEC')
    Mez._mezMobs(ADD, 1)
    TH.assert_eq(said(), 'w MEZZING-> an add <- ID:500', 'necro landed: no JUST MEZZED')

    -- ── Enchanter debuff on resist: MEZ Debuffed (mac:7543) ─────────────────
    st.mez.mezCount = {}
    st.mez.mezDebuffOnResist, st.mez.mezDebuffSpell = true, 'Tashan'
    seed('ENC')
    results = { 'CAST_RESISTED', 'CAST_SUCCESS', 'CAST_SUCCESS' }  -- mez, debuff, mez
    Mez._mezMobs(ADD, 1)
    TH.assert_eq(said(), 'w MEZZING-> an add <- ID:500 | y MEZ Resisted -> an add <- ID:500 | '
        .. 'y MEZ Debuffed -> an add <- ID:500 | g JUST MEZZED -> ' .. SPELL .. ' on an add:500',
        'enchanter: resisted, debuffed, landed')
    st.mez.mezCount = {}
    seed('ENC')
    results = { 'CAST_RESISTED', 'CAST_RESISTED', 'CAST_SUCCESS' }  -- debuff resisted
    Mez._mezMobs(ADD, 1)
    TH.assert_false(said():find('Debuffed', 1, true) ~= nil, 'enchanter: debuff not landed, no MEZ Debuffed')
    st.mez.mezDebuffOnResist, st.mez.mezDebuffSpell = false, ''

    -- ── AE mez ──────────────────────────────────────────────────────────────
    local AE = 'Wave of Nocturn'
    local function aeSeed(class)
        seed(class)
        st.mez.aeSpell = AE
        st.session.chaseAssist = false
        local none = function() return function() return nil end end
        MockMQ.set('TLO.Me.Book', function() return function() return 7 end end)
        MockMQ.set('TLO.Me.AltAbility', none)
        MockMQ.set('TLO.Me.Gem', none)
        MockMQ.set('TLO.Me.GemTimer', function() return function() return 0 end end)
    end

    aeSeed('BRD')
    Mez._mezMobsAE(ADD)
    TH.assert_eq(said(), 'y MEZZING-> AE Mezzing Now - ' .. AE, 'bard AE: MEZZING-> AE Mezzing Now')

    aeSeed('ENC')
    Mez._mezMobsAE(ADD)
    TH.assert_eq(said(), 'y Casting AE Mez-> ' .. AE .. ' | g AE MEZ Complete-> ' .. AE,
        'enchanter AE landed: Casting AE Mez, AE MEZ Complete')

    aeSeed('ENC')
    results = { 'CAST_FIZZLE' }
    Mez._mezMobsAE(ADD)
    TH.assert_eq(said(), 'y Casting AE Mez-> ' .. AE .. ' | y AE MEZ ' .. AE .. ' Failed -> CAST_FIZZLE',
        'enchanter AE failed: AE MEZ ... Failed')

    -- ── No Comms (tests, early start): falls back to a local line ───────────
    package.loaded['modules.cc.mez'] = nil
    Mez = require('modules.cc.mez')
    Mez.init(st, { debug = function() end, zoneIniGet = function() return nil end,
        bookSlot = require('modules.core.utils').bookSlot }, {
        castWhat = function() return 'CAST_SUCCESS' end,
        bardOffMezTarget = function() end,
    }, nil, nil)
    local printed = {}
    local oldPrintf = printf
    printf = function(fmt, ...) printed[#printed + 1] = string.format(fmt, ...) end  -- luacheck: ignore 121
    seed('BRD')
    mezLeft = 0
    local ok = pcall(Mez._mezMobs, ADD, 1)
    printf = oldPrintf  -- luacheck: ignore 121
    TH.assert_true(ok, 'no Comms: no error')
    TH.assert_eq(printed[1], '\awMEZZING-> an add <- ID:500', 'no Comms: printed locally')

    package.loaded['modules.cc.mez'] = nil
end

return M
