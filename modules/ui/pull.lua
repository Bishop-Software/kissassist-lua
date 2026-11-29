-- ui/pull.lua — Pull tab.

local mq = require('mq')
local Helpers  = require('modules.ui.helpers')
local checkbox = Helpers.checkbox
local set      = Helpers.set
local setText  = Helpers.setText
local intInput = Helpers.intInput
local Pull     = require('modules.pull')
local GroupWatch = require('modules.groupwatch')
local Control  = require('modules.control')
local Utils    = require('modules.utils')

local GW_MODE_LABELS = { 'Off', 'Whole group', 'Healers only' }

local PullUI = {}
local _state
local _levelBuf  -- Pull Level text being edited
local _pauseBuf  -- Pull Pause text being edited

-- ── Zone Lists (#347) ────────────────────────────────────────────────────────
-- This zone's MobsToPull, MobsToIgnore, MezImmune, MobsToBurn and CharmImmune
-- from KissAssist_Info.ini (shared by every character in the zone). Every change
-- goes through /kactl list ... (modules/binds.lua), like the commands.

local _addBuf = {}  -- name being typed, per list
local _armed        -- 'list|name' whose x was clicked once; a second click removes

local function listCmd(list, action, ...)
    Control.defer('list', { list, action, ... })
end

-- One entry: x (click twice to remove), an optional widget, then the label.
local function entryRow(list, name, label, extra)
    local id = list .. '|' .. name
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

local function drawPullList(s)
    local pulls = Utils.splitList(s.pull.mobsToPullRaw)
    if not ImGui.CollapsingHeader(string.format('Pull (%d)###zlpull', #pulls)) then return end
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

local function drawIgnoreList(s)
    local ignores = Utils.splitList(s.pull.mobsToIgnore)
    if not ImGui.CollapsingHeader(string.format('Ignore (%d)###zlignore', #ignores)) then return end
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

local function drawMezImmuneList(s)
    local names = Utils.splitList(s.mez.immuneList)
    if not ImGui.CollapsingHeader(string.format('Mez Immune (%d)###zlmez', #names)) then return end
    entries('mezimmune', names, 'none')
    addRow('mezimmune', false)
end

local function drawBurnList(s)
    local names = Utils.splitList(s.combat.burnListRaw)
    if not ImGui.CollapsingHeader(string.format('Burn (%d)###zlburn', #names)) then return end
    entries('burn', names, 'none')
    addRow('burn', true)
end

local function drawCharmImmuneList(s)
    local names = Utils.splitList(s.charm.immuneList)
    local session = ids(s.charm.immuneIds)
    if not ImGui.CollapsingHeader(string.format('Charm Immune (%d)###zlcharm', #names + #session)) then return end
    if #names + #session == 0 then ImGui.TextDisabled('  none') end
    for _, e in ipairs(names) do entryRow('charmimmune', e) end
    -- session IDs: removing one takes off every spawn with that name
    for _, id in ipairs(session) do
        local name = (mq.TLO.Spawn('id ' .. id).CleanName() or ''):gsub('^#', '')
        if name ~= '' then
            entryRow('charmimmune', name, string.format('%s (ID %d, this session)', name, id))
        else
            ImGui.TextDisabled(string.format('  ID %d (gone, this session)', id))
        end
    end
    addRow('charmimmune', false, not s.charm.aaImmune
        and 'AACharmImmune is off: the target is charm immune for this session only' or nil)
end

local function drawZoneLists(s)
    if not ImGui.CollapsingHeader('Zone Lists') then return end
    local zone = s.session.zoneName or ''
    ImGui.TextDisabled(string.format('Zone: %s  (KissAssist_Info.ini, shared by every character here)',
        zone ~= '' and zone or '?'))
    ImGui.Indent()
    drawPullList(s)
    drawIgnoreList(s)
    drawMezImmuneList(s)
    drawBurnList(s)
    drawCharmImmuneList(s)
    ImGui.Unindent()
end

-- Group Watch: hold pulls while group members med (GroupWatchOn "1|20",
-- GroupWatchCheck "condN"); saved together by GroupWatch.save().
local function drawGroupWatch(s)
    local h = s.heal
    ImGui.PushItemWidth(200)
    local mode, modeChanged = ImGui.Combo('Group Watch##gwmode', (h.groupWatchOn or 0) + 1, GW_MODE_LABELS)
    if modeChanged then
        h.groupWatchOn = mode - 1
        GroupWatch.save()
    end
    ImGui.PopItemWidth()
    if ImGui.IsItemHovered() then
        ImGui.SetTooltip('Hold pulls while a group member is low on mana or endurance,\nuntil they med back to 90 percent.')
    end
    if (h.groupWatchOn or 0) > 0 then
        local pct = ImGui.InputInt('Group Watch %##gwpct', h.groupWatchPct or 20)
        if pct ~= (h.groupWatchPct or 20) then
            h.groupWatchPct = math.max(1, math.min(100, pct))
            GroupWatch.save()
        end
        -- Condition picker, as on the other tabs: (none), Cond1..CondN.
        local condLabels = { '(none)' }
        for j = 1, (s.cond.size or 0) do
            condLabels[j + 1] = string.format('Cond%d', j)
        end
        local condNo = h.groupWatchCond or 0
        if condNo > #condLabels - 1 then condNo = 0 end
        ImGui.PushItemWidth(200)
        local idx, condChanged = ImGui.Combo('Group Watch Cond##gwcond', condNo + 1, condLabels)
        ImGui.PopItemWidth()
        if condChanged then
            h.groupWatchCond = idx - 1
            GroupWatch.save()
        end
        if ImGui.IsItemHovered() then
            ImGui.SetTooltip('Also hold pulls while this condition is true. (none) = off.')
        end
    end
end

-- One line saying whether pulls can go ahead, and if not, why.
local function drawHoldStatus()
    local reasons = Pull.holdReasons()
    if #reasons == 0 then
        ImGui.TextColored(0.3, 0.9, 0.4, 1, 'Pulling: nothing is holding pulls')
    else
        ImGui.TextColored(1, 0.8, 0.2, 1, 'Pulls held:')
        for _, r in ipairs(reasons) do ImGui.BulletText(r) end
    end
end

local _locBuf  = {}  -- PullLocs text being edited, per slot
local _locZone       -- zone the buffers belong to

-- Editor for this zone's no-pull areas (PullLocs1-5, 'Y,X|Range'), saved to
-- KissAssist_Info.ini. Used while the No-Pull Areas toggle is on.
local function drawNoPullAreas(s)
    if not ImGui.CollapsingHeader('No-Pull Areas') then return end
    local zone = s.session.zoneName or ''
    if zone ~= _locZone then _locBuf, _locZone = {}, zone end
    ImGui.TextDisabled(string.format('Zone: %s  (Y,X|Range: mobs within Range of Y,X are not pulled)',
        zone ~= '' and zone or '?'))
    if not s.pull.pullLocsOn then
        ImGui.TextColored(1, 0.8, 0.2, 1, 'No-Pull Areas is off, so these are not used.')
    end

    local raws = s.pull.pullLocsRaw or {}
    for i = 1, 5 do
        local raw = raws[i] or ''
        ImGui.PushID(i)
        _locBuf[i] = _locBuf[i] or raw
        ImGui.SetNextItemWidth(180)
        local text = ImGui.InputText(string.format('%d', i), _locBuf[i], 0)
        _locBuf[i] = text
        if ImGui.IsItemDeactivatedAfterEdit() and text ~= raw then
            if not Pull.setPullLoc(i, text) then
                printf('\ayNo-pull area %d: "%s" is not Y,X|Range, e.g. 120,-450|60', i, text)
            end
            _locBuf[i] = s.pull.pullLocsRaw[i] or ''
        end
        ImGui.SameLine()
        if ImGui.SmallButton('My Loc') then
            local cur   = Pull.parsePullLoc(raw)
            local range = cur and cur.range or 50
            Pull.setPullLoc(i, string.format('%d,%d|%d', math.floor(mq.TLO.Me.Y() or 0),
                math.floor(mq.TLO.Me.X() or 0), math.floor(range)))
            _locBuf[i] = s.pull.pullLocsRaw[i]
        end
        if ImGui.IsItemHovered() then
            ImGui.SetTooltip('Centre this area on where you stand (keeps the range, else 50)')
        end
        ImGui.SameLine()
        if ImGui.SmallButton('Clear') then
            Pull.setPullLoc(i, '')
            _locBuf[i] = ''
        end
        ImGui.PopID()
    end
    if Pull.inPullLocArea(mq.TLO.Me.Y() or 0, mq.TLO.Me.X() or 0) then
        ImGui.TextColored(1, 0.8, 0.2, 1, 'You are standing in a no-pull area.')
    end
end

function PullUI.drawPull()
    local s = _state

    -- Toggles
    checkbox('Pull', not s.pull.hold, function(v) Helpers.setRuntime('PullHold', not v) end)
    -- Only the puller role chain pulls (mac:8841).
    if s.session.role == 'puller' then
        ImGui.SameLine(160)
        checkbox('Chain Pull', s.pull.chainPull ~= 0, function(v) set('Pull', 'ChainPull', v) end)
    end

    checkbox('Pull On Return', s.pull.pullOnReturn, function(v) set('Pull', 'PullOnReturn', v) end)
    ImGui.SameLine(160)
    checkbox('No-Pull Areas', s.pull.pullLocsOn, function(v) set('PullAdvanced', 'PullLocsOn', v) end)
    if ImGui.IsItemHovered() then
        ImGui.SetTooltip("Don't pull mobs inside this zone's no-pull areas (set them below)")
    end

    checkbox('Melee Pull Stick', s.pull.meleeStick, function(v) set('Pull', 'PullMeleeStick', v) end)
    ImGui.SameLine(160)
    -- Per session, not saved (mac Bind_SetPullRanking).
    checkbox('Pull Ranking', s.pull.ranking, function(v) Pull.setRanking(v) end)
    if ImGui.IsItemHovered() then
        ImGui.SetTooltip("Pull the MobsToPull entries marked with ':' first")
    end
    if s.session.role == 'pullerpettank' then
        checkbox('Group Puller Role', s.pull.roleToggle, function(v) set('Pull', 'PullRoleToggle', v) end)
        if ImGui.IsItemHovered() then
            ImGui.SetTooltip('Take the group Puller role while pulling (group leader with a merc only)')
        end
        if s.session.iAmABard then ImGui.SameLine(160) end
    end
    if s.session.iAmABard then
        checkbox('Twist On Pull', s.bard.pullTwistOn, function(v) set('Pull', 'PullTwistOn', v) end)
    end

    -- Numeric settings
    ImGui.Spacing()
    ImGui.Separator()
    intInput('Max Radius',  s.pull.maxRadius,    1, 2000, 'Pull', 'MaxRadius')
    intInput('Max Z Range', s.pull.maxZRange,    1, 2000, 'Pull', 'MaxZRange')
    -- Pull range comes from PullWith (Pull.rangeSet); this scales it.
    intInput('Pull Range %', s.pull.radiusToUse,  1,  100, 'Pull', 'PullRadiusToUse', function(v)
        s.pull.radiusToUse = v
        Pull.rangeSet()
    end)
    if s.pull.chainPull ~= 0 then
        intInput('Chain Pull HP %', s.pull.chainPullHP, 1, 100, 'Pull', 'ChainPullHP')
    end
    -- PullLevel: 'min|max', 'min|max|linked', 'auto' or '0|0'. Applied when
    -- the field loses focus so partial text isn't parsed while typing.
    _levelBuf = _levelBuf or s.pull.levelSetting
    local lvlText = ImGui.InputText('Pull Level', _levelBuf, 0)
    _levelBuf = lvlText
    if ImGui.IsItemDeactivatedAfterEdit() and lvlText ~= s.pull.levelSetting then
        setText('Pull', 'PullLevel', lvlText)
        _levelBuf = s.pull.levelSetting
    end
    if ImGui.IsItemHovered() then
        ImGui.SetTooltip("min|max, min|max|linked (moves up as you level), auto (your level -5 to +2), 0|0 = any")
    end
    _pauseBuf = _pauseBuf or s.pull.pauseSetting
    local pauseText = ImGui.InputText('Pull Pause', _pauseBuf, 0)
    _pauseBuf = pauseText
    if ImGui.IsItemDeactivatedAfterEdit() and pauseText ~= s.pull.pauseSetting then
        setText('Pull', 'PullPause', pauseText)
    end
    if ImGui.IsItemHovered() then
        ImGui.SetTooltip("X|Y: pull X minutes, then rest Y minutes. X|Y|condN: also hold pulls while condition N is true. 0 = off")
    end
    intInput('Pull Wait (s)', s.pull.pullWait, 0, 3600, 'Pull', 'PullWait')
    if ImGui.IsItemHovered() then
        ImGui.SetTooltip('Seconds to wait for respawns when no mob can be found. 0 = off')
    end
    intInput('Arc Width°',  s.pull.pullArcWidth,  0,  359, 'Pull', 'PullArcWidth', function(v)
        -- Keep the current aim if an arc is already set, else aim where we face.
        local aimed  = s.pull.lSide ~= s.pull.rSide
        local facing = aimed and s.pull.heading or (mq.TLO.Me.Heading.Degrees() or 0)
        s.pull.pullArcWidth = v
        Pull.setPullAngles(facing, v, true)
    end)
    if s.pull.pullArcWidth > 0 then
        ImGui.SameLine()
        if ImGui.SmallButton('Aim Here') then
            Pull.setPullAngles(mq.TLO.Me.Heading.Degrees() or 0, s.pull.pullArcWidth)
        end
    end

    ImGui.Spacing()
    ImGui.Separator()
    drawGroupWatch(s)

    -- Read-only status
    ImGui.Spacing()
    ImGui.Separator()
    drawHoldStatus()
    ImGui.Text(string.format('Pull With: %s (range %d)', s.pull.withAlt or 'Melee', s.pull.range or 0))
    if s.pull.pauseHold then
        local left = math.floor(math.max(0, (s.timers.pullPause1 or 0) - os.clock()))
        ImGui.TextColored(1, 0.8, 0.2, 1, string.format('Pull Pause: resting, %d:%02d left',
            math.floor(left / 60), left % 60))
    end
    if (s.timers.pullDelay or 0) > os.clock() then
        local left = math.ceil(s.timers.pullDelay - os.clock())
        ImGui.TextColored(1, 0.8, 0.2, 1, string.format('Pull Wait: waiting for respawns, %ds left', left))
    end
    if s.pull.levelMode ~= 'off' then
        ImGui.Text(string.format('Pull Levels: %d to %d (%s)', s.pull.min, s.pull.max, s.pull.levelMode))
    end
    if s.pull.pullArcWidth > 0 then
        ImGui.Text(string.format('Pull Arc: %.0f° to %.0f° (facing %.0f°)',
            s.pull.lSide, s.pull.rSide, s.pull.heading))
    end

    ImGui.Spacing()
    drawZoneLists(s)
    drawNoPullAreas(s)
end

function PullUI.init(state)
    _state = state
end

return PullUI
