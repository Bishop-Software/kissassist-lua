-- tests/unit/test_reload.lua
-- modules/core/reload.lua (#470). The main check: start the real init.lua on config A and
-- reload config B, and State must match a fresh start on B, except what the player set up
-- live. B changes every key of Config.defaultCfg(), so a setting added later that a reload
-- would miss fails here. Then the live values, and an error half way.
local M = {}

-- Kept by a reload, so not compared (checked below instead)
local LIVE = {
    ['.movement.returnToCamp'] = true, ['.session.chaseAssist'] = true,
    ['.movement.whoToChase'] = true, ['.movement.chaseOnValue'] = true,
}

-- Values for the keys whose format flip() can't guess
local CHANGED = {
    RezAcceptOn = '0|50', GroupWatchOn = '1|33', GroupWatchCheck = 'cond2', ChaseAssist = '2',
    PullPause = '10|5', PullLevel = '3|9', PullWith = 'Throw Stone', PullArcWidth = '90',
    MezSpell = 'Bliss|3', MezAESpell = 'Wave|4', LootWith = 'mq2lootmanager', StickHow = 'behind',
    UseMQ2Melee = '2', XTarHealList = '5|6', HealsOn = '2', BuffsOn = '2', DPSOn = '2', LoadSpellSet = '2',
    CampfireOn = '3',
}

local function flip(key, v)
    if CHANGED[key] then return CHANGED[key] end
    if type(v) == 'table' then
        return { 'Alpha|99', 'Beta|50|mash', 'Gamma|90|ambush', 'Delta|80|weave', 'Epsilon|70|cond2', 'Rezzy|0|rez' }
    end
    if key:find('Size$') then return '6' end
    if v == '0' then return '1' elseif v == '1' then return '0' end
    if tonumber(v) then return tostring(tonumber(v) + 7) end
    return key .. 'X'
end

local function changedCfg(defaults)
    local out = {}
    for section, keys in pairs(defaults) do
        out[section] = {}
        for k, v in pairs(keys) do out[section][k] = flip(k, v) end
    end
    return out
end

-- Every value in t by its path
local function flatten(t, path, out, seen)
    out, seen = out or {}, seen or {}
    if seen[t] then return out end
    seen[t] = true
    for k, v in pairs(t) do
        local p = path .. '.' .. tostring(k)
        if type(v) == 'table' then flatten(v, p, out, seen)
        elseif type(v) ~= 'function' then out[p] = v end
    end
    return out
end

local function differences(got, want)
    local out = {}
    for p, v in pairs(want) do
        if got[p] ~= v and not LIVE[p] then out[#out + 1] = string.format('%s = %s, want %s', p, tostring(got[p]), tostring(v)) end
    end
    for p, v in pairs(got) do
        if want[p] == nil and not LIVE[p] then out[#out + 1] = string.format('%s = %s, want nothing', p, tostring(v)) end
    end
    table.sort(out)
    return out
end

function M.run(TH)
    TH.setSuite('test_reload')
    local saved = {}
    for name, mod in pairs(package.loaded) do
        if name:find('^modules%.') or name == 'mq' or name == 'actors' then saved[name] = mod end
    end
    local realClock, realPrintf, realState = os.clock, printf, rawget(_G, 'KAState')
    local function evict()
        for name in pairs(package.loaded) do
            if name:find('^modules%.') then package.loaded[name] = nil end
        end
    end

    -- ── a small game: TLO values by path, e.g. 'Me.Gem[8].Name' ──────────────
    local V, sent
    local function tlo(path)
        return setmetatable({}, {
            __index = function(_, k) return tlo(path == '' and k or path .. '.' .. tostring(k)) end,
            __call = function(_, ...)
                if select('#', ...) > 0 then return tlo(path .. '[' .. tostring((...)) .. ']') end
                if V[path] ~= nil then return V[path] end
                if path:find('^Plugin%[') then return true end
                local gem = path:match('^Me%.Gem%[(%d+)%]%.Name$')
                if gem then return 'Gem' .. gem end
                if path:find('%.Range$') then return 150 end
                if path:find('%.TargetType$') then return 'Group v2' end
            end,
        })
    end
    local mq = { TLO = tlo(''), configDir = 'no-such-folder', luaDir = 'no-such-folder', imgui = {} }
    function mq.cmd(c) sent[#sent + 1] = c end
    function mq.cmdf(f, ...) sent[#sent + 1] = string.format(f, ...) end
    function mq.parse(s) return s end
    function mq.gettime() return 1000 end
    for _, f in ipairs({ 'delay', 'doevents', 'event', 'unevent', 'bind', 'unbind', 'pickle' }) do mq[f] = function() end end
    function mq.imgui.init() end
    function mq.imgui.destroy() end

    local function game(cls)
        sent = {}
        V = {
            ['Me.CleanName'] = 'Toon', ['Me.Name'] = 'Toon', ['Me.Class.ShortName'] = cls, ['Me.Level'] = 120,
            ['Me.ID'] = 7, ['Me.NumGems'] = 13, ['Me.X'] = 10, ['Me.Y'] = 20, ['Me.Z'] = 5, ['Me.FloorZ'] = 5,
            ['Me.Heading.DegreesCCW'] = 90, ['Me.Heading.Degrees'] = 270, ['Me.CombatState'] = 'ACTIVE',
            ['Me.Pet.ID'] = 55, ['Me.Pet.Distance'] = 9, ['Group.Leader.ID'] = 7,
            ['Zone.ID'] = 900, ['Zone.ShortName'] = 'testzone', ['Zone.Name'] = 'Test Zone',
            ['Ini[no-such-folder/MQ2SpawnMaster.ini]'] = 'Spawn1',
        }
    end

    -- The real startup; the main loop ends before its first pass.
    local root = debug.getinfo(1, 'S').source:match('^@(.*)tests[/\\]unit[/\\]') or ''
    local initChunk = assert(loadfile(root .. 'init.lua'))
    local Config
    local compiled = {}
    local function start(cfg, role)
        evict()
        package.loaded['mq'] = mq
        package.loaded['actors'] = { register = function() return { send = function() end } end, send = function() end }
        Config = require('modules.core.config')
        Config.load = function(st)
            st.session.iniFileName, st.session.infoFileName = 'X.ini', 'Info.ini'
            Config._setCfg(cfg())
        end
        Config.findMQCharIni = function() return 'folder', 'char.ini' end
        Config.save = function() end
        Config.scanIni = function() return 0 end
        Config.checkPlugins = function() end
        local state = require('modules.core.state')
        state.terminate = true
        initChunk(role, 'ma', 'Tank')
        if not next(compiled) then  -- the next starts needn't read every file again
            for name in pairs(package.loaded) do
                if name:find('^modules%.') then
                    compiled[name] = loadfile(root .. name:gsub('%.', '/') .. '.lua')
                    package.preload[name] = compiled[name]
                end
            end
        end
        return state
    end
    local function reload(state, cfg)
        Config._setCfg(cfg())
        return require('modules.core.reload').run(state)
    end

    rawset(os, 'clock', function() return 100 end)
    rawset(_G, 'printf', function() end)
    local ran, failure = xpcall(function()
        game('BST')
        package.loaded['mq'] = mq
        evict()
        local schema  = require('modules.core.config')
        local CONFIGS = {
            default = function() return schema.defaultCfg() end,
            changed = function() return changedCfg(schema.defaultCfg()) end,
            empty   = function() return {} end,
        }

        -- ── a reload gives the same State as a fresh start ───────────────────
        for _, who in ipairs({ 'BRD assist', 'ENC puller', 'SHD hunter', 'BST pullerpettank', 'WIZ tank',
                               'ROG manual', 'WAR hunterpettank', 'CLR offtank' }) do
            local cls, role = who:match('(%S+) (%S+)')
            game(cls)
            for _, pair in ipairs({ 'default changed', 'changed default', 'empty changed', 'changed empty' }) do
                local a, b = pair:match('(%S+) (%S+)')
                local want = flatten(start(CONFIGS[b], role), '')
                local state = start(CONFIGS[a], role)
                local before = flatten(state, '')
                sent = {}
                local ok, err = reload(state, CONFIGS[b])
                TH.assert_true(ok, string.format('%s, %s: reloads %s', who, pair, ok and '' or tostring(err)))
                local got = flatten(state, '')
                local diff = differences(got, want)
                TH.assert_eq(#diff, 0, string.format('%s, %s: like a fresh start %s', who, pair, table.concat(diff, '; '):sub(1, 400)))
                TH.assert_true(#differences(got, before) > 50, who .. ', ' .. pair .. ': the two configs differ')
                for p in pairs(LIVE) do
                    -- the chase mode (1 or 2) is only live while chasing
                    local from = (p ~= '.movement.chaseOnValue' or before['.session.chaseAssist']) and before or want
                    TH.assert_eq(got[p], from[p], who .. ', ' .. pair .. ': ' .. p)
                end
                local rez = 0
                for _, c in ipairs(sent) do if c:find('/rez accept', 1, true) then rez = rez + 1 end end
                TH.assert_eq(rez, 1, who .. ', ' .. pair .. ': MQ2Rez set up again')
                local again = 0
                for _, c in ipairs(sent) do if c:find('^Alpha') then again = again + 1 end end
                TH.assert_eq(again, 0, who .. ', ' .. pair .. ': StartupCommands not run')
                TH.assert_eq(require('modules.loot').providerKey(), b == 'changed' and 'mq2lootmanager' or 'lootly',
                    who .. ', ' .. pair .. ': the new LootWith')
            end
        end

        -- ── every module with a loadSettings() is in the list ────────────────
        local inList = {}
        for _, step in ipairs(require('modules.core.reload').STEPS) do inList[step[1]] = true end
        for name, mod in pairs(package.loaded) do
            if name:find('^modules%.') and type(mod) == 'table' and type(rawget(mod, 'loadSettings')) == 'function' then
                TH.assert_true(inList[name], name .. ' is in Reload.STEPS')
            end
        end

        -- ── what the player set up live stays ────────────────────────────────
        game('SHD')
        local s = start(CONFIGS.default, 'assist')
        local Roles = require('modules.roles')
        Roles.switchMA('Toon', 'tank', false)
        s.movement.campX, s.movement.campY, s.movement.campZone = 111, 222, 333
        s.movement.whoToChase, s.movement.chaseOnValue, s.session.chaseAssist = 'Buddy', 2, true
        s.pull.hold, s.session.paused = true, true
        s.buffs.slotTimers[3][1], s.combat.slotTimers[2], s.timers.gomSpellTimers[1] = 999, 999, 999
        s.debuff.timers[1], s.debuff.lists[1] = 999, '|5'
        sent = {}
        TH.assert_true(reload(s, CONFIGS.changed), 'live: reloads')
        TH.assert_eq(s.movement.campX + s.movement.campY + s.movement.campZone, 666, 'live: camp kept')
        TH.assert_true(s.session.chaseAssist and s.movement.whoToChase == 'Buddy' and s.movement.chaseOnValue == 2,
            'live: still chasing the same one, in the same mode')
        TH.assert_true(s.pull.hold, 'live: a pull hold stays on')
        TH.assert_true(s.session.paused, 'live: still paused')
        TH.assert_eq(sent[#sent], '/squelch /melee off', 'paused: MQ2Melee is turned off again')
        TH.assert_eq(s.session.role .. ' ' .. s.session.mainAssist, 'tank Toon', 'live: role and main assist kept')
        TH.assert_eq(s.combat.assistAt, 100, 'live: the role still overrides AssistAt')
        TH.assert_eq(s.buffs.slotTimers[3][1], 0, 'buff row timers cleared')
        TH.assert_true(next(s.combat.slotTimers) == nil and next(s.timers.gomSpellTimers) == nil
            and next(s.debuff.timers) == nil and next(s.debuff.lists) == nil, 'DPS, GoM and debuff row timers cleared')
        TH.assert_eq(s.session.myOriginalRole, 'assist', 'the role from startup is still the original one')
        Roles.switchMA('Other', nil, false)
        TH.assert_eq(s.session.role .. s.combat.assistAt, 'assist102', 'back to it: the new config\'s AssistAt')

        -- ── misc gem: a swapped-out spell isn't forgotten ────────────────────
        s = start(CONFIGS.default, 'assist')
        V['Me.Gem[8].Name'], s.cast.reMemCast = 'A buff', true
        reload(s, CONFIGS.default)
        TH.assert_eq(s.cast.reMemMiscSpell, 'Gem8', 'same misc gem: the spell from before the swap')
        TH.assert_true(s.cast.reMemCast, 'same misc gem: still to be put back')
        reload(s, function() return { Spells = { MiscGem = '5' } } end)
        TH.assert_eq(s.cast.reMemMiscSpell, 'Gem5', 'another misc gem: its own spell')
        TH.assert_false(s.cast.reMemCast, 'another misc gem: nothing to put back')

        -- ── pull arc ─────────────────────────────────────────────────────────
        s = start(CONFIGS.changed, 'puller')
        local left = s.pull.lSide
        V['Me.Heading.Degrees'] = 90
        reload(s, CONFIGS.changed)
        TH.assert_eq(s.pull.lSide, left, 'same arc width: the aim stays')
        reload(s, function() return { Pull = { PullArcWidth = '60' } } end)
        TH.assert_true(s.pull.lSide ~= left, 'another arc width: aimed where the character faces')

        -- ── typed as commands (#470): import, then undo ──────────────────────
        s = start(CONFIGS.default, 'assist')
        local ConfigIO = require('modules.core.configio')
        local pull, healing = require('modules.ui.pull'), require('modules.ui.healing')
        local cleared, backup = 0, nil
        pull.clearText    = function() cleared = cleared + 1 end
        healing.clearText = function() cleared = cleared + 1 end
        Config.path = function() return 'mine.lua' end
        Config.readSource = function() return CONFIGS.changed() end
        Config.readBackup = function() return backup end
        ConfigIO.sources = function() return { { name = 'Bob', class = 'SHD', id = 'Bob_SHD', kind = 'pickle', path = 'theirs', file = 'f' } } end
        ConfigIO.copyFile = function() backup = CONFIGS.default(); return true end
        ConfigIO.canUndo = function() return backup ~= nil end
        s.movement.campX, s.session.chaseAssist = 111, true
        TH.assert_true(require('modules.control').command({ 'import', 'bob' }), 'import typed: accepted')
        TH.assert_eq(s.combat.assistAt, 95, 'import typed: not loaded inside the command')
        TH.assert_true(ConfigIO.runPending(), 'import: loaded on the next pass')
        TH.assert_eq(s.combat.assistAt, 102, 'import: the session has the new AssistAt')
        TH.assert_true(s.session.chaseAssist and s.movement.campX == 111, 'import: chase and camp kept')
        TH.assert_eq(cleared, 2, 'import: the window drops the text it was editing')
        TH.assert_true(require('modules.control').command({ 'import', 'undo' }), 'undo typed: accepted')
        TH.assert_true(ConfigIO.runPending(), 'undo: loaded on the next pass')
        TH.assert_eq(s.combat.assistAt, 95, 'undo: the old AssistAt is back')

        -- ── a loader fails ───────────────────────────────────────────────────
        s = start(CONFIGS.default, 'assist')
        s.movement.returnToCamp = true
        require('modules.pet').loadSettings = function() error('broken') end
        local ok, err = reload(s, CONFIGS.changed)
        TH.assert_false(ok, 'an error in a loader is reported')
        TH.assert_true(tostring(err):find('broken', 1, true) ~= nil, 'with its text')
        TH.assert_true(s.movement.returnToCamp, 'and the live movement mode is back')
    end, debug.traceback)

    rawset(os, 'clock', realClock)
    rawset(_G, 'printf', realPrintf)
    rawset(_G, 'KAState', realState)
    evict()
    for name in pairs(compiled) do package.preload[name] = nil end
    package.loaded['mq'], package.loaded['actors'] = nil, nil
    for name, mod in pairs(saved) do package.loaded[name] = mod end
    TH.assert_true(ran, 'the suite ran to its end ' .. (ran and '' or tostring(failure)))
end

return M
