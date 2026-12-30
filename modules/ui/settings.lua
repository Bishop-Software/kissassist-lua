-- ui/settings.lua — Config tab: Settings, Conditions, AFK Tools sub-tabs.

local mq       = require('mq')
local Helpers  = require('modules.ui.helpers')
local Control  = require('modules.control')
local Roles    = require('modules.roles')
local ZoneLists = require('modules.ui.zonelists')
local Config   = Helpers.Config
local checkbox = Helpers.checkbox
local set      = Helpers.set
local intInput = Helpers.intInput

local AFK_MODE_LABELS   = { 'Off', 'Stranger + GM', 'Stranger only', 'GM only' }
local AFK_ACTION_LABELS = { 'Hold until GM leaves', 'End macro', 'Unload MQ2', 'Quit EQ' }

local Settings = {}
local _state

local _chasePick  -- index into the chase picker; nil = follow the current chase target
local _chaseBuf   -- the Other... name box

-- Chase a named player (#377): /kactl mode chase <name> (was /trackmedown).
-- Group members, the current chase target, or any name typed under Other...
local function drawChase(s)
    local names, idx = Roles.chaseChoices(Roles.maSnapshot(), s.movement.whoToChase)
    names[#names + 1] = 'Other...'
    if not _chasePick or _chasePick > #names then _chasePick = idx end
    ImGui.PushItemWidth(150)
    local pick, changed = ImGui.Combo('##chasename', _chasePick, names)
    if changed then _chasePick = pick end
    local who = names[_chasePick]
    if _chasePick == #names then
        ImGui.SameLine()
        _chaseBuf = ImGui.InputText('##chaseother', _chaseBuf or '', 0)
        who = (_chaseBuf or ''):match('^%s*(.-)%s*$')
    end
    ImGui.PopItemWidth()
    ImGui.SameLine()
    if who == '' then ImGui.BeginDisabled() end
    if ImGui.Button('Chase##chasename') then
        Helpers.setMode('chase', { who = who })
        _chasePick = nil  -- follow the new target next frame
    end
    if who == '' then ImGui.EndDisabled() end
    if ImGui.IsItemHovered() then ImGui.SetTooltip('Chase this player (/kactl mode chase <name>)') end
    if s.session.chaseAssist and (s.movement.whoToChase or '') ~= '' then
        ImGui.SameLine()
        ImGui.TextColored(0.4, 0.9, 1.0, 1.0, 'chasing ' .. s.movement.whoToChase)
    end
end

function Settings.drawControls()
    local s = _state

    local campSet = s.movement.campX ~= 0 or s.movement.campY ~= 0
    if not campSet then ImGui.BeginDisabled() end
    -- On: back to the kept camp (/kactl mode camp resume); off: manual, camp kept.
    checkbox('Return to Camp', s.movement.returnToCamp, function(v)
        Helpers.setMode(v and 'camp' or 'manual', v and { resume = true } or nil)
    end)
    if not campSet then ImGui.EndDisabled() end
    drawChase(s)

    -- Numeric settings
    ImGui.Spacing()
    ImGui.Separator()
    intInput('Camp Radius', s.movement.campRadius,  1, 1000, 'General', 'CampRadius')
    intInput('Chase Distance', s.movement.chaseDistance, 1, 500, 'General', 'ChaseDistance')
    intInput('Med Start %', s.heal.medStart,        1,  100, 'General', 'MedStart')
    intInput('Med Stop %',  s.heal.medStop,         1,  100, 'General', 'MedStop')

    -- Mobs that kill on contact (#420)
    ImGui.Spacing()
    ImGui.Separator()
    checkbox('Avoid Listed Mobs', s.avoid.on, function(v) set('General', 'AvoidOn', v) end)
    if ImGui.IsItemHovered() then
        ImGui.SetTooltip('Run when a mob on this zone\'s Avoid List comes within Avoid Distance, and\n'
            .. 'never melee it. Goes back to normal once clear of it. (AvoidOn)')
    end
    intInput('Avoid Distance', s.avoid.distance, 5, 300, 'General', 'AvoidDistance')
    ZoneLists.drawAvoid(s)

    -- What keeps running under /kactl pause (#353)
    ImGui.Spacing()
    ImGui.Separator()
    ImGui.Text('While Paused (/kactl pause)')
    local function pauseToggle(label, field, key, tip)
        checkbox(label, s.session[field], function(v) set('General', key, v) end)
        if ImGui.IsItemHovered() then ImGui.SetTooltip(tip .. ' (' .. key .. ')') end
    end
    pauseToggle('Heal While Paused', 'healWhilePaused', 'HealWhilePaused',
        'Keep curing and healing while paused')
    pauseToggle('Move While Paused', 'moveWhilePaused', 'MoveWhilePaused',
        'Keep returning to camp and chasing while paused')
    pauseToggle('Warn on Aggro While Paused', 'warnAggroWhilePaused', 'WarnAggroWhilePaused',
        'Warn and beep (every 10s) when something has aggro while paused')

    -- Everything for working with kissassist.mac: its commands, off unless asked
    -- for (#455) and deprecated (#363), and the DanNet relay (#395)
    ImGui.Spacing()
    ImGui.Separator()
    ImGui.Text('KissAssist.mac Compatibility')
    checkbox('KissAssist.mac Commands', s.session.macCommands, function(v)
        set('General', 'MacCommands', v)
    end)
    if ImGui.IsItemHovered() then
        ImGui.SetTooltip('Also accept the commands and aliases of kissassist.mac (/burn, /backoff,\n'
            .. '/camphere, ...). Turn on for old hotkeys, groups with .mac characters, or\n'
            .. 'other macros that send them. Takes effect after a restart. (MacCommands)')
    end
    checkbox('Deprecated Command Notices', s.session.legacyCmdNotice, function(v)
        set('General', 'LegacyCmdNotice', v)
    end)
    if ImGui.IsItemHovered() then
        ImGui.SetTooltip('Once per session, name the /kactl form when a kissassist.mac command\n'
            .. '(/burn, /backoff, /camphere, ...) is used. Turn off for boxes driven by\n'
            .. 'MQ2Boxr or other macros that send them. (LegacyCmdNotice)')
    end
    checkbox('DanNet Relay for .mac Boxes', s.session.danNetOn, function(v)
        local _, err = set('General', 'DanNetOn', v)
        if err == 'nodannet' then
            printf('\ayMQ2DanNet plugin is not loaded. Load it with /plugin mq2dannet first.')
        end
    end)
    if ImGui.IsItemHovered() then
        ImGui.SetTooltip('Also send to kissassist.mac boxes over DanNet: announcements (/dgtell all),\n'
            .. 'camp/chase commands (/dgge), the KissAssist_Buffs.ini buff list and pet buff\n'
            .. 'queries. kissassist-lua boxes talk over actors either way. Needs MQ2DanNet. (DanNetOn)')
    end
end

function Settings.drawConditions()
    local s = _state

    checkbox('Conditions On', s.cond.on, function(v) set('KConditions', 'ConOn', v) end)

    ImGui.Spacing()
    ImGui.Separator()
    ImGui.Spacing()

    -- Conditions are stored as an indexed array under the 'Cond' key. Edits go
    -- through Control.setEntries, which reloads them (Cond.load).
    local condArr  = Config.get('KConditions', 'Cond', nil) or {}
    local condSize = s.cond.size or 5

    if ImGui.BeginTable('##condtbl', 3, 0) then
        ImGui.TableSetupColumn('Expression', ImGuiTableColumnFlags.WidthStretch, 0)
        ImGui.TableSetupColumn('Label',      ImGuiTableColumnFlags.WidthFixed,   68)
        ImGui.TableSetupColumn('',           ImGuiTableColumnFlags.WidthFixed,   32)
        ImGui.TableHeadersRow()

        for i = 1, condSize do
            local current = s.cond.expressions[i] or ''
            ImGui.TableNextRow()
            ImGui.TableSetColumnIndex(0)
            ImGui.PushItemWidth(-1)
            local newVal, changed = ImGui.InputText('##cond' .. i, current, 0)
            ImGui.PopItemWidth()
            if changed and newVal ~= current then
                condArr[i] = newVal ~= '' and newVal or 'null'
                Control.setEntries('cond', condArr, condSize)
            end
            ImGui.TableSetColumnIndex(1)
            -- Match the INI/pickle key the expression is stored under (Cond1,
            -- Cond10, Cond100 — unpadded, per config.lua's `ra` reader).
            ImGui.Text(string.format('Cond%d', i))
            ImGui.TableSetColumnIndex(2)
            if ImGui.Button('[-]##condrem' .. i) then
                -- Only the last row is removed: entries use conditions by number.
                if i == condSize and condSize > 1 then
                    condArr[condSize] = nil
                    condSize = condSize - 1
                else
                    condArr[i] = 'null'
                end
                Control.setEntries('cond', condArr, condSize)
            end
        end
        ImGui.EndTable()
    end

    ImGui.Spacing()
    if ImGui.Button('[+ Add]') then
        condSize = condSize + 1
        condArr[condSize] = 'null'
        Control.setEntries('cond', condArr, condSize)
    end
end

-- Add the targeted player to MQ2Posse's list, so the stranger watch ignores them:
-- /kactl list friend add (#381). Sent, not deferred: the watch holds the main loop
-- while a stranger is near.
local function drawPosse()
    local loaded = mq.TLO.Plugin('MQ2Posse').IsLoaded() == true
    local tID = mq.TLO.Target.ID() or 0
    local pc  = tID > 0 and tID ~= mq.TLO.Me.ID() and (mq.TLO.Target.Type() or ''):upper() == 'PC'
    local off = not (loaded and pc)
    if off then ImGui.BeginDisabled() end
    if ImGui.Button('Add Target to Posse##posseadd') then Control.send('list', { 'friend', 'add' }) end
    if off then ImGui.EndDisabled() end
    if ImGui.IsItemHovered() then
        ImGui.SetTooltip('Add the player you have targeted to the Posse list (/kactl list friend add)')
    end
    if not loaded then
        ImGui.SameLine()
        ImGui.TextDisabled('MQ2Posse is not loaded')
    end
end

function Settings.drawAfkTools()
    local s = _state

    ImGui.PushItemWidth(200)
    local newMode, modeChanged = ImGui.Combo('Mode##afkmode', s.afk.on + 1, AFK_MODE_LABELS)
    if modeChanged then set('AFKTools', 'AFKToolsOn', newMode - 1) end  -- also sets the MQ2Posse radius
    ImGui.PopItemWidth()

    -- GM Action: only when mode includes GM detection
    if s.afk.on == 1 or s.afk.on == 3 then
        ImGui.Spacing()
        ImGui.PushItemWidth(200)
        local newAction, actionChanged = ImGui.Combo('GM Action##afkgmaction', math.max(1, s.afk.gmAction), AFK_ACTION_LABELS)
        if actionChanged then set('AFKTools', 'AFKGMAction', newAction) end
        ImGui.PopItemWidth()
    end

    -- PC Radius: only when mode includes stranger detection
    if s.afk.on == 1 or s.afk.on == 2 then
        ImGui.Spacing()
        intInput('PC Radius##afkpcradius', s.afk.pcRadius, 1, 5000, 'AFKTools', 'AFKPCRadius')
        drawPosse()
    end

    -- Fellowship campfire (mac Campfire / CampfireBack)
    ImGui.Spacing()
    ImGui.Separator()
    ImGui.Text('Fellowship Campfire')
    checkbox('Place Campfire at Camp', (s.misc.campfireOn or 0) ~= 0, function(v)
        set('General', 'CampfireOn', v and math.max(1, s.misc.campfireKit or 1) or 0)
    end)
    if ImGui.IsItemHovered() then
        ImGui.SetTooltip('Out of combat, in camp: place a fellowship campfire when 3+ fellowship\n'
            .. 'members are within 50 (retries every 5 minutes). Replaces one left in\n'
            .. 'another zone; keeps one in a guild hall. (CampfireOn)')
    end
    -- TODO: campsite kit choice. CampfireOn N picks entry N of the Fellowship window's
    -- kit list; entries past 1 need Fellowship Campfire Materials. The toggle only
    -- turns it on/off (on = the INI's kit, else 1) until we know what the other kits are.
    if ImGui.Button('Place Campfire Now##cfnow') then s.misc.pendingCampfire = true end

    checkbox('Click Back to Camp', (s.afk.clickBacktoCamp or 0) ~= 0, function(v)
        set('AFKTools', 'ClickBacktoCamp', v)
    end)
    if ImGui.IsItemHovered() then
        ImGui.SetTooltip('Dead and out of the camp zone: click the Fellowship Registration\n'
            .. 'Insignia back to the campfire once it is ready. Puller roles that die\n'
            .. 'far from camp respawn at bind first. (ClickBacktoCamp)')
    end
end

function Settings.init(state)
    _state = state
end

return Settings
