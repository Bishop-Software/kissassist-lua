-- tests/unit/test_utils.lua
-- Tests Utils.timerExpired, setTimer, setFlag, setAll, isFamiliarName, petHoldCommand.
-- No mq dependency — runs without mock injection.
local M = {}

function M.run(TH, _MockMQ)
    local Utils = require('modules.core.utils')

    TH.setSuite('test_utils')

    -- timerExpired: 0 is always in the past
    TH.assert_true(Utils.timerExpired(0), 'timerExpired(0) is true')

    -- timerExpired: far future is not expired
    TH.assert_false(Utils.timerExpired(os.clock() + 1000), 'timerExpired(future) is false')

    -- setTimer(0): result is immediately expired
    local t0 = Utils.setTimer(0)
    TH.assert_true(Utils.timerExpired(t0), 'setTimer(0) immediately expired')

    -- setTimer(60): not yet expired
    local t60 = Utils.setTimer(60)
    TH.assert_false(Utils.timerExpired(t60), 'setTimer(60) not yet expired')

    -- setTimer(60): result is approximately os.clock() + 60
    TH.assert_near(t60 - os.clock(), 60, 0.1, 'setTimer(60) ≈ os.clock()+60')

    -- setTimer(300): large duration also not expired
    local t300 = Utils.setTimer(300)
    TH.assert_false(Utils.timerExpired(t300), 'setTimer(300) not yet expired')

    -- setFlag / setAll: wire to a test state so we don't pollute any live State
    local testState = { debug = {
        general   = false, all       = false,
        buffs     = false, cast      = false,
        chainpull = false, combat    = false,
        heals     = false, logging   = false,
        mez       = false, move      = false,
        pet       = false, pull      = false,
        rk        = false, time      = false,
    }}
    Utils.init(testState)

    TH.assert_false(testState.debug.combat, 'flag combat starts false')
    Utils.setFlag('combat', true)
    TH.assert_true(testState.debug.combat,  'setFlag combat → true')
    Utils.setFlag('combat', false)
    TH.assert_false(testState.debug.combat, 'setFlag combat → false')

    Utils.setAll(true)
    TH.assert_true(testState.debug.combat, 'setAll(true) → combat')
    TH.assert_true(testState.debug.heals,  'setAll(true) → heals')
    TH.assert_true(testState.debug.pull,   'setAll(true) → pull')

    Utils.setAll(false)
    TH.assert_false(testState.debug.combat, 'setAll(false) → combat')
    TH.assert_false(testState.debug.pull,   'setAll(false) → pull')

    -- setFlag with unknown key is silently ignored (guard on nil check)
    local ok = pcall(function() Utils.setFlag('notakey', true) end)
    TH.assert_true(ok, 'setFlag unknown key no error')

    -- isFamiliarName (mac:5235, 8490)
    TH.assert_true(Utils.isFamiliarName('Toon`s familiar', 'Toon'), 'isFamiliarName: backtick (EQ spelling)')
    TH.assert_true(Utils.isFamiliarName("Toon's familiar", 'Toon'), 'isFamiliarName: apostrophe also matches')
    TH.assert_true(Utils.isFamiliarName('toon`s Familiar', 'Toon'), 'isFamiliarName: case-insensitive like .Equal[]')
    TH.assert_false(Utils.isFamiliarName('Other`s familiar', 'Toon'), 'isFamiliarName: someone else\'s familiar')
    TH.assert_false(Utils.isFamiliarName('Toon`s warder', 'Toon'), 'isFamiliarName: other pet name')
    TH.assert_false(Utils.isFamiliarName(nil, 'Toon'), 'isFamiliarName: no pet')
    TH.assert_false(Utils.isFamiliarName('', 'Toon'), 'isFamiliarName: empty pet name')
    TH.assert_false(Utils.isFamiliarName('`s familiar', nil), 'isFamiliarName: no character name')

    -- petHoldCommand (mac:14828-14834): ghold at Companion's Discipline rank 2+
    TH.assert_eq(Utils.petHoldCommand(2), '/pet ghold on', 'petHoldCommand: rank 2 -> ghold')
    TH.assert_eq(Utils.petHoldCommand(5), '/pet ghold on', 'petHoldCommand: rank 5 -> ghold')
    TH.assert_eq(Utils.petHoldCommand(1), '/pet hold on', 'petHoldCommand: rank 1 -> hold')
    TH.assert_eq(Utils.petHoldCommand(0), '/pet hold on', 'petHoldCommand: no AA -> hold')

    -- the mac's help sentence as a zone list's default value (#347)
    local P = 'List up to 25 mobs. Use full names i.e. a green snake,a blue tiger,a wide eye ooze or NULL'
    TH.assert_eq(Utils.stripListPlaceholder(P), '', 'stripListPlaceholder: the sentence alone -> empty')
    TH.assert_eq(Utils.stripListPlaceholder(
        'List up to 25 mobs. Use full names i.e. a green snake,a blue tiger,a wide eye ooze or ALL for all mobs'),
        '', 'stripListPlaceholder: the MobsToPull sentence -> empty')
    TH.assert_eq(Utils.stripListPlaceholder('List up to 10 mobs. Use full names i.e. Beget Cube,Helias,Raze or NULL'),
        '', 'stripListPlaceholder: the MobsToBurn sentence -> empty (no Helias)')
    TH.assert_eq(Utils.stripListPlaceholder(P .. ',a lightbearer warden,a grove cleric'),
        'a lightbearer warden,a grove cleric', 'stripListPlaceholder: names added after it are kept')
    TH.assert_eq(Utils.stripListPlaceholder('a mob,a rat'), 'a mob,a rat', 'stripListPlaceholder: a real list unchanged')
    TH.assert_eq(Utils.stripListPlaceholder('NULL'), 'NULL', 'stripListPlaceholder: NULL unchanged')
    TH.assert_eq(Utils.stripListPlaceholder('List up to the hill'), 'List up to the hill',
        'stripListPlaceholder: no "or NULL" -> unchanged')
    TH.assert_nil(Utils.stripListPlaceholder(nil), 'stripListPlaceholder: nil passes through')

    -- cleanZoneListPlaceholders: rewrites the zone's keys that hold the sentence
    local ini = {
        MobsToPull   = 'List up to 25 mobs. Use full names i.e. a green snake,a blue tiger,a wide eye ooze or ALL for all mobs',
        MobsToIgnore = P .. ',a grove cleric',
        MezImmune    = 'a rat',            -- a real list: left alone
        -- MobsToBurn missing: left alone (the mac would seed it; not our job)
    }
    local writes = {}
    local n = Utils.cleanZoneListPlaceholders('Info.ini', 'Zone', function(k) return ini[k] end,
        function(c) writes[#writes + 1] = c end)
    TH.assert_eq(n, 2, 'cleanZoneListPlaceholders: two keys rewritten')
    TH.assert_eq(writes[1], '/ini "Info.ini" "Zone" "MobsToPull" "all"', 'clean: MobsToPull sentence -> all')
    TH.assert_eq(writes[2], '/ini "Info.ini" "Zone" "MobsToIgnore" "a grove cleric"', 'clean: names after it kept')
    TH.assert_eq(Utils.cleanZoneListPlaceholders('', 'Zone', function() return P end, function() end), 0,
        'clean: no Info file -> nothing')

    -- zone lists (#347): splitList, listRemove, listSetFirst
    TH.assert_eq(#Utils.splitList('null'), 0, 'splitList: null -> empty')
    TH.assert_eq(#Utils.splitList('all'), 0, 'splitList: all -> empty')
    TH.assert_eq(#Utils.splitList(nil), 0, 'splitList: nil -> empty')
    local parts = Utils.splitList(' a mob , :a rat,, a*')
    TH.assert_eq(#parts, 3, 'splitList: empty entries dropped')
    TH.assert_eq(parts[2], ':a rat', 'splitList: trimmed, mark kept')
    TH.assert_eq(#Utils.splitList('a mob|a rat,a bat'), 3, "splitList: '|' also separates")
    TH.assert_eq(Utils.listRemove('a mob|a rat', 'a mob', 'null'), 'a rat', "listRemove: a '|' list is rewritten with ','")

    local list, found = Utils.listRemove('a mob,A Rat,a bat', 'a rat', 'null')
    TH.assert_true(found, 'listRemove: found ignoring case')
    TH.assert_eq(list, 'a mob,a bat', 'listRemove: others kept in order')
    list, found = Utils.listRemove('a mob, :a rat ,a bat', 'a rat', 'all')
    TH.assert_true(found and list == 'a mob,a bat', 'listRemove: matches a pull-first entry, trims')
    list, found = Utils.listRemove('a mob,:a rat', ':A RAT', 'all')
    TH.assert_true(found and list == 'a mob', 'listRemove: the name may carry the mark')
    list, found = Utils.listRemove('a *,a mob', 'a *', 'null')
    TH.assert_true(found and list == 'a mob', 'listRemove: a wildcard entry is removed by its text')
    list = Utils.listRemove('a mob,a *', 'a mob', 'null')
    TH.assert_eq(list, 'a *', 'listRemove: a wildcard entry is kept as written')
    list, found = Utils.listRemove(':a rat', 'a rat', 'all')
    TH.assert_true(found and list == 'all', 'listRemove: last pull entry -> all')
    list, found = Utils.listRemove('a rat', 'a rat', 'null')
    TH.assert_true(found and list == 'null', 'listRemove: last entry -> null')
    list, found = Utils.listRemove('a mob,a bat', 'a rat', 'null')
    TH.assert_true(not found and list == 'a mob,a bat', 'listRemove: not on the list -> unchanged')
    list, found = Utils.listRemove('null', 'a rat', 'null')
    TH.assert_true(not found and list == 'null', 'listRemove: empty list -> unchanged')
    TH.assert_false(select(2, Utils.listRemove(nil, 'a rat', 'null')), 'listRemove: missing key -> not found')
    TH.assert_false(select(2, Utils.listRemove('a rat', '', 'null')), 'listRemove: empty name -> not found')

    list, found = Utils.listSetFirst('a mob,a rat', 'A Rat', true)
    TH.assert_true(found and list == 'a mob,:a rat', 'listSetFirst on: mark added')
    list = Utils.listSetFirst(':a mob,a rat', 'a mob', true)
    TH.assert_eq(list, ':a mob,a rat', 'listSetFirst on: already marked -> one mark')
    list = Utils.listSetFirst('a mob:,a rat', 'a mob', false)
    TH.assert_eq(list, 'a mob,a rat', 'listSetFirst off: a mark anywhere is cleared')
    list, found = Utils.listSetFirst('a mob', 'a rat', true)
    TH.assert_true(not found and list == 'a mob', 'listSetFirst: not on the list -> unchanged')
end

return M
