-- tests/unit/test_migrate_ini.lua
-- Config.migrateIni (first run): an old kissassist INI becomes the pickle with
-- nothing lost, the INI is kept as .bak, and older pickles are brought up to date.
-- Nothing touches the disk: os / io / dofile are replaced while the test runs.
local M = {}

local INI = 'KissAssist_Tester_CLR.ini'
local PICKLE = 'Z:/none/kissassist-lua/KissAssist_Tester_CLR.lua'

-- Keys of the default config an INI can't bring along: settings of the Lua port
-- that the mac never had. A new key is either read in migrateIni or added here.
local LUA_ONLY = {
    ['General.KissAssistVer']      = true,  -- set to the port's version
    ['General.LegacyCmdNotice']    = true,
    ['General.MacCommands']        = true,
    ['General.AvoidOn']            = true,
    ['General.AvoidDistance']      = true,
    ['Burn.BurnOn']                = true,
    ['Heals.RezGuildFellowship']   = true,
    ['Pull.PullRange']             = true,
    ['Spells.Gems']                = true,  -- Gem1..Gem13, checked on their own
}

function M.run(TH, MockMQ)
    TH.setSuite('test_migrate_ini')
    local Config = require('modules.core.config')
    local oldConfigDir = MockMQ.configDir

    local ini, renamed, existing
    local function reset(class)
        MockMQ.reset()
        ini, renamed, existing = {}, {}, nil
        MockMQ.configDir = 'Z:/none'
        MockMQ.set('TLO.Me.Class.ShortName', class or 'CLR')
        MockMQ.set('TLO.Ini', function(file, section, key)
            -- the INI TLO ignores the case of sections and keys
            return function()
                if file ~= INI then return nil end
                return ini[(section .. '.' .. key):lower()]
            end
        end)
    end
    local function put(section, key, value) ini[(section .. '.' .. key):lower()] = value end
    local function migrate() return Config.migrateIni({ session = { iniFileName = INI } }) end

    local realOpen, realDofile, realRename, realExecute = io.open, dofile, os.rename, os.execute
    rawset(io, 'open', function(path, mode)
        if path == PICKLE then return existing and { close = function() end } or nil end
        if path:find('Z:/none', 1, true) then return nil end
        return realOpen(path, mode)
    end)
    rawset(_G, 'dofile', function(path) return path == PICKLE and existing or nil end)
    rawset(os, 'rename', function(from, to) renamed[from] = to; return true end)
    rawset(os, 'execute', function() return 0 end)

    local ok, err = pcall(function()
        -- Every setting carries over ------------------------------------------------
        reset()
        local want = {}
        for section, keys in pairs(Config.defaultCfg()) do
            for key, value in pairs(keys) do
                local id = section .. '.' .. key
                if not LUA_ONLY[id] and type(value) ~= 'table' and not key:find('Size$') then
                    want[id] = 'v:' .. id
                    -- where the mac kept the ones the port moved
                    if section == 'Spells' and (key:find('^MiscGem') or key:find('SpellSet')) then
                        put('SpellS', key, want[id])
                    elseif key == 'PetTauntOverride' then
                        put('Melee', key, want[id])
                    else
                        put(section, key, want[id])
                    end
                end
            end
        end
        put('General', 'KissAssistVer', '12.0')
        local cfg = migrate()
        local n = 0
        for id, value in pairs(want) do
            local section, key = id:match('^(%w+)%.(%w+)$')
            TH.assert_eq(cfg[section] and cfg[section][key], value, 'carried over: ' .. id)
            n = n + 1
        end
        TH.assert_true(n > 100, 'more than 100 settings compared')
        TH.assert_eq(cfg.General.KissAssistVer, Config.VERSION, 'version is the port\'s')
        TH.assert_eq(MockMQ.unpickle(PICKLE), cfg, 'the config is written to the pickle')
        TH.assert_eq(renamed['Z:/none/' .. INI], 'Z:/none/' .. INI .. '.bak', 'the INI is kept as .bak')

        -- Lists ---------------------------------------------------------------------
        reset()
        put('General', 'KissAssistVer', '12.0')
        local LISTS = {
            { 'Buffs', 'BuffsSize', 'Buffs' }, { 'DPS', 'DPSSize', 'DPS' }, { 'Heals', 'HealsSize', 'Heals' },
            { 'Cures', 'CuresSize', 'Cures' }, { 'Burn', 'BurnSize', 'Burn' }, { 'AE', 'AESize', 'AE' },
            { 'Aggro', 'AggroSize', 'Aggro' }, { 'Debuff', 'DebuffSize', 'Debuff' }, { 'GoM', 'GoMSize', 'GoMSpell' },
            { 'Pet', 'PetBuffsSize', 'PetBuffs' }, { 'Pet', 'PetToysSize', 'PetToys' },
            { 'KConditions', 'CondSize', 'Cond' },
        }
        for _, l in ipairs(LISTS) do
            put(l[1], l[2], '3')
            put(l[1], l[3] .. '1', l[3] .. ' first|50')
            put(l[1], l[3] .. '3', l[3] .. ' third|50')  -- 2 is missing
        end
        cfg = migrate()
        for _, l in ipairs(LISTS) do
            local list = cfg[l[1]][l[3]]
            TH.assert_eq(#list, 3, l[3] .. ': size from the INI')
            TH.assert_eq(list[1], l[3] .. ' first|50', l[3] .. ': first entry')
            TH.assert_eq(list[2], '', l[3] .. ': a missing entry is empty, not a hole')
            TH.assert_eq(list[3], l[3] .. ' third|50', l[3] .. ': the entry after it is kept')
        end

        -- A mac INI has no [Debuff]: its 101%+ DPS entries are the debuffs ----------------
        reset()
        put('General', 'KissAssistVer', '12.0')
        put('DPS', 'DPSSize', '3')
        put('DPS', 'DebuffAllOn', '2')
        put('DPS', 'DPS1', 'Slow|101')
        put('DPS', 'DPS2', 'Nuke|100')
        put('DPS', 'DPS3', 'Tash|101|mob|cond4')
        Config.load({ session = { iniFileName = INI, iniSet = true } })
        TH.assert_eq(table.concat(Config.get('Debuff', 'Debuff'), ' '), 'Slow Tash|cond4', 'mac debuffs move to [Debuff]')
        TH.assert_eq(Config.get('Debuff', 'DebuffOn'), '2', 'DebuffAllOn becomes DebuffOn')
        TH.assert_eq(Config.get('Debuff', 'DebuffSize'), '2', 'DebuffSize set')
        TH.assert_eq(table.concat(Config.get('DPS', 'DPS'), ' '), 'null Nuke|100 null', 'the rest stays in [DPS]')

        -- Gems, and CastingInterruptOn=1 as the mac's "all" ---------------------------
        reset()
        put('General', 'KissAssistVer', '12.0')
        put('Spells', 'Gem1', 'First Spell')
        put('Spells', 'Gem13', 'Last Spell')
        put('Spells', 'CastingInterruptOn', '1')
        cfg = migrate()
        TH.assert_eq(cfg.Spells.Gems[1], 'First Spell', 'gem 1')
        TH.assert_eq(cfg.Spells.Gems[13], 'Last Spell', 'gem 13')
        TH.assert_eq(cfg.Spells.CastingInterruptOn, '62', 'CastingInterruptOn 1 becomes 62')

        -- Unknown keys don't come along -----------------------------------------------
        for section, keys in pairs(cfg) do
            for key in pairs(keys) do
                TH.assert_not_nil(Config.defaultCfg()[section][key], 'known setting: ' .. section .. '.' .. key)
            end
        end

        -- No INI: a starter config, and nothing renamed ---------------------------------
        reset()
        cfg = migrate()
        TH.assert_eq(cfg.General.LootWith, 'lootly', 'no INI: the defaults')
        TH.assert_eq(MockMQ.unpickle(PICKLE), cfg, 'no INI: starter config written')
        TH.assert_nil(next(renamed), 'no INI: nothing renamed')

        -- Existing pickle: used as is, the INI isn't read ---------------------------------
        reset()
        put('General', 'KissAssistVer', '12.0')
        put('General', 'Role', 'from the INI')
        existing = { General = { Role = 'tank' }, Spells = { Gems = {} }, StartupCommands = {} }
        cfg = migrate()
        TH.assert_eq(cfg.General.Role, 'tank', 'existing pickle wins over the INI')
        TH.assert_nil(MockMQ.unpickle(PICKLE), 'an up-to-date pickle is not rewritten')
        TH.assert_nil(next(renamed), 'existing pickle: INI left alone')

        -- Older pickle: SpellS section and Gem1.. keys moved, and saved -----------------
        reset()
        existing = { SpellS = { MiscGem = '9', Gem2 = 'Second Spell' }, Spells = { CheckStuckGem = '1' },
                     StartupCommands = {} }
        cfg = migrate()
        TH.assert_nil(cfg.SpellS, 'older pickle: SpellS section gone')
        TH.assert_nil(cfg.SpellSets, 'older pickle: no SpellSets section left')
        TH.assert_eq(cfg.Spells.MiscGem, '9', 'older pickle: MiscGem moved to Spells')
        TH.assert_eq(cfg.Spells.CheckStuckGem, '1', 'older pickle: Spells keys kept')
        TH.assert_eq(cfg.Spells.Gems[2], 'Second Spell', 'older pickle: Gem2 moved to Gems')
        TH.assert_nil(cfg.Spells.Gem2, 'older pickle: no Gem2 key left')
        TH.assert_eq(MockMQ.unpickle(PICKLE), cfg, 'older pickle: saved again')

        -- The starter config's class defaults: melee, aggro slots, heal slots, hide -------
        -- (mac:14677, 14742, 14763, 14688)
        for class, expect in pairs({
            WAR = '1 10 5 0', SHD = '1 10 5 0', PAL = '1 10 15 0',
            BST = '1 5 5 0',  BER = '1 5 5 0',  MNK = '1 5 5 0',  RNG = '1 5 5 0', ROG = '1 5 5 1',
            CLR = '0 5 15 0', SHM = '0 5 15 0', DRU = '0 5 15 0',
            BRD = '0 5 5 0',  ENC = '0 5 5 0',  MAG = '0 5 5 0',  NEC = '0 5 5 0', WIZ = '0 5 5 0',
        }) do
            reset(class)
            cfg = migrate()
            TH.assert_eq(table.concat({ cfg.Melee.MeleeOn, cfg.Aggro.AggroSize, cfg.Heals.HealsSize,
                                        cfg.Melee.AutoHide }, ' '), expect, 'starter config: ' .. class)
            TH.assert_eq(#cfg.Aggro.Aggro .. ' ' .. #cfg.Heals.Heals,
                         cfg.Aggro.AggroSize .. ' ' .. cfg.Heals.HealsSize, 'starter config: slots match, ' .. class)
        end
    end)

    rawset(io, 'open', realOpen)
    rawset(_G, 'dofile', realDofile)
    rawset(os, 'rename', realRename)
    rawset(os, 'execute', realExecute)
    MockMQ.configDir = oldConfigDir
    if not ok then error(err, 0) end
end

return M
