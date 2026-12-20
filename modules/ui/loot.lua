-- ui/loot.lua — Loot tab: LootOn, the looter LootWith picks, and what the
-- looter bridge (modules/loot.lua) is doing with it.

local Helpers  = require('modules.ui.helpers')
local Loot     = require('modules.loot')
local checkbox = Helpers.checkbox
local set      = Helpers.set

local LootUI = {}
local _state

local GREEN  = { 0.3, 0.9, 0.4, 1 }
local YELLOW = { 1, 0.8, 0.2, 1 }
local RED    = { 1, 0.35, 0.35, 1 }

local function colored(c, text) ImGui.TextColored(c[1], c[2], c[3], c[4], text) end

local function yesNo(label, v, noColor)
    ImGui.Text(label)
    ImGui.SameLine(110)
    colored(v and GREEN or noColor, v and 'yes' or 'no')
end

-- What kissassist is doing with the looter, and the colour to show it in.
local function bridgeLine(s, st)
    local on = s.loot.on == 1
    if not st.managed then
        return YELLOW, 'Not managed: Loot has been off all session, so a looter you run yourself is left alone.'
    end
    if not st.installed then
        return RED, 'Not installed: Loot does nothing.'
    end
    if not st.running then
        if on then
            return YELLOW, 'Not running. It is started once when Loot turns on; if it stopped or exited, turn Loot off and on to try again.'
        end
        return YELLOW, 'Not running.'
    end
    if st.sent == 'on' then return GREEN, 'Looting.' end
    if st.sent == 'off' then
        if not on then return YELLOW, 'Paused: Loot is off.' end
        return YELLOW, 'Paused for the fight.'
    end
    return YELLOW, 'Waiting for the next pass.'
end

function LootUI.drawLoot()
    local s = _state
    ImGui.Spacing()

    checkbox('Loot', s.loot.on == 1, function(v) set('General', 'LootOn', v) end)
    if ImGui.IsItemHovered() then
        ImGui.SetTooltip('Start the looter, pause it while fighting and resume it after.\nOff: it is paused (not stopped).')
    end

    -- Looter picker (LootWith), switched live.
    ImGui.Spacing()
    local keys = Loot.providerKeys()
    local labels, current = {}, 0
    for i, k in ipairs(keys) do
        labels[i] = Loot.providerName(k)
        if k == Loot.providerKey() then current = i end
    end
    ImGui.PushItemWidth(200)
    local pick, changed = ImGui.Combo('Looter##lootwith', current, labels)
    ImGui.PopItemWidth()
    if ImGui.IsItemHovered() then
        ImGui.SetTooltip('[General] LootWith. Switching hands the old looter back\n(resumed if paused) and leaves it running: stop it yourself\nif you do not want both.')
    end
    if changed and keys[pick] and keys[pick] ~= Loot.providerKey() then
        set('General', 'LootWith', keys[pick])
    end

    local key = Loot.providerKey()
    if not key then
        colored(RED, 'LootWith is not a known looter: loot is off. Pick one above.')
        return
    end
    ImGui.TextWrapped(Loot.providerDesc(key))

    -- Status
    ImGui.Spacing()
    ImGui.Separator()
    local st = Loot.status()
    if not st then return end
    yesNo('Installed', st.installed, RED)
    yesNo('Running',   st.running,   YELLOW)
    local c, text = bridgeLine(s, st)
    ImGui.PushTextWrapPos(0)
    colored(c, text)
    ImGui.PopTextWrapPos()
end

function LootUI.init(state)
    _state = state
end

return LootUI
