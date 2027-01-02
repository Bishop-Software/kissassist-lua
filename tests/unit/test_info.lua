-- tests/unit/test_info.lua
-- The lines /kactl check, /kactl info aggro and /kactl info zone print
-- (modules/control/info.lua), and Config > Info showing the same ones (#378).
---@diagnostic disable: duplicate-set-field
local M = {}

function M.run(TH, MockMQ)
    TH.setSuite('test_info')
    local eq, yes = TH.assert_eq, TH.assert_true
    MockMQ.reset()
    local Config  = require('modules.core.config')
    local Control = require('modules.control')
    local Info    = require('modules.control.info')
    local InfoUI  = require('modules.ui.info')

    local spawns = { [7] = { 'Tank', 12.7 }, [50] = { 'a gnoll', 30 }, [51] = { 'a bat 100%', 5 } }
    MockMQ.set('TLO.Spawn', function(search)
        local id = search == '=Tank' and 7 or tonumber(search:match('^id (%d+)$'))
        local sp = spawns[id]
        return { ID = function() return sp and id or 0 end, CleanName = function() return sp and sp[1] end,
                 Distance = function() return sp and sp[2] end }
    end)
    local xt = {}
    MockMQ.set('TLO.Me.XTarget', function(i) return { ID = function() return xt[i] end } end)
    MockMQ.set('TLO.Me.GroupAssistTarget.ID', 50)
    MockMQ.set('TLO.Group.MainAssist.ID', nil)
    MockMQ.set('TLO.Zone.Name', 'The Zone')
    MockMQ.set('TLO.Zone.ShortName', 'thezone')

    local s = {
        session = { role = 'assist', mainAssist = 'Tank', assistAt = 95, iAmMA = false, iAmABard = false,
                    chaseAssist = false, iniFileName = 'Me.ini', zoneName = 'The Zone', infoFileName = 'Info.ini' },
        heal = { healsOn = 1, curesOn = 0 }, buffs = { buffsOn = true }, pet = { on = true }, loot = { on = false },
        movement = { campX = 1, campY = 2, returnToCamp = false, whoToChase = 'Tank' },
        combat = { dpsOn = true, dpsOnOoc = true, meleeOn = true, xTSlot = 1, xTSlot2 = 2, xSlotTotal = 5,
                   myTargetID = 0, burnListRaw = 'null' },
        pull = { mobsToPullRaw = 'a rat,:a bat', mobsToPullFirst = 'a bat', ranking = true, mobsToIgnore = 'a cow',
                 pullLocsRaw = { '10,20|30', '', 'null' } },
        avoid = { listRaw = 'null' }, mez = { immuneList = '' }, charm = { immuneList = '' },
    }
    local function plain(lines) return (table.concat(lines, '\n'):gsub('\a%-?%a', '')) end
    local function has(lines, text, msg) yes(plain(lines):find(text, 1, true) ~= nil, msg .. ': ' .. text) end

    -- ── Config summary ────────────────────────────────────────────────────────────
    has(Info.config(s), 'AssistAt: 95%', 'config')
    has(Info.config(s), 'DPSOn:   2', 'config, DPS out of combat too')
    has(Info.config(s), 'Camp: 2.0, 1.0', 'config, camp is Y, X')
    has(Info.config(s), 'INI: Me.ini', 'config')

    -- ── Aggro ─────────────────────────────────────────────────────────────────────
    has(Info.aggro(s), 'Main assist: Tank (ID 7, 12 away)', 'MA here')
    has(Info.aggro(s), 'Group main assist: none', 'no group MA')
    has(Info.aggro(s), 'Group assist target: a gnoll (ID 50, 30 away)', 'what the group MA fights')
    has(Info.aggro(s), 'My target: none', 'no target')
    has(Info.aggro(s), 'XTarget: empty', 'nothing on XTarget')
    xt = { [2] = 50, [4] = 99 }
    has(Info.aggro(s), 'XTarget 2: a gnoll (ID 50, 30 away)', 'a used slot')
    has(Info.aggro(s), 'XTarget 4: gone (ID 99)', 'a slot whose spawn is gone')
    TH.assert_nil(plain(Info.aggro(s)):find('XTarget 1:', 1, true), 'empty slots are left out')
    s.session.mainAssist = 'Bob'
    has(Info.aggro(s), 'Main assist: Bob (not here)', 'MA in another zone')
    s.session.mainAssist = ''
    has(Info.aggro(s), 'Main assist: none', 'no MA')
    s.session.mainAssist = 'Tank'

    -- ── Zone ──────────────────────────────────────────────────────────────────────
    has(Info.zone(s), 'The Zone - (thezone)', 'zone')
    has(Info.zone(s), 'Section: The Zone in Info.ini', 'zone')
    has(Info.zone(s), 'MobsToPull (2): a rat,:a bat', 'zone')
    has(Info.zone(s), 'MobsToIgnore (1): a cow', 'zone')
    has(Info.zone(s), 'MobsToBurn (0): null', 'zone')
    has(Info.zone(s), 'MezImmune (0): null', 'zone, empty list')
    has(Info.zone(s), 'No-pull areas (1): 10,20|30', 'zone, unused areas are not counted')

    -- ── The tab ───────────────────────────────────────────────────────────────────
    local shown, red, click, open, sent
    local depth = 0
    local fake = setmetatable({
        CollapsingHeader = function(label) return label:gsub('###.*', '') == open end,
        TextWrapped = function(t) shown[#shown + 1] = t; if depth > 0 then red[#red + 1] = t end end,
        Text = function(t) shown[#shown + 1] = t end,
        PushStyleColor = function() depth = depth + 1 end,
        PopStyleColor = function() depth = depth - 1 end,
        Button = function(label) return label == click end,
    }, { __index = function() return function() return false end end })
    local realSend, realImGui, realCol = Control.send, rawget(_G, 'ImGui'), rawget(_G, 'ImGuiCol')
    Control.send = function(verb) sent = verb end
    rawset(_G, 'ImGui', fake)
    rawset(_G, 'ImGuiCol', { Text = 0 })
    local function frame(header, press)
        shown, red, open, click, sent = {}, {}, header, press, nil
        InfoUI.drawInfo()
        eq(depth, 0, 'every pushed color is popped')
    end

    local ok, err = pcall(function()
        InfoUI.init(s)
        frame(nil)
        eq(#shown, 0, 'all closed: nothing drawn')
        frame('Zone')
        eq(table.concat(shown, '\n'), plain(Info.zone(s)), 'Zone shows the lines the command prints')
        frame('Aggro and XTarget')
        eq(table.concat(shown, '\n'), plain(Info.aggro(s)), 'and so does Aggro')

        Config.lastScan = nil
        frame('Config Check', 'Run Check##inforun')
        eq(sent, 'check', 'Run Check: /kactl check')
        eq(table.concat(shown, '\n'), plain(Info.config(s)), 'no check yet: only the summary')

        -- A real check, with a name nobody has
        local none = function() return function() return nil end end
        for _, t in ipairs({ 'Book', 'CombatAbility', 'Skill' }) do MockMQ.set('TLO.Me.' .. t, none) end
        local noID = function() return { ID = function() return nil end } end
        MockMQ.set('TLO.Me.AltAbility', noID)
        MockMQ.set('TLO.FindItem', noID)
        MockMQ.set('TLO.Spell', function(n) return { RankName = function() return n end } end)
        Config._setCfg({ DPS = { DPS = { 'Bogus 100% Nuke|80' } }, Buffs = { Buffs = {} } })
        eq(Config.scanIni('DPS|Buffs'), 1, 'the check finds the problem')
        frame('Config Check')
        eq(sent, nil, 'drawing the tab checks nothing')
        eq(#red, 1, 'one line in red')
        yes(red[1]:find('DPS1=Bogus 100% Nuke', 1, true) ~= nil, 'and it names the entry')
        yes(table.concat(shown, '\n'):find(': 1 problem', 1, true) ~= nil, 'the count is shown')
        yes(table.concat(shown, '\n'):find('Nothing defined in this section', 1, true) ~= nil, 'and the other sections')
        eq(Config.scanIni('Buffs'), 0, 'a clean check')
        frame('Config Check')
        eq(#red, 0, 'nothing in red')
        yes(table.concat(shown, '\n'):find(': no problems', 1, true) ~= nil, 'says so')
    end)
    Control.send = realSend
    rawset(_G, 'ImGui', realImGui)
    rawset(_G, 'ImGuiCol', realCol)
    if not ok then error(err, 0) end
end

return M
