-- tests/unit/test_commands.lua
-- Commands typed as in game, through the registered binds, against the real State,
-- Pause, Roles and ${KissAssist} members (#471; these were integration tests). The
-- verbs' own rules are in test_kactl, test_control, test_camp_toggle and test_roles.
local M = {}

local MODULES = { 'modules.core.state', 'modules.control', 'modules.control.binds', 'modules.control.tlo',
                  'modules.control.pause', 'modules.control.aliases', 'modules.roles' }

function M.run(TH, MockMQ)
    TH.setSuite('test_commands')
    MockMQ.reset()
    local savedBind, saved = MockMQ.bind, {}
    for _, name in ipairs(MODULES) do saved[name], package.loaded[name] = package.loaded[name], nil end

    MockMQ.set('TLO.Me.CleanName', 'Toon')
    MockMQ.set('TLO.Me.ID', 7)
    MockMQ.set('TLO.Me.X', 10)
    MockMQ.set('TLO.Me.Y', 20)
    MockMQ.set('TLO.Me.FloorZ', 5)
    MockMQ.set('TLO.Zone.ID', 3)
    MockMQ.set('TLO.Me.XTarget', function() return { ID = function() return 0 end } end)
    -- 42 is an NPC, 7 is this character
    MockMQ.set('TLO.Spawn', function(q)
        local id = tonumber(tostring(q):match('id (%d+)'))
        local kind = ({ [42] = 'NPC', [7] = 'PC' })[id]
        return { ID = function() return kind and id or 0 end, Type = function() return kind end,
                 CleanName = function() return 'a mob' end }
    end)

    local state = require('modules.core.state')
    local scanned = {}
    local config = {
        get  = function(_, key, default) if key == 'MacCommands' then return '1' end return default end,
        set  = function() end, save = function() end,
        scanIni = function(sections) scanned[#scanned + 1] = sections end,
        defaultCfg = function() return { Melee = { MeleeOn = '1' } } end,
    }
    local broadcasts = 0
    local comms    = { broadcast = function() broadcasts = broadcasts + 1 end }
    local combat   = { combatReset = function() end }
    local movement = { resolveStickHow = function() end }
    package.loaded['modules.control.aliases'] = { sync = function() return 0, 0 end }

    local Control, Tlo, Roles = require('modules.control'), require('modules.control.tlo'), require('modules.roles')
    state.session.role = 'assist'
    Control.init(state, config, comms)
    require('modules.control.pause').init(state, combat, nil)
    Roles.init(state, { debug = function() end }, {}, movement, combat, comms)
    Roles.saveBaseline()
    Tlo.init(state)
    local bound = {}
    MockMQ.bind = function(cmd, fn) bound[cmd] = fn end
    require('modules.control.binds').register(state, {}, {}, combat, config, comms)

    local function type_(line)
        local words = {}
        for w in line:gmatch('%S+') do words[#words + 1] = w end
        bound[table.remove(words, 1)](unpack(words))
    end
    local function tlo(member) return select(2, Tlo.members[member]()) end
    local function ok(line)
        type_(line)
        TH.assert_eq(tlo('LastResult'), 'ok', line .. ': LastResult ok')
    end
    local function refused(line)
        type_(line)
        TH.assert_true(tostring(tlo('LastResult')):find('^error:') ~= nil, line .. ': LastResult error')
    end

    -- ── debug ───────────────────────────────────────────────────────────────
    local d = state.debug
    d.general, d.combat, d.logging = false, false, false
    type_('/debug on')
    TH.assert_true(d.general and not d.combat, '/debug on: general only')
    type_('/debug off')
    TH.assert_false(d.general, '/debug off: general off')
    ok('/kactl debug combat on')
    TH.assert_true(d.combat and not d.general, 'debug combat on: combat only')
    ok('/kactl debug combat off')
    TH.assert_false(d.combat, 'debug combat off')
    ok('/kactl debug all on')
    TH.assert_true(d.all and d.general and d.combat and d.heals, 'debug all on: every area')
    TH.assert_false(d.logging, 'debug all on: logging unchanged')
    ok('/kactl debug all off')
    TH.assert_false(d.all or d.general or d.combat or d.heals, 'debug all off: every area')

    -- ── check and info: every line prints with the default State ────────────
    ok('/kactl check')
    ok('/kactl check Buffs DPS')
    TH.assert_eq(scanned[2], 'Buffs|DPS', 'check: sections passed on')
    ok('/kactl info zone')
    ok('/kactl info aggro')

    -- ── /togglevariable and /changevarint ───────────────────────────────────
    local c = state.combat
    c.meleeOn = false
    type_('/togglevariable MeleeOn on')
    TH.assert_true(c.meleeOn, '/togglevariable MeleeOn on')
    type_('/togglevariable MeleeOn off')
    TH.assert_false(c.meleeOn, '/togglevariable MeleeOn off')
    type_('/togglevariable meleeon 1')
    TH.assert_true(c.meleeOn, '/togglevariable meleeon 1 (any case)')
    type_('/togglevariable MeleeOn')
    TH.assert_false(c.meleeOn, '/togglevariable MeleeOn (no value): off, as in the mac')
    type_('/togglevariable HealsOn 2')
    TH.assert_eq(state.heal.healsOn, 2, '/togglevariable HealsOn 2')
    type_('/togglevariable HealsOn off')
    TH.assert_eq(state.heal.healsOn, 0, '/togglevariable HealsOn off')
    type_('/togglevariable DPSOn 2')
    TH.assert_true(c.dpsOn and c.dpsOnOoc, '/togglevariable DPSOn 2: mode 2')
    type_('/togglevariable DPSOn 1')
    TH.assert_true(c.dpsOn and not c.dpsOnOoc, '/togglevariable DPSOn 1: mode 1')
    type_('/changevarint DPSOn 2')
    TH.assert_true(c.dpsOnOoc, '/changevarint DPSOn 2: mode 2')
    type_('/togglevariable DPSOn off')
    TH.assert_false(c.dpsOn or c.dpsOnOoc, '/togglevariable DPSOn off: both off')
    type_('/togglevariable PetOn on')
    TH.assert_true(state.pet.on, '/togglevariable PetOn on: pet.on')
    type_('/togglevariable MoveWhenHit on')
    TH.assert_true(state.pet.moveWhenHit, '/togglevariable MoveWhenHit on')
    state.session.chaseAssist, state.movement.returnToCamp = true, true
    type_('/togglevariable waithere')
    TH.assert_false(state.session.chaseAssist or state.movement.returnToCamp, 'waithere: chase and camp off')
    type_('/changevarint Melee AssistAt 80')
    TH.assert_eq(c.assistAt, 80, '/changevarint <Section> <Name> <value>')
    type_('/changevarint campRadius 75')
    TH.assert_eq(state.movement.campRadius, 75, '/changevarint <Name> <value>')
    refused('/kactl set notARealVar 1')
    refused('/kactl set DPSMeter 1')
    ok('/kactl set MeleeOn on')
    refused('/kactl set MeleeOn')
    TH.assert_true(c.meleeOn, 'set with no value: unchanged')

    -- ── pause, backoff and hold ─────────────────────────────────────────────
    ok('/kactl pause on')
    TH.assert_true(state.session.paused and tlo('Paused'), 'pause on: State and ${KissAssist.Paused}')
    TH.assert_eq(tlo('State'), 'Paused', '${KissAssist.State} Paused')
    ok('/kactl pause on')
    TH.assert_true(state.session.paused, 'pause on twice: stays paused')
    refused('/kactl pause')
    TH.assert_true(state.session.paused, 'pause with no argument: unchanged')
    ok('/kactl pause toggle')
    TH.assert_false(state.session.paused or tlo('Paused'), 'pause toggle: running')
    ok('/kactl pause toggle')
    TH.assert_true(state.session.paused, 'pause toggle: paused again')
    ok('/kactl pause off')
    TH.assert_eq(tlo('State'), 'Running', 'pause off: ${KissAssist.State} Running')
    ok('/kactl backoff on')
    TH.assert_true(state.dps.paused, 'backoff on')
    ok('/kactl backoff off')
    TH.assert_false(state.dps.paused, 'backoff off')
    ok('/kactl hold on')
    TH.assert_true(state.session.hold and tlo('Hold'), 'hold on: State and ${KissAssist.Hold}')
    ok('/kactl hold toggle')
    refused('/kactl hold')
    TH.assert_false(state.session.hold or tlo('Hold'), 'hold with no argument: unchanged')

    -- ── target ──────────────────────────────────────────────────────────────
    ok('/kactl target 42')
    TH.assert_true(c.forcedTargetID == 42 and c.myTargetID == 0 and c.aggroTargetID == '42', 'target <npc>')
    TH.assert_eq(tlo('Target'), 42, '${KissAssist.Target}')
    c.myTargetID = 777
    for _, line in ipairs({ '/kactl target 7', '/kactl target 999999999', '/kactl target' }) do
        refused(line)
        TH.assert_true(c.forcedTargetID == 42 and c.myTargetID == 777 and c.aggroTargetID == '42',
            line .. ': nothing changed')
    end
    ok('/kactl target clear')
    TH.assert_true(c.forcedTargetID == 0 and c.myTargetID == 0 and c.aggroTargetID == '', 'target clear')
    TH.assert_eq(tlo('Target'), 0, '${KissAssist.Target} 0 after clear')

    -- ── camp and chase ──────────────────────────────────────────────────────
    local mv = state.movement
    state.session.chaseAssist = true
    type_('/makecamphere')
    TH.assert_true(mv.returnToCamp and not state.session.chaseAssist, '/makecamphere: camp on, chase off')
    TH.assert_true(mv.campX == 10 and mv.campY == 20 and mv.campZ == 5 and mv.campZone == 3, '/makecamphere: spot')
    TH.assert_eq(tlo('Mode'), 'camp', '${KissAssist.Mode} camp')
    ok('/kactl mode manual')
    TH.assert_true(not mv.returnToCamp and mv.campX == 10, 'mode manual: camp off, spot kept')
    TH.assert_eq(tlo('Mode'), 'manual', '${KissAssist.Mode} manual')
    ok('/kactl mode camp resume')
    TH.assert_true(mv.returnToCamp and mv.campX == 10, 'mode camp resume: back to the spot')
    mv.returnToCamp, mv.campX, mv.campY = false, 0, 0
    refused('/kactl mode camp resume')
    TH.assert_false(mv.returnToCamp, 'mode camp resume with no camp: stays off')
    ok('/kactl mode chase Leader')
    TH.assert_true(state.session.chaseAssist and not mv.returnToCamp and mv.whoToChase == 'Leader', 'mode chase <name>')
    TH.assert_eq(tlo('Mode'), 'chase', '${KissAssist.Mode} chase')
    refused('/kactl mode camp clear')
    TH.assert_true(state.session.chaseAssist, 'mode camp clear (bad): nothing changed')

    -- ── /switchma <name> [role] [1 = don't broadcast] ───────────────────────
    broadcasts = 0
    c.calledTargetID = 5
    type_('/switchma NewTank tank 1')
    TH.assert_true(state.session.mainAssist == 'NewTank' and not state.session.iAmMA, '/switchma <other>: not the MA')
    TH.assert_eq(c.calledTargetID, 0, '/switchma: called target cleared')
    type_('/switchma Toon tank 1')
    TH.assert_true(state.session.iAmMA and state.session.role == 'tank' and c.assistAt == 100, '/switchma <me> tank')
    type_('/switchma')
    TH.assert_eq(state.session.mainAssist, 'Toon', '/switchma with no name: unchanged')
    type_('/switchma Other tank 1')
    TH.assert_eq(state.session.role, 'assist', '/switchma <other>: back to the original role')
    TH.assert_eq(broadcasts, 0, '/switchma ... 1: nothing broadcast')
    type_('/switchma Other tank')
    TH.assert_eq(broadcasts, 1, '/switchma without the 1: broadcast')

    -- ── charm ───────────────────────────────────────────────────────────────
    local arr = state.arrays.charmArray
    TH.assert_eq(#arr, 50, 'charmArray: 50 slots')
    TH.assert_true(arr[1][1] == 0 and arr[1][3] == 'NULL', 'charmArray: slots start empty')
    state.session.iAmACharmClass = true
    ok('/kactl charm on')
    ok('/kactl charm keep on')
    TH.assert_true(state.charm.on and state.charm.keep, 'charm on, keep on')
    ok('/kactl charm keep off')
    ok('/kactl charm off')
    TH.assert_false(state.charm.on or state.charm.keep, 'charm off, keep off')
    state.session.iAmACharmClass = false
    refused('/kactl charm on')
    TH.assert_false(state.charm.on, 'charm on, not a charm class: unchanged')
    state.charm.petId, state.charm.petZone = 99999, 'crushbone'
    ok('/kactl charm reset')
    TH.assert_true(state.charm.petId == 0 and state.charm.petZone == '', 'charm reset: pet and zone cleared')

    MockMQ.bind = savedBind
    for _, name in ipairs(MODULES) do package.loaded[name] = saved[name] end
    MockMQ.reset()
end

return M
