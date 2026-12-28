-- tests/unit/test_spawnmaster.lua
-- UseSpawnMaster (#345): MQ2SpawnMaster.ini names go on alert list 5.
local T = {}

function T.run(TH, MockMQ)
    local Settings = require('modules.combat.settings')
    local Control  = require('modules.control')
    local ini, state

    local function read(section, key)
        local s = ini[section]
        if not s then return nil end
        if key then return s[key] end
        return s.keys
    end
    local function setup(short, long)
        MockMQ.reset()
        MockMQ.set('TLO.Zone.ShortName', short)
        MockMQ.set('TLO.Zone.Name', long)
        MockMQ.set('TLO.Ini', function(_, section, key)
            return function() return read(section, key) end
        end)
    end
    local function alerts()
        local out = {}
        for _, c in ipairs(MockMQ.calls()) do if c:find('/alert', 1, true) then out[#out + 1] = c end end
        return table.concat(out, '; ')
    end

    ini = {
        crushbone = { keys = 'Spawn1|Sound1|spawn2|Spawn3|Spawn4|', Spawn1 = 'Emperor Crush', Sound1 = 'ding.wav',
                      spawn2 = ' Ambassador DVinn ', Spawn3 = 'emperor crush', Spawn4 = '' },
        ['Greater Faydark'] = { keys = 'Spawn1|', Spawn1 = 'Trumpy' },
    }

    -- Reading the names
    local names = Settings.spawnMasterNames(read, 'crushbone', 'Crushbone')
    TH.assert_eq(table.concat(names, ','), 'Emperor Crush,Ambassador DVinn', 'names: Spawn keys only, trimmed, no repeats or blanks')
    names = Settings.spawnMasterNames(read, 'gfaydark', 'Greater Faydark')
    TH.assert_eq(table.concat(names, ','), 'Trumpy', 'names: long-name section when there is no short one')
    TH.assert_eq(#Settings.spawnMasterNames(read, 'nowhere', 'Nowhere'), 0, 'names: none for an unlisted zone')

    -- Off: nothing is touched
    setup('crushbone', 'Crushbone')
    state = { session = { spawnMasterWanted = false, useSpawnMaster = false } }
    Settings.loadSpawnMaster(state)
    TH.assert_eq(alerts(), '', 'off: alert list 5 left alone')

    -- On, with names
    state.session.spawnMasterWanted = true
    Settings.loadSpawnMaster(state)
    TH.assert_eq(alerts(), '/squelch /alert clear 5; /squelch /alert add 5 "Emperor Crush"; '
        .. '/squelch /alert add 5 "Ambassador DVinn"', 'on: list cleared, then filled')
    TH.assert_true(state.session.useSpawnMaster, 'on: the named check uses the list')

    -- A zone without names: normal check there, back on in the next zone
    setup('nowhere', 'Nowhere')
    Settings.loadSpawnMaster(state)
    TH.assert_eq(alerts(), '/squelch /alert clear 5', "no names: the last zone's are cleared")
    TH.assert_false(state.session.useSpawnMaster, 'no names: normal named check')
    setup('crushbone', 'Crushbone')
    Settings.loadSpawnMaster(state)
    TH.assert_true(state.session.useSpawnMaster, 'next zone with names: on again')

    -- /kactl set UseSpawnMaster
    state.movement = {}
    Control.init(state, { set = function() end, save = function() end })
    Control.set('UseSpawnMaster', 'off')
    TH.assert_false(state.session.useSpawnMaster, 'set off: normal named check')
    TH.assert_false(state.session.spawnMasterWanted, 'set off: stays off after zoning')
    setup('crushbone', 'Crushbone')
    Control.set('UseSpawnMaster', 'on')
    TH.assert_true(state.session.useSpawnMaster, 'set on: loads and uses the list')
    setup('nowhere', 'Nowhere')
    Control.set('UseSpawnMaster', 'on')
    TH.assert_false(state.session.useSpawnMaster, 'set on in a zone without names: normal check')
    TH.assert_true(state.session.spawnMasterWanted, 'and kept for the next zone')
end

return T
