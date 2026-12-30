-- tests/unit/test_configio.lua
-- /kactl import (modules/core/configio.lua, #198): which configs can be copied from, which
-- sections are copied, the condition check, what this character doesn't have, writing
-- with a backup, loading it into the session (#470), undo, and the restart line. Files are kept in a table, not on disk.
---@diagnostic disable: assign-type-mismatch, duplicate-set-field, need-check-nil, param-type-mismatch
local M = {}

local DIR = 'Z:/none/kissassist-lua/'
local MINE = DIR .. 'KissAssist_Me_SHD.lua'

local function config(over)
    local cfg = {
        General = { CampRadius = '30', GroupWatchCheck = 'FALSE' },
        Melee   = { StickHow = 'front', AssistAt = '100' },
        Pull    = { PullWith = 'My Taunt', MaxRadius = '350' },
        KConditions = { ConOn = '1', CondSize = 3, Cond = { '${Me.PctHPs} < 50', '', '' } },
        DPS     = { DPSSize = 1, DPSOn = '1', DPS = { 'My Nuke|95|cond1' } },
        Debuff  = { DebuffOn = '0', DebuffSize = '0', Debuff = {} },
        Buffs   = { BuffsSize = 0, Buffs = {} },
        Spells  = { Gems = { 'My Nuke' } },
        UI      = { MiniMode = '0' },
    }
    for k, v in pairs(over or {}) do cfg[k] = v end
    return cfg
end

local function theirs()
    return config({
        General = { CampRadius = '60', GroupWatchCheck = 'FALSE' },
        Melee   = { StickHow = 'behind', AssistAt = '90' },
        Pull    = { PullWith = 'Their Spell', MaxRadius = '500' },
        KConditions = { ConOn = '1', CondSize = 3, Cond = { '${Me.PctMana} > 20', '', '' } },
        DPS     = { DPSSize = 2, DPSOn = '1', DPS = { 'Their Nuke|95|cond1', 'Their Dot|80' } },
        UI      = { MiniMode = '1' },
    })
end

function M.run(TH, MockMQ)
    TH.setSuite('test_configio')
    MockMQ.reset()
    local oldDir = MockMQ.configDir
    MockMQ.configDir = 'Z:/none'
    local Config   = require('modules.core.config')
    local ConfigIO = require('modules.core.configio')
    local eq, yes, no = TH.assert_eq, TH.assert_true, TH.assert_false

    -- ── File names ────────────────────────────────────────────────────────────────
    local name, class = ConfigIO.parseName('KissAssist_Bob_PAL.lua')
    eq(name, 'Bob', 'name'); eq(class, 'PAL', 'class')
    name, class = ConfigIO.parseName('KissAssist_server_Bob_pal.ini.bak')
    eq(name, 'Bob', 'name after a server'); eq(class, 'PAL', 'class of an .ini.bak')
    TH.assert_nil(ConfigIO.parseName('KissAssist_Buffs.ini'), 'KissAssist_Buffs.ini is not a character')
    TH.assert_nil(ConfigIO.parseName('KissAssist_Info.ini'), 'KissAssist_Info.ini is not a character')

    -- ── Sources ───────────────────────────────────────────────────────────────────
    local state = { session = { iniFileName = 'KissAssist_Me_SHD.ini' }, misc = {} }
    ConfigIO.init(state, Config)
    local dirs = {
        ['Z:/none/kissassist-lua'] = { 'KissAssist_Me_SHD.lua', 'KissAssist_Bob_PAL.lua', 'KissAssist_Bob_PAL.lua.bak-1',
                                       'KissAssist_Me_SHD.lua.before-import' },
        ['Z:/none'] = { 'KissAssist_Buffs.ini', 'KissAssist_Bob_PAL.ini.bak', 'KissAssist_Bob_CLR.ini.bak',
                        'KissAssist_Ann_ENC.ini.bak', 'KissAssist_Ann_ENC.ini', 'KissAssist_Me_SHD.ini.bak' },
    }
    ConfigIO.listDir = function(dir) return dirs[dir] or {} end
    local list = {}
    for i, s in ipairs(ConfigIO.sources()) do list[i] = s.file end
    eq(table.concat(list, ' '), 'KissAssist_Ann_ENC.ini KissAssist_Bob_CLR.ini.bak KissAssist_Bob_PAL.lua',
        'sources: not me, no other files, a saved config before an INI before its backup')
    eq((ConfigIO.find('ann') or {}).class, 'ENC', 'find by name, any case')
    eq((ConfigIO.find('bob_pal') or {}).kind, 'pickle', 'find by name and class')
    local found, why = ConfigIO.find('bob')
    TH.assert_nil(found, 'two configs of that name: none picked')
    eq(why, 'more than one: bob_clr, bob_pal', 'two configs of that name: says which')
    TH.assert_nil(ConfigIO.find('nobody'), 'unknown name')
    -- The server can be in the saved config's name and not in the INI's.
    dirs = {
        ['Z:/none/kissassist-lua'] = { 'KissAssist_Me_SHD.lua', 'KissAssist_srv_Bob_PAL.lua', 'KissAssist_two_Bob_PAL.lua' },
        ['Z:/none'] = { 'KissAssist_Bob_PAL.ini.bak', 'KissAssist_srv_Me_SHD.ini' },
    }
    eq(#ConfigIO.sources(), 2, 'an INI is not listed next to the same character\'s saved config, nor my own')
    found, why = ConfigIO.find('bob_pal')
    TH.assert_nil(found, 'same name on two servers: none picked')
    eq(why, 'more than one: srv_bob_pal, two_bob_pal', 'same name on two servers: says which')
    eq((ConfigIO.find('two_bob_pal') or {}).file, 'KissAssist_two_Bob_PAL.lua', 'picked by server')

    -- ── Sections ──────────────────────────────────────────────────────────────────
    for section in pairs(Config.defaultCfg()) do
        local n = 0
        for _, s in ipairs(ConfigIO.SECTIONS) do if s == section then n = n + 1 end end
        eq(n, section == 'UI' and 0 or 1, 'section ' .. section .. (section == 'UI' and ' is never copied' or ' can be copied'))
    end
    eq(table.concat(ConfigIO.defaultSections(false), ' '), 'General Melee Pull PullAdvanced AFKTools Merc', 'other class: the general sections')
    eq(#ConfigIO.defaultSections(true), #ConfigIO.SECTIONS, 'same class: all of them')
    eq(table.concat(ConfigIO.parseSections({ 'heals,dps', 'PULL' }), ' '), 'Pull DPS Heals', 'sections as typed')
    local none, err = ConfigIO.parseSections({ 'dps', 'nope' })
    TH.assert_nil(none, 'unknown section'); eq(err, 'unknown section nope', 'unknown section: named')

    -- ── Merge ─────────────────────────────────────────────────────────────────────
    local mine, src = config(), theirs()
    local cfg, copied, kept = ConfigIO.merge(mine, src, { 'Melee', 'Pull', 'Heals' }, false)
    eq(cfg.Pull.MaxRadius, '500', 'other class: Pull copied')
    eq(cfg.Pull.PullWith, 'My Taunt', 'other class: PullWith kept')
    eq(cfg.Melee.StickHow, 'front', 'other class: StickHow kept')
    eq(cfg.General.CampRadius, '30', 'a section not asked for stays mine')
    eq(table.concat(copied, ' '), 'Melee Pull', 'a section the source lacks is not copied')
    eq(table.concat(kept, ' '), 'StickHow PullWith', 'the kept settings are reported')
    cfg = ConfigIO.merge(mine, src, { 'Pull', 'DPS' }, true)
    eq(cfg.Pull.PullWith, 'Their Spell', 'same class: PullWith copied')
    -- What the source doesn't have stays mine; class-dependent settings too.
    local bard, other = config(), theirs()
    bard.General.AvoidOn, bard.General.OOCMedley, bard.General.MeleeMedley = '1', 'mySongs', 'mine'
    other.General.MeleeMedley, other.General.TwistWhat, other.Melee.AutoHide = 'melee', '1 2', '1'
    local merged, _, stay = ConfigIO.merge(bard, other, { 'General', 'Melee' }, false)
    eq(merged.General.CampRadius, '60', 'their setting is copied')
    eq(merged.General.AvoidOn, '1', 'a setting the source lacks stays mine')
    eq(merged.General.OOCMedley, 'mySongs', 'other class: my song sets stay')
    eq(merged.General.MeleeMedley, 'mine', 'other class: also when the source has them')
    TH.assert_nil(merged.General.TwistWhat, 'other class: their twist list is not copied')
    TH.assert_nil(merged.Melee.AutoHide, 'other class: nor auto-hide')
    eq(table.concat(stay, ' '), 'MeleeMedley TwistWhat StickHow AutoHide', 'only settings that differ are reported as kept')
    eq(ConfigIO.merge(bard, other, { 'General' }, true).General.MeleeMedley, 'melee', 'same class: song sets are copied')
    cfg.DPS.DPS[1] = 'changed'
    eq(src.DPS.DPS[1], 'Their Nuke|95|cond1', 'the source is not changed')
    eq(mine.Pull.MaxRadius, '350', 'the running config is not changed')

    -- ── Conditions ────────────────────────────────────────────────────────────────
    local function conflicts(sections, m, t) return table.concat(ConfigIO.condConflicts(m or mine, t or src, sections), '; ') end
    eq(conflicts({ 'DPS' }), 'DPS: Their Nuke|95|cond1', 'their entries without their conditions')
    eq(conflicts({ 'KConditions' }), 'DPS: My Nuke|95|cond1', 'their conditions under my entries')
    eq(conflicts({ 'DPS', 'KConditions' }), '', 'both together')
    eq(conflicts({ 'General', 'Melee' }), '', 'sections without conditions')
    local same = theirs(); same.KConditions = config().KConditions
    eq(conflicts({ 'DPS' }, nil, same), '', 'the condition is the same on both')
    local watch = theirs(); watch.General.GroupWatchCheck = 'cond1'
    eq(conflicts({ 'General' }, nil, watch), 'General: cond1', 'a setting that names a condition')
    local lacks, own = theirs(), config()
    own.General.PullPause = 'cond1'
    eq(conflicts({ 'General', 'KConditions', 'DPS' }, own, lacks), 'General: cond1', 'my setting left in a copied section, under their conditions')
    local empty = theirs(); empty.KConditions.Cond = { 'null' }
    local mineEmpty = config(); mineEmpty.KConditions.Cond = {}
    eq(conflicts({ 'DPS' }, mineEmpty, empty), '', 'both empty: the same')

    -- ── Reading a source ──────────────────────────────────────────────────────────
    local files = {}
    local realDofile, realOpen, realRemove = dofile, io.open, os.remove
    rawset(_G, 'dofile', function(path)
        local f = files[path]
        if type(f) ~= 'table' then error('cannot open ' .. path) end
        return f
    end)
    rawset(io, 'open', function(path, mode)
        if not path:find('^Z:/none') then return realOpen(path, mode) end
        if mode == 'wb' then
            if files.readonly then return nil, 'read only' end
            return { write = function(_, d) files[path] = d; return true end, close = function() end }
        end
        if files[path] == nil then return nil, 'no such file' end
        return { read = function() return files[path] end, close = function() end }
    end)
    rawset(os, 'remove', function(path) files[path] = nil end)

    local ok, fail = pcall(function()
        files['Z:/old.lua'] = { SpellS = { MiscGem = '9', Gem1 = 'A' }, Junk = { x = 1 },
                                DPS = { DPSSize = 2, DebuffAllOn = '1', DPS = { 'Slow|101|mob|cond2', 'Nuke|95' } } }
        local old = Config.readSource('Z:/old.lua', 'pickle')
        eq(old.Spells.Gems[1], 'A', 'older saved config: gems upgraded')
        eq(old.Debuff.Debuff[1], 'Slow|cond2', 'older saved config: debuffs split from DPS')
        eq(old.DPS.DPS[1], 'null', 'older saved config: and gone from DPS')
        TH.assert_nil(old.Junk, 'unknown sections dropped')
        TH.assert_nil(Config.readSource('Z:/missing.lua', 'pickle'), 'unreadable file')

        MockMQ.set('TLO.Ini', function(_, section, key)
            return function()
                return ({ ['General.KissAssistVer'] = '12', ['DPS.DPSSize'] = '2', ['DPS.DPS1'] = 'Slow|101',
                          ['DPS.DPS2'] = 'Nuke|95', ['DPS.DebuffAllOn'] = '1' })[section .. '.' .. key]
            end
        end)
        MockMQ.set('TLO.Me.Class.ShortName', 'BRD')
        local ini = Config.readSource('Z:/none/KissAssist_Ann_ENC.ini', 'ini')
        eq(ini.DPS.DPS[2], 'Nuke|95', 'INI read')
        eq(ini.Debuff.Debuff[1], 'Slow', 'INI: debuffs split from DPS')
        eq(#MockMQ.calls(), 0, 'reading an INI sends no commands')

        -- ── Plan and commands ────────────────────────────────────────────────────────
        local loads, breaks
        local function seed(class_)
            MockMQ.reset()
            package.loaded['modules.core.config'] = nil
            Config = require('modules.core.config')
            files = { [MINE] = config(), [DIR .. 'KissAssist_Bob_PAL.lua'] = theirs() }
            MockMQ.set('TLO.EverQuest.Server', 'srv')
            MockMQ.set('TLO.Me.Class.ShortName', class_ or 'SHD')
            MockMQ.set('TLO.Ini', function() return function() return nil end end)
            MockMQ.set('TLO.Spell', function(n) return { RankName = function() return n end } end)
            local hasNone = function() return { ID = function() return nil end } end
            MockMQ.set('TLO.Me.AltAbility', hasNone)
            MockMQ.set('TLO.FindItem', hasNone)
            MockMQ.set('TLO.Me.CombatAbility', function() return function() return nil end end)
            MockMQ.set('TLO.Me.Skill', function() return function() return 0 end end)
            MockMQ.set('TLO.Me.Book', function(n) return function() return (n == 'Their Dot' or n == 'My Nuke') and 5 or nil end end)
            MockMQ.set('TLO.SpawnCount', function() return function() return 0 end end)
            state = { session = { iniFileName = 'KissAssist_Me_SHD.ini', iniSet = true }, misc = {} }
            dirs = { ['Z:/none/kissassist-lua'] = { 'KissAssist_Bob_PAL.lua' } }
            Config.load(state)
            ConfigIO.init(state, Config)
            MockMQ.pickle(MINE, nil)  -- load saves an upgraded config; only an import may write from here
            files[MINE] = config({ Merc = { MercOn = '1' } })  -- the old file, for the backup
            loads, breaks = {}, 0
            while ConfigIO.runPending() ~= nil do end
            loads = {}
        end
        -- Stands in for the session: notes the config it's given, fails while breaks > 0
        package.loaded['modules.core.reload'] = { run = function()
            loads[#loads + 1] = Config.current()
            breaks = breaks - 1
            if breaks >= 0 then return false, 'broken' end
            return true
        end }
        local function command(...) return ConfigIO.command({ ... }) end
        -- The command, then the main loop's next pass
        local function import(...)
            local done, msg = command(...)
            if not done then return done, msg end
            local ran = ConfigIO.runPending()
            return ran == nil or ran, msg
        end

        seed('PAL')
        local plan = ConfigIO.plan(ConfigIO.find('bob'))
        local missing = {}
        for i, m in ipairs(plan.missing) do missing[i] = m[1] .. '=' .. m[2] end
        eq(table.concat(missing, ' '), 'PullWith=Their Spell DPS1=Their Nuke', 'names what this character lacks')
        eq(plan.cfg.UI.MiniMode, '0', 'window settings stay mine')

        seed('PAL')
        yes(import('bob', 'preview'), 'preview works')
        eq(#loads, 0, 'preview: nothing loaded')
        TH.assert_nil(MockMQ.unpickle(MINE), 'preview: nothing written')

        yes((command('bob')), 'same class: accepted')
        TH.assert_nil(MockMQ.unpickle(MINE), 'the command itself writes nothing')
        no((command('bob')), 'a second import before the first ran is refused')
        no((command('undo')), 'and so is an undo')
        yes(ConfigIO.runPending(), 'same class: imported on the next pass')
        TH.assert_nil(ConfigIO.runPending(), 'and only once')
        local new = MockMQ.unpickle(MINE)
        eq(new.DPS.DPS[1], 'Their Nuke|95|cond1', 'same class: DPS copied')
        eq(new.KConditions.Cond[1], '${Me.PctMana} > 20', 'same class: with its conditions')
        eq(files[MINE .. '.before-import'], files[MINE], 'the old file is backed up first')
        eq(#loads, 1, 'loaded into the session once')
        eq(loads[1], new, 'with the imported config')
        eq(Config.get('General', 'CampRadius'), '60', 'the running config is the imported one')
        TH.assert_nil(state.terminate, 'no restart')
        Config.set('General', 'CampRadius', '1')
        Config.save()
        eq(MockMQ.unpickle(MINE).DPS.DPS[1], 'Their Nuke|95|cond1', 'a later save keeps the import')
        yes((import('bob')), 'and it can be imported again')

        -- Settings changed between the command and the pass that runs it
        seed('SHD')
        command('bob')
        Config.set('DPS', 'DPSOn', '0')
        ConfigIO.runPending()
        eq(MockMQ.unpickle(MINE).DPS.DPSOn, '0', 'a change made while it waited is kept')
        seed('SHD')
        command('bob', 'dps,kconditions')
        MockMQ.set('TLO.Me.CombatState', 'COMBAT')
        no(ConfigIO.runPending(), 'a fight started before it ran: refused')
        TH.assert_nil(MockMQ.unpickle(MINE), 'and nothing written')
        eq(#loads, 0, 'nor loaded')
        MockMQ.set('TLO.Me.CombatState', 'ACTIVE')
        TH.assert_nil(ConfigIO.runPending(), 'and not tried again after the fight')

        -- An error while loading
        seed('PAL')
        local before = Config.current()
        breaks = 1
        no((import('bob')), 'a loading error: reported')
        eq(#loads, 2, 'and the old config loaded again')
        eq(loads[2], before, 'the one from before')
        eq(MockMQ.unpickle(MINE), before, 'its file is written back')
        no(ConfigIO.canUndo(), 'nothing left to undo')
        seed('PAL')
        breaks = 2
        no((import('bob')), 'the old config fails to load too: reported')
        yes(ConfigIO.canUndo(), 'the backup is kept')

        seed('SHD')
        yes((import('bob')), 'other class: imported')
        new = MockMQ.unpickle(MINE)
        eq(new.General.CampRadius, '60', 'other class: General copied')
        eq(new.DPS.DPS[1], 'My Nuke|95|cond1', 'other class: DPS stays mine')
        eq(new.Pull.PullWith, 'My Taunt', 'other class: PullWith stays mine')

        seed('SHD')
        no((import('bob', 'dps')), 'entries without their conditions: refused')
        TH.assert_nil(MockMQ.unpickle(MINE), 'refused: nothing written')
        yes((import('bob', 'dps', 'force')), 'force: imported anyway')
        seed('SHD')
        yes((import('bob', 'dps,kconditions')), 'with their conditions: imported')

        for what, setup in pairs({
            ['in combat'] = function() MockMQ.set('TLO.Me.CombatState', 'COMBAT') end,
            ['with a mob on XTarget'] = function() MockMQ.set('TLO.SpawnCount', function() return function() return 1 end end) end,
            ['without a backup'] = function() files.readonly = true end,
        }) do
            seed('PAL')
            setup()
            no((import('bob')), what .. ': refused')
            eq(#loads, 0, what .. ': nothing loaded')
            TH.assert_nil(MockMQ.unpickle(MINE) and MockMQ.unpickle(MINE).DPS.DPS[2], what .. ': nothing imported')
        end

        -- ── Undo ─────────────────────────────────────────────────────────────────────
        seed('PAL')
        no((import('undo')), 'nothing to undo')
        import('bob')
        yes(ConfigIO.view.canUndo, 'the Import tab can undo it')
        files[MINE .. '.before-import'] = 'damaged'
        no((import('undo')), 'a backup that cannot be read: refused')
        eq(#loads, 1, 'and nothing loaded')
        local extra = config({ Merc = { MercOn = '1' }, UI = { MiniMode = '1' } })
        extra.General.StickDist = '20'
        files[MINE .. '.before-import'] = extra
        breaks = 1
        no((import('undo')), 'an error while undoing: reported')
        yes(ConfigIO.canUndo(), 'and it can be tried again')
        yes((import('undo')), 'undo')
        eq(MockMQ.unpickle(MINE).Merc.MercOn, '1', 'undo: the old config is back')
        eq(MockMQ.unpickle(MINE).UI.MiniMode, '1', 'undo: with the window settings')
        eq(MockMQ.unpickle(MINE).General.StickDist, '20', 'undo: and settings the defaults table does not have')
        eq(loads[#loads], MockMQ.unpickle(MINE), 'undo: and loaded')
        TH.assert_nil(files[MINE .. '.before-import'], 'undo: the backup is used up')
        no(ConfigIO.view.canUndo, 'the Import tab has nothing more to undo')

        no((import()), 'no arguments: refused')
        no((import('list', 'x')), 'list takes no arguments')
        yes((import('list')), 'list')
    end)

    package.loaded['modules.core.reload'] = nil
    rawset(_G, 'dofile', realDofile)
    rawset(io, 'open', realOpen)
    rawset(os, 'remove', realRemove)
    MockMQ.configDir = oldDir
    if not ok then error(fail, 0) end

    -- ── Restart line ──────────────────────────────────────────────────────────────
    eq(ConfigIO.runLine('kissassist-lua', { 'tank', 'Bob', '95' }), '/lua run kissassist-lua tank Bob 95', 'same arguments')
    eq(ConfigIO.runLine('kissassist-lua', { 'ini', 'my file.ini' }), '/lua run kissassist-lua ini "my file.ini"', 'quoted when needed')
    eq(ConfigIO.runLine('kissassist-lua'), '/lua run kissassist-lua', 'no arguments')
end

return M
