-- ui/info.lua — Config > Info: what /kactl check and /kactl info aggro|zone print (#378).
-- Aggro and Zone are read each frame while open. The name check looks up every entry,
-- so it only runs on the button; until then the last result (startup, import) is shown.
local Config  = require('modules.core.config')
local Control = require('modules.control')
local Info    = require('modules.control.info')

local InfoUI = {}
local _state

-- One line without its MQ color codes; a scan error (\ar) in red.
local function drawLine(line)
    local bad = line:sub(1, 2) == '\ar'
    if bad then ImGui.PushStyleColor(ImGuiCol.Text, 1.0, 0.35, 0.35, 1.0) end
    ImGui.TextWrapped((line:gsub('\a%-?%a', '')))
    if bad then ImGui.PopStyleColor() end
end

local function drawLines(lines)
    for _, line in ipairs(lines) do drawLine(line) end
end

function InfoUI.drawInfo()
    local s = _state
    if ImGui.CollapsingHeader('Config Check###infocheck') then
        drawLines(Info.config(s))
        ImGui.Separator()
        if ImGui.Button('Run Check##inforun') then Control.send('check') end
        if ImGui.IsItemHovered() then
            ImGui.SetTooltip('Look for spells, AAs, discs, items and skills in the config that this\n'
                .. 'character can\'t use (/kactl check). Also prints to chat.')
        end
        local scan = Config.lastScan
        if scan then
            ImGui.SameLine()
            ImGui.Text(string.format('%s: %s', scan.time,
                scan.errors == 0 and 'no problems' or scan.errors == 1 and '1 problem' or scan.errors .. ' problems'))
            drawLines(scan.lines)
        end
    end
    if ImGui.CollapsingHeader('Aggro and XTarget###infoaggro') then drawLines(Info.aggro(s)) end
    if ImGui.CollapsingHeader('Zone###infozone') then
        drawLines(Info.zone(s))
        ImGui.TextDisabled('The lists are edited on the Pull, Combat, CC and Settings tabs.')
    end
end

function InfoUI.init(state)
    _state = state
end

return InfoUI
