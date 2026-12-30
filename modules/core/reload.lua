-- reload.lua — apply the loaded config to a running session (#470), so an import needs
-- no restart. Runs every module's loadSettings() in the startup order (init.lua), then
-- the role setup, as a fresh start would. What the player set up live stays: the camp,
-- the movement mode, the chase target, the role and main assist, a pause, a pull hold.
--
-- Call it from the main loop, out of a fight: it waits, and some loaders mem spells.
local mq     = require('mq')
local Config = require('modules.core.config')

local Reload = {}

-- { module, function }, in the order init.lua loads them: later ones override fields
-- that earlier ones set. A new loadSettings() goes in here too (test_reload checks).
Reload.STEPS = {
    { 'modules.core.cond', 'load' },
    { 'modules.misc', 'loadSettings' },          { 'modules.misc', 'setupRez' },
    { 'modules.cast', 'loadSettings' },          { 'modules.healing', 'loadSettings' },
    { 'modules.movement', 'loadSettings' },      { 'modules.movement.avoid', 'loadSettings' },
    { 'modules.movement.campfire', 'loadSettings' }, { 'modules.control.comms', 'loadSettings' },
    { 'modules.buffs', 'loadSettings' },         { 'modules.pet', 'loadSettings' },
    { 'modules.bard', 'loadSettings' },          { 'modules.pull', 'loadSettings' },
    { 'modules.loot', 'loadSettings', Config },  { 'modules.cc.mez', 'loadSettings' },
    { 'modules.cc.debuff', 'loadSettings' },     { 'modules.cc.charm', 'loadSettings' },
    { 'modules.merc', 'loadSettings' },          { 'modules.combat', 'loadSettings' },
    { 'modules.control.pause', 'loadSettings', Config }, { 'modules.afk', 'loadSettings' },
    { 'modules.pull.groupwatch', 'loadSettings' }, { 'modules.control.binds', 'loadSettings' },
}

-- Timers kept per list row: the rows may be other spells now.
local function clearRowTimers(s)
    for _, row in pairs(s.buffs.slotTimers) do
        for j in pairs(row) do row[j] = 0 end
    end
    s.combat.slotTimers     = {}
    s.debuff.timers         = {}
    s.debuff.lists          = {}
    s.timers.gomSpellTimers = {}
end

local function load(s)
    local Bard, Cast, Loot, Roles = require('modules.bard'), require('modules.cast'),
        require('modules.loot'), require('modules.roles')
    if s.session.iAmABard then  -- doBardStuff starts the right set again
        Bard.endMed()
        Bard.stopMedley()
        s.bard.twisting, s.bard.dpsTwisting = false, false
    end

    local gem, gemLW = s.cast.miscGem, s.cast.miscGemLW
    for _, step in ipairs(Reload.STEPS) do require(step[1])[step[2]](step[3]) end
    Cast.rememberMiscGems(gem, gemLW)
    clearRowTimers(s)
    require('modules.ui.healing').clearText()
    require('modules.ui.pull').clearText()
    s.pull.mapSet = false  -- draw the map circles again: the radii may differ
    local with = Config.get('General', 'LootWith', 'lootly')
    if not Loot.setProvider(with) then
        printf('\ar[KissAssist] LootWith=%s is not a known looter; keeping %s.\aw Known: %s',
            tostring(with), tostring(Loot.providerKey()), Loot.providerNames())
    end

    -- Before the live movement mode is put back: a hunter's setup goes by the config's
    -- ReturnToCamp, and turns it off.
    Roles.saveBaseline(true)
    Roles.checkRoles(0)
    if s.combat.useMQ2Melee and (s.session.paused or s.dps.paused) then
        mq.cmd('/squelch /melee off')  -- loading turned it on
    end
end

-- Returns true, or false and the error. After an error the settings are part old, part
-- new: the caller (configio.lua) loads the old config again.
function Reload.run(s)
    local mv, ses = s.movement, s.session
    local camp, chase, who, mode, hold = mv.returnToCamp, ses.chaseAssist, mv.whoToChase, mv.chaseOnValue, s.pull.hold
    local ok, err = xpcall(function() load(s) end, debug.traceback)
    mv.returnToCamp, ses.chaseAssist, mv.whoToChase = camp, chase, who
    if chase then mv.chaseOnValue = mode end
    if hold then s.pull.hold = true end  -- pulling doesn't start again by itself
    return ok, err
end

return Reload
