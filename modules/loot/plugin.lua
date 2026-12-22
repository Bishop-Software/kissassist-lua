-- modules/loot/plugin.lua — builds a loot provider for a looter that is an MQ
-- plugin, loaded with /plugin and switched on and off by slash commands.
-- Same interface as lua_script.lua.
local mq = require('mq')

local Plugin = {}

-- opts: name, desc, plugin (DLL name without .dll), resume and pause (commands to send)
function Plugin.new(opts)
    local p = { name = opts.name, desc = opts.desc }

    function p.isInstalled()
        local dir = mq.TLO.MacroQuest.Path('plugins')()
        if not dir or dir == '' then return false end
        local f = io.open(dir .. '/' .. opts.plugin .. '.dll', 'rb')
        if not f then return false end
        f:close()
        return true
    end

    function p.isRunning()
        local pl = mq.TLO.Plugin(opts.plugin)
        return pl ~= nil and pl.IsLoaded() == true
    end

    function p.start()  mq.cmd('/squelch /plugin ' .. opts.plugin .. ' load') end
    function p.stop()   mq.cmd('/squelch /plugin ' .. opts.plugin .. ' unload') end
    function p.resume() mq.cmd(opts.resume) end
    function p.pause()  mq.cmd(opts.pause) end

    return p
end

return Plugin
