-- restart.lua: started by init.lua when kissassist has to start again (#198, after a
-- config import). Waits until the old run has ended, then starts it with the same
-- arguments; MQ refuses a second copy while the first is still running.
local mq = require('mq')
local ConfigIO = require('modules.core.configio')

local SCRIPT = 'kissassist-lua'

local function running()
    local status = tostring(mq.TLO.Lua.Script(SCRIPT).Status() or ''):upper()
    return status == 'RUNNING' or status == 'STARTING' or status == 'PAUSED'
end

mq.delay(15000, function() return not running() end)
if running() then
    printf('\arKissAssist did not stop, so it was not restarted.\aw Use \at/lua stop %s\aw, then start it again.', SCRIPT)
    return
end
mq.cmd(ConfigIO.runLine(SCRIPT, { ... }))
