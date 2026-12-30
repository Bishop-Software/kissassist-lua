-- tests/unit/test_bard_mez.lua
-- A bard's mez is cast directly, not queued through MQ2Medley: a queued song
-- reported CAST_SUCCESS once it started, so a resist or immune never reached
-- mezMobs (the add counted as mezzed and was left on the bard). After the mez,
-- before the medley resumes, the bard targets the kill target again so melee
-- songs don't break the mez (mac:7501-7502, 7569).
---@diagnostic disable: need-check-nil
local M = {}

function M.run(TH, MockMQ)
    local mq = require('mq')
    TH.setSuite('test_bard_mez')

    package.loaded['modules.cast'] = nil
    local Cast = require('modules.cast')

    local ADD, KILL = 500, 400
    local state = {
        session = { iAmABard = true },
        cast    = {},
        buffs   = {},
        combat  = { myTargetID = KILL, combatStart = true },
    }
    Cast.init(state, {
        debug           = function() end,
        resolveCastRank = function(n) return n end,
        pullAggroID     = function() return 0 end,
    })
    local calls = {}
    local function rec(name) return function() calls[#calls + 1] = name; return 'CAST_SUCCESS' end end
    Cast.setBard({ pauseMedley = rec('pause'), resumeMedley = rec('resume'), queueCast = rec('queue') })

    -- castSpell's result: what the chat event sets while the song is playing,
    -- and the spell a resist line named.
    local songResult, resistedName = 'CAST_SUCCESS', 'Slumber of the Diabolist Rk. II'
    local function seed()
        MockMQ.reset()
        calls = {}
        local none = function() return function() return nil end end
        MockMQ.set('TLO.Spell', function()
            return {
                TargetType  = function() return 'Single' end,
                CastTime    = function() return 3000 end,
                SpellType   = function() return 'Detrimental' end,
                Mana        = function() return 0 end,
                RecastTime  = { TotalSeconds = function() return 99 end },
            }
        end)
        MockMQ.set('TLO.Me.AltAbility', function() return { ID = function() return nil end } end)
        MockMQ.set('TLO.Me.AltAbilityReady', none)
        MockMQ.set('TLO.Me.CombatAbility', none)
        MockMQ.set('TLO.Me.CombatAbilityReady', none)
        MockMQ.set('TLO.Me.AbilityReady', none)
        MockMQ.set('TLO.Me.ItemReady', none)
        MockMQ.set('TLO.Me.Skill', none)
        MockMQ.set('TLO.Me.Book', function() return function() return 3 end end)
        MockMQ.set('TLO.Me.Gem', function() return function() return 3 end end)
        MockMQ.set('TLO.Me.GemTimer', function() return function() return 0 end end)
        MockMQ.set('TLO.Me.CurrentMana', 1000)
        MockMQ.set('TLO.FindItem', function() return { ID = function() return nil end } end)
        MockMQ.set('TLO.InvSlot', function() return { Item = { Name = function() return nil end } } end)
        MockMQ.set('TLO.Me.Invis', false)
        MockMQ.set('TLO.Me.Moving', false)
        MockMQ.set('TLO.Me.Sitting', false)
        MockMQ.set('TLO.Me.Stunned', false)
        -- The song has ended by the first poll; the chat event set its result.
        MockMQ.set('TLO.Me.Casting.ID', function()
            state.cast.castReturn = songResult
            if songResult == 'CAST_RESISTED' then state.cast.lastResisted = resistedName end
            return 0
        end)
        MockMQ.set('TLO.Target.ID', ADD)  -- castWhat is already on the add
        MockMQ.set('TLO.Spawn', function() return { ID = function() return KILL end } end)
    end
    local function order() return table.concat(calls, ',') end

    -- ── A resisted mez comes back as CAST_RESISTED ──────────────────────────
    seed()
    songResult = 'CAST_RESISTED'
    local r = Cast.castWhat('Slumber of the Diabolist', ADD, 'MezMobs')
    TH.assert_eq(r, 'CAST_RESISTED', 'bard mez resisted: castWhat reports CAST_RESISTED')
    TH.assert_eq(order(), 'pause,resume', 'bard mez: medley paused and resumed, not queued')
    TH.assert_true(MockMQ.cmdMatched('^/cast "Slumber of the Diabolist"'), 'bard mez: cast directly with /cast')
    TH.assert_true(MockMQ.cmdCalled('/squelch /target id 400'), 'bard mez: kill target targeted again before resuming')

    -- ── A resist line from a melee song doesn't count against the mez ───────
    seed()
    songResult, resistedName = 'CAST_RESISTED', "Nord's Disdain Rk. II"
    TH.assert_eq(Cast.castWhat('Slumber of the Diabolist', ADD, 'MezMobs'), 'CAST_SUCCESS',
        "bard mez: another song's resist line isn't the mez's result")
    resistedName = 'Slumber of the Diabolist Rk. II'

    -- ── sameSpell ───────────────────────────────────────────────────────────
    TH.assert_true(Cast.sameSpell('Slumber of the Diabo Rk. II', 'slumber of the diabo'), 'sameSpell: rank and case ignored')
    TH.assert_false(Cast.sameSpell("Nord's Disdain Rk. II", 'Slumber of the Diabo'), 'sameSpell: different spells')
    TH.assert_false(Cast.sameSpell('', ''), 'sameSpell: empty names never match')

    -- ── Immune and success come back too ────────────────────────────────────
    seed()
    songResult = 'CAST_IMMUNE'
    TH.assert_eq(Cast.castWhat('Slumber of the Diabolist', ADD, 'Mez'), 'CAST_IMMUNE',
        'bard mez immune: castWhat reports CAST_IMMUNE')
    seed()
    songResult = 'CAST_SUCCESS'
    TH.assert_eq(Cast.castWhat('Slumber of the Diabolist', ADD, 'MezMobs'), 'CAST_SUCCESS',
        'bard mez landed: CAST_SUCCESS')

    -- ── Casting.ID stays set after the song: the window closing ends the wait ─
    -- (mac:2862); the song still shown as cast is stopped (mac:2909-2910).
    seed()
    songResult = 'CAST_SUCCESS'
    local polls = 0
    MockMQ.set('TLO.Me.Casting.ID', function() state.cast.castReturn = songResult; return 1234 end)
    MockMQ.set('TLO.Window', function()
        return { Open = function() polls = polls + 1; return polls <= 3 end }
    end)
    local t0 = os.clock()
    r = Cast.castWhat('Slumber of the Diabolist', ADD, 'MezMobs')
    TH.assert_eq(r, 'CAST_SUCCESS', 'bard mez, Casting.ID stuck: result still returned')
    TH.assert_true(os.clock() - t0 < 5, 'bard mez, Casting.ID stuck: no 30 s wait once the window closes')
    TH.assert_true(MockMQ.cmdCalled('/stopcast'), 'bard mez, Casting.ID stuck: the song is stopped')
    TH.assert_true(MockMQ.cmdCalled('/squelch /target id 400'), 'bard mez, Casting.ID stuck: back to the kill target')

    -- ── Bard charm is cast directly too (#390) ──────────────────────────────
    seed()
    songResult, resistedName = 'CAST_RESISTED', 'Charm Song'
    r = Cast.castWhat('Charm Song', ADD, 'CharmMobs')
    TH.assert_eq(r, 'CAST_RESISTED', 'bard charm resisted: castWhat reports CAST_RESISTED')
    TH.assert_eq(order(), 'pause,resume', 'bard charm: medley paused and resumed, not queued')
    TH.assert_true(MockMQ.cmdMatched('^/cast "Charm Song"'), 'bard charm: cast directly with /cast')
    TH.assert_false(MockMQ.cmdCalled('/squelch /target id 400'), 'bard charm: stays on the mob (not a mez)')
    songResult, resistedName = 'CAST_SUCCESS', 'Slumber of the Diabolist Rk. II'

    -- ── Other urgent bard casts are still queued ────────────────────────────
    seed()
    Cast.castWhat('Song of Healing', ADD, 'SingleHeal')
    TH.assert_eq(order(), 'queue,resume', 'bard heal: still queued through MQ2Medley')

    -- ── bardOffMezTarget ────────────────────────────────────────────────────
    seed()
    Cast.bardOffMezTarget(ADD)
    TH.assert_true(MockMQ.cmdCalled('/squelch /target id 400'), 'off mez target: back to the kill target')

    seed()
    state.combat.myTargetID = 0
    Cast.bardOffMezTarget(ADD)
    TH.assert_true(MockMQ.cmdCalled('/squelch /target clear'), 'off mez target: no kill target, target cleared')
    state.combat.myTargetID = KILL

    seed()
    MockMQ.set('TLO.Spawn', function() return { ID = function() return nil end } end)
    Cast.bardOffMezTarget(ADD)
    TH.assert_true(MockMQ.cmdCalled('/squelch /target clear'), 'off mez target: kill target gone, target cleared')

    seed()
    MockMQ.set('TLO.Target.ID', KILL)
    Cast.bardOffMezTarget(ADD)
    TH.assert_eq(#MockMQ.calls(), 0, 'off mez target: already off the add, nothing sent')

    package.loaded['modules.cast'] = nil

    -- ── mezMobs: already mezzed with our mez (mac:7505-7513) ────────────────
    local Config = require('modules.core.config')
    package.loaded['modules.cc.mez'] = nil
    local Mez = require('modules.cc.mez')
    MockMQ.reset()
    Config._setCfg({})
    local mst = {
        session = { zoneName = 'Lavastorm', infoFileName = 'KissAssist_Info.ini', iAmABard = true },
        mez     = { immuneIDs = '', immuneList = '', aaImmune = false, immuneNotified = {} },
        timers  = {},
    }
    local casts, offs, results = 0, 0, {}
    local steps = {}
    local function mark(s) steps[#steps + 1] = s end
    Mez.init(mst, { debug = function() end, zoneIniGet = function() return nil end }, {
        castWhat = function()
            casts = casts + 1
            mark('cast')
            return table.remove(results, 1) or 'CAST_SUCCESS'
        end,
        bardOffMezTarget = function() offs = offs + 1; mark('off') end,
    }, {
        pauseMedley  = function() mark('pause') end,
        resumeMedley = function() mark('resume') end,
    })
    mst.mez.spell = 'Slumber of the Diabolist'

    local myDur   = 18 -- the mez's duration with our focus effects
    local mezLeft = 0  -- seconds of our mez left on the mob (0 = not mezzed)
    local function mseed()
        MockMQ.reset()
        casts, offs, results, steps = 0, 0, {}, {}
        mst.timers.mezTimer1 = 0
        MockMQ.setTime(100000)
        MockMQ.set('TLO.Target.ID', ADD)
        MockMQ.set('TLO.Target.Mezzed.Name', function() return mezLeft > 0 and 'Slumber of the Diabolist Rk. II' or nil end)
        MockMQ.set('TLO.Target.BuffDuration', function() return { TotalSeconds = function() return mezLeft end } end)
        MockMQ.set('TLO.Spell', function()
            return { Duration   = { TotalSeconds = function() return 18 end },
                     MyDuration = { TotalSeconds = function() return myDur end } }
        end)
        MockMQ.set('TLO.Spawn', function() return { CleanName = function() return 'an add' end } end)
        MockMQ.set('TLO.Me.Invis', false)
        MockMQ.set('TLO.Me.Combat', false)
    end

    -- Mezzed with 12 s left (over 10% of 18 s): no cast, timer from what's left.
    mseed()
    mezLeft = 12
    Mez._mezMobs(ADD, 1)
    TH.assert_eq(casts, 0, 'already mezzed: no recast')
    TH.assert_eq(mst.timers.mezTimer1, 100000 + 10200, 'already mezzed: timer = 85% of the 12 s left')
    TH.assert_eq(offs, 1, 'already mezzed, bard: back to the kill target')

    -- Under 10% left (1 s): recast.
    mseed()
    mezLeft = 1
    Mez._mezMobs(ADD, 1)
    TH.assert_eq(casts, 1, 'mez nearly worn off: recast')

    -- Not mezzed: cast; a landed cast sets the full timer.
    mseed()
    mezLeft = 0
    Mez._mezMobs(ADD, 1)
    TH.assert_eq(casts, 1, 'not mezzed: cast once')
    TH.assert_true(mst.timers.mezTimer1 > 100000, 'not mezzed, landed: timer set')

    -- Reported resisted, but the mob shows our mez afterwards: counts as landed.
    mseed()
    mezLeft = 0
    results = { 'CAST_RESISTED' }
    MockMQ.set('TLO.Target.Mezzed.Name', function()
        return casts > 0 and 'Slumber of the Diabolist Rk. II' or nil
    end)
    MockMQ.set('TLO.Target.BuffDuration', function() return { TotalSeconds = function() return casts > 0 and 18 or 0 end } end)
    Mez._mezMobs(ADD, 1)
    TH.assert_eq(casts, 1, 'resisted but mezzed: not cast again')
    TH.assert_true(mst.timers.mezTimer1 > 100000, 'resisted but mezzed: timer set')

    -- A real resist: tried again, timer left alone after the second resist.
    mseed()
    mezLeft = 0
    results = { 'CAST_RESISTED', 'CAST_RESISTED' }
    Mez._mezMobs(ADD, 1)
    TH.assert_eq(casts, 2, 'resisted: tried again once')
    TH.assert_eq(mst.timers.mezTimer1, 0, 'resisted twice: no timer, retried next pass')

    -- ── Attack and songs stop before the mob is targeted (mac:7496-7502) ────
    local realCmd, realCmdf = mq.cmd, mq.cmdf
    local function note(c)
        if c == '/attack off' then mark('attack off') end
        if c:find('/target id ' .. ADD, 1, true) then
            mark('target')
            MockMQ.set('TLO.Target.ID', ADD)
        end
    end
    mq.cmd  = function(c) note(c); return realCmd(c) end
    mq.cmdf = function(f, ...) note(string.format(f, ...)); return realCmdf(f, ...) end

    mseed()
    mezLeft = 12
    MockMQ.set('TLO.Target.ID', KILL)
    MockMQ.set('TLO.Me.Combat', true)
    Mez._mezMobs(ADD, 1)
    TH.assert_eq(table.concat(steps, ','), 'attack off,pause,target,off,resume',
        'still mezzed: attack and songs off before targeting, resumed off the mob')

    -- castWhat resumes the songs, so they stop again before the check after a resist.
    mseed()
    mezLeft = 0
    results = { 'CAST_RESISTED', 'CAST_RESISTED' }
    Mez._mezMobs(ADD, 1)
    TH.assert_eq(table.concat(steps, ','), 'pause,cast,pause,cast,pause,off,resume',
        'resisted: songs stopped again before each check')
    mq.cmd, mq.cmdf = realCmd, realCmdf

    -- ── Timer from MyDuration, not the base duration (mac:7571) ─────────────
    mseed()
    myDur = 54
    Mez._mezMobs(ADD, 1)
    TH.assert_eq(mst.timers.mezTimer1, 100000 + 48600, 'landed: timer = 90% of the 54 s it lasts, not of 18 s')
    myDur = 18

    -- ── MezBroke clears the slot timer whatever the name's case ─────────────
    package.loaded['modules.control.events'] = nil
    local Events = require('modules.control.events')
    local realEvent, onBroke = mq.event, nil
    mq.event = function(_, pattern, cb)
        if pattern == '#1# has been awakened by #2#.' then onBroke = cb end
    end
    local est = {
        mez = { on = 1 }, combat = { myTargetID = KILL }, session = {}, misc = {},
        timers = { mezTimer1 = 5, mezTimer2 = 5, mezTimer3 = 5 },
        arrays = { mezArray = {
            { tostring(ADD), 120, 'a scorching nekhon' },
            { '501', 120, 'an infernal nekhon' },
            { tostring(KILL), 120, 'a scorching nekhon' },
        } },
    }
    Events.register(est, { debug = function() end }, {}, {}, nil)
    mq.event = realEvent
    onBroke('', 'A scorching nekhon', 'Bard')
    TH.assert_eq(est.timers.mezTimer1, 0, 'mez broke: slot timer cleared, "A" matches "a"')
    TH.assert_eq(est.timers.mezTimer2, 5, 'mez broke: another mob keeps its timer')
    TH.assert_eq(est.timers.mezTimer3, 5, 'mez broke: the kill target is left alone')

    package.loaded['modules.control.events'] = nil
    package.loaded['modules.cc.mez'] = nil
end

return M
