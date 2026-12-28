-- configio.lua — copy another character's setup into this character's config (#198):
-- /kactl import list | undo | <name> [preview] [sections] [force].
--
-- Whole sections are copied. The new config is written to this character's file only;
-- the running session keeps its own settings until the restart that follows, and can't
-- save over the file in between. A source file is never changed.
local mq = require('mq')

local ConfigIO = {}

local _state, _config

-- What the last /kactl import looked up, for the Import tab: sources and canUndo from
-- list; key (what was asked), plan and error from a preview or import.
ConfigIO.view = {}

-- Every section that can be copied, in display order. [UI] is this window's own.
ConfigIO.SECTIONS = {
    'General', 'Melee', 'Pull', 'PullAdvanced', 'AFKTools', 'Merc', 'KConditions', 'Spells', 'Buffs', 'DPS',
    'Debuff', 'Burn', 'AE', 'Aggro', 'GoM', 'Heals', 'Cures', 'Pet', 'Mez', 'Charm', 'StartupCommands',
}
-- The ones that make sense for any class.
local GENERAL = { General = true, Melee = true, Pull = true, PullAdvanced = true, AFKTools = true, Merc = true }
-- Settings in those that depend on the class or its job: kept when the class differs.
local KEEP = {
    General = { 'OOCMedley', 'MeleeMedley', 'BurnMedley', 'GoMMedley', 'MedMedley',
                'TwistOn', 'TwistWhat', 'TwistMed', 'TwistHold' },
    Melee   = { 'StickHow', 'AutoHide', 'MeleeTwistOn', 'MeleeTwistWhat' },
    Pull    = { 'PullWith', 'PullTwistOn' },
}

local CLASSES = {}
for c in ('WAR CLR PAL RNG SHD DRU MNK BRD ROG SHM NEC WIZ MAG ENC BST BER'):gmatch('%S+') do CLASSES[c] = true end

function ConfigIO.init(state, config)
    _state, _config = state, config
end

-- ─── Sources ──────────────────────────────────────────────────────────────────

-- 'KissAssist_Name_CLS' or 'KissAssist_Server_Name_CLS' (any extension) -> name, class.
function ConfigIO.parseName(file)
    local stem = file:match('^(.-)%.') or file
    local name, class = stem:match('^KissAssist_.-([^_]+)_(%a%a%a)$')
    class = class and class:upper()
    if not name or not CLASSES[class] then return nil end
    return name, class, stem
end

-- The files in a folder that match a pattern.
function ConfigIO.listDir(dir, pattern)
    local files = {}
    local handle = io.popen(string.format('dir /b "%s\\%s" 2>nul', dir:gsub('/', '\\'), pattern))
    if not handle then return files end
    for line in handle:lines() do files[#files + 1] = line:match('^%s*(.-)%s*$') end
    handle:close()
    return files
end

local function myStem() return (_state.session.iniFileName or ''):match('^(.-)%.') or '' end

-- Characters to copy from: { { name, class, id, kind, path, file }, ... }. A character's
-- INI is listed only without a saved config, and its backup only without an INI. The
-- server may be in one file name and not the other, so INIs go by name and class; saved
-- configs go by the whole name, since the same name can exist on two servers.
function ConfigIO.sources()
    local out, seen = {}, {}
    local myName, myClass, mine = ConfigIO.parseName(myStem())
    if myName then seen[(myName .. '_' .. myClass):lower()] = true end
    local function add(file, kind, path)
        local name, class, stem = ConfigIO.parseName(file)
        if not (name and class and stem) or stem:lower() == tostring(mine):lower() then return end
        local who = (name .. '_' .. class):lower()
        if kind == 'ini' and seen[who] then return end
        seen[who] = true
        out[#out + 1] = { name = name, class = class, id = stem:match('^KissAssist_(.*)$'), kind = kind, path = path, file = file }
    end
    local dir = mq.configDir .. '/kissassist-lua'
    for _, f in ipairs(ConfigIO.listDir(dir, 'KissAssist_*.lua')) do
        if f:lower():find('%.lua$') then add(f, 'pickle', dir .. '/' .. f) end
    end
    local inis = ConfigIO.listDir(mq.configDir, 'KissAssist_*.ini*')
    for _, ext in ipairs({ '%.ini$', '%.ini%.bak$' }) do
        for _, f in ipairs(inis) do
            if f:lower():find(ext) then add(f, 'ini', mq.configDir .. '/' .. f) end
        end
    end
    table.sort(out, function(a, b) return (a.name .. a.class):lower() < (b.name .. b.class):lower() end)
    return out
end

-- The source called 'name', 'name_class' or 'server_name_class'. nil, reason when there is none or several.
function ConfigIO.find(want, sources)
    want = tostring(want or ''):lower()
    local found = {}
    for _, s in ipairs(sources or ConfigIO.sources()) do
        if want == s.id:lower() then return s end
        if want == (s.name .. '_' .. s.class):lower() or want == s.name:lower() then found[#found + 1] = s end
    end
    if #found == 1 then return found[1] end
    if #found == 0 then return nil, 'no other config for ' .. want .. ' (see /kactl import list)' end
    local names = {}
    for i, s in ipairs(found) do names[i] = s.id:lower() end
    return nil, 'more than one: ' .. table.concat(names, ', ')
end

-- ─── Building the new config ──────────────────────────────────────────────────

local function copy(v)
    if type(v) ~= 'table' then return v end
    local t = {}
    for k, x in pairs(v) do t[k] = copy(x) end
    return t
end

-- The sections copied when none are named.
function ConfigIO.defaultSections(sameClass)
    local out = {}
    for _, s in ipairs(ConfigIO.SECTIONS) do
        if sameClass or GENERAL[s] then out[#out + 1] = s end
    end
    return out
end

-- Section names as typed -> their spelling in the config, in display order. nil, reason
-- for an unknown one.
function ConfigIO.parseSections(words)
    local want, any = {}, false
    for _, w in ipairs(words) do
        for part in tostring(w):gmatch('[^,|%s]+') do
            local known
            for _, s in ipairs(ConfigIO.SECTIONS) do if s:lower() == part:lower() then known = s end end
            if not known then return nil, 'unknown section ' .. part end
            want[known], any = true, true
        end
    end
    if not any then return nil end
    local out = {}
    for _, s in ipairs(ConfigIO.SECTIONS) do if want[s] then out[#out + 1] = s end end
    return out
end

-- mine with the given sections taken from source. Neither is changed. Whatever the
-- source doesn't have, a section or a single setting, stays mine. Also returns the
-- sections copied and the settings kept although the source has another value.
function ConfigIO.merge(mine, source, sections, sameClass)
    local out, copied, kept = copy(mine), {}, {}
    for _, s in ipairs(sections) do
        if source[s] then
            local keep = {}
            for _, key in ipairs(not sameClass and KEEP[s] or {}) do
                keep[key] = true
                local theirs, own = source[s][key], mine[s] and mine[s][key]
                if theirs ~= nil and tostring(theirs) ~= tostring(own) then kept[#kept + 1] = key end
            end
            out[s] = out[s] or {}
            for key, v in pairs(source[s]) do
                if not keep[key] then out[s][key] = copy(v) end
            end
            copied[#copied + 1] = s
        end
    end
    return out, copied, kept
end

local function condText(cfg, n)
    local list = cfg.KConditions and cfg.KConditions.Cond or {}
    local text = tostring(list[n] or ''):match('^%s*(.-)%s*$')
    local low = text:lower()
    return (low == 'null' or low == 'true') and '' or text  -- an empty slot is always true
end

-- Entries refer to conditions by number. The ones that would get a different condition
-- than they had, because only they or only [KConditions] were copied: { 'DPS: ...', ... }.
function ConfigIO.condConflicts(mine, source, copied)
    local from = {}
    for _, s in ipairs(copied) do from[s] = true end
    local result = from.KConditions and source or mine
    local out = {}
    local function scan(section, origin, v)
        if type(v) == 'table' then
            for i = 1, #v do scan(section, origin, v[i]) end
        elseif type(v) == 'string' then
            for n in v:lower():gmatch('%f[%a]cond(%d+)') do
                n = tonumber(n)
                if condText(origin, n) ~= condText(result, n) then
                    out[#out + 1] = section .. ': ' .. v
                    return
                end
            end
        end
    end
    for _, s in ipairs(ConfigIO.SECTIONS) do
        if s ~= 'KConditions' then
            local origin, keys = {}, {}  -- setting -> the config it comes from
            for k in pairs(mine[s] or {}) do origin[k] = mine end
            for k in pairs(from[s] and source[s] or {}) do origin[k] = source end
            for k in pairs(origin) do keys[#keys + 1] = k end
            table.sort(keys, function(a, b) return tostring(a) < tostring(b) end)
            for _, k in ipairs(keys) do
                if origin[k] ~= result then scan(s, origin[k], origin[k][s][k]) end
            end
        end
    end
    return out
end

-- What importing from a source would do; nothing is written.
-- { cfg, source, sections, kept, conflicts, missing }, or nil, reason.
function ConfigIO.plan(source, sections)
    local mine = _config.current()
    if not mine then return nil, 'no config loaded' end
    local theirs = _config.readSource(source.path, source.kind)
    if not theirs then return nil, 'could not read ' .. source.file end
    local sameClass = source.class == (mq.TLO.Me.Class.ShortName() or ''):upper()
    local cfg, copied, kept = ConfigIO.merge(mine, theirs, sections or ConfigIO.defaultSections(sameClass), sameClass)
    if #copied == 0 then return nil, source.file .. ' has none of those sections' end
    return {
        cfg = cfg, source = source, sections = copied, kept = kept,
        conflicts = ConfigIO.condConflicts(mine, theirs, copied),
        missing = _config.missingAbilities(cfg, copied),
    }
end

-- ─── Writing ──────────────────────────────────────────────────────────────────

local function backupPath() return _config.path() .. '.before-import' end

-- Copy a file. Returns true, or false and the reason.
function ConfigIO.copyFile(from, to)
    local src, err = io.open(from, 'rb')
    if not src then return false, err end
    local data = src:read('*a')
    src:close()
    if not data or data == '' then return false, from .. ' is empty' end
    local dst, err2 = io.open(to, 'wb')
    if not dst then return false, err2 end
    local ok, err3 = dst:write(data)
    dst:close()
    return ok and true or false, err3
end

-- Stop kissassist and start it again with the arguments it was started with (init.lua
-- hands them to restart.lua once everything has shut down).
local function restart()
    _state.misc.restart = true
    _state.terminate = true
end

local function busy()
    if (mq.TLO.Me.CombatState() or '') == 'COMBAT' or (mq.TLO.SpawnCount('xtarhater')() or 0) > 0 then
        return 'not in a fight'
    end
    if not _config.path() then return 'no config file to write to' end
    if _state.misc.restart then return 'already restarting' end
end

-- Back up this character's config, write the planned one and restart.
function ConfigIO.apply(plan)
    local why = busy()
    if why then return false, why end
    _config.save()  -- the backup has what this session changed
    local ok, err = ConfigIO.copyFile(_config.path(), backupPath())
    if not ok then return false, 'no backup, nothing imported: ' .. tostring(err) end
    _config.replaceFile(function(path)
        mq.pickle(path, plan.cfg)
        return true
    end)
    restart()
    return true
end

function ConfigIO.canUndo()
    local bak = _config.path() and io.open(backupPath(), 'rb')
    if bak then bak:close() end
    return bak and true or false
end

-- Put the config from before the last import back and restart.
function ConfigIO.undo()
    local why = busy()
    if why then return false, why end
    if not ConfigIO.canUndo() then return false, 'no import to undo' end
    local ok, err = _config.replaceFile(function(path) return ConfigIO.copyFile(backupPath(), path) end)
    if not ok then return false, 'could not restore the backup: ' .. tostring(err) end
    os.remove(backupPath())  -- undone: a second undo would drop later changes
    restart()
    return true
end

-- ─── /kactl import ────────────────────────────────────────────────────────────

local MAX_SHOWN = 15

local function printList(title, list)
    printf('\ay%s (%d):', title, #list)
    for i = 1, math.min(#list, MAX_SHOWN) do printf('   \aw%s', list[i]) end
    if #list > MAX_SHOWN then printf('   \aw... and %d more', #list - MAX_SHOWN) end
end

local function show(plan)
    local s = plan.source
    printf('\agImport from \at%s\ag (%s): \aw%s', s.name, s.class, table.concat(plan.sections, ', '))
    if #plan.kept > 0 then printf('\awKept, since the class differs: %s', table.concat(plan.kept, ', ')) end
    if #plan.missing > 0 then
        local names = {}
        for i, m in ipairs(plan.missing) do names[i] = m[1] .. ' = ' .. m[2] end
        printList('This character does not have', names)
    end
    if #plan.conflicts > 0 then printList('These entries would get a different condition', plan.conflicts) end
end

-- /kactl prints a verb's failures but not its successes, so those are printed here.
-- 'quiet' (the Import tab) leaves them out: the tab shows the result itself.
function ConfigIO.command(words)
    local rest, quiet = {}, false
    for _, w in ipairs(words) do
        if tostring(w):lower() == 'quiet' then quiet = true else rest[#rest + 1] = w end
    end
    local ok, msg = ConfigIO.run(rest, quiet)
    if ok and not quiet then printf('\agImport: \aw%s', msg) end
    return ok, msg
end

-- What a source and its sections are remembered under in ConfigIO.view.
function ConfigIO.key(words) return table.concat(words, ' '):lower() end

function ConfigIO.run(words, quiet)
    local first = tostring(words[1] or ''):lower()
    if first == '' then return false, 'expects list, undo or a character name' end
    if first == 'list' or first == 'undo' then
        if #words > 1 then return false, first .. ' takes no arguments' end
        if first == 'undo' then
            local ok, err = ConfigIO.undo()
            return ok, ok and 'config from before the import is back, restarting' or err
        end
        local sources = ConfigIO.sources()
        ConfigIO.view.sources, ConfigIO.view.canUndo = sources, ConfigIO.canUndo()
        for _, s in ipairs(quiet and {} or sources) do printf('   \at%s\aw %s (%s)', s.name, s.class, s.file) end
        return true, #sources .. ' to import from'
    end

    local rest, preview, force = {}, false, false
    for i = 2, #words do
        local w = tostring(words[i]):lower()
        if w == 'preview' then preview = true
        elseif w == 'force' then force = true
        else rest[#rest + 1] = words[i] end
    end
    local view = ConfigIO.view
    view.key, view.plan, view.error = ConfigIO.key({ first, unpack(rest) }), nil, nil
    local function fail(why)
        view.error = why
        return false, why
    end
    local sections, err = ConfigIO.parseSections(rest)
    if err then return fail(err) end
    local source, why = ConfigIO.find(first)
    if not source then return fail(why) end
    local plan, bad = ConfigIO.plan(source, sections)
    if not plan then return fail(bad) end
    view.plan = plan
    if not quiet then show(plan) end
    if preview then return true, 'preview only, nothing changed' end
    if #plan.conflicts > 0 and not force then
        return false, 'conditions and the entries that use them must be imported together'
            .. ' (add KConditions or the sections above, or force)'
    end
    local ok, failed = ConfigIO.apply(plan)
    if not ok then return false, failed end
    return true, 'imported, restarting (/kactl import undo puts the old config back)'
end

-- The /lua run command that starts kissassist again, for restart.lua. Pure.
function ConfigIO.runLine(script, args)
    local parts = { '/lua run ' .. script }
    for _, a in ipairs(args or {}) do
        a = tostring(a)
        parts[#parts + 1] = a:find('%s') and ('"' .. a .. '"') or a
    end
    return table.concat(parts, ' ')
end

return ConfigIO
