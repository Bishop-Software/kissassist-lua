-- tests/unit/test_ui_charm_posse.lua
-- The charmed pet on CC > Charm and Add Target to Posse on Config > AFK Tools (#381),
-- drawn with a stand-in ImGui: what they show, when the buttons can be used, and the
-- /kactl command each one sends.
---@diagnostic disable: duplicate-set-field
local M = {}

function M.run(TH, MockMQ)
    TH.setSuite('test_ui_charm_posse')
    local eq = TH.assert_eq
    local Control  = require('modules.control')
    local CC       = require('modules.ui.cc')
    local Settings = require('modules.ui.settings')

    local click, disabled, buttons, texts, sent
    local fake = setmetatable({
        Button = function(label)
            label = label:gsub('##.*', '')
            buttons[label] = not disabled
            return label == click and not disabled
        end,
        Text = function(t) texts[#texts + 1] = t end,
        TextDisabled = function(t) texts[#texts + 1] = t end,
        BeginDisabled = function() disabled = true end,
        EndDisabled = function() disabled = false end,
        BeginTabBar = function() return true end,
        BeginTabItem = function() return true end,
        CollapsingHeader = function() return false end,
        IsItemHovered = function() return false end,
        Combo = function(_, idx) return idx, false end,
        InputText = function(_, text) return text, false end,
        InputInt = function(_, n) return n, false end,
        GetCursorScreenPos = function() return 0, 0 end,
        GetWindowDrawList = function() return { AddRectFilled = function() end, AddCircleFilled = function() end } end,
    }, { __index = function() return function() return false end end })

    local realSend, realImGui, realVec = Control.send, rawget(_G, 'ImGui'), rawget(_G, 'ImVec2')
    Control.send = function(verb, words) sent = verb .. ' ' .. table.concat(words, ' ') end
    rawset(_G, 'ImGui', fake)
    rawset(_G, 'ImVec2', function() return {} end)

    local function frame(draw, press)
        click, disabled, buttons, texts, sent = press, false, {}, {}, nil
        draw()
        TH.assert_false(disabled, 'BeginDisabled is always closed')
        return sent
    end
    local function shows(text) return table.concat(texts, '\n'):find(text, 1, true) ~= nil end

    local ok, err = pcall(function()
        -- ── CC > Charm ────────────────────────────────────────────────────────────
        MockMQ.reset()
        local petID = 0
        MockMQ.set('TLO.Me.Pet.ID', function() return petID end)
        MockMQ.set('TLO.Zone.ShortName', 'here')
        MockMQ.set('TLO.Spawn', function(s)
            return { CleanName = function() return s == 'id 77' and 'a wolf' or nil end }
        end)
        local charm = { on = true, keep = true, radius = 50, minLevel = 1, maxLevel = 0, spell = 'Charm',
                        petId = 0, petZone = '', immuneList = 'null', immuneIds = '' }
        CC.init({ session = { iAmAMezClass = false, iAmACharmClass = true }, charm = charm })

        frame(CC.drawCC)
        TH.assert_true(shows('Charmed pet: none'), 'no record: none')
        eq(buttons['Set Charmed'], false, 'no pet: Set Charmed is greyed out')
        eq(buttons['Reset'], false, 'no record: Reset is greyed out')

        petID = 77
        eq(frame(CC.drawCC, 'Set Charmed'), 'charm set', 'Set Charmed: /kactl charm set')

        charm.petId, charm.petZone = 77, 'here'
        eq(frame(CC.drawCC, 'Reset'), 'charm reset', 'Reset: /kactl charm reset')
        TH.assert_true(shows('Charmed pet: a wolf (ID 77, here)'), 'record: name, ID and zone')

        charm.petZone = 'there'
        frame(CC.drawCC)
        TH.assert_true(shows('Charmed pet: not here (ID 77, there)'), 'other zone: not the name of the spawn with that ID here')
        charm.petId, charm.petZone = 78, 'here'
        frame(CC.drawCC)
        TH.assert_true(shows('Charmed pet: not here (ID 78, here)'), 'spawn gone: no name')

        -- ── Config > AFK Tools ────────────────────────────────────────────────────
        local target, kind, loaded = 0, 'NPC', true
        MockMQ.set('TLO.Me.ID', 5)
        MockMQ.set('TLO.Target.ID', function() return target end)
        MockMQ.set('TLO.Target.Type', function() return kind end)
        MockMQ.set('TLO.Plugin', function() return { IsLoaded = function() return loaded end } end)
        local afk = { on = 1, gmAction = 1, pcRadius = 500, clickBacktoCamp = 0 }
        Settings.init({ afk = afk, misc = { campfireOn = 0 } })
        local ADD = 'Add Target to Posse'

        eq(frame(Settings.drawAfkTools, ADD), nil, 'no target: nothing sent')
        eq(buttons[ADD], false, 'no target: greyed out')
        target = 9
        frame(Settings.drawAfkTools)
        eq(buttons[ADD], false, 'an NPC: greyed out')
        kind, target = 'PC', 5
        frame(Settings.drawAfkTools)
        eq(buttons[ADD], false, 'myself: greyed out')
        target = 9
        eq(frame(Settings.drawAfkTools, ADD), 'list friend add', 'a player: /kactl list friend add')
        loaded = false
        frame(Settings.drawAfkTools)
        eq(buttons[ADD], false, 'MQ2Posse not loaded: greyed out')
        TH.assert_true(shows('MQ2Posse is not loaded'), 'and says why')
        afk.on = 3
        frame(Settings.drawAfkTools)
        eq(buttons[ADD], nil, 'GM only: no button, the stranger watch is off')
    end)
    Control.send = realSend
    rawset(_G, 'ImGui', realImGui)
    rawset(_G, 'ImVec2', realVec)
    if not ok then error(err, 0) end
end

return M
