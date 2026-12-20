-- modules/loot/lootly.lua — Lootly (lua/lootly), an Advanced Loot script (#391).
-- Lootly itself is not changed: only its existing interface is used
-- (/lua run lootly, /lootly on|off). It exits at startup when MQ2DanNet isn't
-- loaded, which the bridge handles by not starting it again.
return require('modules.loot.lua_script').new({
    name   = 'Lootly',
    desc   = 'Lua script (lua/lootly): loots through the Advanced Loot window by its own loot file. Needs MQ2DanNet.',
    script = 'lootly',
    resume = '/squelch /lootly on',
    pause  = '/squelch /lootly off',
})
