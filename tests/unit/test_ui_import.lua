-- tests/unit/test_ui_import.lua
-- The Import tab (modules/ui/import.lua, #198), drawn with a stand-in ImGui: a button or
-- checkbox named in 'click' is pressed, a combo in 'pick' gets that index. Checks the
-- /kactl import words it queues, and when the Import button can be used.
---@diagnostic disable: duplicate-set-field, need-check-nil
local M = {}

function M.run(TH, MockMQ)
    TH.setSuite('test_ui_import')
    MockMQ.reset()
    MockMQ.set('TLO.Me.Class.ShortName', 'SHD')
    local Control  = require('modules.control')
    local ConfigIO = require('modules.core.configio')
    local Import   = require('modules.ui.import')
    local eq, yes  = TH.assert_eq, TH.assert_true

    local click, pick, toggle, disabled, seen = nil, nil, nil, false, {}
    local fake = setmetatable({
        Button = function(label) seen[label] = not disabled; return label == click and not disabled end,
        InvisibleButton = function(id) toggle = id:match('^##tog_(.*)$') end,
        IsItemClicked = function() return toggle == click end,
        GetColorU32 = function(r) seen[toggle] = r < 0.4; return 0 end,  -- green = on
        GetCursorScreenPos = function() return 0, 0 end,
        GetWindowDrawList = function() return { AddRectFilled = function() end, AddCircleFilled = function() end } end,
        Combo = function(_, idx, labels)
            seen.combo = labels
            if pick then return pick, true end
            return idx, false
        end,
        BeginDisabled = function() disabled = true end,
        EndDisabled = function() disabled = false end,
        IsItemHovered = function() return false end,
    }, { __index = function() return function(...)
        for _, a in ipairs({ ... }) do if type(a) == 'string' and seen[a] == nil then seen[a] = true end end
    end end })
    fake.SmallButton = fake.Button

    local queued
    local realDefer, realImGui, realVec = Control.defer, rawget(_G, 'ImGui'), rawget(_G, 'ImVec2')
    Control.defer = function(verb, words) queued[#queued + 1] = verb .. ' ' .. table.concat(words, ' ') end
    rawset(_G, 'ImGui', fake)
    rawset(_G, 'ImVec2', function() return {} end)

    -- One frame; returns what it queued.
    local function frame(opts)
        opts = opts or {}
        click, pick, disabled, seen, queued = opts.click, opts.pick, false, {}, {}
        Import.drawImport()
        TH.assert_false(disabled, 'BeginDisabled is always closed')
        return table.concat(queued, '; ')
    end

    local ok, err = pcall(function()
        local view = ConfigIO.view
        eq(frame(), 'import list quiet', 'first frame: asks for the list')
        eq(frame(), '', 'asks once')
        view.sources = {
            { id = 'Bob_PAL', name = 'Bob', class = 'PAL', kind = 'pickle' },
            { id = 'srv_Ann_SHD', name = 'Ann', class = 'SHD', kind = 'ini' },
        }
        eq(frame(), '', 'nothing picked: nothing queued')
        eq(table.concat(seen.combo, ', '), 'Pick a character..., Bob PAL, srv Ann SHD (INI)', 'the characters to pick from')
        TH.assert_nil(seen['Import and Restart'], 'nothing picked: no Import button')

        -- Another class: the general sections
        local general = 'bob_pal general melee pull pulladvanced afktools merc'
        eq(frame({ pick = 2 }):lower(), 'import ' .. general .. ' preview quiet', 'picking a character previews its default sections')
        frame()
        eq(seen['Import and Restart'], false, 'Import is off until the preview is there')
        yes(seen['General'], 'General is ticked')
        eq(seen['DPS'], false, 'DPS is not')
        view.key, view.plan = general, { conflicts = {}, missing = { { 'DPS1', 'Nuke' } }, kept = { 'PullWith' } }
        eq(frame({ click = 'Import and Restart' }):lower(), 'import ' .. general, 'Import queues the same sections, not quiet')
        yes(seen['   DPS1 = Nuke'], 'shows what this character lacks')
        yes(seen['Kept, since the class differs: PullWith'], 'shows what is kept')

        -- Ticks
        eq(frame({ click = 'DPS' }):lower(), 'import bob_pal general melee pull pulladvanced afktools merc dps preview quiet', 'a tick previews again')
        frame()
        eq(seen['Import and Restart'], false, 'the old preview does not count for the new sections')
        view.key = 'bob_pal general melee pull pulladvanced afktools merc dps'
        view.plan = { conflicts = { 'DPS: Nuke|95|cond1' }, missing = {}, kept = {} }
        eq(frame({ click = 'Import and Restart' }), '', 'conflicting conditions: Import is off')
        yes(seen['   DPS: Nuke|95|cond1'], 'and the entry is shown')
        frame({ click = 'Import anyway' })
        yes(frame({ click = 'Import and Restart' }):find(' force$') ~= nil, 'Import anyway: force')
        frame({ click = 'General' })
        frame({ click = 'General' })
        frame()
        eq(seen['Import anyway'], false, 'a changed choice clears Import anyway')

        view.plan, view.error = nil, 'could not read it'
        frame()
        yes(seen['could not read it'], 'a failed preview says why')
        eq(frame({ click = 'None##import' }), '', 'no sections: nothing queued')
        eq(frame({ click = 'Import and Restart' }), '', 'no sections: Import is off')
        eq(select(2, frame({ click = 'All##import' }):gsub('%S+', '')), #ConfigIO.SECTIONS + 4, 'All: every section')

        -- Same class: everything
        eq(select(2, frame({ pick = 3 }):gsub('%S+', '')), #ConfigIO.SECTIONS + 4, 'same class: every section')

        -- Undo
        frame()
        TH.assert_nil(seen['Undo Last Import'], 'no backup: no undo')
        view.canUndo = true
        eq(frame({ click = 'Undo Last Import' }), '', 'undo asks first')
        frame({ click = 'Cancel##importundo' })
        frame()
        yes(seen['Undo Last Import'], 'cancelled')
        frame({ click = 'Undo Last Import' })
        eq(frame({ click = 'Undo and Restart' }), 'import undo', 'confirmed: undo')

        view.sources = {}
        frame({ })
        yes(seen["No other characters' configs found."], 'nobody to import from')
    end)
    Control.defer = realDefer
    rawset(_G, 'ImGui', realImGui)
    rawset(_G, 'ImVec2', realVec)
    if not ok then error(err, 0) end

    -- quiet, and what the command leaves for the tab
    local state = { session = { iniFileName = 'KissAssist_Me_SHD.ini' }, misc = {} }
    ConfigIO.init(state, { path = function() return nil end })
    ConfigIO.listDir = function() return {} end
    local printed = 0
    local realPrintf = rawget(_G, 'printf')
    rawset(_G, 'printf', function() printed = printed + 1 end)
    local listed = ConfigIO.command({ 'list', 'quiet' })
    local found = ConfigIO.command({ 'Bob', 'DPS', 'preview', 'quiet' })
    rawset(_G, 'printf', realPrintf)
    yes(listed, 'list quiet works')
    eq(#ConfigIO.view.sources, 0, 'list leaves the sources')
    TH.assert_false(found, 'unknown character')
    eq(ConfigIO.view.key, 'bob dps', 'a preview leaves what was asked')
    yes(ConfigIO.view.error, 'and why it failed')
    eq(printed, 0, 'quiet prints nothing')
end

return M
