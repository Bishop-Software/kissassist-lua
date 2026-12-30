-- tests/unit/test_cond.lua
-- Tests Cond.evalStr and Cond.eval, including the TARGETCHECK sentinel.
-- Requires mock injection (useMock=true) because cond.lua calls mq.parse and mq.TLO.*.
local M = {}

function M.run(TH, MockMQ)
    local Cond = require('modules.core.cond')

    -- Minimal state and utils stubs — we set cond fields directly per test.
    local state = {
        cond = {
            on          = false,
            size        = 5,
            expressions = {},
        }
    }
    local utils = { debug = function() end }
    Cond.init(state, utils)

    TH.setSuite('test_cond')

    -- Cond.evalStr --------------------------------------------------------
    -- nil / empty → true (no condition = unconditional pass)
    TH.assert_true(Cond.evalStr(nil), 'evalStr(nil) = true')
    TH.assert_true(Cond.evalStr(''),  'evalStr("") = true')

    -- parse returns '1' → truthy (TLO that returns numeric 1)
    MockMQ.set('parse:${Me.PctHPs}>50', '1')
    TH.assert_true(Cond.evalStr('${Me.PctHPs}>50'), 'evalStr "1" = true')

    -- parse returns a non-zero numeric string → truthy
    MockMQ.set('parse:${Target.ID}', '12345')
    TH.assert_true(Cond.evalStr('${Target.ID}'), 'evalStr numeric string = true')

    -- parse returns '0' → false (explicit terminal value)
    MockMQ.set('parse:${Me.PctHPs}<10', '0')
    TH.assert_false(Cond.evalStr('${Me.PctHPs}<10'), 'evalStr "0" = false')

    -- parse returns 'FALSE' → false (explicit terminal value)
    MockMQ.set('parse:${Me.Invis}', 'FALSE')
    TH.assert_false(Cond.evalStr('${Me.Invis}'), 'evalStr "FALSE" = false')

    -- no mock set for this expr → default '0' → false
    TH.assert_false(Cond.evalStr('${UnknownExpr}'), 'evalStr unmocked = false')

    -- mq.parse expands TLOs but not comparison operators: '100 < 75' via Lua eval → false
    MockMQ.set('parse:${Me.PctHPs} < 75', '100 < 75')
    TH.assert_false(Cond.evalStr('${Me.PctHPs} < 75'), 'evalStr TLO-expanded comparison false')

    -- mq.parse expands TLOs but not comparison operators: '50 < 75' via Lua eval → true
    MockMQ.set('parse:${Me.PctHPs} < 75', '50 < 75')
    TH.assert_true(Cond.evalStr('${Me.PctHPs} < 75'), 'evalStr TLO-expanded comparison true')

    -- complex comparison: >= operator
    MockMQ.set('parse:${Me.PctMana} >= 30', '80 >= 30')
    TH.assert_true(Cond.evalStr('${Me.PctMana} >= 30'), 'evalStr >= true')

    MockMQ.set('parse:${Me.PctMana} >= 30', '20 >= 30')
    TH.assert_false(Cond.evalStr('${Me.PctMana} >= 30'), 'evalStr >= false')

    -- MQ '!=' must become Lua '~=' (it used to fail to load and fall through to true)
    MockMQ.set('parse:${Me.PctHPs}!=100', '100!=100')
    TH.assert_false(Cond.evalStr('${Me.PctHPs}!=100'), 'evalStr != equal → false')
    MockMQ.set('parse:${Me.PctHPs}!=100', '90!=100')
    TH.assert_true(Cond.evalStr('${Me.PctHPs}!=100'), 'evalStr != different → true')
    MockMQ.set('parse:${Me.PctHPs}!=100 && !0', '90!=100 && !0')
    TH.assert_true(Cond.evalStr('${Me.PctHPs}!=100 && !0'), 'evalStr != mixed with !0 → true')

    -- '!(' negates a group (#297). It used to fail to load and fall through to true.
    MockMQ.set('parse:!(${Me.Combat} && ${Me.Moving})', '!(TRUE && FALSE)')
    TH.assert_true(Cond.evalStr('!(${Me.Combat} && ${Me.Moving})'), 'evalStr !(TRUE && FALSE) → true')
    MockMQ.set('parse:!(${Me.Combat} && ${Me.Moving})', '!(TRUE && TRUE)')
    TH.assert_false(Cond.evalStr('!(${Me.Combat} && ${Me.Moving})'), 'evalStr !(TRUE && TRUE) → false')
    MockMQ.set('parse:!( ${Me.PctHPs} < 50 )', '! ( 80 < 50 )')
    TH.assert_true(Cond.evalStr('!( ${Me.PctHPs} < 50 )'), 'evalStr spaced ! ( 80 < 50 ) → true')
    MockMQ.set('parse:${Me.XTarget} > 0 && !(${Me.PctHPs} > 90 || ${Me.Invis})',
        '3 > 0 && !(95 > 90 || FALSE)')
    TH.assert_false(Cond.evalStr('${Me.XTarget} > 0 && !(${Me.PctHPs} > 90 || ${Me.Invis})'),
        'evalStr && !( ... || ... ) → false')
    MockMQ.set('parse:!(${Me.PctHPs}!=100)', '!(100!=100)')
    TH.assert_true(Cond.evalStr('!(${Me.PctHPs}!=100)'), 'evalStr !( != ) keeps != intact → true')

    -- An expression that still can't be evaluated fails closed (false), not open.
    MockMQ.set('parse:${Target.CleanName} < 5', 'a decaying skeleton < 5')
    TH.assert_false(Cond.evalStr('${Target.CleanName} < 5'), 'evalStr unloadable → false')
    MockMQ.set('parse:${Me.Song[Foo]} > 1', 'Foo > 1')
    TH.assert_false(Cond.evalStr('${Me.Song[Foo]} > 1'), 'evalStr runtime error → false')

    -- Mac variables (#295) ------------------------------------------------
    -- Resolved from State before mq.parse; the mock parse key is the substituted text.
    state.combat  = { burnOn = true, burnActive = false, combatStart = true,
                      myTargetID = 4242, aggroTargetID = '' }
    state.session = { role = 'pullertank', mainAssist = 'Tankone', iAmMA = true }
    state.dps     = { paused = false }

    MockMQ.set('parse:1 > 0', '1 > 0')
    TH.assert_true(Cond.evalStr('${BurnOn} > 0'), 'macvar: ${BurnOn} > 0 with burn on → true')
    state.combat.burnOn = false
    MockMQ.set('parse:0 > 0', '0 > 0')
    TH.assert_false(Cond.evalStr('${BurnOn} > 0'), 'macvar: ${BurnOn} > 0 after /burn off → false')

    MockMQ.set('parse:1', '1')
    state.combat.burnActive = true
    TH.assert_true(Cond.evalStr('${BurnActive}'), 'macvar: ${BurnActive} active → true')
    state.combat.burnActive = false
    TH.assert_false(Cond.evalStr('${BurnActive}'), 'macvar: ${BurnActive} inactive → false')

    MockMQ.set('parse:${Target.PctHPs} > 85 && FALSE', '90 > 85 && FALSE')
    TH.assert_false(Cond.evalStr('${Target.PctHPs} > 85 && ${Role.NotEqual[pullertank]}'),
        'macvar: ${Role.NotEqual[pullertank]} as pullertank → false')
    state.session.role = 'tank'
    MockMQ.set('parse:${Target.PctHPs} > 85 && TRUE', '90 > 85 && TRUE')
    TH.assert_true(Cond.evalStr('${Target.PctHPs} > 85 && ${Role.NotEqual[pullertank]}'),
        'macvar: ${Role.NotEqual[pullertank]} as tank → true')

    state.session.role = 'pullertank'
    MockMQ.set('parse:TRUE', 'TRUE')
    TH.assert_true(Cond.evalStr('${role.Equal[PULLERTANK]}'), 'macvar: name and Equal ignore case')
    MockMQ.set('parse:7', '7')
    TH.assert_true(Cond.evalStr('${Role.Find[tank]}'), 'macvar: ${Role.Find[tank]} → position')
    state.session.role = 'assist'
    MockMQ.set('parse:NULL', 'NULL')
    TH.assert_false(Cond.evalStr('${Role.Find[tank]}'), 'macvar: ${Role.Find[tank]} as assist → NULL')
    TH.assert_true(Cond.evalStr('${MainAssist.Equal[TANKONE]}'), 'macvar: ${MainAssist.Equal[..]}')

    MockMQ.set('parse:!1', '!1')
    TH.assert_false(Cond.evalStr('!${IAmMA}'), 'macvar: !${IAmMA} as MA → false')
    MockMQ.set('parse:4242 > 0 && 0 == 0', '4242 > 0 && 0 == 0')
    TH.assert_true(Cond.evalStr('${MyTargetID} > 0 && ${AggroTargetID} == 0'),
        'macvar: ${MyTargetID} / empty ${AggroTargetID} → 0')

    -- Unknown member on a mac var is left for mq.parse (unmocked → '0' → false).
    TH.assert_false(Cond.evalStr('${Role.Foo}'), 'macvar: unknown member left alone')

    -- Cond.eval — cond.on = false: bypass regardless of slot content -----------
    MockMQ.reset()
    state.cond.on = false
    state.cond.expressions[1] = '${Me.PctHPs}<50'
    MockMQ.set('parse:${Me.PctHPs}<50', '0')   -- would be false if evaluated
    TH.assert_true(Cond.eval(1), 'eval cond.on=false → bypass → true')

    -- Cond.eval — n=0: bypass regardless of cond.on -----------------------
    state.cond.on = true
    TH.assert_true(Cond.eval(0), 'eval n=0 → bypass → true')

    -- Cond.eval — empty slot: no expression → true -------------------------
    state.cond.expressions = {}
    TH.assert_true(Cond.eval(1), 'eval empty slot → true')
    TH.assert_true(Cond.eval(5), 'eval nil slot → true')

    -- Cond.eval — truthy expression ----------------------------------------
    MockMQ.reset()
    state.cond.on = true
    state.cond.expressions[1] = '${Me.PctHPs}>50'
    MockMQ.set('parse:${Me.PctHPs}>50', '1')
    TH.assert_true(Cond.eval(1), 'eval truthy expr → true')

    -- Cond.eval — false expression -----------------------------------------
    state.cond.expressions[2] = '${Me.PctHPs}>99'
    MockMQ.set('parse:${Me.PctHPs}>99', '0')
    TH.assert_false(Cond.eval(2), 'eval false expr → false')

    -- Cond.eval — TARGETCHECK: valid NPC at >0% HP -------------------------
    state.cond.expressions[3] = 'TARGETCHECK'
    MockMQ.reset()
    state.cond.on = true
    state.cond.expressions[3] = 'TARGETCHECK'
    MockMQ.set('TLO.Target',        'SomeMob')   -- tgt() returns non-nil
    MockMQ.set('TLO.Target.Type',   'NPC')
    MockMQ.set('TLO.Target.Dead',   false)
    MockMQ.set('TLO.Target.PctHPs', 80)
    TH.assert_true(Cond.eval(3), 'TARGETCHECK valid NPC 80%HP → true')

    -- TARGETCHECK: no target (tgt() returns nil) ---------------------------
    MockMQ.reset()
    -- TLO.Target not set → proxy returns nil
    TH.assert_false(Cond.eval(3), 'TARGETCHECK no target → false')

    -- TARGETCHECK: target exists but is a PC, not NPC ----------------------
    MockMQ.reset()
    MockMQ.set('TLO.Target',        'FriendlyPC')
    MockMQ.set('TLO.Target.Type',   'PC')
    MockMQ.set('TLO.Target.Dead',   false)
    MockMQ.set('TLO.Target.PctHPs', 100)
    TH.assert_false(Cond.eval(3), 'TARGETCHECK PC type → false')

    -- TARGETCHECK: NPC but Dead=true ---------------------------------------
    MockMQ.reset()
    MockMQ.set('TLO.Target',        'DeadMob')
    MockMQ.set('TLO.Target.Type',   'NPC')
    MockMQ.set('TLO.Target.Dead',   true)
    MockMQ.set('TLO.Target.PctHPs', 0)
    TH.assert_false(Cond.eval(3), 'TARGETCHECK dead NPC → false')

    -- TARGETCHECK: NPC, not dead, but PctHPs=0 (corpse not yet flagged dead)
    MockMQ.reset()
    MockMQ.set('TLO.Target',        'DyingMob')
    MockMQ.set('TLO.Target.Type',   'NPC')
    MockMQ.set('TLO.Target.Dead',   false)
    MockMQ.set('TLO.Target.PctHPs', 0)
    TH.assert_false(Cond.eval(3), 'TARGETCHECK NPC 0%HP → false')

    -- TARGETCHECK embedded inside a longer expr string --------------------
    -- The find() check is a substring match; the whole expr goes to TARGETCHECK path.
    state.cond.expressions[4] = 'USE_TARGETCHECK_ON_TARGET'
    MockMQ.reset()
    MockMQ.set('TLO.Target',        'AnotherMob')
    MockMQ.set('TLO.Target.Type',   'NPC')
    MockMQ.set('TLO.Target.Dead',   false)
    MockMQ.set('TLO.Target.PctHPs', 50)
    TH.assert_true(Cond.eval(4), 'TARGETCHECK substring in expr → true')
end

return M
