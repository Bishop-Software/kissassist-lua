-- ui/zonelists.lua — the zone lists (#347), each drawn on the tab it
-- belongs to: Pull and Ignore on the Pull tab, Mez Immune on CC > Mez, Charm
-- Immune on CC > Charm, Burn on Combat > Burn, Avoid on Config > Settings.
--
-- The lists are this zone's MobsToPull, MobsToIgnore, MezImmune, MobsToBurn and
-- CharmImmune in KissAssist_Info.ini, shared by every character in the zone.
-- Every change goes through /kactl list ... (modules/control/binds.lua), like the
-- commands.

local mq      = require('mq')
local Control = require('modules.control')
local Utils   = require('modules.core.utils')

local ZoneLists = {}

local _addBuf = {}  -- name being typed, per list
local _armed        -- 'list|name' whose x was clicked once; a second click removes

local function listCmd(list, action, ...)
    Control.defer('list', { list, action, ... })
end

local function zoneNote(s)
    local zone = s.session.zoneName or ''
    ImGui.TextDisabled(string.format('Zone: %s  (KissAssist_Info.ini, shared by every character here)',
        zone ~= '' and zone or '?'))
end

-- One entry: x (click twice to remove), an optional widget, then the label.
-- key: tells rows with the same name apart (two spawns), else the name does.
local function entryRow(list, name, label, extra, key)
    local id = list .. '|' .. (key or name)
    ImGui.PushID(id)
    if _armed == id then
        ImGui.PushStyleColor(ImGuiCol.Button, 0.7, 0.15, 0.15, 1)
        if ImGui.SmallButton('Remove?') then
            listCmd(list, 'remove', name)
            _armed = nil
        end
        ImGui.PopStyleColor()
        if ImGui.IsItemHovered() then ImGui.SetTooltip('Click again to remove ' .. name) end
    else
        if ImGui.SmallButton('x') then _armed = id end
        if ImGui.IsItemHovered() then ImGui.SetTooltip('Remove (asks once more)') end
    end
    ImGui.SameLine()
    if extra then
        extra()
        ImGui.SameLine()
    end
    ImGui.Text(label or name)
    ImGui.PopID()
end

-- Add Target, and for the lists that take one a name box + Add.
local function addRow(list, takesName, tip)
    if ImGui.SmallButton('Add Target##zladdt' .. list) then listCmd(list, 'add') end
    if tip and ImGui.IsItemHovered() then ImGui.SetTooltip(tip) end
    if not takesName then return end
    ImGui.SameLine()
    ImGui.SetNextItemWidth(160)
    _addBuf[list] = ImGui.InputText('##zlname' .. list, _addBuf[list] or '', 0)
    ImGui.SameLine()
    -- a comma would split the entry in two
    local name = (_addBuf[list] or ''):gsub(',', ''):match('^%s*(.-)%s*$')
    if ImGui.SmallButton('Add##zladd' .. list) and name ~= '' then
        listCmd(list, 'add', name)
        _addBuf[list] = ''
    end
end

local function entries(list, names, none)
    if #names == 0 then ImGui.TextDisabled('  ' .. none) end
    for _, e in ipairs(names) do entryRow(list, e) end
end

-- '|42|43' -> { 42, 43 }
local function ids(raw)
    local out = {}
    for id in tostring(raw or ''):gmatch('(%d+)') do out[#out + 1] = tonumber(id) end
    return out
end

-- Pull tab: MobsToPull, with the ':' pull-first mark as a checkbox.
function ZoneLists.drawPull(s)
    local pulls = Utils.splitList(s.pull.mobsToPullRaw)
    if not ImGui.CollapsingHeader(string.format('Pull List (%d)###zlpull', #pulls)) then return end
    zoneNote(s)
    if #pulls == 0 then ImGui.TextDisabled('  all mobs') end
    for _, e in ipairs(pulls) do
        local first = e:find(':', 1, true) ~= nil
        local name  = (e:gsub(':', '')):match('^%s*(.-)%s*$')
        entryRow('pull', name, nil, function()
            local v, pressed = ImGui.Checkbox('first', first)
            if pressed then listCmd('pull', 'first', name, v and 'on' or 'off') end
            if ImGui.IsItemHovered() then ImGui.SetTooltip('Pull first when Pull Ranking is on') end
        end)
    end
    addRow('pull', true)
end

-- Pull tab: MobsToIgnore, plus the spawn IDs ignored for this session.
function ZoneLists.drawIgnore(s)
    local ignores = Utils.splitList(s.pull.mobsToIgnore)
    if not ImGui.CollapsingHeader(string.format('Ignore List (%d)###zlignore', #ignores)) then return end
    zoneNote(s)
    entries('ignore', ignores, 'none')
    addRow('ignore', true)
    local session = ids(s.pull.mobsToIgnoreByID)
    if #session > 0 then
        local shown = {}
        for _, id in ipairs(session) do shown[#shown + 1] = tostring(id) end
        ImGui.Text('This session, by ID: ' .. table.concat(shown, ', '))
        ImGui.SameLine()
        if ImGui.SmallButton('Clear##zlignids') then Control.defer('ignore', { 'clear' }) end
    end
end

-- CC > Mez: MezImmune.
function ZoneLists.drawMezImmune(s)
    local names = Utils.splitList(s.mez.immuneList)
    if not ImGui.CollapsingHeader(string.format('Mez Immune List (%d)###zlmez', #names)) then return end
    zoneNote(s)
    entries('mezimmune', names, 'none')
    addRow('mezimmune', false)
end

-- Combat > Burn: MobsToBurn, the list Burn Named uses.
function ZoneLists.drawBurn(s)
    local names = Utils.splitList(s.combat.burnListRaw)
    if not ImGui.CollapsingHeader(string.format('Burn List (%d)###zlburn', #names)) then return end
    zoneNote(s)
    entries('burn', names, 'none')
    addRow('burn', true)
end

-- Config > Settings: AvoidMobs, the mobs AvoidOn keeps away from (#420).
function ZoneLists.drawAvoid(s)
    local names = Utils.splitList(s.avoid.listRaw)
    if not ImGui.CollapsingHeader(string.format('Avoid List (%d)###zlavoid', #names)) then return end
    zoneNote(s)
    entries('avoid', names, 'none')
    addRow('avoid', true)
end

-- CC > Charm: CharmImmune names, plus the spawn IDs found immune this session.
function ZoneLists.drawCharmImmune(s)
    local names = Utils.splitList(s.charm.immuneList)
    local session = ids(s.charm.immuneIds)
    if not ImGui.CollapsingHeader(string.format('Charm Immune List (%d)###zlcharm', #names + #session)) then
        return
    end
    zoneNote(s)
    if #names + #session == 0 then ImGui.TextDisabled('  none') end
    for _, e in ipairs(names) do entryRow('charmimmune', e) end
    -- session IDs: removing one takes off every spawn with that name
    for _, id in ipairs(session) do
        local name = (mq.TLO.Spawn('id ' .. id).CleanName() or ''):gsub('^#', '')
        if name ~= '' then
            entryRow('charmimmune', name, string.format('%s (ID %d, this session)', name, id), nil, id)
        else
            ImGui.TextDisabled(string.format('  ID %d (gone, this session)', id))
        end
    end
    addRow('charmimmune', false, not s.charm.aaImmune
        and 'AACharmImmune is off: the target is charm immune for this session only' or nil)
end

return ZoneLists
