-- tests/unit/test_window.lua
-- The KissAssist window (#488), drawn on every tab with a stand-in ImGui that is as strict as
-- MacroQuest's: every Begin/Push is closed in order, text is formatted and arguments have the
-- right type, and no two controls share an ID. Then every control is used once with the real
-- Control and config behind it: nothing errors, each /kactl command it sends is accepted, and a
-- setting still shows what was picked, also after the config is loaded again.
---@diagnostic disable: discard-returns, duplicate-set-field, inject-field, param-type-mismatch
local M = {}

-- Two rows in every list, and the settings that make more controls show
local FILLED = {
    ['DPS/DPS'] = { 'Nuke|90', 'Dot|50|me|x|cond2' },            ['DPS/DPSSize'] = '2',
    ['Aggro/Aggro'] = { 'Taunt|90|<|me', 'Roar|80|<<|ma|cond1' }, ['Aggro/AggroSize'] = '2',
    ['Debuff/Debuff'] = { 'Slow', 'Snare|cond2' },               ['Debuff/DebuffSize'] = '2',
    ['Burn/Burn'] = { 'Rage|Mob', 'Fury|Me|cond2' },             ['Burn/BurnSize'] = '2',
    ['AE/AE'] = { 'Quake|2|Mob', 'Rain|3|Me|cond1' },            ['AE/AESize'] = '2',
    ['Heals/Heals'] = { 'Mend|60', 'Light|70|MA|cond1' },        ['Heals/HealsSize'] = '2',
    ['Cures/Cures'] = { 'Pure|poison', 'Clean|curse|Me|cond1' }, ['Cures/CuresSize'] = '2',
    ['Buffs/Buffs'] = { 'Haste|Me', 'Armor|MA|cond1' },          ['Buffs/BuffsSize'] = '2',
    ['GoM/GoMSpell'] = { 'Gift|MA', 'Boon|Me' },                 ['GoM/GoMSize'] = '2',
    ['Pet/PetBuffs'] = { 'Burnout', 'Bark' },                    ['Pet/PetBuffsSize'] = '2',
    ['Pet/PetToys'] = { 'Axes|Axe', 'Belt' },                    ['Pet/PetToysSize'] = '2',
    ['KConditions/Cond'] = { 'TRUE', 'FALSE' },                  ['KConditions/CondSize'] = '2',
    ['Pet/PetShrinkOn'] = '1', ['Buffs/BuffsOn'] = '1', ['Heals/HealsOn'] = '1', ['Heals/XTarHeal'] = '1', ['AFKTools/AFKToolsOn'] = '1',
    ['General/GroupWatchOn'] = '1|20', ['Pull/ChainPull'] = '1', ['Pull/PullArcWidth'] = '90', ['Spells/LoadSpellSet'] = '1',
}

local SESSION_ONLY = { ['##tog_Pull'] = true, ['##tog_Pull Ranking'] = true }  -- not in the config
local AT_MOST = { ['Misc Gem##miscgem'] = 8, ['Misc Gem LW##miscgemlw'] = 8, ['Med Stop %'] = 100, ['Assist %'] = 100 }
local BY_ROLE = {         -- set by the role, whatever the config says
    pullerpettank = { ['##tog_Melee'] = true, ['##tog_Mount On'] = true, ['Assist %'] = true, ['##tog_Group Puller Role'] = true },
}
local NEEDS_TEXT = { Add = true, Clear = true }  -- buttons for the text box beside them, which is empty
local SONGS = '[MQ2Medley-ooc]\nsong1=Hymn^30^TRUE\nsong2=Aria\n[MQ2Medley-melee]\nsong1=March\n[MQ2Medley-burn]\nsong1=Epic\n[MQ2Medley-gomSong]\nsong1=Gift\n[MQ2Medley-med]\nsong1=Rest\n[Other]\nx=1'

function M.run(TH, MockMQ)
    TH.setSuite('test_window')
    MockMQ.reset()
    local saved, savedActors = {}, package.loaded['actors']
    for name, mod in pairs(package.loaded) do if name:find('^modules%.') then saved[name] = mod end end
    for name in pairs(saved) do package.loaded[name] = nil end
    local sent = {}
    local function send() sent[#sent + 1] = 'actors' end
    package.loaded['actors'] = { register = function() return { send = send } end, send = send }
    local real = { cmd = MockMQ.cmd, cmdf = MockMQ.cmdf, delay = MockMQ.delay, gettime = MockMQ.gettime, imgui = MockMQ.imgui, unbind = MockMQ.unbind, configDir = MockMQ.configDir }
    local globals = {}
    local function global(name, value) globals[name] = { rawget(_G, name) }; rawset(_G, name, value) end

    -- ── The stand-in ImGui ───────────────────────────────────────────────────
    local stack, seen, widgets, press, value, last, hover, texts
    local function top() return stack[#stack] or {} end
    local function open(kind, id) stack[#stack + 1] = { kind = kind, id = id } end
    local function close(kind)
        if top().kind ~= kind then error('closes ' .. kind .. ' but ' .. tostring(top().kind) .. ' is open', 3) end
        stack[#stack] = nil
    end
    local function within(kind)
        for i = #stack, 1, -1 do if stack[i].kind == kind then return stack[i] end end
    end
    local function text(v) if type(v) ~= 'string' and type(v) ~= 'number' then error('text is ' .. type(v), 3) end; return tostring(v) end
    local function int(v) if type(v) ~= 'number' or v ~= math.floor(v) then error('not a whole number: ' .. tostring(v), 3) end; return v end
    -- A control: its ID is its label (from ### on) under the IDs that are open. True when used.
    local function control(kind, label, shown)
        label = text(label)
        local id = label:match('###.*$') or label
        for i = #stack, 1, -1 do if stack[i].id then id = stack[i].id .. '/' .. id end end
        if seen[id] then error('two controls with the ID ' .. id, 3) end
        last = { id = id, kind = kind, label = label, shown = shown, disabled = within('Disabled') ~= nil }
        seen[id], widgets[#widgets + 1] = last, last
        return id == press and not last.disabled
    end
    local function write(v, ...) texts[#texts + 1] = select('#', ...) > 0 and string.format(v, ...) or text(v) end
    local function begin(kind)
        return function(label) control(kind, label); widgets[#widgets] = nil; open(kind, label); return true end
    end
    local nothing = function() end
    local ImGui = {
        Begin = function(label, isOpen) open('Window', label); return isOpen and press ~= 'close', true end,
        End = function() close('Window') end,
        BeginTabBar = begin('TabBar'), EndTabBar = function() close('TabBar') end,
        BeginTabItem = function(label)
            if top().kind ~= 'TabBar' then error('a tab outside a tab bar', 2) end
            return begin('TabItem')(label)
        end,
        EndTabItem = function() close('TabItem') end,
        BeginTable = function(label, columns) begin('Table')(label); top().columns, top().setup, top().at = int(columns), 0, 0; return true end,
        EndTable = function()
            if top().setup ~= top().columns then error('table with ' .. top().columns .. ' columns, ' .. top().setup .. ' set up', 2) end
            close('Table')
        end,
        TableSetupColumn = function(label) text(label); local t = within('Table'); t.setup = t.setup + 1 end,
        TableHeadersRow = nothing, TableNextRow = nothing,
        TableNextColumn = function() if top().kind ~= 'Table' then error('next column inside ' .. tostring(top().kind), 2) end; return true end,
        TableSetColumnIndex = function(i) if int(i) >= within('Table').columns then error('no column ' .. i, 2) end; return true end,
        PushID = function(id) open('ID', tostring(id)) end, PopID = function() close('ID') end,
        PushItemWidth = function() open('Width') end, PopItemWidth = function() close('Width') end,
        PushStyleColor = function(col, r, g, b, a) int(col); assert(r and g and b and a); open('Color') end,
        PopStyleColor = function() close('Color') end,
        PushTextWrapPos = function() open('Wrap') end, PopTextWrapPos = function() close('Wrap') end,
        BeginDisabled = function() open('Disabled') end, EndDisabled = function() close('Disabled') end,
        CollapsingHeader = function(label) control('Header', label); widgets[#widgets] = nil; return true end,
        Button = function(label) return control('Button', label) end,
        SmallButton = function(label) return control('Button', label) end,
        InvisibleButton = function(label) last = nil; local used = control('Toggle', label); last.used = used; return used end,
        IsItemClicked = function() return last.used == true end,
        GetColorU32 = function(r) if last.kind == 'Toggle' and last.shown == nil then last.shown = r < 0.4 end; return 0 end,
        Checkbox = function(label, v)
            if type(v) ~= 'boolean' then error('checkbox shows ' .. type(v), 2) end
            if control('Check', label, v) then return not v, true end
            return v, false
        end,
        Combo = function(label, index, items)
            for i = 1, #items do text(items[i]) end
            local used = control('Combo', label, int(index)); last.items = #items
            if used then return value, true end
            return index, false
        end,
        InputInt = function(label, v) if control('Int', label, int(v)) then return value, true end; return v, false end,
        InputText = function(label, v)
            if type(v) ~= 'string' then error('text box shows ' .. type(v), 2) end
            if control('Text', label, v) then return value, true end
            return v, false
        end,
        IsItemDeactivatedAfterEdit = function() return last.id == press and not last.disabled end,
        IsItemHovered = function() return hover end,
        SetTooltip = function(...) string.format(...) end,  -- formatted even without values
        Text = write, TextWrapped = write, TextDisabled = write, TextUnformatted = write, BulletText = write,
        TextColored = function(r, g, b, a, v, ...) assert(r + g + b + a); write(v, ...) end,
        Separator = nothing, Spacing = nothing, SetNextWindowSize = nothing, SetNextItemWidth = nothing,
        SameLine = function(x) assert(x == nil or type(x) == 'number') end,
        SetCursorPosX = nothing, SetCursorPosY = nothing,
        GetCursorPosY = function() return 0 end, GetCursorScreenPos = function() return 0, 0 end,
        GetWindowWidth = function() return 640 end, GetWindowSize = function() return 640, 500 end,
        GetContentRegionAvail = function() return 620, 400 end,
        GetStyle = function() return { ItemSpacing = { x = 8 }, FramePadding = { x = 4 } } end,
        CalcTextSize = function(t) return #t * 7, 14 end,
        GetWindowDrawList = function() return { AddRectFilled = nothing, AddCircleFilled = nothing } end,
    }
    global('ImGui', setmetatable(ImGui, { __index = function(_, k) error('ImGui.' .. k .. ' is not in the stand-in', 2) end }))
    global('ImVec2', function(x, y) return { x = x, y = y } end)
    global('ImGuiCol', { Button = 21, Text = 0 })
    global('ImGuiWindowFlags', { NoResize = 2 })
    global('ImGuiTableFlags', { Borders = 1920, SizingFixedFit = 8192 })
    global('ImGuiTableColumnFlags', { WidthFixed = 16, WidthStretch = 8 })
    global('printf', nothing)

    -- ── The character ────────────────────────────────────────────────────────
    local none = setmetatable({}, { __index = function() return function() return nil end end, __call = function() return nil end })
    local function lookup(name, make) MockMQ.set('TLO.' .. name, make or function() return none end) end
    local function thing(t) return setmetatable({}, { __index = function(_, k) return function() return t[k] end end, __call = function() return t.Name end }) end
    for _, n in ipairs({ 'Ini', 'Me.AltAbility', 'Me.AltAbilityReady', 'Me.Book', 'Me.CombatAbility', 'Me.CombatAbilityReady', 'Me.Gem', 'Me.GemTimer',
        'Me.Inventory', 'Me.ItemReady', 'Me.Skill', 'Me.Ability', 'Me.AbilityReady', 'Me.SpellReady', 'Me.Buff', 'Me.Song', 'FindItem', 'FindItemCount', 'Spell', 'Group.Member',
        'SpawnCount', 'NearestSpawn', 'InvSlot', 'Lua.Script', 'Alias', 'Window', 'MacroQuest.Path' }) do lookup(n) end
    lookup('Me.XTarget', function() return thing({ TargetType = 'Auto Hater', ID = 0 }) end)
    lookup('Plugin', function(n) return thing({ Name = n, IsLoaded = true }) end)
    lookup('Spawn', function() return thing({ ID = 50, CleanName = 'a rat', Name = 'a_rat00', Type = 'NPC', Distance = 20, Y = 1, X = 1, Z = 1 }) end)
    for path, v in pairs({ ['Me.Class.ShortName'] = 'BRD', ['Me.Class'] = 'Bard', ['Me.ID'] = 5, ['Me.CleanName'] = 'Me', ['Me.Name'] = 'Me', ['Me.Level'] = 60, ['Me.X'] = 10,
        ['Me.Y'] = 20, ['Me.Z'] = 0, ['Me.Heading.Degrees'] = 90, ['Me.Heading.DegreesCCW'] = 90, ['Me.NumGems'] = 13, ['Me.PctAggro'] = 80, ['Me.Pet.ID'] = 77, ['Me.PctHPs'] = 100,
        ['Me.CurrentMana'] = 100, ['Me.PctMana'] = 100, ['Target.ID'] = 50, ['Target.Type'] = 'NPC', ['Target.CleanName'] = 'a rat', ['Target.Distance'] = 20,
        ['Zone.ID'] = 5, ['Zone.ShortName'] = 'here', ['Zone.Name'] = 'Here', ['EverQuest.Server'] = 'server' }) do MockMQ.set('TLO.' .. path, v) end

    local now, draw = 0, nil
    MockMQ.gettime = function() return now end
    MockMQ.delay = function(ms) now = now + (tonumber(ms) or 0) + 1; if now > 1e8 then error('it never ended', 0) end end
    -- Zone lists and no-pull areas are kept in KissAssist_Info.ini
    local ini, charIni = {}, ''
    MockMQ.cmd = function(c)
        sent[#sent + 1] = c
        local file, section, key, v = c:match('/ini "([^"]*)" "([^"]*)" "([^"]*)" "([^"]*)"')
        if file == 'Info.ini' and section == 'Here' then ini[key] = v end
    end
    MockMQ.cmdf = function(f, ...) MockMQ.cmd(string.format(f, ...)) end
    lookup('Ini', function(file, section, key)
        return function()
            if file == 'Info.ini' then return section == 'Here' and ini[key] or nil end
            if file ~= 'char.ini' then return nil end
            local body = (charIni .. '\n['):match('%[' .. section:gsub('%-', '%%-') .. '%]\n(.-)\n%[')  -- the bard's song sets
            return body and ('\n' .. body .. '\n'):match('\n' .. key .. '=([^\n]*)') or nil
        end
    end)
    local realOpen = io.open
    rawset(io, 'open', function(path, mode)
        if path ~= 'folder/char.ini' then return realOpen(path, mode) end
        return { lines = function() return (charIni .. '\n'):gmatch('([^\n]*)\n') end, write = function(_, t) charIni = t end, close = nothing }
    end)
    MockMQ.unbind, MockMQ.configDir = nothing, '.'
    MockMQ.imgui = { init = function(_, fn) draw = fn end }

    local function copy(t) if type(t) ~= 'table' then return t end; local c = {}; for k, v in pairs(t) do c[k] = copy(v) end; return c end
    local function restore(t, from)
        for k in pairs(t) do if from[k] == nil then t[k] = nil end end
        for k, v in pairs(from) do
            if type(v) == 'table' and type(t[k]) == 'table' then restore(t[k], v) else t[k] = copy(v) end
        end
    end

    local function same(x, y)
        if type(x) ~= 'table' or type(y) ~= 'table' then return x == y end
        for k, v in pairs(x) do if not same(v, y[k]) then return false end end
        for k in pairs(y) do if x[k] == nil then return false end end
        return true
    end

    local ok, err = xpcall(function()
        package.loaded['modules.control.aliases'] = { sync = function() return 0, 0 end }
        local Config, state, utils = require('modules.core.config'), require('modules.core.state'), require('modules.core.utils')
        local cfg = Config.defaultCfg()
        for path, v in pairs(FILLED) do local section, key = path:match('(%w+)/(%w+)'); cfg[section][key] = copy(v) end
        Config._setCfg(cfg)
        Config.findMQCharIni = function() return 'folder/char.ini', 'char.ini' end
        state.session.iAmABard, state.session.iAmAMezClass, state.session.iAmACharmClass = true, true, true
        utils.init(state)
        -- Every module, wired as init.lua does
        local function mod(name) return require('modules.' .. name) end
        local Cond, Misc, Cast, Heal, Movement, Comms, Buffs = mod('core.cond'), mod('misc'), mod('cast'), mod('healing'), mod('movement'), mod('control.comms'), mod('buffs')
        local Pet, Bard, Pull, Mez, Debuff, Charm = mod('pet'), mod('bard'), mod('pull'), mod('cc.mez'), mod('cc.debuff'), mod('cc.charm')
        local Merc, Combat, Pause, Roles, Control = mod('merc'), mod('combat'), mod('control.pause'), mod('roles'), mod('control')
        Cond.init(state, utils)
        Misc.init(state)
        Cast.init(state, utils)
        Heal.init(state, utils, Cast, Cond, Movement, Comms)
        Movement.init(state, utils)
        mod('movement.avoid').init(state)
        mod('movement.campfire').init(state, Movement)
        Comms.init(state, utils)
        Buffs.init(state, utils, Cast, Heal, Comms, Cond)
        Pet.init(state, utils, Cast, Buffs, Movement)
        Bard.init(state, utils, Cast)
        Pull.init(state, utils, Cast, Movement, Combat, Pet, Bard, Heal, Comms)
        mod('loot').init(state, 'lootly')
        Mez.init(state, utils, Cast, Bard, Comms)
        Debuff.init(state, utils, Cast, Heal, Cond, Combat)
        Charm.init(state, utils, Cast, Pet, Bard, Comms)
        Merc.init(state, utils)
        Combat.init(state, utils, Cast, Heal, Movement, Bard, Cond, Mez, Debuff, Buffs, Comms, Merc, Charm)
        Pause.init(state, Combat, Bard)
        mod('afk').init(state, utils, Combat, Comms, Config)
        mod('pull.groupwatch').init(state, utils, Cond, Comms, Combat)
        Roles.init(state, utils, Pull, Movement, Combat, Comms)
        Roles.saveBaseline()
        Control.init(state, Config, Comms)
        mod('control.binds').register(state, Buffs, Cast, Combat, Config, Comms)
        mod('ui').init(state)
        state.session.infoFileName, state.session.zoneName = 'Info.ini', 'Here'
        local Reload = mod('core.reload')
        assert(Reload.run(state))

        local function frame(id, v)
            stack, seen, widgets, texts, press, value, last = {}, {}, {}, {}, id, v, nil
            local fine, why = xpcall(draw, function(e) return tostring(e) .. '\n' .. debug.traceback() end)
            if fine and #stack > 0 then fine, why = false, top().kind .. ' is left open' end
            return fine, why
        end
        local commands = {}
        Control.defer = function(verb, words) commands[#commands + 1] = { verb, unpack(words or {}) } end
        Control.send = Control.defer
        M.explore(TH, { frame = frame, state = state, Config = Config, Reload = Reload, Control = Control, copy = copy, same = same, sent = sent,
            widgets = function() return widgets end, seen = function() return seen end, setHover = function(h) hover = h end,
            commands = function() local c = commands; commands = {}; return c end,
            files = function(newIni, newChar) if newIni then ini, charIni = copy(newIni), newChar end; return copy(ini), charIni end,
            back = function(toState, toCfg)  -- as it was before a control was used
                mod('loot').setProvider('lootly'); mod('ui.pull').clearText(); mod('ui.healing').clearText()
                restore(state, toState); Config._setCfg(copy(toCfg)); commands = {}
                for i = #sent, 1, -1 do sent[i] = nil end
            end })
    end, debug.traceback)

    for name in pairs(package.loaded) do if name:find('^modules%.') then package.loaded[name] = nil end end
    for name, m in pairs(saved) do package.loaded[name] = m end
    package.loaded['actors'] = savedActors
    rawset(io, 'open', realOpen)
    for name, g in pairs(globals) do rawset(_G, name, g[1]) end
    for _, k in ipairs({ 'cmd', 'cmdf', 'delay', 'gettime', 'imgui', 'unbind', 'configDir' }) do MockMQ[k] = real[k] end
    MockMQ.reset()
    if not ok then error(err, 0) end
end

-- What to pick in a control: every other choice, one more, or another text (and none)
local function picksFor(c)
    local picks = {}
    if c.kind == 'Combo' then
        for i = 1, c.items do if i ~= c.shown then picks[#picks + 1] = i end end
    elseif c.kind == 'Int' then picks = { c.shown + (c.shown >= (AT_MOST[c.label] or 1e9) and -1 or 1) }
    elseif c.kind == 'Text' then picks = { c.id:find('/Pull/') and '10,20|30' or 'Zz', '' }
    else picks = { not c.shown } end
    return picks
end

function M.explore(TH, w)
    local problems
    local function fail(...) problems[#problems + 1] = string.format(...) end
    local function draw(id, v, when)
        local fine, why = w.frame(id, v)
        if not fine then fail('%s: %s', when, why:match('^[^\n]*')) end
    end
    local function find(id) return w.seen()[id] end

    -- Each look of the window is drawn with and without the tooltips
    local function look(name, change)
        problems = {}
        if change then change(w.state) end
        draw(nil, nil, 'drawn')
        w.setHover(true); draw(nil, nil, 'with tooltips'); w.setHover(false)
        TH.assert_eq(table.concat(problems, '; '), '', name)
    end

    local used = {}  -- not again in a later look, unless it shows something else
    local function useAll(name, change)
        look(name, change)
        local base, baseState, baseCfg = w.widgets(), w.copy(w.state), w.copy(w.Config.current())
        local baseIni, baseChar = w.files()
        local byRole = BY_ROLE[w.state.session.role] or {}
        for _, c in ipairs(base) do if not c.disabled and not used[c.id .. '=' .. tostring(c.shown)] then
            used[c.id .. '=' .. tostring(c.shown)] = true
            problems = {}
            local short = c.id:gsub('^KissAssist Lua/', ''):gsub('^KATabs/', '')
            for _, v in ipairs(picksFor(c)) do
                w.back(baseState, baseCfg); w.files(baseIni, baseChar)
                local as = tostring(v)
                draw(c.id, v, 'using it, ' .. as)
                if c.label == 'x' then draw(c.id:gsub('x$', 'Remove?'), v, 'removing it') end  -- asks once more
                local commands = w.commands()
                for _, words in ipairs(commands) do
                    local ok, done, msg = pcall(w.Control.command, w.copy(words))
                    if not (ok and done) then fail('/kactl %s: %s', table.concat(words, ' '), tostring(ok and msg or done)) end
                end
                draw(nil, nil, 'after ' .. as)
                if c.kind == 'Button' then
                    if #w.sent == 0 and #commands == 0 and w.same(w.state, baseState) and w.same(w.Config.current(), baseCfg) and #w.widgets() == #base and not NEEDS_TEXT[c.label:gsub('##.*', '')] then
                        fail('does nothing')
                    end
                elseif not (v == '' and c.label:find('^##sname_')) then  -- a song without a name is taken off the list
                    local now = find(c.id)
                    if not now or now.shown ~= v then fail('picked %s, shows %s', as, tostring(now and now.shown))
                    elseif not SESSION_ONLY[c.label] and not byRole[c.label] then
                        local ok, why = w.Reload.run(w.state)
                        if not ok then fail('loading the config: %s', tostring(why):match('^[^\n]*')) end
                        draw(nil, nil, 'loaded again')
                        now = find(c.id)
                        if not now or now.shown ~= v then fail('picked %s, after loading the config %s', as, tostring(now and now.shown)) end
                    end
                end
            end
            TH.assert_eq(table.concat(problems, '; '), '', name .. ', ' .. short)
        end end
    end

    local start, startCfg = w.copy(w.state), w.copy(w.Config.current())
    -- Another look from the same start: `saved` changes files and role, `live` what's going on
    local function as(name, how, saved, live)
        w.back(start, startCfg); w.files({}, '')
        if saved then saved(w.state); assert(w.Reload.run(w.state)) end
        how(name, live)
    end
    local function lists()
        w.files({ MobsToPull = ':a wolf,a bear', MobsToIgnore = 'a guard', MobsToBurn = 'Boss,a chief', MezImmune = 'a ghost', AvoidMobs = 'a golem',
                  CharmImmune = 'a snake', PullLocs1 = '15,20|30' }, SONGS)
    end
    local function ids(s) s.pull.mobsToIgnoreByID, s.charm.immuneIds, s.charm.petId, s.charm.petZone = '|42|43', '|44', 77, 'here' end

    as('a bard', useAll, lists)
    as('a pet tank puller', useAll, function(s) lists(); s.session.role, s.session.iAmABard = 'pullerpettank', false end, function(s)
        ids(s); s.session.iAmMA, s.session.iAmARogue = true, true
        s.movement.campX, s.movement.campY, s.movement.returnToCamp = 10, 20, true
    end)
    as('a puller in a fight', useAll, function(s) lists(); s.session.role = 'puller' end, function(s)
        ids(s); s.combat.combatStart, s.combat.aggroTargetID, s.combat.forcedTargetID = true, '50', 50
        s.session.hold, s.pull.hold, s.dps.paused, s.session.paused = true, true, true, true
    end)
    as('mini', useAll, nil, function(s) s.ui.miniMode = true end)

    -- Only drawn: what the character is doing, and settings nobody would pick here
    for name, change in pairs({
        ['no bard INI']       = function(s) s.bard.mqIniPath = nil end,
        ['empty lists']       = function() for path in pairs(FILLED) do local section, key = path:match('(%w+)/(%w+)'); w.Config.current()[section][key] = nil end end,
        ['dead']              = function(s) s.session.iAmDead = true end,
        ['chasing']           = function(s) s.session.chaseAssist, s.movement.whoToChase = true, 'Friend' end,
        ['running away']      = function(s) s.avoid.running = true end,
        ['pull pause']        = function(s) s.pull.pauseHold, s.timers.pullPause1, s.timers.pullDelay = true, os.clock() + 90, os.clock() + 30 end,
        ['another AutoFireOn'] = function(s) s.combat.autoFireOn = 3 end,
        ['two immune spawns with one name'] = function(s) s.charm.immuneList, s.charm.immuneIds = 'a rat', '|44|45' end,
        ['auto fire paused']  = function(s) s.combat.autoFireOn = 2 end,
        ['a hunter, no camp'] = function(s) s.session.role = 'hunter' end,
        ['no caster tabs']    = function(s) s.session.iAmABard, s.session.iAmAMezClass, s.session.iAmACharmClass = false, false, false end,
        ['a typed StickHow']  = function(s) s.movement.dStickHow = 'snaproll front moveback' end,
        ['XTarget heals']     = function(s) s.heal.xTarToHeal = { 5, 6 } end,
        ['AFK tools off']     = function(s) s.afk.on = 0 end,
        ['a check with problems'] = function() w.Config.lastScan = { time = '10:00:00', errors = 2, lines = { '\arNuke not found', 'done' } } end,
    }) do as(name, look, nil, change) end

    -- Cures: what a change saves
    local function cure(entry, control, v)
        w.back(start, startCfg)
        w.Config.current().Cures.Cures[1] = entry
        w.frame('KissAssist Lua/KATabs/Healing/KAHealingTabs/Cures/cures_tbl/##c' .. control .. '1', v)
        return w.Config.current().Cures.Cures[1]
    end
    TH.assert_eq(cure('Pure|poison|Me|cond1', 'self'), 'Pure|poison|cond1', 'cure: Self off')
    TH.assert_eq(cure('Pure|poison', 'self'), 'Pure|poison|Me', 'cure: Self on')
    TH.assert_eq(cure('Pure|poison|Me', 'type', 1), 'Pure', 'cure: any type, for everyone')
    TH.assert_eq(cure('Pure|Me', 'type', 1), 'Pure', 'cure: from Self to any')
    TH.assert_eq(cure('Pure|poison|Me', 'type', 2), 'Pure|me', 'cure: Self as the type')
    TH.assert_eq(cure('Pure|poison|Me', 'type', 3), 'Pure|disease|Me', 'cure: another type keeps Self')
    TH.assert_eq(cure('Pure|poison|Me', 'spell', 'Zz'), 'Zz|poison|Me', 'cure: another spell keeps the rest')
    TH.assert_eq(cure('Pure|poison|cond1', 'spell', ''), 'null', 'cure: no spell, an empty row')

    -- Bard songs: a condition that isn't in KConditions stays in the character's INI
    local OOC = 'KissAssist Lua/KATabs/Bard/BardSongSets/OOC/songs_ooc/'
    local function song(control, v)
        as('own song conditions', look, function() w.files({}, (SONGS:gsub('Aria', 'Aria^20^${Me.Combat}'))) end)
        w.frame(OOC .. control, v)
        local _, char = w.files()
        return char:match('song1=[^\n]*\nsong2=[^\n]*')
    end
    TH.assert_eq(song('##sdur_ooc_1', '40'), 'song1=Hymn^40^TRUE\nsong2=Aria^20^${Me.Combat}', 'own condition: kept when another song changes')
    TH.assert_eq(song('##sdur_ooc_2', '40'), 'song1=Hymn^30^TRUE\nsong2=Aria^40^${Me.Combat}', 'own condition: kept when its song changes')
    TH.assert_eq(song('##scond_ooc_2', 3), 'song1=Hymn^30^TRUE\nsong2=Aria^20^FALSE', 'own condition: replaced by a picked one')
    TH.assert_eq(song('##scond_ooc_2', 1), 'song1=Hymn^30^TRUE\nsong2=Aria^20^', 'own condition: taken off')

    -- The import tab with a source picked
    w.back(start, startCfg)
    local ConfigIO = require('modules.core.configio')
    ConfigIO.view.sources = { { id = 'server_Other', kind = 'pickle', class = 'BRD' }, { id = 'server_Alt', kind = 'ini', class = 'CLR' } }
    ConfigIO.view.canUndo = true
    w.frame('KissAssist Lua/KATabs/Config/KAConfigTabs/Import/##importfrom', 2)
    ConfigIO.view.key = ConfigIO.key(require('modules.ui.import').words('server_Other', { General = true }))
    ConfigIO.view.plan = { conflicts = { 'DPS: Nuke|95|cond1' }, missing = { { 'DPS1', 'Nuke' } }, kept = { 'PullWith' } }
    look('an import')

    -- Closing the window ends the script; a closed window draws nothing
    w.back(start, startCfg)
    TH.assert_false(w.state.terminate, 'the window is open')
    w.frame('close')
    TH.assert_true(w.state.terminate, 'closing the window ends the script')
    w.frame()
    TH.assert_eq(#w.widgets(), 0, 'closed: nothing is drawn')
end

return M
