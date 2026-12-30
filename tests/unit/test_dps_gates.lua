-- tests/unit/test_dps_gates.lua
-- Cast.combatCast: what keeps a [DPS] entry from being cast (mob HP, DPSSkip,
-- conditions, not ready, its own timer) and how long it waits after a cast (spell
-- duration, DAMod, once / maonce, DPSInterval). Also Cast.doBurn's targets and
-- conditions.
local M = {}

function M.run(TH, MockMQ)
    TH.setSuite('test_dps_gates')
    local Cast = require('modules.cast')
    local MOB, ME, TANK, PET = 555, 7, 50, 60

    local s, cast, mobHP, duration, ready, condTrue, result
    local realCastWhat = Cast.castWhat
    ---@diagnostic disable-next-line: duplicate-set-field
    Cast.castWhat = function(name, id, _, condNo)
        cast[#cast + 1] = { name = name, id = id, condNo = condNo }
        return result
    end

    local none = function() return { ID = function() return nil end } end
    local function reset(entries)
        MockMQ.reset()
        cast, mobHP, duration, ready, condTrue, result = {}, 50, 0, true, true, 'CAST_SUCCESS'
        s = {
            session  = { iAmDead = false, iAmABard = false, iAmMA = false, role = 'assist', mainAssist = 'Tank' },
            combat   = {
                dpsArray = {}, myTargetID = MOB, slotTimers = {}, dpsImmune = {}, dpsSkip = 0, dpsInterval = 2,
                dpsOn = true, dpsOnOoc = false, assistAt = 95, meleeOn = false, targetSwitchingOn = false,
                manualTargetMode = false, burnOn = true, burnActive = true, burnArray = {},
            },
            dps      = { paused = false },
            cast     = {},
            movement = { returnToCamp = false, campZone = 0 },
            timers   = {},
            arrays   = { mashArray = { 'null' }, weaveArray = { 'null' } },
        }
        for i, e in ipairs(entries or {}) do
            local n = tonumber(e:match('|cond(%d+)$')) or 0
            s.combat.dpsArray[i] = { name = e:gsub('|cond%d+$', ''), condNo = n }
        end
        MockMQ.set('TLO.Target.ID', MOB)
        MockMQ.set('TLO.Target.Buff', function()
            return { ID = function() return nil end, Caster = function() return nil end }
        end)
        MockMQ.set('TLO.Me.ID', ME)
        MockMQ.set('TLO.Me.Pet.ID', PET)
        MockMQ.set('TLO.Spawn', function(search)
            local id = search == '=Tank' and TANK or tonumber(search:match('id (%d+)')) or 0
            return { ID = function() return id end, Type = function() return 'NPC' end,
                     PctHPs = function() return mobHP end, CleanName = function() return 'a mob' end }
        end)
        MockMQ.set('TLO.Spell', function(name)
            return {
                RankName = function() return name end, Category = function() return '' end,
                TargetType = function() return 'Single' end,
                HasSPA = function() return function() return false end end,
                MyDuration = { TotalSeconds = function() return duration end },
            }
        end)
        local isReady = function() return function() return ready end end
        for _, t in ipairs({ 'SpellReady', 'AltAbilityReady', 'CombatAbilityReady', 'AbilityReady', 'ItemReady' }) do
            MockMQ.set('TLO.Me.' .. t, isReady)
        end
        MockMQ.set('TLO.Me.Buff', none)
        MockMQ.set('TLO.Me.Song', none)
        Cast.init(s, { debug = function() end, resolveCastRank = function(name) return name end })
        Cast.setCond({ eval = function() return condTrue end })
    end
    local function names()
        local t = {}
        for i, c in ipairs(cast) do t[i] = c.name end
        return table.concat(t, ',')
    end
    local function wait(slot) return (s.combat.slotTimers[slot] or 0) - os.clock() end

    -- ── What gets cast ────────────────────────────────────────────────────────────
    reset({ 'Nuke A|95', 'Nuke B|95', 'Nuke C|95' })
    Cast.combatCast()
    TH.assert_eq(names(), 'Nuke A,Nuke B,Nuke C', 'entries are cast in list order')

    reset({ 'Early|40', 'Now|60' })
    Cast.combatCast()
    TH.assert_eq(names(), 'Now', 'mob at 50%: an entry for 40% waits, one for 60% is cast')

    reset({ 'Early|40' })
    s.combat.dpsOnOoc = true
    Cast.combatCast()
    TH.assert_eq(names(), 'Early', 'DPSOn 2: cast at any mob HP')

    reset({ 'Early|40' })
    s.session.iAmMA = true
    Cast.combatCast()
    TH.assert_eq(names(), 'Early', 'main assist: AssistAt counts, not the entry')

    reset({ 'Nuke A|95' })
    s.combat.dpsSkip, mobHP = 20, 20
    Cast.combatCast()
    TH.assert_eq(names(), '', 'DPSSkip 20: no DPS on a mob at 20%')
    mobHP = 21
    Cast.combatCast()
    TH.assert_eq(names(), 'Nuke A', 'DPSSkip 20: DPS on a mob at 21%')

    reset({ 'Zero|0', 'No Percent', 'Nuke A|95' })
    Cast.combatCast()
    TH.assert_eq(names(), 'Nuke A', 'an entry with 0 or no percent is skipped, the rest still run')

    reset({ 'Nuke A|95|weave', 'Kick|95|mash', 'Leap|95|ambush', 'Nuke B|95' })
    Cast.combatCast()
    TH.assert_eq(names(), 'Nuke B', 'weave, mash and ambush entries are left to their own code')

    reset({ 'Nuke A|95' })
    ready = false
    Cast.combatCast()
    TH.assert_eq(names(), '', 'not ready: skipped')

    reset({ 'Nuke A|95|cond1', 'Nuke B|95' })
    condTrue = false
    Cast.combatCast()
    TH.assert_eq(names(), 'Nuke B', 'false condition: that entry is skipped, the rest still run')
    reset({ 'Nuke A|95|cond1', 'Nuke B|95' })
    Cast.combatCast()
    TH.assert_eq(names(), 'Nuke A,Nuke B', 'true condition: cast')

    reset({ 'Self Buff|95|me', 'Tank Buff|95|ma' })
    Cast.combatCast()
    TH.assert_eq(cast[1] and cast[1].id, ME, "'me' is cast on me")
    TH.assert_eq(cast[2] and cast[2].id, TANK, "'ma' is cast on the main assist")

    reset({ 'Nuke A|95' })
    s.dps.paused = true
    Cast.combatCast()
    TH.assert_eq(names(), '', 'DPS paused: nothing')

    -- ── How long an entry waits ───────────────────────────────────────────────────
    local function timerFor(entry, dur, res)
        reset({ entry })
        duration, result = dur, res or 'CAST_SUCCESS'
        Cast.combatCast()
        return wait(1)
    end
    TH.assert_near(timerFor('Dot|95', 60), 60, 1, 'waits the spell duration')
    Cast.combatCast()
    TH.assert_eq(#cast, 1, 'not cast again while its timer runs')
    s.combat.slotTimers = {}
    Cast.combatCast()
    TH.assert_eq(#cast, 2, 'cast again once the timers are cleared (a new fight)')

    TH.assert_near(timerFor('Dot|95|DAMod=-10', 60), 50, 1, 'DAMod=-10: 10 seconds shorter')
    TH.assert_near(timerFor('Dot|95|DAMod=+10', 60), 70, 1, 'DAMod=+10: 10 seconds longer')
    TH.assert_near(timerFor('Dot|95|DAMod=25', 60), 25, 1, 'DAMod=25: 25 seconds')
    TH.assert_near(timerFor('Dot|95|mob|DAMod=-10', 60), 50, 1, 'DAMod after the target')
    TH.assert_near(timerFor('Nuke|95', 0), 2, 1, 'no duration: DPSInterval')
    TH.assert_near(timerFor('Nuke|95|once', 0), 300, 1, "'once': 5 minutes")
    TH.assert_near(timerFor('Heal|95|maonce', 0), 300, 1, "'maonce': 5 minutes")
    TH.assert_eq(cast[1].id, TANK, "'maonce' is cast on the main assist")

    -- ── Burn ──────────────────────────────────────────────────────────────────────
    reset()
    s.combat.burnArray = { 'Big Hit|Mob', 'My Cooldown|Me', 'Tank Cooldown|MA', 'Pet Cooldown|Pet', 'null',
                           'Sometimes|Mob|cond3', 'Old Form|0|me' }
    Cast.doBurn()
    TH.assert_eq(names(), 'Big Hit,My Cooldown,Tank Cooldown,Pet Cooldown,Sometimes,Old Form',
        'burn: every entry in order, empty ones skipped')
    TH.assert_eq(cast[1].id, MOB, 'burn: Mob is my target')
    TH.assert_eq(cast[2].id, ME, 'burn: Me')
    TH.assert_eq(cast[3].id, TANK, 'burn: MA')
    TH.assert_eq(cast[4].id, PET, 'burn: Pet')
    TH.assert_eq(cast[5].condNo, 3, 'burn: the condition goes to castWhat')
    TH.assert_eq(cast[6].id, ME, "burn: the old 'spell|0|me' form still targets me")

    reset()
    MockMQ.set('parse:${InvSlot[Charm].Item.Name}', 'NULL')
    MockMQ.set('parse:${InvSlot[Chest].Item.Name}', 'Worn Robe')
    s.combat.burnArray = { '${InvSlot[Charm].Item.Name}|Mob', '${InvSlot[Chest].Item.Name}|Mob', 'Big Hit|Mob' }
    Cast.doBurn()
    TH.assert_eq(names(), 'Worn Robe,Big Hit', 'burn: ${...} name looked up, one that is NULL skipped')

    reset()
    s.combat.burnArray, s.combat.burnOn = { 'Big Hit|Mob' }, false
    Cast.doBurn()
    TH.assert_eq(names(), '', 'burn turned off: nothing')

    Cast.castWhat = realCastWhat

    -- castWhat itself refuses a false condition (burn entries rely on it)
    reset()
    condTrue = false
    MockMQ.set('TLO.Me.AltAbility', none)
    for _, tlo in ipairs({ 'CombatAbility', 'Skill', 'Book', 'Gem' }) do
        MockMQ.set('TLO.Me.' .. tlo, function() return function() return nil end end)
    end
    MockMQ.set('TLO.FindItem', none)
    TH.assert_eq(Cast.castWhat('command:/echo hi', MOB, 'burn', 3), 'CAST_COND_FAILED', 'castWhat: false condition, no cast')
end

return M
