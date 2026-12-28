-- ui/import.lua — Config tab: Import sub-tab. Copy another character's setup (#198).
--
-- Reading configs and looking up spells is too slow for an ImGui frame, so every action
-- queues /kactl import for the main loop and the tab draws what it left in ConfigIO.view.

local mq       = require('mq')
local Helpers  = require('modules.ui.helpers')
local Control  = require('modules.control')
local ConfigIO = require('modules.core.configio')
local checkbox = Helpers.checkbox

local Import = {}

local COLUMNS, COLUMN_WIDTH, MAX_SHOWN = 3, 185, 200

local _asked = false      -- the list was requested
local _id                 -- the picked source's id; nil = none yet
local _ticks = {}         -- section -> true
local _force = false
local _confirmUndo = false

-- The /kactl import words for a source and the ticked sections; nil if nothing is ticked
-- (without sections the command would take the default ones).
function Import.words(id, ticks, ...)
    local words = { id }
    for _, s in ipairs(ConfigIO.SECTIONS) do if ticks[s] then words[#words + 1] = s end end
    if #words == 1 then return nil end
    for _, extra in ipairs({ ... }) do words[#words + 1] = extra end
    return words
end

-- Why the Import button is off, or nil when it can be used.
function Import.blocked(view, words, force)
    if not words then return 'Tick at least one section.' end
    if view.key ~= ConfigIO.key(words) then return 'Checking...' end
    if not view.plan then return view.error or 'Nothing to import.' end
    if #view.plan.conflicts > 0 and not force then
        return 'Conditions and the entries that use them must be imported together.'
    end
end

local function preview()
    _force = false
    local words = Import.words(_id, _ticks, 'preview', 'quiet')
    if words then Control.defer('import', words) end
end

local function tick(sections)
    _ticks = {}
    for _, s in ipairs(sections) do _ticks[s] = true end
    preview()
end

local function sameClass(source)
    return source.class == (mq.TLO.Me.Class.ShortName() or ''):upper()
end

local function drawSource(view)
    local labels, idx = { 'Pick a character...' }, 1
    for i, s in ipairs(view.sources) do
        labels[i + 1] = s.id:gsub('_', ' ') .. (s.kind == 'ini' and ' (INI)' or '')
        if s.id == _id then idx = i + 1 end
    end
    ImGui.PushItemWidth(260)
    local pick, changed = ImGui.Combo('##importfrom', idx, labels)
    ImGui.PopItemWidth()
    if changed then
        local source = view.sources[pick - 1]
        _id = source and source.id
        if source then tick(ConfigIO.defaultSections(sameClass(source))) end
        idx = pick
    end
    ImGui.SameLine()
    if ImGui.Button('Refresh##import') then Control.defer('import', { 'list', 'quiet' }) end
    if ImGui.IsItemHovered() then ImGui.SetTooltip('Look for configs again (/kactl import list)') end
    return view.sources[idx - 1]
end

local function drawSections(source)
    for i, s in ipairs(ConfigIO.SECTIONS) do
        local col = (i - 1) % COLUMNS
        if col > 0 then ImGui.SameLine(col * COLUMN_WIDTH + 8) end
        checkbox(s, _ticks[s] == true, function(v)
            _ticks[s] = v or nil
            preview()
        end)
    end
    if ImGui.SmallButton('Default##import') then tick(ConfigIO.defaultSections(sameClass(source))) end
    if ImGui.IsItemHovered() then
        ImGui.SetTooltip('Same class: everything. Another class: the sections that suit any class.')
    end
    ImGui.SameLine()
    if ImGui.SmallButton('All##import') then tick(ConfigIO.SECTIONS) end
    ImGui.SameLine()
    if ImGui.SmallButton('None##import') then tick({}) end
end

local function drawList(title, list, r, g, b)
    if #list == 0 then return end
    ImGui.TextColored(r, g, b, 1.0, string.format('%s (%d)', title, #list))
    for i = 1, math.min(#list, MAX_SHOWN) do ImGui.TextUnformatted('   ' .. list[i]) end
end

local function drawPlan(plan)
    if #plan.kept > 0 then
        ImGui.TextWrapped('Kept, since the class differs: ' .. table.concat(plan.kept, ', '))
    end
    drawList('These entries would get a different condition', plan.conflicts, 1.0, 0.5, 0.4)
    local names = {}
    for i, m in ipairs(plan.missing) do names[i] = m[1] .. ' = ' .. m[2] end
    drawList('This character does not have', names, 1.0, 0.85, 0.4)
end

local function drawUndo(view)
    if not view.canUndo then return end
    if not _confirmUndo then
        if ImGui.Button('Undo Last Import') then _confirmUndo = true end
        return
    end
    ImGui.TextWrapped('Put the config from before the last import back and restart KissAssist? '
        .. 'Settings changed since then are lost.')
    if ImGui.Button('Undo and Restart') then
        _confirmUndo = false
        Control.defer('import', { 'undo' })
    end
    ImGui.SameLine()
    if ImGui.Button('Cancel##importundo') then _confirmUndo = false end
end

function Import.drawImport()
    local view = ConfigIO.view
    if not _asked then
        _asked = true
        Control.defer('import', { 'list', 'quiet' })
    end
    ImGui.TextWrapped('Copy another character\'s settings into this one, by section. '
        .. 'The current config is backed up, then KissAssist restarts.')
    if not view.sources then
        ImGui.Text('Looking for configs...')
        return
    end
    if #view.sources == 0 then ImGui.Text('No other characters\' configs found.') end

    local source = drawSource(view)
    if source then
        drawSections(source)
        ImGui.Separator()
        local words = Import.words(_id, _ticks)
        local current = words and view.key == ConfigIO.key(words) and view.plan
        if current and #current.conflicts > 0 then
            checkbox('Import anyway', _force, function(v) _force = v end)
        end
        local why = Import.blocked(view, words, _force)
        if why then ImGui.BeginDisabled() end
        if ImGui.Button('Import and Restart') then
            Control.defer('import', Import.words(_id, _ticks, _force and 'force' or nil))
        end
        if why then
            ImGui.EndDisabled()
            ImGui.SameLine()
            ImGui.Text(why)
        end
        if current then drawPlan(current) end
        ImGui.Separator()
    end
    drawUndo(view)
end

return Import
