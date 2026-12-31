local mq = require('mq')
local Helpers = require('modules.core.helpers')

local Config = {}

Config.VERSION = '0.9.1'

-- Loaded config table (populated by Config.load, consumed by modules at startup).
local _cfg = nil
-- Path to the pickle file on disk; set by migrateIni so save() knows where to write.
local _picklePath = nil

local ROLES = {
    assist=true, manual=true, petassist=true, tank=true, pettank=true,
    puller=true, pullertank=true, pullerpettank=true,
    hunter=true, hunterpettank=true, offtank=true,
}
Config.ROLES = ROLES  -- also used by /switchma (modules/roles.lua)

-- Step 1.4a: Parse CLI args into State.
-- Mirrors PParse() from kissassist.mac.
-- Arg forms:  role [MAname] [assistAt%]  |  ma <name>  |  assistat <n>  |  debug/debugall
--             ini <file>  |  forcealias  |  autoload
function Config.parseArgs(state, args)
    local i = 1
    while i <= #args do
        local a = args[i]:lower()
        if a == 'debug' then
            state.debug.general = true
        elseif a == 'debugall' then
            for k in pairs(state.debug) do state.debug[k] = true end
        elseif a == 'ini' and args[i+1] then
            state.session.iniFileName = args[i+1]
            state.session.iniSet = true
            i = i + 1
        elseif a == 'forcealias' then
            state.session.forceAlias = true
        elseif a == 'autoload' then
            state.session.loadFromIni = true
        elseif a == 'paused' then
            -- Start soft-paused (#353); /kactl pause off to begin. Checked before the
            -- bare-name MA fallback below.
            state.session.paused = true
        elseif a == 'ma' and args[i+1] then
            state.session.mainAssist = args[i+1]
            i = i + 1
        elseif a == 'assistat' and args[i+1] then
            state.session.assistAt = tonumber(args[i+1]) or 95
            i = i + 1
        elseif ROLES[a] then
            state.session.role = a
        else
            local n = tonumber(args[i])
            if n and n >= 1 and n <= 100 then
                state.session.assistAt = n
            elseif not n then
                -- bare string with no role match = MA name (.mac fallback)
                state.session.mainAssist = args[i]
            end
        end
        i = i + 1
    end
end

-- Step 1.4b: Resolve INI filename from character identity if not set by CLI.
-- Mirrors the INI detection block in Sub Main.
function Config.resolveIniName(state)
    if state.session.iniSet then return end
    local name     = Helpers.ownName(mq.TLO.Me.CleanName())
    local class    = mq.TLO.Me.Class.ShortName()
    local server   = mq.TLO.EverQuest.Server()
    local macroName = state.session.macroName

    local serverIni   = string.format('%s_%s_%s_%s.ini', macroName, server, name, class)
    local fallbackIni = string.format('%s_%s_%s.ini', macroName, name, class)

    -- Prefer server-specific INI if it has a KissAssistVer entry.
    if mq.TLO.Ini(serverIni, 'General', 'KissAssistVer')() ~= nil then
        state.session.iniFileName = serverIni
    else
        state.session.iniFileName = fallbackIni
    end
end

-- Bard-only migration: convert MQ2Twist gem-slot lists (TwistWhat / MeleeTwistWhat)
-- to named MQ2Medley sections written into the MQ2 character config INI.
-- Called during migrateIni before the pickle is written; readFn is the local r() helper.
local function migrateBardMedley(readFn, cfg)
    if mq.TLO.Me.Class.ShortName() ~= 'BRD' then return end

    local twistWhat = cfg.General.TwistWhat
    local meleeWhat = cfg.Melee and cfg.Melee.MeleeTwistWhat
    if not twistWhat and not meleeWhat then return end

    -- Read memorised gem names from [SpellSets] Gem1..Gem13.
    local gemNames = {}
    for i = 1, 13 do
        local name = readFn('SpellS', 'Gem' .. i)
        if name and name ~= '' then gemNames[i] = name end
    end

    local function slotsToSongs(slotStr)
        local songs = {}
        if not slotStr then return songs end
        for slot in slotStr:gmatch('%d+') do
            local n = tonumber(slot)
            if n and gemNames[n] then songs[#songs + 1] = gemNames[n] end
        end
        return songs
    end

    -- Locate the MQ2 character config INI (ServerShortName_CharName.ini).
    local mqIniPath, mqIniFile = Config.findMQCharIni()

    if not mqIniPath then
        printf('\ayKissAssist: \awCould not find MQ2 character config for %s - add [MQ2Medley-ooc] and [MQ2Medley-melee] manually.', Helpers.ownName(mq.TLO.Me.CleanName()))
    else
        local function writeMedleySection(setName, songs)
            if #songs == 0 then return end
            -- Skip if section already populated.
            if mq.TLO.Ini(mqIniFile, 'MQ2Medley-' .. setName, 'song1')() ~= nil then
                printf('\ayKissAssist: [MQ2Medley-%s] already exists in %s - skipping', setName, mqIniFile)
                return
            end
            local f = io.open(mqIniPath, 'a')
            if not f then
                printf('\arKissAssist: could not open %s for writing', mqIniFile)
                return
            end
            f:write(string.format('\n[MQ2Medley-%s]\n', setName))
            for i, name in ipairs(songs) do
                f:write(string.format('song%d=%s\n', i, name))
            end
            f:close()
            printf('\agKissAssist: \awWrote [MQ2Medley-%s] (%d songs) to \at%s', setName, #songs, mqIniFile)
        end
        writeMedleySection('ooc',   slotsToSongs(twistWhat))
        writeMedleySection('melee', slotsToSongs(meleeWhat))
    end

    -- Replace old slot-list keys with medley set names; nil removes them from pickle.
    cfg.General.OOCMedley    = cfg.General.OOCMedley   or 'ooc'
    cfg.General.MeleeMedley  = cfg.General.MeleeMedley or 'melee'
    cfg.General.BurnMedley   = cfg.General.BurnMedley  or 'burn'
    cfg.General.GoMMedley    = cfg.General.GoMMedley   or 'gomSong'
    cfg.General.MedMedley    = cfg.General.MedMedley   or 'med'
    cfg.General.TwistWhat    = nil
    cfg.General.TwistMed     = nil
    if cfg.Melee then cfg.Melee.MeleeTwistWhat = nil end
end

-- Purge any section or key not present in the defaultCfg schema.
-- Keeps pickles clean after migration without needing a manual orphan list.
local function purgeOrphanedFields(cfg)
    local schema = Config.defaultCfg()
    for section in pairs(cfg) do
        if not schema[section] then
            cfg[section] = nil
        else
            for key in pairs(cfg[section] or {}) do
                if schema[section][key] == nil then
                    cfg[section][key] = nil
                end
            end
        end
    end
end

-- [StartupCommands] (mac StartupCommands, mac:15946): CommandSize plus Command1..N.
-- readFn(section, key) returns an INI value or nil. Returns nil when the INI has
-- no CommandSize, so callers can tell "no section" from "empty section".
function Config.readStartupCommands(readFn)
    local size = readFn('StartupCommands', 'CommandSize')
    if size == nil then return nil end
    local n = tonumber(size) or 0
    local cmds = {}
    for i = 1, n do
        -- Pad with '' so ipairs walks the whole list (see ra in migrateIni).
        cmds[i] = readFn('StartupCommands', 'Command' .. i) or ''
    end
    return { CommandSize = tostring(n), Command = cmds }
end

-- One-time backfill for pickles made before [StartupCommands] was migrated (#318).
-- The INI is renamed to .bak by migration, so look there too. Returns true if
-- cfg changed. Writes an empty section when there's nothing to import, so the
-- INI is only checked once.
function Config.backfillStartupCommands(cfg, iniFile, readIni)
    if cfg.StartupCommands ~= nil then return false end
    readIni = readIni or function(file, section, key) return mq.TLO.Ini(file, section, key)() end
    local found
    for _, file in ipairs({ iniFile, mq.configDir .. '/' .. iniFile .. '.bak' }) do
        found = Config.readStartupCommands(function(s, k) return readIni(file, s, k) end)
        if found then break end
    end
    cfg.StartupCommands = found or { CommandSize = '0', Command = {} }
    return true
end

-- Bring a config table saved by an older version up to date. Returns true if it
-- changed. Works on any table: this character's pickle or one to import from.
function Config.upgrade(cfg)
    local dirty = false
    -- One-time rename: SpellS → SpellSets (legacy)
    if cfg.SpellS and not cfg.SpellSets then
        cfg.SpellSets = cfg.SpellS
        cfg.SpellS    = nil
        dirty = true
    end
    -- One-time merge: SpellSets → Spells
    if cfg.SpellSets then
        cfg.Spells = cfg.Spells or {}
        for k, v in pairs(cfg.SpellSets) do
            if cfg.Spells[k] == nil then cfg.Spells[k] = v end
        end
        cfg.SpellSets = nil
        dirty = true
    end
    -- One-time: migrate Spells.GemN individual keys → Spells.Gems array
    if cfg.Spells and not cfg.Spells.Gems then
        local gems = {}
        for i = 1, 13 do
            local v = cfg.Spells['Gem' .. i]
            if v then gems[i] = v; cfg.Spells['Gem' .. i] = nil end
        end
        cfg.Spells.Gems = gems
        dirty = true
    end
    return dirty
end

-- Read a kissassist INI into a config table. Only reads: nothing is written or renamed.
-- Returns the table and the reader, r(section, key).
function Config.readIniToCfg(iniFile)
    -- Helpers: read a single key or a numbered array (key1, key2 ...) from the INI.
    local function r(section, key)
        return mq.TLO.Ini(iniFile, section, key)()
    end
    local function ra(section, key, n)
        local arr = {}
        for i = 1, n do
            -- Pad missing keys with '' so the array has no holes: every loader
            -- walks these with ipairs, which stops at the first nil.
            arr[i] = mq.TLO.Ini(iniFile, section, key .. i)() or ''
        end
        return arr
    end

    local cfg = {}

    -- [General] — role, camp, movement, comms, misc toggles
    cfg.General = {
        KissAssistVer    = Config.VERSION,
        Role             = r('General','Role'),
        CampRadius       = r('General','CampRadius'),
        CampRadiusExceed = r('General','CampRadiusExceed'),
        ReturnToCamp     = r('General','ReturnToCamp'),
        ChaseAssist      = r('General','ChaseAssist'),
        ChaseDistance    = r('General','ChaseDistance'),
        MedOn            = r('General','MedOn'),
        MedStart         = r('General','MedStart'),
        MedStop          = r('General','MedStop'),
        MedCombat        = r('General','MedCombat'),
        LootOn           = r('General','LootOn'),
        LootWith         = r('General','LootWith'),
        RezAcceptOn      = r('General','RezAcceptOn'),
        AcceptInvitesOn  = r('General','AcceptInvitesOn'),
        GroupWatchOn     = r('General','GroupWatchOn'),
        GroupWatchCheck  = r('General','GroupWatchCheck'),
        CorpseRecoveryOn = r('General','CorpseRecoveryOn'),
        EQBCOn           = r('General','EQBCOn'),
        ChatRelay        = r('General','ChatRelay'),
        DanNetOn         = r('General','DanNetOn'),
        DanNetDelay      = r('General','DanNetDelay'),
        IRCOn            = r('General','IRCOn'),
        CampfireOn       = r('General','CampfireOn'),
        GroupEscapeOn    = r('General','GroupEscapeOn'),
        DPSMeter         = r('General','DPSMeter'),
        ScatterOn        = r('General','ScatterOn'),
        LOSBeforeCombat  = r('General','LOSBeforeCombat'),
        UseSpawnMaster   = r('General','UseSpawnMaster'),
        TwistOn          = r('General','TwistOn'),
        TwistMed         = r('General','TwistMed'),
        TwistWhat        = r('General','TwistWhat'),
        OOCMedley        = r('General','OOCMedley') or 'ooc',
        MeleeMedley      = r('General','MeleeMedley') or 'melee',
        BurnMedley       = r('General','BurnMedley') or 'burn',
        GoMMedley        = r('General','GoMMedley') or 'gomSong',
        MedMedley        = r('General','MedMedley') or 'med',
        MountOn          = r('General','MountOn'),
        -- Lua port only (#353): what keeps running under /kactl pause
        HealWhilePaused      = r('General','HealWhilePaused'),
        MoveWhilePaused      = r('General','MoveWhilePaused'),
        WarnAggroWhilePaused = r('General','WarnAggroWhilePaused'),
    }

    local gemsArr = {}
    for i = 1, 13 do
        local v = r('Spells', 'Gem' .. i)
        if v then gemsArr[i] = v end
    end
    -- [Spells] — gem layout, cast settings, spell set config (INI [Spells] + [SpellS])
    -- mac:14643-14645 — a legacy CastingInterruptOn=1 expands to bitmask 62
    -- (buffs+heals+dps+mez+cure) rather than being used as a raw bitmask.
    local castingInterruptOn = r('Spells','CastingInterruptOn')
    if tonumber(castingInterruptOn) == 1 then castingInterruptOn = '62' end
    cfg.Spells = {
        CastingInterruptOn = castingInterruptOn,
        CheckStuckGem      = r('Spells','CheckStuckGem'),
        Gems               = gemsArr,
        MiscGem            = r('SpellS','MiscGem'),
        MiscGemLW          = r('SpellS','MiscGemLW'),
        MiscGemRemem       = r('SpellS','MiscGemRemem'),
        LoadSpellSet       = r('SpellS','LoadSpellSet'),
        SpellSetName       = r('SpellS','SpellSetName'),
    }

    -- [Buffs] — self/group buff list (numbered array: Buffs1..BuffsN)
    local buffsSize = tonumber(r('Buffs','BuffsSize')) or 20
    cfg.Buffs = {
        BuffsOn         = r('Buffs','BuffsOn'),
        BuffsSize       = buffsSize,
        RebuffOn        = r('Buffs','RebuffOn'),
        CheckBuffsTimer = r('Buffs','CheckBuffsTimer'),
        PowerSource     = r('Buffs','PowerSource'),
        Buffs           = ra('Buffs','Buffs', buffsSize),
    }

    -- [Melee] — melee engagement settings
    cfg.Melee = {
        AssistAt          = r('Melee','AssistAt'),
        MeleeOn           = r('Melee','MeleeOn'),
        FaceMobOn         = r('Melee','FaceMobOn'),
        MeleeDistance     = r('Melee','MeleeDistance'),
        StickHow          = r('Melee','StickHow'),
        AutoFireOn        = r('Melee','AutoFireOn'),
        UseMQ2Melee       = r('Melee','UseMQ2Melee'),
        TargetSwitchingOn  = r('Melee','TargetSwitchingOn'),
        ManualTargetMode   = r('Melee','ManualTargetMode'),
        AutoHide          = r('Melee','AutoHide'),
        MeleeTwistOn      = r('Melee','MeleeTwistOn'),
        MeleeTwistWhat    = r('Melee','MeleeTwistWhat'),
    }

    -- [GoM] — Gift of Mana / proc spells (numbered array)
    local gomSize = tonumber(r('GoM','GoMSize')) or 3
    cfg.GoM = {
        GoMSize  = gomSize,
        GoMSpell = ra('GoM','GoMSpell', gomSize),
    }

    -- [AE] — AE spell list (numbered array)
    local aeSize = tonumber(r('AE','AESize')) or 10
    cfg.AE = {
        AEOn     = r('AE','AEOn'),
        AESize   = aeSize,
        AERadius = r('AE','AERadius'),
        AESkipMezzed = r('AE','AESkipMezzed'),
        AE       = ra('AE','AE', aeSize),
    }

    -- [DPS] — DPS spell/disc list (numbered array, sorted by priority)
    local dpsSize = tonumber(r('DPS','DPSSize')) or 20
    cfg.DPS = {
        DPSOn       = r('DPS','DPSOn'),
        DPSSize     = dpsSize,
        DPSSkip     = r('DPS','DPSSkip'),
        DPSInterval = r('DPS','DPSInterval'),
        DebuffAllOn = r('DPS','DebuffAllOn'),
        DPS         = ra('DPS','DPS', dpsSize),
    }

    -- [Debuff] — debuff spell list; format "SpellName|target|damod[|condNNN]"
    local debuffSize = tonumber(r('Debuff','DebuffSize')) or 0
    cfg.Debuff = {
        DebuffOn   = r('Debuff','DebuffOn'),
        -- nil without a [Debuff] section (every mac INI): splitDebuffs then fills it from [DPS]
        DebuffSize = r('Debuff','DebuffSize') and debuffSize or nil,
        Debuff     = ra('Debuff','Debuff', debuffSize),
    }

    -- [Aggro] — aggro/taunt spell list (numbered array)
    local aggroSize = tonumber(r('Aggro','AggroSize')) or 10
    cfg.Aggro = {
        AggroOn   = r('Aggro','AggroOn'),
        AggroSize = aggroSize,
        Aggro     = ra('Aggro','Aggro', aggroSize),
    }

    -- [Heals] — heal spell list; format "SpellName|pct" (numbered array)
    local healsSize = tonumber(r('Heals','HealsSize')) or 15
    cfg.Heals = {
        HealsOn         = r('Heals','HealsOn'),
        HealsSize       = healsSize,
        HealInterval    = r('Heals','HealInterval'),
        AutoRezOn       = r('Heals','AutoRezOn'),
        XTarHeal        = r('Heals','XTarHeal'),
        XTarHealList    = r('Heals','XTarHealList'),
        HealGroupPetsOn = r('Heals','HealGroupPetsOn'),
        RezMeLast       = r('Heals','RezMeLast'),
        Heals           = ra('Heals','Heals', healsSize),
    }

    -- [Cures] — cure spell list (numbered array)
    local curesSize = tonumber(r('Cures','CuresSize')) or 5
    cfg.Cures = {
        CuresOn   = r('Cures','CuresOn'),
        CuresSize = curesSize,
        Cures     = ra('Cures','Cures', curesSize),
    }

    -- [Pet] — pet management and buff list
    local petBuffsSize = tonumber(r('Pet','PetBuffsSize')) or 8
    local petToysSize  = tonumber(r('Pet','PetToysSize'))  or 6
    cfg.Pet = {
        PetOn              = r('Pet','PetOn'),
        PetSpell           = r('Pet','PetSpell'),
        PetFocus           = r('Pet','PetFocus'),
        PetShrinkOn        = r('Pet','PetShrinkOn'),
        PetShrinkSpell     = r('Pet','PetShrinkSpell'),
        PetBuffsOn         = r('Pet','PetBuffsOn'),
        PetBuffsSize       = petBuffsSize,
        PetBuffs           = ra('Pet','PetBuffs', petBuffsSize),
        PetCombatOn        = r('Pet','PetCombatOn'),
        PetAssistAt        = r('Pet','PetAssistAt'),
        PetAttackDistance  = r('Pet','PetAttackDistance'),
        PetToysSize        = petToysSize,
        PetToysOn          = r('Pet','PetToysOn'),
        PetToysGave        = r('Pet','PetToysGave'),
        PetToys            = ra('Pet','PetToys', petToysSize),
        PetBreakMezSpell   = r('Pet','PetBreakMezSpell'),
        PetRampPullWait    = r('Pet','PetRampPullWait'),
        PetSuspend         = r('Pet','PetSuspend'),
        MoveWhenHit        = r('Pet','MoveWhenHit'),
        PetHoldOn          = r('Pet','PetHoldOn'),
        PetForceHealOnMed  = r('Pet','PetForceHealOnMed'),
        PetTauntOverride   = r('Melee','PetTauntOverride'),  -- .mac stored under [Melee]; Lua port uses [Pet]
    }

    -- [Merc] — mercenary assist settings
    cfg.Merc = {
        MercOn       = r('Merc','MercOn'),
        MercAssistAt = r('Merc','MercAssistAt'),
    }

    -- [Mez] — mez spell assignments (BRD/ENC/NEC only)
    cfg.Mez = {
        MezOn             = r('Mez','MezOn'),
        MezRadius         = r('Mez','MezRadius'),
        MezMinLevel       = r('Mez','MezMinLevel'),
        MezMaxLevel       = r('Mez','MezMaxLevel'),
        MezStopHPs        = r('Mez','MezStopHPs'),
        MezSpell          = r('Mez','MezSpell'),
        MezDebuffOnResist = r('Mez','MezDebuffOnResist'),
        MezDebuffSpell    = r('Mez','MezDebuffSpell'),
        MezAESpell        = r('Mez','MezAESpell'),
    }

    -- [Charm] — charm settings (DRU/ENC/NEC/BRD only)
    cfg.Charm = {
        CharmOn       = r('Charm','CharmOn'),
        CharmSpell    = r('Charm','CharmSpell'),
        CharmMinLevel = r('Charm','CharmMinLevel'),
        CharmMaxLevel = r('Charm','CharmMaxLevel'),
        CharmRadius   = r('Charm','CharmRadius'),
        CharmKeep     = r('Charm','CharmKeep'),
    }

    -- [Burn] — burn phase spell/disc list (numbered array, sorted by priority)
    local burnSize = tonumber(r('Burn','BurnSize')) or 15
    cfg.Burn = {
        BurnAllNamed = r('Burn','BurnAllNamed'),
        UseTribute   = r('Burn','UseTribute'),
        BurnSize     = burnSize,
        Burn         = ra('Burn','Burn', burnSize),
    }

    -- [Pull] — pull settings and mob lists; zone-specific lists live in KissAssist_Info.ini
    cfg.Pull = {
        PullWith        = r('Pull','PullWith'),
        PullMeleeStick  = r('Pull','PullMeleeStick'),
        MaxRadius       = r('Pull','MaxRadius'),
        MaxZRange       = r('Pull','MaxZRange'),
        UseWayPointZ    = r('Pull','UseWayPointZ'),
        PullWait        = r('Pull','PullWait'),
        PullRadiusToUse = r('Pull','PullRadiusToUse'),
        PullRoleToggle  = r('Pull','PullRoleToggle'),
        ChainPull       = r('Pull','ChainPull'),
        ChainPullHP     = r('Pull','ChainPullHP'),
        PullPause       = r('Pull','PullPause'),
        PullLevel       = r('Pull','PullLevel'),
        PullArcWidth    = r('Pull','PullArcWidth'),
        PullTwistOn     = r('Pull','PullTwistOn'),
        PullOnReturn    = r('Pull','PullOnReturn'),
    }

    -- [PullAdvanced] — PullLocsOn turns on the no-pull areas. The areas
    -- themselves (PullLocs1-5) are per zone in KissAssist_Info.ini (mac:14979).
    cfg.PullAdvanced = {
        PullLocsOn = r('PullAdvanced','PullLocsOn'),
    }

    -- [AFKTools] — GM detection and death handling
    cfg.AFKTools = {
        AFKToolsOn      = r('AFKTools','AFKToolsOn'),
        AFKGMAction     = r('AFKTools','AFKGMAction'),
        AFKPCRadius     = r('AFKTools','AFKPCRadius'),
        CampOnDeath     = r('AFKTools','CampOnDeath'),
        ClickBacktoCamp = r('AFKTools','ClickBacktoCamp'),
    }

    -- [KConditions] — conditional expressions for pull hold and other logic
    local condSize = tonumber(r('KConditions','CondSize')) or 5
    cfg.KConditions = {
        ConOn    = r('KConditions','ConOn'),
        CondSize = condSize,
        Cond     = ra('KConditions','Cond', condSize),
    }

    -- [StartupCommands] — lines run once at startup (mac:15946)
    cfg.StartupCommands = Config.readStartupCommands(r) or { CommandSize = '0', Command = {} }
    return cfg, r
end

-- Step 1.4b: Migrate an existing .ini to mq.pickle() on first run.
-- KissAssist_Buffs.ini and KissAssist_Info.ini stay as .ini — they are shared
-- cross-character files; pickle conversion is unsafe while chars still run .mac.
-- Returns the loaded config table, or nil if no INI and no pickle exists.
function Config.migrateIni(state)
    local iniFile   = state.session.iniFileName
    local pickleDir = mq.configDir .. '/kissassist-lua'
    local pickleName = iniFile:gsub('%.ini$', '') .. '.lua'
    local picklePath = pickleDir .. '/' .. pickleName

    -- 1. If pickle already exists, load and return it.
    local pf = io.open(picklePath, 'r')
    if pf then
        pf:close()
        local ok, cfg = pcall(dofile, picklePath)
        if ok and type(cfg) == 'table' then
            _picklePath = picklePath
            local dirty = false
            if Config.upgrade(cfg) then dirty = true end
            -- One-time: import [StartupCommands] from the INI / .bak (#318)
            if Config.backfillStartupCommands(cfg, iniFile) then dirty = true end
            if dirty then mq.pickle(picklePath, cfg) end
            printf('\agKissAssist: \awLoaded config from \at%s', pickleName)
            return cfg
        end
        printf('\arKissAssist: \awPickle found but failed to load - re-migrating from INI.')
    end

    -- 2. Check INI exists via TLO (handles path resolution automatically).
    local ver = mq.TLO.Ini(iniFile, 'General', 'KissAssistVer')()
    if not ver then
        local cfg = Config.defaultCfg()
        local dir = pickleDir:gsub('/', '\\')
        os.execute(string.format('if not exist "%s" mkdir "%s"', dir, dir))
        _picklePath = picklePath
        mq.pickle(picklePath, cfg)
        printf('\agKissAssist: \awNo INI found - created starter config at \at%s', pickleName)
        printf('\awEdit %s to configure spells, heals, and buffs for this character.', pickleName)
        return cfg
    end

    printf('\agKissAssist: \awMigrating \at%s\aw to pickle...', iniFile)

    local cfg, r = Config.readIniToCfg(iniFile)

    -- 3. Bard: convert MQ2Twist slot lists → MQ2Medley sections (one-time migration).
    migrateBardMedley(r, cfg)

    -- 3b. Purge any fields not in the schema (covers all .mac orphans generically).
    purgeOrphanedFields(cfg)

    -- 4. Ensure output directory exists and write pickle.
    local dir = pickleDir:gsub('/', '\\')
    os.execute(string.format('if not exist "%s" mkdir "%s"', dir, dir))
    _picklePath = picklePath
    mq.pickle(picklePath, cfg)

    -- 4. Rename original INI to .bak (INI lives in mq.configDir alongside other MQ2 configs).
    local iniFullPath = mq.configDir .. '/' .. iniFile
    local renamed = os.rename(iniFullPath, iniFullPath .. '.bak')
    if renamed then
        printf('\agKissAssist: \awMigration complete. Backup: \at%s.bak', iniFile)
    else
        printf('\ayKissAssist: \awPickle written to \at%s\aw - could not rename INI (may be in a different path). Rename \at%s\aw to \at%s.bak\aw manually to avoid re-migration.', pickleName, iniFile, iniFile)
    end

    return cfg
end

-- Returns a role-neutral starter config table for all sections. Used when no INI
-- and no pickle exist so the character gets a persistent file on first run. It is
-- also the key schema purgeOrphanedFields keeps, so removing a key here deletes
-- it from existing pickles.
--
-- Values follow the .mac's LoadIni defaults (mac:14555-14993, #244), except:
--  - mac placeholder text ('YourPetSpell', 'Your Mez Spell|2', 'Tiny Companion',
--    'NULL', ...) is left empty; Mez levels use 1/115 instead of placeholder text
--  - Role is '' (the role comes from the command line)
--  - CastingInterruptOn is 62, what the mac turns its default 1 into (mac:14646)
--  - keys the mac doesn't have (medleys, charm, MountOn, ...) keep the port's values
-- Keep the Config.get fallbacks in the modules in step with these.
function Config.defaultCfg()
    local function emptyArr(n) local t = {} for i = 1, n do t[i] = 'null' end return t end
    -- Settings whose mac default depends on the class
    local class = mq.TLO.Me.Class.ShortName() or ''
    local function isAny(list)
        return class ~= '' and (' ' .. list .. ' '):find(' ' .. class .. ' ', 1, true) ~= nil
    end
    local melee     = isAny('BST BER MNK PAL RNG ROG SHD WAR') and '1' or '0'  -- mac:14677
    local aggroSize = isAny('SHD WAR PAL') and 10 or 5                         -- mac:14742
    local healsSize = isAny('CLR SHM DRU PAL') and 15 or 5                     -- mac:14763
    return {
        General = {
            KissAssistVer    = Config.VERSION,
            Role             = '', CampRadius = '30', CampRadiusExceed = '400',
            ReturnToCamp     = '0', ChaseAssist = '0', ChaseDistance = '25',
            MedOn            = '1', MedStart = '20', MedStop = '100', MedCombat = '0',
            LootOn           = '0', RezAcceptOn = '1|90', AcceptInvitesOn = '1',
            LootWith         = 'lootly',  -- Lua port only: looter LootOn drives (modules/loot/)
            GroupWatchOn     = '0', GroupWatchCheck = 'FALSE', CorpseRecoveryOn = '0',
            EQBCOn           = '0', DanNetOn = '0', DanNetDelay = '20',
            ChatRelay        = '0',  -- Lua port only: guild/fellowship relay over actors
            IRCOn            = '0', CampfireOn = '0', GroupEscapeOn = '0',
            DPSMeter         = '0', ScatterOn = '0', LOSBeforeCombat = '0',
            UseSpawnMaster   = '0', TwistOn = '0',
            OOCMedley = 'ooc', MeleeMedley = 'melee', BurnMedley = 'burn', GoMMedley = 'gomSong',
            MedMedley = 'med',
            MountOn          = '0',
            HealWhilePaused  = '0', MoveWhilePaused = '0', WarnAggroWhilePaused = '0',  -- Lua port only (#353)
            AvoidOn          = '0', AvoidDistance = '40',  -- Lua port only (#420)
            MacCommands      = '0',  -- Lua port only (#455): register the mac's commands and aliases
            LegacyCmdNotice  = '1',  -- Lua port only (#363): notice when a deprecated mac command is used
        },
        Spells = {
            CastingInterruptOn = '62', CheckStuckGem = '1',
            Gems = {},
            MiscGem = '8', MiscGemLW = '0', MiscGemRemem = '1',
            LoadSpellSet = '0', SpellSetName = 'KissAssist',
        },
        Melee = {
            AssistAt = '95', MeleeOn = melee, FaceMobOn = '1', MeleeDistance = '75',
            StickHow = 'snaproll', AutoFireOn = '0', UseMQ2Melee = '0',
            TargetSwitchingOn = '0', ManualTargetMode = '0',
            AutoHide = isAny('ROG') and '1' or '0',  -- rogues only (mac:14688)
            MeleeTwistOn = '0',
        },
        DPS = {
            DPSOn = '0', DPSSize = '20', DPSSkip = '20', DPSInterval = '2',
            DebuffAllOn = '0', DPS = emptyArr(20),
        },
        Debuff = {
            DebuffOn = '0', DebuffSize = '0', Debuff = emptyArr(0),
        },
        Buffs = {
            BuffsOn = '0', BuffsSize = '20', RebuffOn = '1', CheckBuffsTimer = '10',
            PowerSource = '', Buffs = emptyArr(20),
        },
        Heals = {
            HealsOn = '0', HealsSize = tostring(healsSize), HealInterval = '0', AutoRezOn = '0',
            XTarHeal = '0', XTarHealList = '', HealGroupPetsOn = '0',
            RezMeLast = '0', RezGuildFellowship = '1', Heals = emptyArr(healsSize),
        },
        Cures = {
            CuresOn = '0', CuresSize = '5', Cures = emptyArr(5),
        },
        Pet = {
            PetOn = '0', PetSpell = '', PetFocus = '', PetShrinkOn = '0',
            PetShrinkSpell = '', PetBuffsOn = '0', PetBuffsSize = '8',
            PetBuffs = emptyArr(8), PetCombatOn = '1', PetAssistAt = '95',
            PetAttackDistance = '115', PetToysSize = '6', PetToysOn = '0',
            PetToysGave = '0', PetToys = emptyArr(6), PetBreakMezSpell = '',
            PetRampPullWait = '0', PetSuspend = '0', MoveWhenHit = '0',
            PetHoldOn = '1', PetForceHealOnMed = '0', PetTauntOverride = '0',
        },
        Mez = {
            MezOn = '0', MezRadius = '50', MezMinLevel = '1', MezMaxLevel = '115',
            MezStopHPs = '80', MezSpell = '', MezDebuffOnResist = '0',
            MezDebuffSpell = '', MezAESpell = '',
        },
        Charm = {
            CharmOn = '0', CharmSpell = '', CharmMinLevel = '5', CharmMaxLevel = '0',
            CharmRadius = '50', CharmKeep = '0',
        },
        Burn = {
            BurnOn = '1', BurnAllNamed = '0', UseTribute = '0', BurnSize = '15', Burn = emptyArr(15),
        },
        Aggro = {
            AggroOn = '0', AggroSize = tostring(aggroSize), Aggro = emptyArr(aggroSize),
        },
        GoM = {
            GoMSize = '3', GoMSpell = emptyArr(3),
        },
        AE = {
            AEOn = '0', AESize = '10', AERadius = '50', AESkipMezzed = '1', AE = emptyArr(10),
        },
        Pull = {
            PullWith = 'Melee', PullRange = '15', PullMeleeStick = '0', MaxRadius = '350', MaxZRange = '50',
            UseWayPointZ = '0', PullWait = '5', PullRadiusToUse = '90',
            PullRoleToggle = '0', ChainPull = '0', ChainPullHP = '90',
            PullPause = '30|2', PullLevel = '0|0', PullArcWidth = '0',
            PullTwistOn = '0', PullOnReturn = '0',
        },
        PullAdvanced = {
            PullLocsOn = '0',
        },
        Merc = {
            MercOn = '0', MercAssistAt = '92',
        },
        AFKTools = {
            AFKToolsOn = '1', AFKGMAction = '1', AFKPCRadius = '500',
            CampOnDeath = '0', ClickBacktoCamp = '0',
        },
        KConditions = {
            ConOn = '0', CondSize = '5', Cond = emptyArr(5),
        },
        StartupCommands = {
            CommandSize = '0', Command = {},
        },
    }
end

-- Parse a single INI entry that may carry a |condNNN suffix.
-- Returns stripped name and condition slot number (0 = no condition).
-- e.g. "Harm Touch|cond001" → "Harm Touch", 1
local function extractCond(entry)
    local pos = entry:lower():find('|cond')
    if not pos then return entry, 0 end
    -- Accept both padded (cond001) and unpadded (cond1) references.
    local condNo = tonumber(entry:lower():match('|cond(%d+)')) or 0
    return entry:sub(1, pos - 1), condNo
end

-- Convert a raw string array (as loaded from the pickle) into an array of
-- { name, condNo } slot tables.  Nil/absent entries are preserved as
-- { name = entry, condNo = 0 } so index positions stay stable.
-- Used by combat, buffs, healing, and cast modules at init time.
function Config.parseCondArray(arr)
    if not arr then return {} end
    local out = {}
    for i, v in ipairs(arr) do
        if v then
            local name, condNo = extractCond(v)
            out[i] = { name = name, condNo = condNo }
        end
    end
    return out
end

-- Parse a [Burn] entry in .mac format: SpellName|Target[|abort][|condNNN] (mac:11788-11816).
-- Target is Mob/Me/MA/Pet/abort. Entries written by older UI builds used the DPS layout
-- (SpellName|HP%|Target|...), so a numeric second field is skipped to recover the target.
-- Returns spell, target, condNo (0 = no condition).
function Config.parseBurnEntry(raw)
    local condNo  = tonumber(raw:lower():match('|cond(%d+)')) or 0
    local condPos = raw:lower():find('|cond%d')
    local body    = condPos and raw:sub(1, condPos - 1) or raw
    local parts = {}
    for p in (body .. '|'):gmatch('([^|]*)|') do parts[#parts + 1] = p end
    local target = parts[2] or ''
    if tonumber(target) then target = parts[3] or '' end
    return parts[1] or '', target, condNo
end

-- An entry's ability name with ${...} looked up, e.g. ${InvSlot[Chest].Item.Name} for the
-- worn item: the mac does this by itself. '' when it comes out as NULL (an empty slot).
function Config.expandName(name)
    if not name:find('${', 1, true) then return name end
    name = mq.parse(name)
    return name == 'NULL' and '' or name
end

-- Read a value from the loaded config. Returns default if section/key absent.
-- All values are stored as strings (matching INI); callers convert types as needed.
function Config.get(section, key, default)
    if not _cfg then return default end
    local sec = _cfg[section]
    if not sec then return default end
    local val = sec[key]
    if val == nil then return default end
    return val
end

-- Mutate a single key in the live config table (does not write to disk).
function Config.set(section, key, value)
    if not _cfg then return end
    if not _cfg[section] then _cfg[section] = {} end
    _cfg[section][key] = value
end

-- Flush the current in-memory config table back to its pickle file.
-- No-op if the pickle path was never resolved (e.g. no INI and no pickle on first run).
function Config.save()
    if not _cfg or not _picklePath then return end
    mq.pickle(_picklePath, _cfg)
end

-- For the config import (modules/core/configio.lua): the loaded table, its file, and
-- making another table the loaded one, saved to that file.
function Config.current() return _cfg end
function Config.path() return _picklePath end
function Config.use(cfg)
    _cfg = cfg
    Config.save()
end

-- A backup of this character's own config, read as a start reads the file: nothing is
-- dropped (readSource keeps known settings only). nil if it can't be read.
function Config.readBackup(path)
    local ok, cfg = pcall(dofile, path)
    if not ok or type(cfg) ~= 'table' then return nil end
    Config.upgrade(cfg)
    return cfg
end

-- An import source: a pickle or INI made into an up-to-date table with known
-- settings only. kind: 'pickle' or 'ini'. nil if it can't be read.
function Config.readSource(path, kind)
    local cfg
    if kind == 'pickle' then
        local ok, tbl = pcall(dofile, path)
        cfg = ok and type(tbl) == 'table' and tbl or nil
    elseif mq.TLO.Ini(path, 'General', 'KissAssistVer')() then
        cfg = Config.readIniToCfg(path)
    end
    if not cfg then return nil end
    Config.upgrade(cfg)
    Config.splitDebuffs(cfg)
    purgeOrphanedFields(cfg)
    return cfg
end

-- Write the character's current memorised gem loadout into [Spells] and save.
-- Mirrors Bind_WriteMySpells from kissassist.mac.
function Config.writeSpells(state)
    local gemSlots = state.cast.gemSlots or 8
    local gems = {}
    for i = 1, gemSlots do
        gems[i] = mq.TLO.Me.Gem(i).Name() or 'null'
    end
    Config.set('Spells', 'Gems', gems)
    Config.save()
end

-- One-time migration: extract >=101 HP% entries from [DPS] into a new [Debuff] section.
-- Skipped if [Debuff] DebuffSize already exists (already split). Returns true if done.
function Config.splitDebuffs(cfg)
    if cfg.Debuff and cfg.Debuff.DebuffSize ~= nil then return false end

    local dps         = cfg.DPS or {}
    local dpsRaw      = dps.DPS or {}
    local debuffAllOn = dps.DebuffAllOn or '0'

    local debuffEntries = {}
    for i, raw in ipairs(dpsRaw) do
        if raw and raw ~= '' and raw ~= 'null' then
            -- Extract optional condNNN suffix
            local cond    = ''
            local condPos = raw:lower():find('|cond%d')
            if condPos then
                cond = raw:sub(condPos + 1)
                raw  = raw:sub(1, condPos - 1)
            end
            local parts = {}
            for p in (raw .. '|'):gmatch('([^|]*)|') do parts[#parts + 1] = p end
            local thresh = tonumber(parts[2]) or 0
            local target = parts[3] or ''
            if thresh >= 101 or target:lower() == 'debuffall' then
                local spell = parts[1] or ''
                local entry = spell .. (cond ~= '' and '|' .. cond or '')
                debuffEntries[#debuffEntries + 1] = entry
                dpsRaw[i] = 'null'
            end
        end
    end

    cfg.Debuff = cfg.Debuff or {}
    cfg.Debuff.DebuffOn   = debuffAllOn
    cfg.Debuff.DebuffSize = tostring(#debuffEntries)
    cfg.Debuff.Debuff     = debuffEntries
    return true
end

-- Load config: resolve INI name, migrate if needed, store for Config.get().
function Config.load(state)
    Config.resolveIniName(state)
    _cfg = Config.migrateIni(state)
    if Config.splitDebuffs(_cfg) then Config.save() end
end

-- ---------------------------------------------------------------------------
-- INI spell-name check — mirrors Sub ScanIni (mac:12972-13088), run by
-- /kisscheck and at startup (mac:285, 15009-15012).
-- ---------------------------------------------------------------------------

Config.SCAN_SECTIONS = { 'Buffs', 'DPS', 'Burn', 'Heals', 'AE', 'Cures', 'Pet', 'PetBuffs', 'GoM', 'Mez', 'Aggro', 'Pull' }

local function arg(entry, n)
    local i = 0
    for part in (entry .. '|'):gmatch('([^|]*)|') do
        i = i + 1
        if i == n then return part end
    end
    return ''
end

-- The entries one section checks, in INI order: { {key, value}, ... }.
local function scanEntries(section, summoned, get)
    get = get or Config.get
    local out = {}
    local function addArr(sec, key)
        for i, v in ipairs(get(sec, key, {}) or {}) do out[#out + 1] = { key .. i, v } end
    end
    local function add(sec, key) out[#out + 1] = { key, get(sec, key, '') } end
    if section == 'Buffs' then
        for i, v in ipairs(get('Buffs', 'Buffs', {}) or {}) do
            local a2 = arg(v, 2):lower()
            -- Summon/remove/begfor entries and the items they summon aren't
            -- spells to look up (mac:13024-13031).
            if a2 ~= 'summon' and a2 ~= 'remove' and a2 ~= 'begfor' and not summoned[arg(v, 1):lower()] then
                out[#out + 1] = { 'Buffs' .. i, v }
            end
        end
    elseif section == 'PetBuffs' then addArr('Pet', 'PetBuffs')
    elseif section == 'GoM' then addArr('GoM', 'GoMSpell')
    elseif section == 'Pet' then add('Pet', 'PetSpell'); add('Pet', 'PetShrinkSpell'); add('Pet', 'PetBreakMezSpell')
    elseif section == 'Mez' then add('Mez', 'MezSpell'); add('Mez', 'MezAESpell')
    elseif section == 'Pull' then add('Pull', 'PullWith')
    elseif section == 'Charm' then add('Charm', 'CharmSpell')
    else addArr(section, section)
    end
    return out
end

-- Is name something this character can use: spell (any rank), AA, disc, item or skill?
local function canUse(name)
    local me = mq.TLO.Me
    local base = name:match('^(.-) Rk%.') or name
    local rankName = mq.TLO.Spell(base).RankName() or base
    if (me.Book(base)() or 0) ~= 0 or (me.Book(rankName)() or 0) ~= 0 then return true end
    if (me.AltAbility(base).ID() or 0) ~= 0 then return true end
    if me.CombatAbility(base)() ~= nil or me.CombatAbility(rankName)() ~= nil then return true end
    if (mq.TLO.FindItem('=' .. name).ID() or 0) ~= 0 then return true end
    if name:lower() == 'banestrike' then return true end
    return (me.Skill(name)() or 0) > 0
end

-- The ability name an entry needs, or nil when there is nothing to look up. The second
-- value is true for an empty slot (or a ;comment).
local function entryAbility(section, raw)
    local name = arg(tostring(raw or ''), 1)
    local low = name:lower()
    if name == '' or low == 'null' or name:sub(1, 1) == ';' then return nil, true end
    if low:find('command:', 1, true) then return nil end
    if section == 'GoM' and low:find('gift of mana', 1, true) then return nil end
    if section == 'AE' and low:find('burn', 1, true) then return nil end
    if section == 'Pull' and (low == 'melee' or low == 'pet') then return nil end
    return name
end

-- Can this character use the entry's ability? A ${...} name is looked up first, but only
-- where the entry's code does the same; elsewhere it would never cast, so it stays an error.
local EXPANDS = { Buffs = true, DPS = true, Burn = true, AE = true }
local function entryUsable(section, name)
    if EXPANDS[section] then name = Config.expandName(name) end
    return name ~= '' and canUse(name)
end

-- Items the [Buffs] summon entries make: not spells to look up.
local function summonedItems(buffs)
    local summoned = {}
    for _, v in ipairs(buffs or {}) do
        if arg(v, 2):lower() == 'summon' and arg(v, 3) ~= '' then summoned[arg(v, 3):lower()] = true end
    end
    return summoned
end

-- What a config names that this character doesn't have: { { key, name }, ... }, for
-- the given sections (default config section names).
function Config.missingAbilities(cfg, sections)
    local out = {}
    local function get(section, key, default)
        local v = cfg[section] and cfg[section][key]
        if v == nil then return default end
        return v
    end
    local summoned = summonedItems(get('Buffs', 'Buffs', {}))
    local SCAN = { Buffs = true, DPS = true, Debuff = true, Burn = true, Heals = true, AE = true, Cures = true,
                   Pet = true, GoM = true, Mez = true, Charm = true, Aggro = true, Pull = true }
    for _, section in ipairs(sections) do
        for _, scan in ipairs(section == 'Pet' and { 'Pet', 'PetBuffs' } or SCAN[section] and { section } or {}) do
            for _, kv in ipairs(scanEntries(scan, summoned, get)) do
                local name = entryAbility(scan, kv[2])
                if name and not entryUsable(scan, name) then out[#out + 1] = { kv[1], name } end
            end
        end
    end
    return out
end

-- sections: nil/'all' for every section, else names separated by '|' or spaces.
-- Returns the total number of errors found.
-- Unit tests: replace the loaded config table.
function Config._setCfg(cfg) _cfg = cfg end

function Config.scanIni(sections)
    local list = Config.SCAN_SECTIONS
    if sections and sections ~= '' and sections:lower() ~= 'all' and sections:lower() ~= 'null' then
        list = {}
        for s in sections:gmatch('[^|%s]+') do
            for _, known in ipairs(Config.SCAN_SECTIONS) do
                if known:lower() == s:lower() then list[#list + 1] = known end
            end
        end
    end
    local summoned = summonedItems(Config.get('Buffs', 'Buffs', {}))
    local total = 0
    local lines = {}
    local function say(...)
        lines[#lines + 1] = string.format(...)
        printf('%s', lines[#lines])
    end
    for _, section in ipairs(list) do
        say('---------------->> Scanning %s <<----------------', section)
        local entries, errors = 0, 0
        for _, kv in ipairs(scanEntries(section, summoned)) do
            local key = kv[1]
            local name, empty = entryAbility(section, kv[2])
            if not empty then entries = entries + 1 end
            if not name then goto continue end
            if not entryUsable(section, name) then
                say('\ar...ERROR: %s=%s unable to find as a AA, Combat Ability, Item, Skill, or Spell', key, name)
                errors = errors + 1
            end
            ::continue::
        end
        if entries == 0 then
            say('-- Nothing defined in this section')
        elseif errors == 0 then
            say('-- No Spelling Errors or Missing Items Detected')
        end
        total = total + errors
    end
    Config.lastScan = { lines = lines, errors = total, time = os.date('%H:%M:%S') }  -- for Config > Info
    return total
end

-- Load and validate required plugins.
local REQUIRED_PLUGINS = {
    'MQ2Exchange', 'MQ2MoveUtils', 'MQ2Posse', 'MQ2Rez',
}

function Config.checkPlugins()
    local failed = {}
    for _, plugin in ipairs(REQUIRED_PLUGINS) do
        if not mq.TLO.Plugin(plugin)() then
            printf('\ayKissAssist: loading missing plugin \aw%s', plugin)
            mq.cmdf('/plugin %s load', plugin)
            mq.delay(500)
            if not mq.TLO.Plugin(plugin)() then
                failed[#failed+1] = plugin
            end
        end
    end
    if #failed > 0 then
        printf('\arKissAssist: failed to load required plugins: \aw%s', table.concat(failed, ', '))
        return false
    end
    return true
end

-- Returns the full path and filename of the MQ2 character config INI
-- (e.g. "ServerName_CharName.ini" in mq.configDir).  Returns nil, nil if
-- not found.  Used by bard.lua to locate the [MQ2Medley-*] sections.
function Config.findMQCharIni()
    local charName  = Helpers.ownName(mq.TLO.Me.CleanName())
    local configWin = mq.configDir:gsub('/', '\\')
    local handle = io.popen(string.format('dir /b "%s\\*_%s.ini" 2>nul', configWin, charName))
    if not handle then return nil, nil end
    local mqIniPath, mqIniFile
    for line in handle:lines() do
        line = line:match('^%s*(.-)%s*$')
        if line ~= '' and not line:lower():find('kissassist') then
            mqIniPath = mq.configDir .. '/' .. line
            mqIniFile = line
            break
        end
    end
    handle:close()
    return mqIniPath, mqIniFile
end

return Config
