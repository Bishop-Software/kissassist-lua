local mq     = require('mq')
local Helpers = require('modules.core.helpers')
local MezList = require('modules.cc.mezlist')
local Config = require('modules.core.config')

local Mez = {}
local _state, _utils, _cast, _comms, _bard

local MEZ_CLASSES = { BRD = true, ENC = true, NEC = true }

-- Mez results go to the group, as the mac's BroadCast g (#389): /dgtell all with
-- DanNet peers, else a local /echo (Comms.announce). color: MQ colour letter.
local function announce(color, fmt, ...)
    local msg = string.format(fmt, ...)
    if _comms and _comms.announce then
        _comms.announce(msg, color)
    else
        printf('\a%s%s', color, msg)
    end
end

-- Per-slot mez count (the mac's MezCount[13]): how often this slot's mob has been
-- mezzed, for MEZZING vs ReMEZZING. Kept with the mob ID, so a new mob in the slot
-- starts at 0 however the slot was emptied (mac:7249 resets it in RemoveFromArray).
local function mezCount(slot, mobID)
    local c = _state.mez.mezCount and _state.mez.mezCount[slot]
    return (c and c.id == mobID) and c.n or 0
end

local function setMezCount(slot, mobID, n)
    _state.mez.mezCount = _state.mez.mezCount or {}
    _state.mez.mezCount[slot] = { id = mobID, n = n }
end

function Mez.init(state, utils, cast, bard, comms)
    _state = state
    _utils = utils
    _cast  = cast
    _bard  = bard
    _comms = comms
    _state.mez.mezCount = {}

    local class = (mq.TLO.Me.Class.ShortName() or ''):upper()
    _state.session.iAmAMezClass = MEZ_CLASSES[class] == true

    Mez.loadSettings()
    Mez.loadZoneLists()
end

-- [Mez] from the config into State. Mirrors the LoadIni Mez block (kissassist.mac:14861-14874).
function Mez.loadSettings()
    _state.mez.on               = tonumber(Config.get('Mez', 'MezOn',             '0')) or 0
    _state.mez.radius           = tonumber(Config.get('Mez', 'MezRadius',         '50')) or 50
    _state.mez.minLevel         = tonumber(Config.get('Mez', 'MezMinLevel',       '1')) or 1
    _state.mez.maxLevel         = tonumber(Config.get('Mez', 'MezMaxLevel',       '115')) or 115
    _state.mez.stopHPs          = tonumber(Config.get('Mez', 'MezStopHPs',        '80')) or 80
    _state.mez.mezDebuffOnResist = Config.get('Mez', 'MezDebuffOnResist', '0') == '1'
    _state.mez.mezDebuffSpell   = Config.get('Mez', 'MezDebuffSpell',    '') or ''

    -- Parse "SpellName|N" format: N = min mob count threshold (mac:14869-14871).
    -- singleCount minimum is 2 (mac enforces this); aeCount 0 = disabled.
    local rawSpell = Config.get('Mez', 'MezSpell', '') or ''
    local spPipe   = rawSpell:find('|', 1, true)
    if spPipe then
        _state.mez.spell        = rawSpell:sub(1, spPipe - 1)
        _state.mez.singleCount  = math.max(2, tonumber(rawSpell:sub(spPipe + 1)) or 2)
    else
        _state.mez.spell        = rawSpell
        _state.mez.singleCount  = 2
    end

    local rawAE  = Config.get('Mez', 'MezAESpell', '') or ''
    local aePipe = rawAE:find('|', 1, true)
    if aePipe then
        _state.mez.aeSpell  = rawAE:sub(1, aePipe - 1)
        _state.mez.aeCount  = tonumber(rawAE:sub(aePipe + 1)) or 0
    else
        _state.mez.aeSpell  = rawAE
        _state.mez.aeCount  = 0
    end

    -- PetBreakMezSpell lives in [Pet] section (mac:14822)
    _state.mez.petBreakSpell    = Config.get('Pet', 'PetBreakMezSpell',  '') or ''
end

-- ─── MezImmune list (per zone, KissAssist_Info.ini) ──────────────────────────
-- mac:14885-14895 loads [<zone>] MezImmune (comma list of names) and AAMezImmune,
-- and puts the names in MQ alert list 4. Alert list 4 is used by the tank's
-- target pick (combat/targeting.lua, mac:853: kill the unmezzable mob first);
-- Mez.isImmuneName does the mez-candidate skip (mac:7372-7380).

-- Splits a MezImmune value into names: trimmed, no empties, 'null' = none.
-- Entries containing ':' are skipped, as AlertAddToList does (mac:13850).
function Mez.parseImmuneList(raw)
    local out = {}
    raw = tostring(raw or '')
    if raw:lower():find('null', 1, true) then return out end  -- mac: MezImmune.Find[null]
    for entry in raw:gmatch('[^,]+') do
        local name = entry:match('^%s*(.-)%s*$')
        if name ~= '' and not name:find(':', 1, true) then out[#out + 1] = name end
    end
    return out
end

-- Alert list 4 commands for a name list (AlertAddToList, mac:13842-13858):
-- '*' entries match by part of the name, the rest by the exact name ('=').
function Mez.alertCommands(names)
    local cmds = { '/squelch /alert clear 4' }
    for _, name in ipairs(names) do
        if name:find('*', 1, true) then
            cmds[#cmds + 1] = string.format('/squelch /alert add 4 "%s"', (name:gsub('%*', '')))
        else
            cmds[#cmds + 1] = string.format('/squelch /alert add 4 "=%s"', name)
        end
    end
    return cmds
end

-- True if name is on this zone's MezImmune list (case-insensitive; a '*' entry
-- matches any name containing it).
function Mez.isImmuneName(name)
    name = tostring(name or ''):lower()
    if name == '' then return false end
    for _, entry in ipairs(Mez.parseImmuneList(_state.mez.immuneList)) do
        local e = entry:lower()
        if e:find('*', 1, true) then
            local part = e:gsub('%*', '')
            if part ~= '' and name:find(part, 1, true) then return true end
        elseif e == name then
            return true
        end
    end
    return false
end

-- Loads this zone's MezImmune and AAMezImmune and rebuilds alert list 4.
-- Called from Mez.init and after zoning. cmd is injectable for tests.
-- Unlike the mac, alert list 4 is also cleared when the new zone has no list,
-- so the last zone's names don't linger.
function Mez.loadZoneLists(cmd)
    local run  = cmd or mq.cmd
    local file = _state.session.infoFileName or 'KissAssist_Info.ini'
    local zone = _state.session.zoneName or ''
    local raw  = _utils.zoneIniGet(file, zone, 'MezImmune') or ''
    local names = Mez.parseImmuneList(raw)
    _state.mez.immuneList = table.concat(names, ',')
    _state.mez.aaImmune   = (_utils.zoneIniGet(file, zone, 'AAMezImmune') or '0') == '1'
    for _, c in ipairs(Mez.alertCommands(names)) do run(c) end
    _utils.debug('mez', 'MezImmune for %s: %s (AAMezImmune=%s)', zone,
        _state.mez.immuneList ~= '' and _state.mez.immuneList or 'none', tostring(_state.mez.aaImmune))
end

-- Adds name to this zone's MezImmune list: the Info INI, state and alert list 4
-- (Bind_AddMezImmune, mac:8226-8263). Used by /addimmune and by AAMezImmune on a
-- CAST_IMMUNE mez result (mac:7551). Returns false if it was already listed.
function Mez.addImmuneName(name, cmd)
    local run = cmd or mq.cmd
    name = tostring(name or ''):match('^%s*(.-)%s*$')
    if name == '' then return false end
    if Mez.isImmuneName(name) then
        printf('\ay>> %s << already on Mez Immune List.', name)
        return false
    end
    local list = _state.mez.immuneList or ''
    list = list == '' and name or (list .. ',' .. name)
    _state.mez.immuneList = list
    local file = _state.session.infoFileName or ''
    local zone = _state.session.zoneName or ''
    if file ~= '' and zone ~= '' then
        run(string.format('/ini "%s" "%s" "MezImmune" "%s"', file, zone, list))
    end
    run(string.format('/squelch /alert add 4 "=%s"', name))
    printf('\ayMezImmune -> %s <- Adding to Mez Immune list.', name)
    return true
end

-- True for a mob a mez can't work on: on the zone's MezImmune list, found immune in
-- this fight, or above MezMaxLevel.
function Mez.cantMez(id, name, level)
    return Mez.isImmuneName(name) or Helpers.hasID(_state.mez.immuneIDs or '', id)
        or (tonumber(level) or 0) > _state.mez.maxLevel
end

-- Scan XTarget haters within MezRadius; populate mezArray, mobCount, mobAECount, aeClosest.
-- Port of Sub MezRadar (kissassist.mac:7190). Unlike the mac, mobAECount and aeClosest
-- leave out mobs a mez can't work on, so an AE mez isn't sung for those alone.
local function mezRadar()
    if _state.misc.dmz and not mq.TLO.Me.InInstance() then return end

    local radius = _state.mez.radius

    -- Total hater count (all XTarget haters)
    local mobCount   = mq.TLO.SpawnCount('xtarhater')() or 0
    local mobAECount = mq.TLO.SpawnCount('xtarhater radius ' .. radius)() or 0

    -- XTSlot non-auto-hater adds one to each count (mac:7199-7202)
    local xtSlot = _state.combat.xTSlot or 0
    if xtSlot > 0 then
        local xt = mq.TLO.Me.XTarget(xtSlot)
        if xt and (xt.ID() or 0) > 0 and (xt.TargetType() or '') ~= 'Auto Hater' then
            mobCount   = mobCount   + 1
            mobAECount = mobAECount + 1
        end
    end

    _state.mez.mobCount = mobCount
    local immune, closest = 0, 0

    -- Build mezArray from nearby haters not already tracked (mac:7203-7211)
    local arr = _state.arrays.mezArray
    if mobAECount > 0 then
        for i = 1, mobAECount do
            local sp = mq.TLO.NearestSpawn(i, 'xtarhater radius ' .. radius)
            if sp then
                local id = sp.ID() or 0
                if id > 0 then
                    if Mez.cantMez(id, sp.CleanName(), sp.Level()) then
                        immune = immune + 1
                    elseif closest == 0 then
                        closest = id  -- NearestSpawn: closest first (mac:7213)
                    end
                    -- Check if already in array
                    local found = false
                    for _, entry in ipairs(arr) do
                        if tostring(entry[1]) == tostring(id) then found = true; break end
                    end
                    if not found then
                        -- Add to first empty slot
                        for slot, entry in ipairs(arr) do
                            if entry[1] == 'NULL' then
                                -- not the timer of the mob that had this slot (mac:7250)
                                _state.timers['mezTimer' .. slot] = 0
                                entry[1] = tostring(id)  -- compared as strings elsewhere
                                entry[2] = sp.Level() or 0
                                entry[3] = sp.CleanName() or ''
                                _utils.debug('mez', 'mezRadar: adding %s (ID:%d)', entry[3], id)
                                break
                            end
                        end
                    end
                end
            end
        end
    end

    mobAECount = mobAECount - immune
    _state.mez.mobAECount = mobAECount
    _state.mez.aeClosest  = closest

    _utils.debug('mez', 'mezRadar: mobCount=%d mobAECount=%d aeClosest=%d',
        mobCount, mobAECount, _state.mez.aeClosest)
end

-- The mob the AE mez is cast on: a bard sings it on the target it has (mac:7450).
local function aeTarget(closestID)
    local tid = mq.TLO.Target.ID() or 0
    return (_state.session.iAmABard and tid ~= 0) and tid or closestID
end

-- True when the AE mez would also hit mobs that aren't fighting us, and pull them
-- (mac:7294-7297). A mob in an XTSlot that isn't Auto Hater is one of ours too.
local function aeHitsBystanders(closestID)
    local sp    = mq.TLO.Spawn('id ' .. aeTarget(closestID))
    local range = mq.TLO.Spell(_state.mez.aeSpell).AERange() or 0
    if range <= 0 then return false end
    local around = string.format('loc %.2f %.2f radius %d', sp.X() or 0, sp.Y() or 0, range)
    local all    = mq.TLO.SpawnCount('npc ' .. around)() or 0
    local ours   = mq.TLO.SpawnCount('npc xtarhater ' .. around)() or 0
    local xt     = mq.TLO.Me.XTarget(_state.combat.xTSlot or 0)
    if (xt.ID() or 0) > 0 and xt.TargetType() ~= 'Auto Hater' and xt.Type() ~= 'PC' then ours = ours + 1 end
    if ours >= all then return false end
    _utils.debug('mez', 'AE mez held: %d of %d mobs in range are not fighting us', all - ours, all)
    return true
end

-- True while the mob is in the extended target window.
local function onXTarget(mobID)
    for n = 1, _state.combat.xSlotTotal or 20 do
        if (mq.TLO.Me.XTarget(n).ID() or 0) == mobID then return true end
    end
    return false
end

-- AE mez cast dispatch. Port of Sub MezMobsAE (kissassist.mac:7440).
local function mezMobsAE(aeTargetID)
    local spell   = _state.mez.aeSpell
    _utils.debug('mez', 'mezMobsAE: spell="%s" targetID=%d', spell, aeTargetID)
    if spell == '' or spell == 'null' then return end

    local myClass = (mq.TLO.Me.Class.ShortName() or ''):upper()
    local isBard  = myClass == 'BRD'
    local isEnc   = myClass == 'ENC'

    if not isBard and not isEnc then return end

    local inBook = _utils.bookSlot(spell)
    local hasAA  = mq.TLO.Me.AltAbility(spell)()
    _utils.debug('mez', 'mezMobsAE: inBook=%s hasAA=%s', tostring(inBook), tostring(hasAA))
    if not hasAA and not inBook then
        printf('\ay[Mez] Invalid AEMezSpell "%s" - check spelling.', spell)
        return
    end

    if isBard then
        local tid = aeTarget(aeTargetID)
        if _state.terminate then return end
        _cast.castWhat(spell, tid, 'Mez', 0, 0)
        if _state.terminate then return end
        announce('y', 'MEZZING-> AE Mezzing Now - %s', spell)  -- mac:7452
        local dur = (mq.TLO.Spell(spell).Duration() and
                     mq.TLO.Spell(spell).Duration.TotalSeconds() or 0)
        _state.timers.mezAE = mq.gettime() + (dur > 0 and dur * 1000 or 30000)
    elseif isEnc then
        local wasChasing = _state.session.chaseAssist
        if wasChasing then
            _state.session.chaseAssist = false
            mq.cmd('/squelch /stick off')
            mq.cmd('/squelch /moveto off')
            mq.delay(3000, function() return not mq.TLO.Me.Moving() or _state.terminate end)
        end
        if _state.terminate then if wasChasing then _state.session.chaseAssist = true end; return end
        printf('\ay[Mez] AE Mezzing (Enc) -> %s', spell)
        -- Wait only for something that can become ready: an AA, or a spell already in a gem.
        -- An unmemmed book spell falls through so castWhat can mem it.
        local function aeReady()
            return mq.TLO.Me.SpellReady(spell)() or mq.TLO.Me.AltAbilityReady(spell)()
        end
        if hasAA or mq.TLO.Me.Gem(spell)() then
            local deadline = mq.gettime() + 5000
            while not aeReady() and not _state.terminate and mq.gettime() < deadline do mq.delay(200) end
            if not _state.terminate and not aeReady() then
                _state.timers.mezAE = mq.gettime() + 2000
                if wasChasing then _state.session.chaseAssist = true end
                return
            end
        end
        if _state.terminate then if wasChasing then _state.session.chaseAssist = true end; return end
        announce('y', 'Casting AE Mez-> %s', spell)  -- mac:7471
        local result = _cast.castWhat(spell, aeTargetID, 'Mez', 0, 0)

        -- SUCCESS/RESISTED/IMMUNE all count as "landed on the group" for AE purposes
        -- (mac:7472) — only a hard failure (fizzle/interrupt/etc) falls back to the
        -- short GemTimer-based retry instead of the full spell-duration cooldown.
        if result == 'CAST_SUCCESS' or result == 'CAST_RESISTED' or result == 'CAST_IMMUNE' then
            local dur = (mq.TLO.Spell(spell).Duration() and
                         mq.TLO.Spell(spell).Duration.TotalSeconds() or 0)
            _state.timers.mezAE = mq.gettime() + (dur > 0 and dur * 1000 or 30000)
            -- Reset all per-slot mez timers after AE (mac:7484-7486)
            for i = 1, 30 do _state.timers['mezTimer' .. i] = 0 end
            announce('g', 'AE MEZ Complete-> %s', spell)  -- mac:7477
        else
            announce('y', 'AE MEZ %s Failed -> %s', spell, tostring(result))  -- mac:7479
            _state.timers.mezAE = mq.gettime() + (mq.TLO.Me.GemTimer(spell)() or 0)  -- ms
        end
        if wasChasing then _state.session.chaseAssist = true end
    end
end

-- Seconds left on our mez on mobID, or 0 if it isn't mezzed with it. Targets
-- the mob and waits for its buffs (mac:7503-7506).
local function mezSecondsLeft(mobID, spell)
    if (mq.TLO.Target.ID() or 0) ~= mobID then
        mq.cmdf('/squelch /target id %d', mobID)
        mq.delay(2000, function()
            return (mq.TLO.Target.ID() or 0) == mobID and mq.TLO.Target.BuffsPopulated() or _state.terminate
        end)
    end
    if (mq.TLO.Target.ID() or 0) ~= mobID then return 0 end
    local mezName = mq.TLO.Target.Mezzed.Name()
    if not mezName or not Mez.sameSpell(mezName, spell) then return 0 end
    return mq.TLO.Target.BuffDuration(mezName).TotalSeconds() or 0
end

-- Rank-blind spell name compare (as Cast.sameSpell; kept here so the mez tests
-- don't need the cast module).
function Mez.sameSpell(a, b)
    local function base(n) return ((n or ''):gsub('%s+Rk%.%s*%w+$', '')):lower() end
    local x, y = base(a), base(b)
    return x ~= '' and x == y
end

-- Our mez still has more than 10% of its duration on the mob: set the slot
-- timer from what's left (85%) and report true (mac:7506-7512).
local function stillMezzed(mobID, slotIndex, spell, dur)
    local left = mezSecondsLeft(mobID, spell)
    if left <= dur * 0.10 then return false end
    _state.timers['mezTimer' .. slotIndex] = mq.gettime() + math.floor(left * 1000 * 85 / 100)
    MezList.share(mobID, left)
    _utils.debug('mez', 'mezMobs: ID:%d still mezzed, %ds left', mobID, left)
    return true
end

-- A bard's songs land on whatever is targeted, so they are stopped before a mezzed
-- mob is targeted (mac:7502 CastBardCheck, "Mob to mez was getting DOTed").
local function pauseSongs()
    if _state.session.iAmABard and _bard then _bard.pauseMedley() end
end

-- Off the mezzed mob first, then the songs again. Both do nothing if castWhat
-- already did them.
local function resumeSongs(mobID)
    if not _state.session.iAmABard then return end
    if _cast.bardOffMezTarget then _cast.bardOffMezTarget(mobID) end
    if _bard then _bard.resumeMedley() end
end

-- The check and cast of mezMobs. Attack is off and a bard's songs are stopped.
local function checkAndMez(mobID, slotIndex)
    local spell = _state.mez.spell
    -- MyDuration includes our focus effects and AAs (mac:7506, 7532, 7571).
    local dur = mq.TLO.Spell(spell).MyDuration.TotalSeconds() or 0
    if dur <= 0 then dur = 60 end

    -- Already mezzed with our mez: don't recast (mac:7505-7513).
    if stillMezzed(mobID, slotIndex, spell, dur) then
        setMezCount(slotIndex, mobID, 1)  -- mac:7509
        return
    end
    MezList.share(mobID, 0)  -- awake, or about to be

    if mq.TLO.Me.Invis() then mq.cmd('/makemevisible') end
    if _state.terminate then return end

    local mobName = (mq.TLO.Spawn('id ' .. tostring(mobID)).CleanName() or tostring(mobID))
    local reMez   = mezCount(slotIndex, mobID) >= 1
    announce('w', '%s-> %s <- ID:%d', reMez and 'ReMEZZING' or 'MEZZING', mobName, mobID)  -- mac:7514-7519

    -- Landed: JUST (RE)MEZZED; a necro doesn't announce it (mac:7527-7529, 7565-7567, 7592).
    local function landed()
        setMezCount(slotIndex, mobID, mezCount(slotIndex, mobID) + 1)
        if (mq.TLO.Me.Class.ShortName() or ''):upper() == 'NEC' then return end
        announce('g', '%s -> %s on %s:%d', reMez and 'JUST REMEZZED' or 'JUST MEZZED', spell, mobName, mobID)
    end

    -- Retry once on resist, mirroring MezMobs' CAST_RESISTED handling (mac:7533-7548).
    -- Only a landed cast (CAST_SUCCESS) arms the per-slot timer — a resisted-twice or
    -- otherwise-failed cast leaves the timer alone so the mob is retried next pass.
    for tryNum = 1, 2 do
        local result = _cast.castWhat(spell, mobID, 'Mez', 0, 0)
        if _state.terminate then return end

        if result == 'CAST_SUCCESS' then
            _state.timers['mezTimer' .. slotIndex] = mq.gettime() + math.floor(dur * 1000 * 90 / 100)
            MezList.share(mobID, dur)  -- the others hold their AEs (#444)
            landed()
            return
        elseif result == 'CAST_IMMUNE' then
            -- AddMezImmune (mac:8218-8223): skip this mob from now on
            local ids = _state.mez.immuneIDs or ''
            if not Helpers.hasID(ids, mobID) then
                _state.mez.immuneIDs = ids .. '|' .. tostring(mobID)
                announce('r', 'MEZ Immune -> %s <- ID:%d Skipping.', mobName, mobID)
            end
            -- AAMezImmune: remember the name for this zone (mac:7552)
            if _state.mez.aaImmune and mobName ~= tostring(mobID) then Mez.addImmuneName(mobName) end
            return
        end

        -- castWhat started the songs again; the check below targets the mob
        if result == 'CAST_RESISTED' then pauseSongs() end

        if result == 'CAST_RESISTED' and stillMezzed(mobID, slotIndex, spell, dur) then
            -- Reported resisted, but the mob has our mez: it landed
            landed()
            return
        elseif result == 'CAST_RESISTED' and tryNum < 2 then
            announce('y', 'MEZ Resisted -> %s <- ID:%d', mobName, mobID)  -- mac:7535
            -- Enchanter only, and not on an already-tashed target (mac:7521, 7537)
            if _state.mez.mezDebuffOnResist and _state.mez.mezDebuffSpell ~= ''
               and mq.TLO.Me.Class.ShortName() == 'ENC'
               and (mq.TLO.Target.Tashed.ID() or 0) == 0 then
                mq.delay(3000, function() return not mq.TLO.Me.SpellInCooldown() or _state.terminate end)
                if _state.terminate then return end
                if _cast.castWhat(_state.mez.mezDebuffSpell, mobID, 'MezDebuff', 0, 0) == 'CAST_SUCCESS' then
                    announce('y', 'MEZ Debuffed -> %s <- ID:%d', mobName, mobID)  -- mac:7543
                end
                mq.delay(3000, function() return not mq.TLO.Me.SpellInCooldown() or _state.terminate end)
                if _state.terminate then return end
            end
            -- loop retries
        else
            -- fizzle/interrupted/resisted-twice/cancelled — leave timer alone, retry next pass
            return
        end
    end
end

-- Port of Sub MezMobs (kissassist.mac:7491) — cast single mez on one mob.
local function mezMobs(mobID, slotIndex)
    _utils.debug('mez', 'mezMobs: checking %s on ID:%d', _state.mez.spell, mobID)

    -- Attack off and songs stopped before the mob is targeted, even just to read
    -- its mez: a hit or a song landing then wakes it (mac:7496-7502).
    if mq.TLO.Me.Combat() then
        mq.cmd('/attack off')
        mq.delay(2500, function() return not mq.TLO.Me.Combat() or _state.terminate end)
    end
    if _state.terminate then return end

    pauseSongs()
    checkAndMez(mobID, slotIndex)
    resumeSongs(mobID)
end

Mez._mezMobs   = mezMobs    -- for tests
Mez._mezMobsAE = mezMobsAE  -- for tests
Mez._mezRadar  = mezRadar   -- for tests

-- Core mez loop. Port of Sub MezCheck / DoMezStuff (kissassist.mac:8074 / 7256).
-- sentFrom: 'CheckForCombat' | 'Combat' | 'Combat1' | 'CombatCast' | 'CheckBeforeCombat'
function Mez.check(sentFrom)
    if _state.mez.on == 0 then _utils.debug('mez', 'Mez.check: skip MezOn=0'); return end
    if mq.TLO.Me.Hovering() then _utils.debug('mez', 'Mez.check: skip hovering'); return end
    if _state.misc.dmz and not mq.TLO.Me.InInstance() then _utils.debug('mez', 'Mez.check: skip dmz'); return end

    -- No combat target and MA is alive → nothing to mez around yet (mac:7271)
    local maSpawn = mq.TLO.Spawn('=' .. (_state.session.mainAssist or ''))
    local maID    = maSpawn and (maSpawn.ID() or 0) or 0
    local maAlive = maID > 0
    if _state.combat.myTargetID == 0 and maAlive
       and (maSpawn.Type() or ''):lower() ~= 'mercenary' then
        _utils.debug('mez', 'Mez.check: skip myTargetID=0 maAlive=%s maType=%s', tostring(maAlive), (maSpawn and maSpawn.Type() or 'nil'))
        return
    end

    _state.mez.broke = false
    _utils.debug('mez', 'Mez.check: enter sentFrom=%s', sentFrom)

    mezRadar()

    -- Return if mob count is below single-mez threshold (mac:7283-7287)
    if _state.mez.mobCount < _state.mez.singleCount and maAlive then
        _utils.debug('mez', 'Mez.check: skip mobCount=%d < singleCount=%d', _state.mez.mobCount, _state.mez.singleCount)
        _state.mez.mobDone = true
        return
    end

    local myClass = (mq.TLO.Me.Class.ShortName() or ''):upper()
    local canAE   = myClass == 'BRD' or myClass == 'ENC'

    -- AE mez: modes 1 (single+AE) or 3 (AE only), BRD/ENC only (mac:7290-7297)
    _utils.debug('mez', 'Mez.check: AE gate canAE=%s on=%d aeCount=%d mobAECount=%d timerOk=%s aeClosest=%d',
        tostring(canAE), _state.mez.on, _state.mez.aeCount or 0, _state.mez.mobAECount,
        tostring((_state.timers.mezAE or 0) < mq.gettime()), _state.mez.aeClosest)
    if canAE and (_state.mez.on == 1 or _state.mez.on == 3)
       and _state.mez.aeCount > 0
       and _state.mez.mobAECount >= _state.mez.aeCount
       and (_state.timers.mezAE or 0) < mq.gettime()
       and _state.mez.aeClosest > 0
       and not aeHitsBystanders(_state.mez.aeClosest) then
        mezMobsAE(_state.mez.aeClosest)
        -- Bard AE mez covers all targets; skip single-mez this pass.
        -- Single mez handles stragglers on the next tick via onMezBroke + per-slot timers.
        if myClass == 'BRD' then return end
    end

    -- Single mez: modes 1 or 2 only (mac:7411)
    if _state.mez.on ~= 1 and _state.mez.on ~= 2 then return end

    local spell = _state.mez.spell
    if spell == '' or spell == 'null' then return end

    -- Spell ready check (mac:7304-7313); bards skip this gate
    if not _state.session.iAmABard and not mq.TLO.Me.SpellReady(spell)() then return end

    local arr = _state.arrays.mezArray
    local mezzedOne = false
    for i = 1, math.min(#arr, 13) do
        if mezzedOne then break end
        local entry   = arr[i]
        local mobID   = entry[1]
        local mobLvl  = tonumber(entry[2]) or 0

        if mobID == 'NULL' or mobID == nil then goto continue_mez end

        local mob = mq.TLO.Spawn('id ' .. tostring(mobID))

        -- Dead or despawned (mac:7320-7323)
        if not mob or (mob.ID() or 0) == 0 or (mob.Type() or ''):lower() == 'corpse' then
            entry[1] = 'NULL'; entry[2] = 'NULL'; entry[3] = 'NULL'
            goto continue_mez
        end

        -- Not fighting us any more (charmed, memory blurred): a mez would wake up a fight
        -- with it (mac:7402)
        if mob.Type() == 'Pet' or not onXTarget(mob.ID()) then
            entry[1] = 'NULL'; entry[2] = 'NULL'; entry[3] = 'NULL'
            goto continue_mez
        end

        -- Out of mez radius (mac:7326-7329)
        if (mob.Distance() or 999) >= _state.mez.radius then
            entry[1] = 'NULL'; entry[2] = 'NULL'; entry[3] = 'NULL'
            goto continue_mez
        end

        -- MA's current target — let group kill it (mac:7332-7335)
        if (mob.ID() or 0) == _state.combat.myTargetID and maAlive then
            entry[1] = 'NULL'; entry[2] = 'NULL'; entry[3] = 'NULL'
            goto continue_mez
        end

        -- Skip first target when MA is a merc with no mytarget (mac:7338-7341)
        if (tonumber(_state.combat.aggroTargetID) or 0) ~= 0
           and _state.combat.myTargetID == 0 and maAlive
           and (maSpawn.Type() or ''):lower() == 'mercenary' then
            entry[1] = 'NULL'; entry[2] = 'NULL'; entry[3] = 'NULL'
            goto continue_mez
        end

        -- HP threshold — mob too low to bother re-mezzing (mac:7344-7347). With the MA
        -- gone the mac drops the floor to 1% so near-dead adds still get mezzed (mac:7279).
        local stopHPs = maAlive and _state.mez.stopHPs or 1
        if (mob.PctHPs() or 100) < stopHPs then
            entry[1] = 'NULL'; entry[2] = 'NULL'; entry[3] = 'NULL'
            goto continue_mez
        end

        -- Level range filter (mac:7350-7353)
        if mobLvl > _state.mez.maxLevel or (mobLvl > 0 and mobLvl < _state.mez.minLevel) then
            entry[1] = 'NULL'; entry[2] = 'NULL'; entry[3] = 'NULL'
            goto continue_mez
        end

        -- Line of sight (mac:7356-7358)
        if not mob.LineOfSight() then goto continue_mez end

        -- Giant body type — always immune (mac:7366-7368)
        if (mob.Body.Name() or '') == 'Giant' then goto continue_mez end

        -- On this zone's MezImmune list (mac:7372-7380). The mac broadcasts this
        -- once a minute per slot; here it's once a minute per mob.
        if Mez.isImmuneName(mob.CleanName()) then
            local seen = _state.mez.immuneNotified
            local now  = mq.gettime()
            if (seen[mobID] or 0) <= now then
                seen[mobID] = now + 60000
                announce('r', 'MEZ Immune Detected -> %s <- ID:%s', mob.CleanName() or '', tostring(mobID))
            end
            goto continue_mez
        end

        -- Runtime immune IDs (mac:7405-7408)
        local ids = _state.mez.immuneIDs or ''
        if Helpers.hasID(ids, mobID) then
            entry[1] = 'NULL'; entry[2] = 'NULL'; entry[3] = 'NULL'
            goto continue_mez
        end

        -- Mana check (mac:7387-7389)
        local manaCost = mq.TLO.Spell(spell).Mana() or 0
        if (mq.TLO.Me.CurrentMana() or 0) < manaCost then goto continue_mez end

        -- Per-slot cooldown timer (mac:7392-7394)
        local timerKey = 'mezTimer' .. i
        if (_state.timers[timerKey] or 0) > mq.gettime() then goto continue_mez end

        -- Stop mezzing last mob when MA is a merc/pet (they won't attack a mezzed mob) (mac:7397-7399)
        if _state.mez.mobCount <= 1 and maAlive then
            local maType = (maSpawn.Type() or ''):lower()
            if maType == 'mercenary' or maType == 'pet' then goto continue_mez end
        end

        -- Cast single mez (mac:7419); set flag so the loop exits after one cast.
        mezMobs(tonumber(mobID) or 0, i)
        _state.mez.mobDone = true
        mezzedOne = true

        ::continue_mez::
    end

    _utils.debug('mez', 'Mez.check: leave')
end

-- Port of Sub AECheck (kissassist.mac:12473) — simplified for mez AE threshold gate.
function Mez.aeCheck()
    if _state.mez.on ~= 1 and _state.mez.on ~= 3 then return end  -- 2 = single mez only
    if (mq.TLO.Target.Type() or ''):lower() == 'corpse' then return end
    if (tonumber(_state.combat.aggroTargetID) or 0) == 0 then return end

    if _state.mez.aeSpell == '' or _state.mez.aeCount <= 0
       or (_state.timers.mezAE or 0) >= mq.gettime() then return end

    -- Only mobs a mez can work on count, and the closest of those is the target.
    local search = 'npc xtarhater targetable los radius ' .. _state.mez.radius
    local count, closest = 0, 0
    for i = 1, mq.TLO.SpawnCount(search)() or 0 do
        local sp = mq.TLO.NearestSpawn(i, search)
        local id = sp.ID() or 0
        if id > 0 and not Mez.cantMez(id, sp.CleanName(), sp.Level()) then
            count = count + 1
            if closest == 0 then closest = id end
        end
    end
    if count >= _state.mez.aeCount and not aeHitsBystanders(closest) then mezMobsAE(closest) end
end

-- Port of Sub BreakMez (kissassist.mac:2123) — pettank roles only.
function Mez.breakMez()
    local spell = _state.mez.petBreakSpell
    if spell == '' or spell == 'null' then return end

    local tID = _state.combat.myTargetID
    if tID == 0 then tID = mq.TLO.Target.ID() or 0 end
    if tID == 0 then return end

    _utils.debug('mez', 'Mez.breakMez: breaking mez on ID:%d with %s', tID, spell)
    printf('\aw[Mez] Breaking mez on %s (ID:%d) with %s',
        mq.TLO.Spawn('id ' .. tID).CleanName() or '?', tID, spell)
    _cast.castWhat(spell, tID, 'BreakMez', 0, 0)
end

return Mez
