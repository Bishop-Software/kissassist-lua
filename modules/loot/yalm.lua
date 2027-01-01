-- modules/loot/yalm.lua — YALM (lua/yalm), an Advanced Loot script by fuddles.
-- YALM itself is not changed. It has no pause command, so MacroQuest pauses the
-- script: /lua pause --on|--off sets the state (without a flag it toggles).
return require('modules.loot.luascript').new({
    name   = 'YALM',
    desc   = 'Lua script (lua/yalm): loots through the Advanced Loot window by its own rules. Run it once by hand first. Loads MQ2DanNet and unloads MQ2AutoLoot.',
    script = 'yalm',
    resume = '/squelch /lua pause --off yalm',
    pause  = '/squelch /lua pause --on yalm',
})
