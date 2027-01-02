-- tests/unit/test_saved_note.lua
-- Combat tab, Melee panel, drawn with a stand-in ImGui: the note beside a setting that is
-- off now but saved as on, and Auto-Acquire Targets locked for a non-MA. Debuff panel: the
-- mode names don't promise debuffs out of combat.
---@diagnostic disable: duplicate-set-field
local M = {}

function M.run(TH, MockMQ)
    TH.setSuite('test_saved_note')
    MockMQ.reset()
    local Helpers = require('modules.ui.helpers')
    local eq, yes = TH.assert_eq, TH.assert_true

    local MANUAL, NOW = '(saved as on; the manual role turns it off)', '(saved as on; off for now)'
    eq(Helpers.savedNote('manual', false, '1'), MANUAL, 'manual: off now, saved on')
    eq(Helpers.savedNote('manual', false, 2), MANUAL, 'manual: a mode number counts as on')
    eq(Helpers.savedNote('petassist', false, '1'), NOW, 'other role: off now, saved on')
    TH.assert_nil(Helpers.savedNote('manual', true, '1'), 'on now: no note')
    for _, off in ipairs({ '0', '', 'null' }) do
        TH.assert_nil(Helpers.savedNote('manual', false, off), 'saved off: no note, "' .. off .. '"')
    end
    TH.assert_nil(Helpers.savedNote('manual', false, nil), 'not saved: no note')

    -- The panel itself
    local CombatUI = require('modules.ui.combat')
    local click, toggle, disabled, notes
    local ENUMS, realEnums = { 'ImGuiTableFlags', 'ImGuiTableColumnFlags' }, {}
    for _, name in ipairs(ENUMS) do realEnums[name] = rawget(_G, name) end
    local realBit32 = rawget(_G, 'bit32')
    local combos, tips, hovered = {}, {}, false
    local fake = setmetatable({
        InvisibleButton = function(id) toggle = id:match('^##tog_(.*)$') end,
        IsItemClicked = function() return toggle == click and not disabled end,
        GetCursorScreenPos = function() return 0, 0 end,
        GetWindowDrawList = function() return { AddRectFilled = function() end, AddCircleFilled = function() end } end,
        Combo = function(label, idx, items) combos[label] = items return idx, false end,
        SetTooltip = function(t) tips[#tips + 1] = t end,
        InputInt = function(_, v) return v, false end,
        InputText = function(_, v) return v, false end,
        BeginDisabled = function() disabled = true end,
        EndDisabled = function() disabled = false end,
        TextDisabled = function(t) notes[t] = true end,
        IsItemHovered = function() return hovered end,
    }, { __index = function() return function() end end })

    local Config, sets = Helpers.Config, {}
    local realGet = Config.get
    local Control = require('modules.control')
    local realControlSet, realImGui, realVec = Control.set, rawget(_G, 'ImGui'), rawget(_G, 'ImVec2')
    local saved = { MeleeOn = '1' }
    Config.get = function(_, key, default) return saved[key] or default end
    Control.set = function(name, value) sets[#sets + 1] = name .. '=' .. tostring(value) return true end
    rawset(_G, 'ImGui', fake)
    rawset(_G, 'ImVec2', function() return {} end)

    local state = require('modules.core.state')
    local was = { role = state.session.role, ma = state.session.iAmMA, melee = state.combat.meleeOn }
    local function frame(role, isMA, meleeOn, clicked)
        state.session.role, state.session.iAmMA, state.combat.meleeOn = role, isMA, meleeOn
        click, disabled, notes, sets = clicked, false, {}, {}
        CombatUI.drawMelee()
    end
    local ok, err = pcall(function()
        require('modules.roles').init(state, {}, {}, {}, {}, {})
        CombatUI.init(state)
        frame('manual', false, false, 'Auto-Acquire Targets')
        yes(notes[MANUAL], 'panel: melee off in manual, saved on, says so')
        yes(notes['(main assist only)'], 'panel: Auto-Acquire is marked for the main assist')
        eq(#sets, 0, 'panel: a non-MA click on Auto-Acquire does nothing')
        eq(disabled, false, 'panel: nothing else left greyed out')

        frame('tank', true, true, 'Auto-Acquire Targets')
        TH.assert_nil(notes[NOW] or notes[MANUAL], 'panel: melee on, no note')
        TH.assert_nil(notes['(main assist only)'], 'panel: no main-assist note for the MA')
        eq(sets[1], 'TargetSwitchingOn=true', 'panel: the MA can turn Auto-Acquire on')

        hovered = true
        for _, name in ipairs(ENUMS) do rawset(_G, name, setmetatable({}, { __index = function() return 0 end })) end
        rawset(_G, 'bit32', rawget(_G, 'bit32') or require('bit'))
        CombatUI.drawDebuffs()
        local modes = combos['Debuff##debuffon']
        eq(table.concat(modes, ', '), 'Off, Once I engage, Also before I engage', 'debuff: mode names')
        yes((tips[1] or ''):find('only cast during a fight', 1, true), 'debuff: the tooltip says only in a fight')
    end)
    state.session.role, state.session.iAmMA, state.combat.meleeOn = was.role, was.ma, was.melee
    Config.get, Control.set = realGet, realControlSet
    rawset(_G, 'ImGui', realImGui)
    rawset(_G, 'ImVec2', realVec)
    for _, name in ipairs(ENUMS) do rawset(_G, name, realEnums[name]) end
    rawset(_G, 'bit32', realBit32)
    if not ok then error(err, 0) end
end

return M
