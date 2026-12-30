-- tests/unit/test_kactl.lua
-- /kactl verbs (control API phase 3, #363): the verb router and
-- ${KissAssist.LastResult}, set (values, toggle, save under the INI section),
-- pause, stop, target, charm, medley, list, test (3a); the replacements for the
-- mac's commands (backoff, burn, ignore, switch, ma, cast, debug, buff, ini,
-- set PullRanking, list toobuff, info, parse) and the once-per-session
-- deprecation notice on the mac's commands (3b); the forced target and hold, with
-- ${KissAssist.Target} / ${KissAssist.Hold} (phase 4, #364); pullhold with
-- ${KissAssist.PullHold} (#350); Control.run; and that the
-- Lua-only commands are no longer bound. (mode is in test_camp_toggle; ui needs
-- the ImGui window and is covered in game.)
---@diagnostic disable: duplicate-set-field
local M = {}

local function fakeConfig()
    local cfg = { sets = {}, saves = 0 }
    function cfg.set(section, key, value) cfg.sets[#cfg.sets + 1] = section .. '/' .. key .. '=' .. tostring(value) end
    function cfg.save() cfg.saves = cfg.saves + 1 end
    function cfg.get(_, key) return key == 'MacCommands' and '1' or nil end
    function cfg.defaultCfg()
        return {
            Melee  = { MeleeOn = '1', ManualTargetMode = '0' },
            Spells = { CastingInterruptOn = '62' },
            Charm  = { CharmOn = '0' },
            Twice  = { Dup = '1' }, Other = { Dup = '0' },
        }
    end
    function cfg.last() return cfg.sets[#cfg.sets] end
    return cfg
end

local function newState()
    return {
        session = { chaseAssist = false, iAmACharmClass = true, iAmABard = true,
                    infoFileName = '', zoneName = '', iAmMA = true },
        movement = { returnToCamp = false, campX = 0, campY = 0, whoToChase = '' },
        combat  = { meleeOn = true, manualTargetMode = false, myTargetID = 5, aggroTargetID = '',
                    namedWatchList = {}, assistAt = 95, burnOn = false, burnID = 0, calledTargetID = 0 },
        cast    = { castingInterruptOn = 0 },
        misc    = { mountOn = false, pendingTest = '' },
        charm   = { on = false, keep = false, petId = 0, petZone = '', immuneIds = '', aaImmune = false },
        bard    = { medleyQuiet = false },
        pull    = { mapSet = true, mobsToIgnoreByID = 'null', ranking = false },
        dps     = { paused = false },
        debug   = { all = false, combat = false, logging = false },
        buffs   = { extendedList = '' },
        timers  = {},
    }
end

function M.run(TH, MockMQ)
    TH.setSuite('test_kactl')
    MockMQ.reset()

    local savedPause = package.loaded['modules.control.pause']
    local pause = { on = false }
    package.loaded['modules.control.pause'] = {
        isPaused = function() return pause.on end,
        set = function(on) pause.on = on; return true end,
    }

    package.loaded['modules.control'] = nil
    local Control = require('modules.control')
    local state, cfg = newState(), fakeConfig()
    Control.init(state, cfg, nil)

    local saved = { aliases = package.loaded['modules.control.aliases'], bind = MockMQ.bind }
    package.loaded['modules.control.aliases'] = { sync = function() return 0, 0 end }
    package.loaded['modules.control.binds'] = nil
    local bound = {}
    MockMQ.bind = function(cmd, fn) bound[cmd] = fn end
    local Binds = require('modules.control.binds')
    local calls = { reset = 0, buffs = 0 }
    local combat = {
        combatReset       = function(...) calls.reset = calls.reset + 1; calls.resetArgs = { ... } end,
        combatTargetCheck = function() end,
    }
    local cast  = { castWhat = function(what, id) calls.cast = { what, id } end }
    local buffs = {
        recheckTimers = function() calls.rechecked = true end,
        checkBuffs    = function() calls.buffs = calls.buffs + 1 end,
    }
    Binds.register(state, buffs, cast, combat, cfg, nil)

    local function kactl(...) return Control.command({ ... }) end

    -- ── the Lua-only commands are gone ──────────────────────────────────────
    for _, cmd in ipairs({ '/kapause', '/kastop', '/katest', '/kaswitchtarget', '/katargetmode',
                           '/kainterrupton', '/mounton', '/mountoff', '/kamedleyquiet', '/addburn',
                           '/charmon', '/charmkeep', '/setcharmed', '/resetcharmed', '/addcimmune' }) do
        TH.assert_nil(bound[cmd], cmd .. ' is no longer bound')
    end
    TH.assert_not_nil(bound['/kactl'], '/kactl is bound')
    TH.assert_not_nil(bound['/addignore'], 'mac commands stay (/addignore)')

    -- ── router and LastResult ───────────────────────────────────────────────
    TH.assert_false(kactl('dance'), 'unknown verb fails')
    TH.assert_eq(Control.lastResult, 'error: unknown verb', 'LastResult after an unknown verb')
    TH.assert_true(kactl('stop', 'verbose'), "'verbose' is not passed to the verb")
    TH.assert_eq(Control.lastResult, 'ok', 'LastResult ok')
    TH.assert_true(state.terminate, 'stop: terminate set')
    state.terminate = nil
    TH.assert_false(kactl('stop', 'now'), 'stop takes no arguments')
    TH.assert_eq(Control.lastResult, 'error: takes no arguments', 'LastResult carries the reason')

    package.loaded['modules.control.tlo'] = nil
    local Tlo = require('modules.control.tlo')
    Tlo.init(state)
    TH.assert_eq(select(2, Tlo.members.LastResult()), 'error: takes no arguments', '${KissAssist.LastResult}')
    package.loaded['modules.control.tlo'] = nil

    -- ── set ─────────────────────────────────────────────────────────────────
    TH.assert_true(kactl('set', 'MeleeOn', 'off'), 'set MeleeOn off')
    TH.assert_false(state.combat.meleeOn, 'set: value applied')
    TH.assert_eq(#cfg.sets, 0, 'set without save: nothing written')
    TH.assert_true(kactl('set', 'MeleeOn', 'toggle'), 'set MeleeOn toggle')
    TH.assert_true(state.combat.meleeOn, 'set toggle: flipped')
    TH.assert_true(kactl('set', 'castinginterrupton', 'toggle', 'save'), 'set number toggle save')
    TH.assert_eq(state.cast.castingInterruptOn, 62, 'set toggle on a number field: on (62)')
    TH.assert_eq(cfg.last(), 'Spells/CastingInterruptOn=62', 'set save: INI section and key spelling found')
    TH.assert_true(kactl('set', 'ManualTargetMode', 'on', 'save'), 'set ManualTargetMode on save')
    TH.assert_true(state.combat.manualTargetMode, 'ManualTargetMode on (was /katargetmode)')
    TH.assert_eq(cfg.last(), 'Melee/ManualTargetMode=1', 'ManualTargetMode saved under Melee')
    TH.assert_true(kactl('set', 'MountOn', 'on'), 'set MountOn on (was /mounton)')
    TH.assert_true(state.misc.mountOn, 'MountOn on')
    TH.assert_false(kactl('set', 'MeleeOn'), 'set needs a value (no "no value means off")')
    TH.assert_false(kactl('set', 'NoSuchSetting', 'on'), 'set unknown name fails')
    TH.assert_false(kactl('set', 'MountOn', 'on', 'save'), 'set save with no known section fails')
    TH.assert_eq(Control.sectionOf('Dup'), nil, 'sectionOf: a key in two sections is ambiguous')
    TH.assert_false(kactl('set', 'MeleeOn', 'on', 'extra'), 'set: extra words rejected')

    -- ── pause ───────────────────────────────────────────────────────────────
    TH.assert_true(kactl('pause', 'on'), 'pause on')
    TH.assert_true(pause.on, 'pause on: paused')
    TH.assert_true(kactl('pause', 'toggle'), 'pause toggle')
    TH.assert_false(pause.on, 'pause toggle: resumed')
    TH.assert_false(kactl('pause'), 'pause needs on, off or toggle')
    TH.assert_false(kactl('pause', '1'), 'pause 1 rejected (strict)')

    -- ── target ──────────────────────────────────────────────────────────────
    -- A fake Spawn: ID 42 is an NPC called 'a mob'. Set again after each MockMQ.reset().
    local function fakeSpawn()
        -- 43 is a PC, 44 an NPC's pet, 45 a PC's pet.
        local types = { [42] = 'NPC', [43] = 'PC', [44] = 'Pet', [45] = 'Pet' }
        MockMQ.set('TLO.Spawn', function(q)
            local id = tonumber(tostring(q):match('id (%d+)'))
            return { ID = function() return types[id] and id or 0 end, CleanName = function() return 'a mob' end,
                     Type = function() return types[id] end,
                     Master = { Type = function() return id == 44 and 'NPC' or 'PC' end } }
        end)
    end
    fakeSpawn()
    TH.assert_true(kactl('target', '42'), 'target 42')
    TH.assert_eq(state.combat.aggroTargetID, '42', 'target: aggroTargetID set')
    TH.assert_eq(state.combat.myTargetID, 0, 'target: current target dropped')
    state.combat.myTargetID = 9
    TH.assert_false(kactl('target', '99'), 'target with no such spawn fails')
    TH.assert_true(state.combat.myTargetID == 9 and state.combat.aggroTargetID == '42',
        'target with no such spawn: nothing changed')
    TH.assert_eq(state.combat.forcedTargetID, 42, 'target: forced target set (#364)')
    TH.assert_false(kactl('target', '43'), 'target: a PC is refused')
    TH.assert_eq(Control.lastResult, 'error: not an NPC: a mob', 'target: PC refused with the reason')
    TH.assert_false(kactl('target', '45'), "target: a PC's pet is refused")
    TH.assert_eq(state.combat.forcedTargetID, 42, 'target refused: forced target unchanged')
    TH.assert_true(kactl('target', '44'), "target: an NPC's pet is accepted")
    TH.assert_eq(state.combat.forcedTargetID, 44, "target: forced target is the NPC's pet")
    TH.assert_true(kactl('target', 'clear'), 'target clear')
    TH.assert_eq(state.combat.aggroTargetID, '', 'target clear: cleared')
    TH.assert_eq(state.combat.forcedTargetID, 0, 'target clear: no forced target')
    TH.assert_false(kactl('target'), 'target needs an ID or clear')
    package.loaded['modules.control.tlo'] = nil
    local Tlo2 = require('modules.control.tlo')
    Tlo2.init(state)
    TH.assert_eq(select(2, Tlo2.members.Target()), 0, '${KissAssist.Target} 0 with none')
    kactl('target', '42')
    TH.assert_eq(select(2, Tlo2.members.Target()), 42, '${KissAssist.Target} is the forced ID')
    kactl('target', 'clear')

    -- ── hold (#364) ─────────────────────────────────────────────────────────
    cfg.sets = {}
    local stickOn = true
    MockMQ.set('TLO.Stick.Active', function() return stickOn end)
    local cmds = {}
    local savedCmd = MockMQ.cmd
    MockMQ.cmd = function(c) cmds[#cmds + 1] = c; if c:find('/stick off', 1, true) then stickOn = false end end
    TH.assert_false(select(2, Tlo2.members.Hold()), '${KissAssist.Hold} FALSE at start')
    TH.assert_true(kactl('hold', 'on'), 'hold on')
    TH.assert_true(state.session.hold, 'hold on: holding')
    TH.assert_true(select(2, Tlo2.members.Hold()), '${KissAssist.Hold} TRUE while holding')
    TH.assert_false(stickOn, 'hold on: our stick turned off')
    local navStopped = false
    for _, c in ipairs(cmds) do if c:find('/nav stop', 1, true) or c:find('/moveto off', 1, true) then navStopped = true end end
    TH.assert_false(navStopped, "hold on: nav and moveto left alone (they may be the script's)")
    TH.assert_false(Control.setHold(true), 'hold on twice: nothing changes')
    TH.assert_true(kactl('hold', 'toggle'), 'hold toggle')
    TH.assert_false(state.session.hold, 'hold toggle: off')
    TH.assert_false(kactl('hold'), 'hold needs on, off or toggle')
    TH.assert_false(kactl('hold', '1'), 'hold 1 rejected (strict)')
    TH.assert_eq(#cfg.sets, 0, 'hold is never saved')
    MockMQ.cmd = savedCmd

    -- ── pullhold (#350) ─────────────────────────────────────────────────────
    cfg.sets = {}
    state.pull.hold = false
    TH.assert_false(select(2, Tlo2.members.PullHold()), '${KissAssist.PullHold} FALSE at start')
    TH.assert_true(kactl('pullhold', 'on'), 'pullhold on')
    TH.assert_true(state.pull.hold, 'pullhold on: pull.hold set')
    TH.assert_true(select(2, Tlo2.members.PullHold()), '${KissAssist.PullHold} TRUE while paused')
    TH.assert_false(Control.setPullHold(true), 'pullhold on twice: nothing changes')
    TH.assert_true(kactl('pullhold', 'toggle'), 'pullhold toggle')
    TH.assert_false(state.pull.hold, 'pullhold toggle: resumed')
    TH.assert_true(kactl('pullhold', 'toggle'), 'pullhold toggle again')
    TH.assert_true(state.pull.hold, 'pullhold toggle: paused again')
    TH.assert_true(kactl('pullhold', 'off'), 'pullhold off')
    TH.assert_false(state.pull.hold, 'pullhold off: resumed')
    -- the same flag as /togglevariable PullHold and the Pull tab checkbox
    TH.assert_true(kactl('set', 'PullHold', 'on'), 'set PullHold on')
    TH.assert_true(select(2, Tlo2.members.PullHold()), 'set PullHold and pullhold share pull.hold')
    TH.assert_true(kactl('pullhold', 'toggle'), 'pullhold toggle after set PullHold')
    TH.assert_false(state.pull.hold, 'pullhold toggle reads the shared flag')
    TH.assert_false(kactl('pullhold'), 'pullhold needs on, off or toggle')
    TH.assert_false(kactl('pullhold', '1'), 'pullhold 1 rejected (strict)')
    TH.assert_eq(#cfg.sets, 0, 'pullhold is never saved')
    package.loaded['modules.control.tlo'] = nil

    -- ── charm ───────────────────────────────────────────────────────────────
    cfg.sets = {}
    TH.assert_true(kactl('charm', 'on'), 'charm on')
    TH.assert_true(state.charm.on, 'charm on: CharmOn')
    TH.assert_eq(#cfg.sets, 0, 'charm on without save: nothing written')
    TH.assert_true(kactl('charm', 'keep', 'toggle', 'save'), 'charm keep toggle save')
    TH.assert_true(state.charm.keep, 'charm keep: on')
    TH.assert_eq(cfg.last(), 'Charm/CharmKeep=1', 'charm keep saved under Charm')
    MockMQ.set('TLO.Me.Pet.ID', 77)
    MockMQ.set('TLO.Zone.ShortName', 'zone')
    TH.assert_true(kactl('charm', 'set'), 'charm set')
    TH.assert_true(state.charm.petId == 77 and state.charm.petZone == 'zone', 'charm set: pet recorded')
    TH.assert_true(kactl('charm', 'reset'), 'charm reset')
    TH.assert_eq(state.charm.petId, 0, 'charm reset: cleared')
    state.session.iAmACharmClass = false
    TH.assert_false(kactl('charm', 'on'), 'charm on: not a charm class fails')
    state.session.iAmACharmClass = true
    TH.assert_false(kactl('charm', 'maybe'), 'charm: bad word fails')

    -- ── medley ──────────────────────────────────────────────────────────────
    MockMQ.reset()
    TH.assert_true(kactl('medley', 'quiet', 'on'), 'medley quiet on')
    TH.assert_true(state.bard.medleyQuiet and MockMQ.cmdCalled('/medley quiet'), 'medley quiet on: sent once')
    MockMQ.reset()
    TH.assert_true(kactl('medley', 'quiet', 'on'), 'medley quiet on again')
    TH.assert_false(MockMQ.cmdCalled('/medley quiet'), 'medley quiet on again: nothing sent (no flip back)')
    state.session.iAmABard = false
    TH.assert_false(kactl('medley', 'quiet', 'off'), 'medley: bard only')
    state.session.iAmABard = true

    -- ── list ────────────────────────────────────────────────────────────────
    TH.assert_false(kactl('list', 'burn', 'add', 'a mob'), 'list burn add: fails before the zone is known')
    TH.assert_false(kactl('list', 'nolist', 'add'), 'list: unknown list fails')
    TH.assert_false(kactl('list', 'burn', 'remove'), 'list remove: needs a name')
    MockMQ.set('TLO.Target.ID', 0)
    TH.assert_false(kactl('list', 'charmimmune', 'add'), 'list charmimmune add: needs an NPC target')
    MockMQ.set('TLO.Target.ID', 42)
    MockMQ.set('TLO.Target.Type', 'NPC')
    MockMQ.set('TLO.Target.CleanName', 'a mob')
    TH.assert_true(kactl('list', 'charmimmune', 'add'), 'list charmimmune add (was /addcimmune)')
    TH.assert_eq(state.charm.immuneIds, '|42', 'charmimmune: ID on the runtime list')

    -- ── list remove, pull first, add results (#347) ─────────────────────────
    do
        local ini = { MobsToPull = 'a mob,:A Rat', MobsToIgnore = 'a bat', MobsToBurn = 'Big Boss,a mob',
                      MezImmune = 'a rat,a *', CharmImmune = 'null' }
        MockMQ.set('TLO.Ini', function(_, _, key) return function() return ini[key] end end)
        -- 42 is 'a mob', 43 'a rat'
        MockMQ.set('TLO.Spawn', function(q)
            local id = tonumber(tostring(q):match('id (%d+)'))
            return { CleanName = function() return id == 42 and 'a mob' or 'a rat' end }
        end)
        local savedPullMod = package.loaded['modules.pull']
        local ranked = 0
        package.loaded['modules.pull'] = { setRanking = function() ranked = ranked + 1 end }
        state.session.infoFileName, state.session.zoneName = 'KissAssist_Info.ini', 'Testzone'
        state.pull.mobsToPullRaw, state.pull.mobsToIgnore = ini.MobsToPull, ini.MobsToIgnore
        state.mez = { immuneList = 'a rat,a *', immuneIDs = '|43|42' }
        state.charm.immuneList = ''

        TH.assert_true(kactl('list', 'pull', 'remove', 'a', 'rat'), 'list pull remove a rat')
        TH.assert_true(MockMQ.cmdCalled('/ini "KissAssist_Info.ini" "Testzone" "MobsToPull" "a mob"'),
            'pull remove: the INI key rewritten without the entry')
        TH.assert_eq(state.pull.mobsToPullRaw, 'a mob', 'pull remove: live list updated')
        TH.assert_eq(ranked, 1, 'pull remove: pull list rebuilt (ranking)')
        TH.assert_false(kactl('list', 'pull', 'remove', 'a', 'bat'), 'pull remove: not on the list fails')
        TH.assert_eq(Control.lastResult, 'error: a bat is not on the pull list', 'pull remove: reason')
        ini.MobsToPull = 'a mob'
        TH.assert_true(kactl('list', 'pull', 'remove', 'A', 'MOB'), 'pull remove: last entry, any case')
        TH.assert_true(MockMQ.cmdCalled('/ini "KissAssist_Info.ini" "Testzone" "MobsToPull" "all"'),
            'pull remove: an empty pull list is written as all')

        ini.MobsToPull = 'a mob,a rat'
        TH.assert_true(kactl('list', 'pull', 'first', 'a', 'rat', 'on'), 'list pull first a rat on')
        TH.assert_eq(state.pull.mobsToPullRaw, 'a mob,:a rat', 'pull first on: ":" mark added')
        ini.MobsToPull = 'a mob,:a rat'
        TH.assert_true(kactl('list', 'pull', 'first', 'a', 'rat', 'off'), 'list pull first a rat off')
        TH.assert_eq(state.pull.mobsToPullRaw, 'a mob,a rat', 'pull first off: mark cleared')
        TH.assert_false(kactl('list', 'pull', 'first', 'a', 'rat'), 'pull first: needs on|off')
        TH.assert_false(kactl('list', 'pull', 'first', 'a', 'bat', 'on'), 'pull first: not on the list fails')
        TH.assert_false(kactl('list', 'ignore', 'first', 'a', 'bat', 'on'), 'first is pull only')

        TH.assert_true(kactl('list', 'ignore', 'remove', 'a', 'bat'), 'list ignore remove')
        TH.assert_eq(state.pull.mobsToIgnore, 'null', 'ignore remove: last entry -> null')

        TH.assert_true(kactl('list', 'burn', 'remove', 'big', 'boss'), 'list burn remove')
        TH.assert_eq(state.combat.burnListRaw, 'a mob', 'burn remove: list as written updated')
        TH.assert_true(#state.combat.namedWatchList == 1 and state.combat.namedWatchList[1] == 'a mob',
            'burn remove: named watch list rebuilt')

        TH.assert_true(kactl('list', 'mezimmune', 'remove', 'a', 'rat'), 'list mezimmune remove')
        TH.assert_eq(state.mez.immuneList, 'a *', 'mezimmune remove: live list updated')
        TH.assert_eq(state.mez.immuneIDs, '|42', "mezimmune remove: a rat's session ID dropped")
        TH.assert_true(MockMQ.cmdCalled('/squelch /alert clear 4') and MockMQ.cmdCalled('/squelch /alert add 4 "a "'),
            'mezimmune remove: alert list 4 rebuilt')

        -- CharmImmune with AACharmImmune off: only the session ID is there
        TH.assert_true(kactl('list', 'charmimmune', 'remove', 'a', 'mob'), 'charmimmune remove: session ID only')
        TH.assert_eq(state.charm.immuneIds, '', 'charmimmune remove: ID dropped')
        TH.assert_false(MockMQ.cmdMatched('"CharmImmune"'), 'charmimmune remove: INI untouched when not listed there')
        TH.assert_false(kactl('list', 'charmimmune', 'remove', 'a', 'mob'), 'charmimmune remove: nothing left fails')

        -- an add reports "already listed" in its result (was always 'added')
        ini.MobsToPull = 'a mob,:a rat'
        local ok, msg = kactl('list', 'pull', 'add', ':a', 'rat')
        TH.assert_true(ok, 'pull add of a listed mob')
        TH.assert_eq(msg, ':a rat is already on the pull list', 'pull add: duplicate seen with a ":" mark')
        ini.MobsToIgnore = 'null'
        ok, msg = kactl('list', 'ignore', 'add', 'a', 'bat')
        TH.assert_true(ok, 'list ignore add')
        TH.assert_eq(msg, 'added a bat to the ignore list', 'ignore add: result passed through')

        package.loaded['modules.pull'] = savedPullMod
        state.session.infoFileName, state.session.zoneName = '', ''
    end

    -- ── test ────────────────────────────────────────────────────────────────
    TH.assert_true(kactl('test', 'live'), 'test live')
    TH.assert_eq(state.misc.pendingTest, 'live', 'test: queued for the main loop')
    TH.assert_false(kactl('test', 'nosuite'), 'test: unknown suite fails')
    TH.assert_false(kactl('test'), 'test: needs a suite')
    do  -- an install from the release zip, which has no tests/ (#471)
        local helpers = package.loaded['tests.test_helpers']
        package.loaded['tests.test_helpers'] = nil
        package.preload['tests.test_helpers'] = function() error('not found') end
        state.misc.pendingTest = ''
        local ok, why = kactl('test', 'live')
        package.preload['tests.test_helpers'] = nil
        package.loaded['tests.test_helpers'] = helpers
        TH.assert_false(ok, 'test: refused when the tests are not installed')
        TH.assert_true(why:find('git checkout', 1, true) ~= nil, 'test: says where to get them')
        TH.assert_eq(state.misc.pendingTest, '', 'test: nothing queued without the tests')
    end

    -- ── 3b: replacements for the mac's commands ─────────────────────────────
    fakeSpawn()  -- the medley checks reset the mock
    TH.assert_true(kactl('backoff', 'on'), 'backoff on')
    TH.assert_true(state.dps.paused and calls.reset > 0, 'backoff on: backed off, combat reset')
    TH.assert_true(kactl('backoff', 'toggle'), 'backoff toggle')
    TH.assert_false(state.dps.paused, 'backoff toggle: fighting again')
    TH.assert_false(kactl('backoff'), 'backoff needs on, off or toggle')

    state.combat.myTargetID = 0
    TH.assert_true(kactl('burn', '42'), 'burn 42')
    TH.assert_true(state.combat.burnOn and state.combat.burnID == 42, 'burn: BurnOn on, burning ID 42')
    TH.assert_false(kactl('burn', 'now'), 'burn: a non-number is rejected')

    TH.assert_true(kactl('ignore', '42'), 'ignore 42')
    TH.assert_true(state.pull.mobsToIgnoreByID:find('|42|', 1, true) ~= nil, 'ignore: ID on the session list')
    TH.assert_false(kactl('ignore', '99'), 'ignore: no such NPC fails')
    TH.assert_true(kactl('ignore', 'clear'), 'ignore clear')
    TH.assert_eq(state.pull.mobsToIgnoreByID, 'null', 'ignore clear: session list empty')

    state.session.iAmMA = true
    TH.assert_false(kactl('switch', '42'), 'switch: refused on the MA')
    state.session.iAmMA = false
    local before = calls.reset
    TH.assert_true(kactl('switch', '42'), 'switch 42 (non-MA)')
    TH.assert_true(state.combat.calledTargetID == 42 and calls.reset == before + 1, 'switch: called target, combat reset')
    state.session.iAmMA = true

    local savedRoles = package.loaded['modules.roles']
    local maCall
    package.loaded['modules.roles'] = { switchMA = function(...) maCall = { ... } end }
    TH.assert_true(kactl('ma', 'Tank'), 'ma Tank')
    TH.assert_true(maCall[1] == 'Tank' and maCall[2] == nil and maCall[3] == false, 'ma: no broadcast without group')
    TH.assert_true(kactl('ma', 'Tank', 'pettank', 'group'), 'ma Tank pettank group')
    TH.assert_true(maCall[2] == 'pettank' and maCall[3] == true, 'ma: role and group passed')
    TH.assert_false(kactl('ma'), 'ma needs a name')
    package.loaded['modules.roles'] = savedRoles

    TH.assert_true(kactl('cast', 'Spear', 'of', 'Bloodwretch', '42'), 'cast <spell> <id>')
    TH.assert_true(calls.cast[1] == 'Spear of Bloodwretch' and calls.cast[2] == 42, 'cast: name joined, trailing ID')
    TH.assert_false(kactl('cast'), 'cast needs a spell')

    TH.assert_true(kactl('debug', 'combat', 'on'), 'debug combat on')
    TH.assert_true(state.debug.combat, 'debug combat: on')
    TH.assert_false(kactl('debug', 'nowhere', 'on'), 'debug: unknown area fails')
    TH.assert_false(kactl('debug', 'combat'), 'debug needs on, off or toggle')
    do
        local Recorder = require('modules.core.recorder')
        local realDump, why = Recorder.dumpState, nil
        Recorder.dumpState = function(_, _, _, reason) why = reason; return 'x.log', 3 end
        TH.assert_true(kactl('debug', 'dump'), 'debug dump')
        TH.assert_eq(why, '/kactl debug dump', 'debug dump: writes the recorder')
        Recorder.dumpState = function() return nil, 'no folder' end
        TH.assert_false(kactl('debug', 'dump'), 'debug dump: a failed write is reported')
        Recorder.dumpState = realDump
    end

    TH.assert_true(kactl('buff', 'now'), 'buff now')
    TH.assert_true(state.buffs.forceBuffs, 'buff now: the main loop is asked for a forced pass')
    TH.assert_eq(calls.buffs, 0, 'buff now: no pass of its own')
    TH.assert_true(calls.rechecked, 'buff now: timers rechecked')
    TH.assert_false(kactl('buff'), 'buff needs now')

    local saves = cfg.saves
    TH.assert_true(kactl('ini', 'write'), 'ini write')
    TH.assert_eq(cfg.saves, saves + 1, 'ini write: config saved')

    TH.assert_true(kactl('list', 'toobuff', 'add', '42'), 'list toobuff add 42')
    TH.assert_eq(state.buffs.extendedList, 'a mob|', 'toobuff: name on the list')
    TH.assert_true(kactl('list', 'toobuff', 'clear'), 'list toobuff clear')
    TH.assert_eq(state.buffs.extendedList, '', 'toobuff clear: empty')
    TH.assert_false(kactl('list', 'toobuff', 'add', 'Bob'), 'toobuff takes an ID, not a name')
    TH.assert_false(kactl('list', 'mezimmune', 'add', 'a mob'), 'mezimmune adds the target; no name')

    local savedPull, savedUtil = package.loaded['modules.pull'], package.loaded['modules.pull.util']
    local rank
    package.loaded['modules.pull'] = { setRanking = function(on, quiet) rank = { on, quiet } end }
    package.loaded['modules.pull.util'] = { isPullerRole = function(r) return r == 'puller' end }
    state.session.role = 'puller'
    TH.assert_true(kactl('set', 'PullRanking', 'on'), 'set PullRanking on')
    TH.assert_true(state.pull.ranking and rank[1] == true, 'PullRanking: pull list rebuilt ranked')
    state.session.role = 'assist'
    kactl('set', 'PullRanking', 'on')
    TH.assert_true(rank[1] == false and rank[2] == true, 'PullRanking: not a puller, turned off quietly')
    package.loaded['modules.pull'], package.loaded['modules.pull.util'] = savedPull, savedUtil

    TH.assert_false(kactl('info'), 'info needs zone or aggro')
    TH.assert_false(kactl('parse'), 'parse needs an expression')

    -- Control.run: the GUI's way in, no LastResult
    kactl('dance')
    TH.assert_true(Control.run('buff', { 'now' }), 'Control.run buff now')
    TH.assert_eq(Control.lastResult, 'error: unknown verb', 'Control.run leaves LastResult alone')

    -- ── 3b: deprecation notice on the mac's commands ────────────────────────
    -- Binds.shownNotices(): every notice shown, '<key> -> <replacement>'.
    local function noticesFor(text)
        local n = 0
        for _, line in ipairs(Binds.shownNotices()) do
            if line:find(text, 1, true) then n = n + 1 end
        end
        return n
    end
    state.session.legacyCmdNotice = true
    bound['/buffgroup']()
    bound['/buffgroup']()
    TH.assert_eq(noticesFor('/kactl buff now'), 1, '/buffgroup: one notice per session')
    bound['/togglevariable']('MeleeOn', 'on')
    TH.assert_eq(noticesFor('/togglevariable MeleeOn'), 1, '/togglevariable: the notice names the variable')
    TH.assert_eq(noticesFor('/kactl set MeleeOn'), 1, '/togglevariable: points at /kactl set')
    bound['/togglevariable']('ReturnToCamp', 'off')
    TH.assert_eq(noticesFor('/kactl mode camp'), 1, '/togglevariable ReturnToCamp (the /camphere alias): points at mode')
    bound['/changevarint']('Melee', 'AssistAt', '80')
    TH.assert_eq(noticesFor('/kactl set AssistAt <value> save'), 1, '/changevarint <Section>: points at set ... save')
    TH.assert_eq(state.combat.assistAt, 80, 'the mac command still works after the notice')
    state.session.legacyCmdNotice = false
    bound['/iniwrite']()
    TH.assert_eq(noticesFor('/kactl ini write'), 0, 'LegacyCmdNotice off: no notice')

    MockMQ.bind = saved.bind
    package.loaded['modules.control.aliases'] = saved.aliases
    package.loaded['modules.control.binds']   = nil
    package.loaded['modules.control'] = nil
    package.loaded['modules.control.pause']   = savedPause
end

return M
