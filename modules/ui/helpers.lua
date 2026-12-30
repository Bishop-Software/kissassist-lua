-- ui/helpers.lua — shared ImGui widgets and lookup tables used across the
-- ui/* tab modules. Stateless: takes everything it needs as parameters.

local Config  = require('modules.core.config')
local Control = require('modules.control')

local Helpers = {}
Helpers.Config = Config

Helpers.GLT_VALUES  = { '<', '<<', '>' }
Helpers.GLT_LABELS  = { '< gain', '<< sec', '> lose' }
Helpers.ATGT_VALUES = { '', 'me', 'ma', 'pet', 'inc', 'weave', 'mash', 'ambush' }
Helpers.ATGT_LABELS = { 'current', 'me', 'ma', 'pet', 'inc', 'weave', 'mash', 'ambush' }

function Helpers.checkbox(label, value, onChange)
    local W, H = 40, 20
    local cx, cy = ImGui.GetCursorScreenPos()
    local dl = ImGui.GetWindowDrawList()
    ImGui.InvisibleButton('##tog_' .. label, W, H)
    if ImGui.IsItemClicked() then onChange(not value) end
    local col = value
        and ImGui.GetColorU32(0.2, 0.78, 0.35, 1.0)
        or  ImGui.GetColorU32(0.45, 0.45, 0.45, 1.0)
    dl:AddRectFilled(ImVec2(cx, cy), ImVec2(cx + W, cy + H), col, H * 0.5)
    local knobX = value and (cx + W - H * 0.5) or (cx + H * 0.5)
    dl:AddCircleFilled(ImVec2(knobX, cy + H * 0.5), H * 0.5 - 2, 0xFFFFFFFF)
    ImGui.SameLine()
    ImGui.Text(label)
end

-- Change a setting from the GUI: Control.set (modules/control.lua) sets it with
-- its side effects and, as the GUI always has, saves it to the INI on click.
function Helpers.set(section, key, value)
    return Control.set(key, value, { section = section, save = true })
end

-- A text setting (spell name, slot list): saved exactly as typed, empty included.
function Helpers.setText(section, key, text)
    return Control.set(key, text, { section = section, save = true, text = true })
end

-- The controls show what is active now. When a setting is off for the session but on
-- in the config (the manual role turns most of them off), say so next to it; nil when
-- the two agree.
function Helpers.savedNote(role, on, saved)
    if on or not tostring(saved or ''):match('^%s*[1-9]') then return nil end
    return role == 'manual' and '(saved as on; the manual role turns it off)' or '(saved as on; off for now)'
end

-- Draws savedNote beside the control just drawn.
function Helpers.drawSavedNote(state, on, section, key)
    local note = Helpers.savedNote(state.session.role, on, Config.get(section, key, '0'))
    if not note then return end
    ImGui.SameLine()
    ImGui.TextDisabled(note)
end

-- Same for the few runtime-only settings the GUI never saved (PullHold).
function Helpers.setRuntime(key, value)
    return Control.set(key, value)
end

-- Movement mode (manual / camp / chase): Control.setMode, not saved.
function Helpers.setMode(mode, opts)
    return Control.setMode(mode, opts)
end

-- Number input for one INI setting. onChange(v), if given, runs after the set
-- for GUI-only follow-up work.
function Helpers.intInput(label, value, min, max, configSection, configKey, onChange)
    local newVal = ImGui.InputInt(label, value)
    if newVal ~= value then
        newVal = math.max(min, math.min(max, newVal))
        Helpers.set(configSection, configKey, newVal)
        if onChange then onChange(newVal) end
    end
end

return Helpers
