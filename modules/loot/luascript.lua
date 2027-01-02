-- modules/loot/luascript.lua — builds a loot provider for a looter that is a
-- Lua script under lua/<script> and is switched on and off by slash commands.
--
-- A provider is the table modules/loot.lua drives:
--   name          display name for messages
--   desc          one line for the GUI's Loot tab
--   isInstalled() the looter can be started
--   isRunning()   the looter is running now
--   start()       start it (sent at most once per LootOn turn-on)
--   stop()        stop it (only a looter kissassist started, on a LootWith switch)
--   resume()      let it loot
--   pause()       stop it looting without stopping it
local mq = require('mq')

local LuaScript = {}

-- opts: name, desc, script (folder under lua/), resume and pause (commands to send)
function LuaScript.new(opts)
    local p = { name = opts.name, desc = opts.desc }

    function p.isInstalled()
        local dir = mq.luaDir
        if not dir then return false end
        local f = io.open(dir .. '/' .. opts.script .. '/init.lua', 'r')
        if not f then return false end
        f:close()
        return true
    end

    -- A paused script counts: it is still there to be resumed (YALM's pause).
    function p.isRunning()
        local s = mq.TLO.Lua.Script(opts.script)
        local status = s and s.Status()
        return status == 'RUNNING' or status == 'PAUSED'
    end

    function p.start()  mq.cmd('/lua run ' .. opts.script) end
    function p.stop()   mq.cmd('/lua stop ' .. opts.script) end
    function p.resume() mq.cmd(opts.resume) end
    function p.pause()  mq.cmd(opts.pause) end

    return p
end

return LuaScript
