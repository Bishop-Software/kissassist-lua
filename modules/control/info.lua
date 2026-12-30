-- modules/control/info.lua
-- The text of /kactl check's summary, /kactl info aggro and /kactl info zone (#378).
-- Each builder returns a list of lines with MQ color codes: the commands print them,
-- and Config > Info (modules/ui/info.lua) shows the same lines.
local mq    = require('mq')
local Utils = require('modules.core.utils')

local Info = {}

-- Config summary (Bind_KissCheck, mac:11464). The name check is Config.scanIni.
function Info.config(s)
    return {
        string.format('Role: \at%-12s\aw  MA: \at%-20s\aw  AssistAt: \at%d%%',
            s.session.role, s.session.mainAssist, s.session.assistAt),
        string.format('IAmMA: \at%-5s\aw  IAmBard: \at%s', tostring(s.session.iAmMA), tostring(s.session.iAmABard)),
        string.format('HealsOn: \at%-2s\aw  CuresOn: \at%-2s\aw  BuffsOn: \at%s',
            tostring(s.heal.healsOn), tostring(s.heal.curesOn), tostring(s.buffs.buffsOn)),
        string.format('DPSOn:   \at%-5s\aw  MeleeOn: \at%s',
            s.combat.dpsOn and (s.combat.dpsOnOoc and '2' or '1') or '0', tostring(s.combat.meleeOn)),
        string.format('PetOn:   \at%-5s\aw  LootOn:  \at%s', tostring(s.pet.on), tostring(s.loot.on)),
        string.format('Camp: \at%.1f, %.1f\aw  ReturnToCamp: \at%s',
            s.movement.campY, s.movement.campX, tostring(s.movement.returnToCamp)),
        string.format('Chase: \at%-5s\aw  ChaseTarget: \at%s',
            tostring(s.session.chaseAssist), s.movement.whoToChase),
        string.format('INI: \at%s', s.session.iniFileName),
    }
end

-- 'a gnoll (ID 12, 35 away)', or 'none'.
local function spawnText(id)
    id = tonumber(id) or 0
    if id == 0 then return 'none' end
    local sp = mq.TLO.Spawn('id ' .. id)
    if (sp.ID() or 0) == 0 then return string.format('gone (ID %d)', id) end
    return string.format('%s (ID %d, %d away)', sp.CleanName() or '?', id, sp.Distance() or 0)
end

-- Main assist, targets and the XTarget slots in use.
function Info.aggro(s)
    local c = s.combat
    local ma = s.session.mainAssist or ''
    local maID = ma ~= '' and mq.TLO.Spawn('=' .. ma).ID() or 0
    local lines = {
        string.format('Main assist: \at%s\aw  I am MA: \at%s', ma == '' and 'none' or maID > 0 and spawnText(maID) or ma .. ' (not here)',
            tostring(s.session.iAmMA)),
        string.format('Group main assist: \at%s', spawnText(mq.TLO.Group.MainAssist.ID())),
        string.format('Group assist target: \at%s', spawnText(mq.TLO.Me.GroupAssistTarget.ID())),
        string.format('My target: \at%s', spawnText(c.myTargetID)),
        string.format('Assist XTarget slots: \at%d, %d', c.xTSlot or 0, c.xTSlot2 or 0),
    }
    local used = 0
    for i = 1, c.xSlotTotal or 0 do
        local id = mq.TLO.Me.XTarget(i).ID() or 0
        if id > 0 then
            used = used + 1
            lines[#lines + 1] = string.format('XTarget %d: \at%s', i, spawnText(id))
        end
    end
    if used == 0 then lines[#lines + 1] = 'XTarget: \atempty' end
    return lines
end

-- This zone's section of KissAssist_Info.ini: its lists and no-pull areas.
function Info.zone(s)
    local function list(key, raw)
        return string.format('%s (%d): \at%s', key, #Utils.splitList(raw), (raw or '') ~= '' and raw or 'null')
    end
    local areas = {}
    for _, raw in ipairs(s.pull.pullLocsRaw or {}) do
        if raw ~= '' and raw:lower() ~= 'null' then areas[#areas + 1] = raw end
    end
    return {
        string.format('%s - (%s)', mq.TLO.Zone.Name() or '', mq.TLO.Zone.ShortName() or ''),
        string.format('Section: \at%s\aw in \at%s', s.session.zoneName, s.session.infoFileName),
        list('MobsToPull', s.pull.mobsToPullRaw),
        string.format('  Pull first: \at%s\aw  Pull Ranking: \at%s', s.pull.mobsToPullFirst,
            s.pull.ranking and 'on' or 'off'),
        list('MobsToIgnore', s.pull.mobsToIgnore),
        list('MobsToBurn', s.combat.burnListRaw),
        list('AvoidMobs', s.avoid.listRaw),
        list('MezImmune', s.mez.immuneList),
        list('CharmImmune', s.charm.immuneList),
        string.format('No-pull areas (%d): \at%s', #areas, #areas > 0 and table.concat(areas, '  ') or 'none'),
    }
end

-- Print a titled block of lines to chat.
function Info.print(title, lines)
    printf('----------- %s -----------', title)
    for _, line in ipairs(lines) do printf('%s', line) end
    printf('-----------------------------------------------')
end

return Info
