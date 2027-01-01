-- tests/unit/test_status_layout.lua
-- Status.buttonLayout: the status button row fits every label, wrapping onto
-- balanced rows when the window (e.g. mini mode) is too narrow.
local M = {}

function M.run(TH, MockMQ)
    TH.setSuite('test_status_layout')
    MockMQ.reset()
    local Status = require('modules.ui.status')
    local L = Status.buttonLayout

    local per, bw = L(700, 80, 8, 7)
    TH.assert_eq(per, 7, 'wide window: all 7 on one row')
    TH.assert_eq(bw, 93, 'wide window: width shares the row (700 - 6*8) / 7')

    per, bw = L(480, 75, 8, 7)
    TH.assert_eq(per, 4, 'mini width: 5 would fit, balanced to 4 + 3')
    TH.assert_eq(bw, 114, 'mini width: (480 - 3*8) / 4')
    TH.assert_true(bw >= 75, 'mini width: every label fits')

    per, bw = L(600, 80, 8, 7)
    TH.assert_eq(per, 4, '6 fit a row: balanced to 4 + 3, not 6 + 1')
    TH.assert_eq(bw, 144, '600 wide: (600 - 3*8) / 4')

    per, bw = L(50, 80, 8, 7)
    TH.assert_eq(per, 1, 'narrower than one label: one per row')
    TH.assert_eq(bw, 50, 'narrower than one label: full width')

    per, bw = L(700, 80, 8, 0)
    TH.assert_eq(per, 0, 'no buttons: nothing')
    TH.assert_eq(bw, 0, 'no buttons: width 0')

    -- Power source: label and color from the worn item
    local function power(max, left, pct)
        MockMQ.set('TLO.Me.Inventory', function(slot)
            TH.assert_eq(slot, 'powersource', 'power source: reads the worn slot')
            return {
                MaxPower = function() return max end,
                Power    = function() return left end,
                PctPower = function() return pct end,
            }
        end)
        local label, r = Status.powerLabel()
        return label .. ' ' .. tostring(r)
    end
    TH.assert_eq(power(2000000, 1131400, 56.0), '56% 0.4', 'power source: 56%, green')
    TH.assert_eq(power(2000000, 400000, 20.0), '20% 1', 'power source: 20%, yellow')
    TH.assert_eq(power(2000000, 100, 0.0), '<1% 1', 'power source: nearly empty is not 0%')
    TH.assert_eq(power(2000000, 0, 0.0), '0% 1', 'power source: empty')
    TH.assert_eq(power(nil, nil, nil), 'None 0.6', 'power source: nothing worn')
    TH.assert_eq(power(0, 0, 0), 'None 0.6', 'power source: an item without power')

    -- Zone row: the camp's zone shows only when it's another one. The camp keeps the
    -- short name, the session the long one.
    local function zone(campZone)
        return Status.zoneLabel({ session = { zoneName = 'Guild Lobby' }, movement = { campZoneName = campZone } })
    end
    MockMQ.set('TLO.Zone.ShortName', 'guildlobby')
    TH.assert_eq(zone('guildlobby'), 'Zone: Guild Lobby', 'zone: camp here, not repeated')
    TH.assert_eq(zone(''), 'Zone: Guild Lobby', 'zone: no camp')
    TH.assert_eq(zone('poknowledge'), 'Zone: Guild Lobby (camp: poknowledge)', 'zone: camp in another zone')

    -- RETURNING is for an actual walk, not for being away with ReturnToCamp on.
    local function state()
        return {
            session  = {}, avoid = { evadeID = 0 }, dps = {}, combat = {}, pull = {}, heal = {},
            movement = { returnToCamp = true, campX = 100, campY = 100, campZone = 1, campRadius = 30 },
        }
    end
    MockMQ.set('TLO.Zone.ID', 1)
    MockMQ.set('TLO.Me.X', 300)
    MockMQ.set('TLO.Me.Y', 300)
    local s = state()
    TH.assert_eq((Status.combatLabel(s)), 'IDLE', 'away from camp, standing still: IDLE')
    s.movement.walkingToCamp = true
    TH.assert_eq((Status.combatLabel(s)), 'RETURNING', 'walking back: RETURNING')
    s.combat.combatStart = true
    TH.assert_eq((Status.combatLabel(s)), 'FIGHTING', 'a fight comes first')

    -- The buttons used in a fight send their command at once (they used to wait
    -- for the main loop, so for the end of the fight). Read from the source: the
    -- window itself needs ImGui.
    local function src(path)
        local dir = debug.getinfo(1, 'S').source:gsub('^@', ''):gsub('tests[/\\]unit[/\\][^/\\]*$', '')
        local f = assert(io.open(dir .. path, 'rb'))
        local text = f:read('*a')
        f:close()
        return text
    end
    local status, combat = src('modules/ui/status.lua'), src('modules/ui/combat.lua')
    for _, verb in ipairs({ 'pause', 'hold', 'backoff', 'burn', 'pullhold', 'target' }) do
        TH.assert_true(status:find("Control.send('" .. verb .. "'", 1, true) ~= nil, verb .. ' button: sent at once')
        TH.assert_nil(status:find("Control.defer('" .. verb .. "'", 1, true), verb .. ' button: not queued')
    end
    -- A pause can land anywhere in a main-loop pass: each step that can take a while
    -- is followed by a check, so the rest of the pass is skipped.
    local loop = src('init.lua')
    for _, pair in ipairs({
        { "checkForCombat(0, 'main', 0)", 'Heal.recoverCorpses()' },
        { "checkHealth('MainLoop')",      'GroupWatch.check()' },
        { 'Movement.doWeChase() end\n    if Pause', 'Pet.doPetStuff()' },
        { 'checkBegforPetBuffs()',        'Misc.doMiscStuff()' },
        { 'Merc.check()',                 'Buffs.writeBuffs()' },
        { 'checkBegforBuffs()',           'Bard.doBardStuff()' },
        { 'Heal.doWeMed()',               'Pull.paintMap()' },
    }) do
        local text = loop:gsub('\r', '')
        local from = text:find(pair[1], 1, true)
        local to   = from and text:find(pair[2], from, true)
        local check = from and text:find('if Pause.isPaused() then goto pass_done end', from, true)
        TH.assert_true(check ~= nil and to ~= nil and check < to, 'pause is checked before ' .. pair[2])
    end
    for _, verb in ipairs({ 'ma', 'burn' }) do
        TH.assert_true(combat:find("Control.send('" .. verb .. "'", 1, true) ~= nil, 'Combat tab ' .. verb .. ': sent at once')
        TH.assert_nil(combat:find("Control.defer('" .. verb .. "'", 1, true), 'Combat tab ' .. verb .. ': not queued')
    end
end

return M
