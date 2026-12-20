-- modules/loot/mq2lootmanager.lua — MQ2LootManager, an Advanced Loot plugin
-- that follows EQ's own Always Need/Greed and Never settings. It loads
-- unpaused and has no TLO for its pause state, so the bridge's "send the
-- setting again after a (re)load" covers it. Commands from its source:
-- /lootmanager pause on|off.
return require('modules.loot.plugin').new({
    name   = 'MQ2LootManager',
    desc   = "Plugin: follows EQ's own Advanced Loot settings (Always Need/Greed, Never). Does nothing as master looter or with Auto Loot All.",
    plugin = 'MQ2LootManager',
    resume = '/squelch /lootmanager pause off',
    pause  = '/squelch /lootmanager pause on',
})
