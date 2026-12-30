-- tests/unit/test_mac_commands.lua
-- [General] MacCommands (#455): off by default, so only /kactl is registered and
-- no aliases are written. 1 registers the mac's commands and syncs its aliases.
local M = {}

function M.run(TH, MockMQ)
    TH.setSuite('test_mac_commands')
    local saved = {
        aliases = package.loaded['modules.control.aliases'],
        binds   = package.loaded['modules.control.binds'],
        control = package.loaded['modules.control'],
        bind    = MockMQ.bind,
    }

    local function start(value)
        MockMQ.reset()
        local bound, syncs = {}, 0
        MockMQ.bind = function(cmd, fn) bound[cmd] = fn end
        package.loaded['modules.control.aliases'] = {
            sync = function() syncs = syncs + 1; return 0, 0 end,
        }
        package.loaded['modules.control']       = nil
        package.loaded['modules.control.binds'] = nil
        package.loaded['modules.core.state']    = nil
        local state = require('modules.core.state')
        package.loaded['modules.core.state']    = nil
        local config = {
            get = function(_, key, default)
                if key == 'MacCommands' and value ~= nil then return value end
                return default
            end,
            set = function() end, save = function() end,
        }
        require('modules.control').init(state, config, nil)
        require('modules.control.binds').register(state, {}, {}, {}, config, nil)
        local count = 0
        for _ in pairs(bound) do count = count + 1 end
        return bound, count, syncs, state
    end

    for _, value in ipairs({ 'missing', '0' }) do
        local bound, count, syncs, state = start(value ~= 'missing' and value or nil)
        TH.assert_not_nil(bound['/kactl'], value .. ': /kactl is registered')
        TH.assert_eq(count, 1, value .. ': no other command is')
        TH.assert_eq(syncs, 0, value .. ': aliases left alone')
        TH.assert_false(state.session.macCommands, value .. ': state says off')
    end

    local bound, count, syncs, state = start('1')
    TH.assert_not_nil(bound['/kactl'], 'on: /kactl is registered')
    TH.assert_not_nil(bound['/burn'], 'on: /burn is registered')
    TH.assert_not_nil(bound['/togglevariable'], 'on: /togglevariable is registered')
    TH.assert_eq(count, 31, 'on: the 30 mac commands and /kactl')
    TH.assert_eq(syncs, 1, 'on: aliases synced once')
    TH.assert_true(state.session.macCommands, 'on: state says on')

    MockMQ.bind = saved.bind
    package.loaded['modules.control.aliases'] = saved.aliases
    package.loaded['modules.control.binds']   = saved.binds
    package.loaded['modules.control']         = saved.control
    MockMQ.reset()
end

return M
