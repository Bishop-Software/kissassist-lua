-- tests/run_tests.lua
-- KissAssist unit test runner.
-- Invoke with: /lua run kissassist-lua/tests/run_tests
--
-- Unit tests run with a programmable mock injected into package.loaded['mq'],
-- so the modules under test get the mock instead of the real MacroQuest mq module.
-- After each test file the real mq is restored.

-- MQ2Lua only searches this script's own folder and lua/, so add the repo root.
local root = debug.getinfo(1, 'S').source:match('^@(.*)[/\\]tests[/\\][^/\\]*$')
if root then package.path = root .. '/?.lua;' .. package.path end

local standalone = false
local mq
do
    local ok, loaded = pcall(require, 'mq')
    if ok then
        mq = loaded
    else
        standalone = true
        mq = require('tests.mock_mq')
        package.loaded['mq'] = mq
    end
end

-- Stand-ins for the globals MacroQuest's Lua runtime provides (standalone only).
if standalone then
    -- MQ's printf ends the line itself and turns \a codes into colors: \ag, \a-g, \a#RRGGBB.
    rawset(_G, 'printf', function(fmt, ...)
        local line = string.format(fmt, ...)
        line = line:gsub('\a#%x%x%x%x%x%x', ''):gsub('\a%-?%a', '')
        io.write(line, '\n')
    end)
    if rawget(_G, 'bit32') == nil then rawset(_G, 'bit32', require('bit')) end
end

local MockMQ = require('tests.mock_mq')
local TH     = require('tests.test_helpers')

-- Clear module cache entries before a test that needs a fresh require.
local function clearCache(names)
    for _, n in ipairs(names) do TH.unload(n) end
end

-- Unit test descriptors.
-- useMock:      inject MockMQ into package.loaded['mq'] before requiring the test file.
-- clearModules: modules to evict from package.loaded so they re-require with the mock.
--               The files in a module's folder go with it (modules.cast -> modules.cast.*).
local unitTests = {
    {
        name         = 'test_state',
        path         = 'tests.unit.test_state',
        useMock      = false,
        clearModules = {},
    },
    {
        name         = 'test_utils',
        path         = 'tests.unit.test_utils',
        useMock      = false,
        clearModules = {},
    },
    {
        name         = 'test_cast_rank',
        path         = 'tests.unit.test_cast_rank',
        useMock      = true,
        clearModules = { 'modules.core.utils' },
    },
    {
        name         = 'test_buffs_parse',
        path         = 'tests.unit.test_buffs_parse',
        useMock      = true,
        clearModules = { 'modules.buffs' },
    },
    {
        name         = 'test_weave',
        path         = 'tests.unit.test_weave',
        useMock      = true,
        clearModules = { 'modules.combat.settings', 'modules.cast', 'modules.core.config', 'modules.core.utils' },
    },
    {
        name         = 'test_mash',
        path         = 'tests.unit.test_mash',
        useMock      = true,
        clearModules = { 'modules.cast', 'modules.core.config', 'modules.core.utils' },
    },
    {
        name         = 'test_helpers',
        path         = 'tests.unit.test_helpers_module',
        useMock      = false,
        clearModules = { 'modules.core.helpers' },
    },
    {
        name         = 'test_cond',
        path         = 'tests.unit.test_cond',
        useMock      = true,
        clearModules = { 'modules.core.cond', 'modules.core.config' },
    },
    {
        name         = 'test_config_args',
        path         = 'tests.unit.test_config_args',
        useMock      = true,
        clearModules = { 'modules.core.config' },
    },
    {
        name         = 'test_config_cond',
        path         = 'tests.unit.test_config_cond',
        useMock      = true,
        clearModules = { 'modules.core.config' },
    },
    {
        name         = 'test_config_burn',
        path         = 'tests.unit.test_config_burn',
        useMock      = true,
        clearModules = { 'modules.core.config' },
    },
    {
        name         = 'test_charm',
        path         = 'tests.unit.test_charm',
        useMock      = true,
        clearModules = { 'modules.cc.charm', 'modules.core.config' },
    },
    {
        name         = 'test_buffs',
        path         = 'tests.unit.test_buffs',
        useMock      = false,
        clearModules = {},
    },
    {
        name         = 'test_healing_rez',
        path         = 'tests.unit.test_healing_rez',
        useMock      = true,
        clearModules = { 'modules.healing', 'modules.core.config' },
    },
    {
        name         = 'test_healing_tap',
        path         = 'tests.unit.test_healing_tap',
        useMock      = true,
        clearModules = { 'modules.healing', 'modules.core.config', 'modules.cast' },
    },
    {
        name         = 'test_debuff_attack',
        path         = 'tests.unit.test_debuff_attack',
        useMock      = true,
        clearModules = { 'modules.cc.debuff', 'modules.core.config' },
    },
    {
        name         = 'test_healing_xtar',
        path         = 'tests.unit.test_healing_xtar',
        useMock      = true,
        clearModules = { 'modules.healing', 'modules.core.config' },
    },
    {
        name         = 'test_healing_pet',
        path         = 'tests.unit.test_healing_pet',
        useMock      = true,
        clearModules = { 'modules.healing', 'modules.core.config' },
    },
    {
        name         = 'test_healing_med',
        path         = 'tests.unit.test_healing_med',
        useMock      = true,
        clearModules = { 'modules.healing', 'modules.core.config' },
    },
    {
        name         = 'test_bard_med',
        path         = 'tests.unit.test_bard_med',
        useMock      = true,
        clearModules = { 'modules.healing', 'modules.bard', 'modules.core.config' },
    },
    {
        name         = 'test_tank_combat',
        path         = 'tests.unit.test_tank_combat',
        useMock      = true,
        clearModules = { 'modules.buffs', 'modules.core.config', 'modules.combat',
                         'modules.combat.settings', 'modules.combat.util', 'modules.combat.abilities',
                         'modules.combat.radar', 'modules.combat.targeting', 'modules.combat.fight' },
    },
    {
        name         = 'test_targeting',
        path         = 'tests.unit.test_targeting',
        useMock      = true,
        clearModules = { 'modules.core.config', 'modules.combat.util', 'modules.combat.radar',
                         'modules.combat.targeting' },
    },
    {
        name         = 'test_fight',
        path         = 'tests.unit.test_fight',
        useMock      = true,
        clearModules = { 'modules.core.config', 'modules.combat.util', 'modules.combat.abilities',
                         'modules.combat.fight' },
    },
    {
        name         = 'test_check_buffs',
        path         = 'tests.unit.test_check_buffs',
        useMock      = true,
        clearModules = { 'modules.core.config', 'modules.buffs' },
    },
    {
        name         = 'test_pet',
        path         = 'tests.unit.test_pet',
        useMock      = true,
        clearModules = { 'modules.core.config', 'modules.core.cond', 'modules.pet' },
    },
    {
        name         = 'test_mez_check',
        path         = 'tests.unit.test_mez_check',
        useMock      = true,
        clearModules = { 'modules.core.config', 'modules.cc.mezlist', 'modules.cc.mez' },
    },
    {
        name         = 'test_adds_and_start',
        path         = 'tests.unit.test_adds_and_start',
        useMock      = true,
        clearModules = { 'modules.combat', 'modules.combat.util', 'modules.movement.avoid' },
    },
    {
        name         = 'test_pull_approach',
        path         = 'tests.unit.test_pull_approach',
        useMock      = true,
        clearModules = { 'modules.pull.util', 'modules.pull.execute', 'modules.movement.avoid' },
    },
    {
        name         = 'test_chase',
        path         = 'tests.unit.test_chase',
        useMock      = true,
        clearModules = { 'modules.core.config', 'modules.movement', 'modules.movement.avoid' },
    },
    {
        name         = 'test_buff_requests',
        path         = 'tests.unit.test_buff_requests',
        useMock      = true,
        clearModules = { 'modules.core.config', 'modules.buffs' },
    },
    {
        name         = 'test_casting',
        path         = 'tests.unit.test_casting',
        useMock      = true,
        clearModules = { 'modules.core.config', 'modules.control.events', 'modules.movement.avoid', 'modules.cast' },
    },
    {
        name         = 'test_window',
        path         = 'tests.unit.test_window',
        useMock      = true,
        clearModules = {},  -- loads its own copy of every module and puts the old ones back
    },
    {
        name         = 'test_group_pet_buffs',
        path         = 'tests.unit.test_group_pet_buffs',
        useMock      = true,
        clearModules = { 'modules.buffs', 'modules.core.config' },
    },
    {
        name         = 'test_rebuff_after_death',
        path         = 'tests.unit.test_rebuff_after_death',
        useMock      = true,
        clearModules = { 'modules.buffs', 'modules.core.config', 'modules.control.comms', 'modules.control.events' },
    },
    {
        name         = 'test_rebuff_worn_off',
        path         = 'tests.unit.test_rebuff_worn_off',
        useMock      = true,
        clearModules = { 'modules.buffs', 'modules.core.config', 'modules.control.comms', 'modules.control.events' },
    },
    {
        name         = 'test_memmyspells_bard',
        path         = 'tests.unit.test_memmyspells_bard',
        useMock      = true,
        clearModules = { 'modules.control.binds' },
    },
    {
        name         = 'test_mq2melee',
        path         = 'tests.unit.test_mq2melee',
        useMock      = true,
        clearModules = { 'modules.control.binds', 'modules.combat.settings' },
    },
    {
        name         = 'test_healing_pet_med',
        path         = 'tests.unit.test_healing_pet_med',
        useMock      = true,
        clearModules = { 'modules.healing', 'modules.core.config' },
    },
    {
        name         = 'test_healing_ooc_rez',
        path         = 'tests.unit.test_healing_ooc_rez',
        useMock      = true,
        clearModules = { 'modules.healing', 'modules.core.config' },
    },
    {
        name         = 'test_healing_cures',
        path         = 'tests.unit.test_healing_cures',
        useMock      = true,
        clearModules = { 'modules.healing', 'modules.core.config' },
    },
    {
        name         = 'test_healing_group_rez',
        path         = 'tests.unit.test_healing_group_rez',
        useMock      = true,
        clearModules = { 'modules.healing', 'modules.core.config' },
    },
    {
        name         = 'test_healing_corpses',
        path         = 'tests.unit.test_healing_corpses',
        useMock      = true,
        clearModules = { 'modules.healing', 'modules.core.config' },
    },
    {
        name         = 'test_pull_ranged_swap',
        path         = 'tests.unit.test_pull_ranged_swap',
        useMock      = true,
        clearModules = { 'modules.pull.execute', 'modules.pull.util' },
    },
    {
        name         = 'test_pull_hold',
        path         = 'tests.unit.test_pull_hold',
        useMock      = true,
        clearModules = { 'modules.pull', 'modules.pull.util', 'modules.pull.settings',
                         'modules.pull.arc', 'modules.pull.roles', 'modules.pull.holds',
                         'modules.pull.validate', 'modules.pull.search', 'modules.pull.execute', 'modules.core.config' },
    },
    {
        name         = 'test_comms_announce',
        path         = 'tests.unit.test_comms_announce',
        useMock      = true,
        clearModules = { 'modules.control.comms' },
    },
    {
        name         = 'test_comms_server',
        path         = 'tests.unit.test_comms_server',
        useMock      = true,
        clearModules = { 'modules.control.comms', 'modules.control.events' },
    },
    {
        name         = 'test_beg_cures_actors',
        path         = 'tests.unit.test_beg_cures_actors',
        useMock      = true,
        clearModules = { 'modules.control.comms', 'modules.control.events', 'modules.healing', 'modules.core.config' },
    },
    {
        name         = 'test_merc',
        path         = 'tests.unit.test_merc',
        useMock      = true,
        clearModules = { 'modules.merc', 'modules.core.config' },
    },
    {
        name         = 'test_bard_aa_ready',
        path         = 'tests.unit.test_bard_aa_ready',
        useMock      = true,
        clearModules = { 'modules.cast', 'modules.core.config' },
    },
    {
        name         = 'test_cast_disc_fired',
        path         = 'tests.unit.test_cast_disc_fired',
        useMock      = true,
        clearModules = { 'modules.cast', 'modules.core.config' },
    },
    {
        name         = 'test_bard_burn',
        path         = 'tests.unit.test_bard_burn',
        useMock      = true,
        clearModules = { 'modules.bard', 'modules.cast', 'modules.core.config' },
    },
    {
        name         = 'test_bard_mez',
        path         = 'tests.unit.test_bard_mez',
        useMock      = true,
        clearModules = { 'modules.cast', 'modules.cc.mez', 'modules.core.config' },
    },
    {
        name         = 'test_bard_pause_medley',
        path         = 'tests.unit.test_bard_pause_medley',
        useMock      = true,
        clearModules = { 'modules.bard', 'modules.core.config' },
    },
    {
        name         = 'test_dps_rotation',
        path         = 'tests.unit.test_dps_rotation',
        useMock      = true,
        clearModules = { 'modules.cast', 'modules.core.config', 'modules.core.state', 'modules.combat.settings' },
    },
    {
        name         = 'test_dps_immune',
        path         = 'tests.unit.test_dps_immune',
        useMock      = true,
        clearModules = { 'modules.cast', 'modules.core.config' },
    },
    {
        name         = 'test_pull_aggro',
        path         = 'tests.unit.test_pull_aggro',
        useMock      = true,
        clearModules = { 'modules.core.utils', 'modules.core.config' },
    },
    {
        name         = 'test_pull_arc',
        path         = 'tests.unit.test_pull_arc',
        useMock      = true,
        clearModules = { 'modules.pull', 'modules.pull.util', 'modules.pull.settings',
                         'modules.pull.arc', 'modules.pull.roles', 'modules.pull.holds',
                         'modules.pull.validate', 'modules.pull.search', 'modules.pull.execute', 'modules.core.config' },
    },
    {
        name         = 'test_pull_ready',
        path         = 'tests.unit.test_pull_ready',
        useMock      = true,
        clearModules = { 'modules.pull', 'modules.pull.util', 'modules.pull.settings',
                         'modules.pull.arc', 'modules.pull.roles', 'modules.pull.holds',
                         'modules.pull.validate', 'modules.pull.search', 'modules.pull.execute', 'modules.core.config' },
    },
    {
        name         = 'test_pull_wait',
        path         = 'tests.unit.test_pull_wait',
        useMock      = true,
        clearModules = { 'modules.pull', 'modules.pull.util', 'modules.pull.settings',
                         'modules.pull.arc', 'modules.pull.roles', 'modules.pull.holds',
                         'modules.pull.validate', 'modules.pull.search', 'modules.pull.execute', 'modules.core.config' },
    },
    {
        name         = 'test_pull_range',
        path         = 'tests.unit.test_pull_range',
        useMock      = true,
        clearModules = { 'modules.pull', 'modules.pull.util', 'modules.pull.settings',
                         'modules.pull.arc', 'modules.pull.roles', 'modules.pull.holds',
                         'modules.pull.validate', 'modules.pull.search', 'modules.pull.execute', 'modules.core.config' },
    },
    {
        name         = 'test_pull_ignore',
        path         = 'tests.unit.test_pull_ignore',
        useMock      = true,
        clearModules = { 'modules.pull', 'modules.pull.util', 'modules.pull.settings',
                         'modules.pull.arc', 'modules.pull.roles', 'modules.pull.holds',
                         'modules.pull.validate', 'modules.pull.search', 'modules.pull.execute', 'modules.core.config' },
    },
    {
        name         = 'test_pull_map',
        path         = 'tests.unit.test_pull_map',
        useMock      = true,
        clearModules = { 'modules.pull', 'modules.pull.util', 'modules.pull.settings',
                         'modules.pull.arc', 'modules.pull.roles', 'modules.pull.holds',
                         'modules.pull.validate', 'modules.pull.search', 'modules.pull.execute', 'modules.core.config' },
    },
    {
        name         = 'test_pull_ranking',
        path         = 'tests.unit.test_pull_ranking',
        useMock      = true,
        clearModules = { 'modules.pull', 'modules.pull.util', 'modules.pull.settings',
                         'modules.pull.arc', 'modules.pull.roles', 'modules.pull.holds',
                         'modules.pull.validate', 'modules.pull.search', 'modules.pull.execute', 'modules.core.config' },
    },
    {
        name         = 'test_pull_move',
        path         = 'tests.unit.test_pull_move',
        useMock      = true,
        clearModules = { 'modules.pull', 'modules.pull.util', 'modules.pull.settings',
                         'modules.pull.arc', 'modules.pull.roles', 'modules.pull.holds',
                         'modules.pull.validate', 'modules.pull.search', 'modules.pull.execute', 'modules.core.config' },
    },
    {
        name         = 'test_pull_level',
        path         = 'tests.unit.test_pull_level',
        useMock      = true,
        clearModules = { 'modules.pull', 'modules.pull.util', 'modules.pull.settings',
                         'modules.pull.arc', 'modules.pull.roles', 'modules.pull.holds',
                         'modules.pull.validate', 'modules.pull.search', 'modules.pull.execute', 'modules.core.config' },
    },
    {
        name         = 'test_pull_pause',
        path         = 'tests.unit.test_pull_pause',
        useMock      = true,
        clearModules = { 'modules.pull', 'modules.pull.util', 'modules.pull.settings',
                         'modules.pull.arc', 'modules.pull.roles', 'modules.pull.holds',
                         'modules.pull.validate', 'modules.pull.search', 'modules.pull.execute', 'modules.core.config' },
    },
    {
        name         = 'test_pull_role',
        path         = 'tests.unit.test_pull_role',
        useMock      = true,
        clearModules = { 'modules.pull', 'modules.pull.util', 'modules.pull.settings',
                         'modules.pull.arc', 'modules.pull.roles', 'modules.pull.holds',
                         'modules.pull.validate', 'modules.pull.search', 'modules.pull.execute', 'modules.core.config' },
    },
    {
        name         = 'test_pull_chain',
        path         = 'tests.unit.test_pull_chain',
        useMock      = true,
        clearModules = { 'modules.pull', 'modules.pull.util', 'modules.pull.settings',
                         'modules.pull.arc', 'modules.pull.roles', 'modules.pull.holds',
                         'modules.pull.validate', 'modules.pull.search', 'modules.pull.execute', 'modules.core.config' },
    },
    {
        name         = 'test_pull_search',
        path         = 'tests.unit.test_pull_search',
        useMock      = true,
        clearModules = { 'modules.pull', 'modules.pull.util', 'modules.pull.settings',
                         'modules.pull.arc', 'modules.pull.roles', 'modules.pull.holds',
                         'modules.pull.validate', 'modules.pull.search', 'modules.pull.execute', 'modules.core.config' },
    },
    {
        name         = 'test_pull_wait_for_mob',
        path         = 'tests.unit.test_pull_wait_for_mob',
        useMock      = true,
        clearModules = { 'modules.pull', 'modules.pull.util', 'modules.pull.settings',
                         'modules.pull.arc', 'modules.pull.roles', 'modules.pull.holds',
                         'modules.pull.validate', 'modules.pull.search', 'modules.pull.execute', 'modules.core.config' },
    },
    {
        name         = 'test_pull_target_range',
        path         = 'tests.unit.test_pull_target_range',
        useMock      = true,
        clearModules = { 'modules.pull', 'modules.pull.util', 'modules.pull.settings',
                         'modules.pull.arc', 'modules.pull.roles', 'modules.pull.holds',
                         'modules.pull.validate', 'modules.pull.search', 'modules.pull.execute', 'modules.core.config' },
    },
    {
        name         = 'test_pull_on_return',
        path         = 'tests.unit.test_pull_on_return',
        useMock      = true,
        clearModules = { 'modules.pull', 'modules.pull.util', 'modules.pull.settings',
                         'modules.pull.arc', 'modules.pull.roles', 'modules.pull.holds',
                         'modules.pull.validate', 'modules.pull.search', 'modules.pull.execute', 'modules.core.config' },
    },
    {
        name         = 'test_pull_locs',
        path         = 'tests.unit.test_pull_locs',
        useMock      = true,
        clearModules = { 'modules.pull', 'modules.pull.util', 'modules.pull.settings',
                         'modules.pull.arc', 'modules.pull.roles', 'modules.pull.holds',
                         'modules.pull.validate', 'modules.pull.search', 'modules.pull.execute', 'modules.core.config' },
    },
    {
        name         = 'test_pull_hunter_role',
        path         = 'tests.unit.test_pull_hunter_role',
        useMock      = true,
        clearModules = { 'modules.pull', 'modules.pull.util', 'modules.pull.settings',
                         'modules.pull.arc', 'modules.pull.roles', 'modules.pull.holds',
                         'modules.pull.validate', 'modules.pull.search', 'modules.pull.execute', 'modules.core.config' },
    },
    {
        name         = 'test_pull_puller_role',
        path         = 'tests.unit.test_pull_puller_role',
        useMock      = true,
        clearModules = { 'modules.pull', 'modules.pull.util', 'modules.pull.settings',
                         'modules.pull.arc', 'modules.pull.roles', 'modules.pull.holds',
                         'modules.pull.validate', 'modules.pull.search', 'modules.pull.execute', 'modules.movement', 'modules.core.config' },
    },
    {
        name         = 'test_afk_camp_on_death',
        path         = 'tests.unit.test_afk_camp_on_death',
        useMock      = true,
        clearModules = { 'modules.afk' },
    },
    {
        name         = 'test_config_scan_ini',
        path         = 'tests.unit.test_config_scan_ini',
        useMock      = true,
        clearModules = { 'modules.core.config' },
    },
    {
        name         = 'test_camp_toggle',
        path         = 'tests.unit.test_camp_toggle',
        useMock      = true,
        clearModules = { 'modules.control.binds', 'modules.control.comms', 'modules.core.config', 'modules.control', 'modules.control.tlo' },
    },
    {
        name         = 'test_comms_chat_relay',
        path         = 'tests.unit.test_comms_chat_relay',
        useMock      = true,
        clearModules = { 'modules.control.comms', 'modules.core.config' },
    },
    {
        name         = 'test_groupwatch',
        path         = 'tests.unit.test_groupwatch',
        useMock      = true,
        clearModules = { 'modules.pull.groupwatch', 'modules.core.config' },
    },
    {
        name         = 'test_aliases',
        path         = 'tests.unit.test_aliases',
        useMock      = true,
        clearModules = { 'modules.control.aliases' },
    },
    {
        name         = 'test_startup',
        path         = 'tests.unit.test_startup',
        useMock      = true,
        clearModules = { 'modules.control.startup', 'modules.core.config', 'modules.core.utils' },
    },
    {
        name         = 'test_misc',
        path         = 'tests.unit.test_misc',
        useMock      = true,
        clearModules = { 'modules.misc', 'modules.core.config' },
    },
    {
        name         = 'test_roles',
        path         = 'tests.unit.test_roles',
        useMock      = true,
        clearModules = { 'modules.roles', 'modules.core.config' },
    },
    {
        name         = 'test_mezlist',
        path         = 'tests.unit.test_mezlist',
        useMock      = true,
        clearModules = { 'modules.cc.mezlist', 'modules.cc.mez', 'modules.combat.abilities',
                         'modules.combat.util', 'modules.core.config' },
    },
    {
        name         = 'test_mez_immune',
        path         = 'tests.unit.test_mez_immune',
        useMock      = true,
        clearModules = { 'modules.cc.mez', 'modules.core.config' },
    },
    {
        name         = 'test_mez_announce',
        path         = 'tests.unit.test_mez_announce',
        useMock      = true,
        clearModules = { 'modules.cc.mez', 'modules.core.config' },
    },
    {
        name         = 'test_stuck_gems',
        path         = 'tests.unit.test_stuck_gems',
        useMock      = true,
        clearModules = { 'modules.cast', 'modules.core.config', 'modules.core.utils' },
    },
    {
        name         = 'test_gap14_small',
        path         = 'tests.unit.test_gap14_small',
        useMock      = true,
        clearModules = { 'modules.cast', 'modules.combat.abilities', 'modules.combat.util',
                         'modules.core.config', 'modules.core.utils' },
    },
    {
        name         = 'test_campfire',
        path         = 'tests.unit.test_campfire',
        useMock      = true,
        clearModules = { 'modules.movement.campfire', 'modules.core.config' },
    },
    {
        name         = 'test_gothit',
        path         = 'tests.unit.test_gothit',
        useMock      = true,
        clearModules = { 'modules.movement.gothit' },
    },
    {
        name         = 'test_cantsee',
        path         = 'tests.unit.test_cantsee',
        useMock      = true,
        clearModules = { 'modules.movement.cantsee' },
    },
    {
        name         = 'test_pause',
        path         = 'tests.unit.test_pause',
        useMock      = true,
        clearModules = { 'modules.control.pause' },
    },
    {
        name         = 'test_tlo',
        path         = 'tests.unit.test_tlo',
        useMock      = true,
        clearModules = { 'modules.control.tlo' },
    },
    {
        name         = 'test_status_layout',
        path         = 'tests.unit.test_status_layout',
        useMock      = true,
        clearModules = { 'modules.ui.status' },
    },
    {
        name         = 'test_heals_mode_ui',
        path         = 'tests.unit.test_heals_mode_ui',
        useMock      = true,
        clearModules = { 'modules.ui.healing' },
    },
    {
        name         = 'test_pull_retry',
        path         = 'tests.unit.test_pull_retry',
        useMock      = true,
        clearModules = { 'modules.pull.execute', 'modules.pull.util' },
    },
    {
        name         = 'test_control',
        path         = 'tests.unit.test_control',
        useMock      = true,
        clearModules = { 'modules.control', 'modules.control.binds', 'modules.core.state' },
    },
    {
        name         = 'test_kactl',
        path         = 'tests.unit.test_kactl',
        useMock      = true,
        clearModules = { 'modules.control', 'modules.control.binds', 'modules.control.tlo' },
    },
    {
        name         = 'test_commands',
        path         = 'tests.unit.test_commands',
        useMock      = true,
        clearModules = { 'modules.control', 'modules.control.binds', 'modules.core.state', 'modules.roles' },
    },
    {
        name         = 'test_mac_commands',
        path         = 'tests.unit.test_mac_commands',
        useMock      = true,
        clearModules = { 'modules.control', 'modules.control.binds', 'modules.core.state' },
    },
    {
        name         = 'test_assist_retarget',
        path         = 'tests.unit.test_assist_retarget',
        useMock      = true,
        clearModules = { 'modules.combat.util', 'modules.combat.radar', 'modules.combat.targeting' },
    },
    {
        name         = 'test_forced_target',
        path         = 'tests.unit.test_forced_target',
        useMock      = true,
        clearModules = { 'modules.movement', 'modules.core.config', 'modules.combat.settings', 'modules.combat.util', 'modules.combat.abilities',
                         'modules.combat.radar', 'modules.combat.targeting', 'modules.combat.fight' },
    },
    {
        name         = 'test_hold',
        path         = 'tests.unit.test_hold',
        useMock      = true,
        clearModules = { 'modules.movement', 'modules.core.config', 'modules.cast' },
    },
    {
        name         = 'test_walk_to_gone_mob',
        path         = 'tests.unit.test_walk_to_gone_mob',
        useMock      = true,
        clearModules = { 'modules.movement', 'modules.movement.avoid', 'modules.core.config' },
    },
    {
        name         = 'test_camp_off_walk',
        path         = 'tests.unit.test_camp_off_walk',
        useMock      = true,
        clearModules = { 'modules.movement', 'modules.core.config' },
    },
    {
        name         = 'test_camp_cleared_walk',
        path         = 'tests.unit.test_camp_cleared_walk',
        useMock      = true,
        clearModules = { 'modules.movement', 'modules.core.config', 'modules.control.events' },
    },
    {
        name         = 'test_loot_lootly',
        path         = 'tests.unit.test_loot_lootly',
        useMock      = true,
        clearModules = { 'modules.loot', 'modules.loot.lootly', 'modules.loot.luascript',
                         'modules.loot.mq2lootmanager', 'modules.loot.plugin', 'modules.loot.yalm',
                         'modules.core.config', 'modules.combat',
                         'modules.combat.settings', 'modules.combat.util', 'modules.combat.abilities',
                         'modules.combat.radar', 'modules.combat.targeting', 'modules.combat.fight' },
    },
    {
        name         = 'test_recorder',
        path         = 'tests.unit.test_recorder',
        useMock      = true,
        clearModules = { 'modules.core.recorder', 'modules.core.utils' },
    },
    {
        name         = 'test_avoid',
        path         = 'tests.unit.test_avoid',
        useMock      = true,
        clearModules = { 'modules.movement.avoid', 'modules.core.config', 'modules.core.utils', 'modules.control' },
    },
    {
        name         = 'test_spawnmaster',
        path         = 'tests.unit.test_spawnmaster',
        useMock      = true,
        clearModules = { 'modules.combat.settings', 'modules.core.config', 'modules.core.utils', 'modules.control' },
    },
    {
        name         = 'test_migrate_ini',
        path         = 'tests.unit.test_migrate_ini',
        useMock      = true,
        clearModules = { 'modules.core.config' },
    },
    {
        name         = 'test_clear_dead',
        path         = 'tests.unit.test_clear_dead',
        useMock      = true,
        clearModules = { 'modules.combat', 'modules.combat.settings', 'modules.combat.util', 'modules.combat.abilities',
                         'modules.combat.radar', 'modules.combat.targeting', 'modules.combat.fight',
                         'modules.core.state', 'modules.core.config' },
    },
    {
        name         = 'test_named_burn',
        path         = 'tests.unit.test_named_burn',
        useMock      = true,
        clearModules = { 'modules.combat', 'modules.combat.settings', 'modules.combat.util', 'modules.combat.abilities',
                         'modules.combat.radar', 'modules.combat.targeting', 'modules.combat.fight',
                         'modules.core.state', 'modules.core.config' },
    },
    {
        name         = 'test_abilities',
        path         = 'tests.unit.test_abilities',
        useMock      = true,
        clearModules = { 'modules.combat.abilities', 'modules.combat.util', 'modules.core.config' },
    },
    {
        name         = 'test_dps_gates',
        path         = 'tests.unit.test_dps_gates',
        useMock      = true,
        clearModules = { 'modules.cast', 'modules.core.config' },
    },
    {
        name         = 'test_files',
        path         = 'tests.unit.test_files',
        useMock      = true,
        clearModules = { 'modules.core.files', 'modules.core.config' },
    },
    {
        name         = 'test_configio',
        path         = 'tests.unit.test_configio',
        useMock      = true,
        clearModules = { 'modules.core.config', 'modules.core.configio' },
    },
    {
        name         = 'test_spell_ranks',
        path         = 'tests.unit.test_spell_ranks',
        useMock      = true,
        clearModules = { 'modules.core.utils', 'modules.core.config', 'modules.buffs', 'modules.pet', 'modules.roles' },
    },
    {
        name         = 'test_event_args',
        path         = 'tests.unit.test_event_args',
        useMock      = true,
        clearModules = { 'modules.control.events' },
    },
    {
        name         = 'test_saved_note',
        path         = 'tests.unit.test_saved_note',
        useMock      = true,
        clearModules = { 'modules.core.config', 'modules.core.state', 'modules.control', 'modules.ui.helpers', 'modules.ui.combat' },
    },
    {
        name         = 'test_ui_import',
        path         = 'tests.unit.test_ui_import',
        useMock      = true,
        clearModules = { 'modules.core.config', 'modules.core.configio', 'modules.control', 'modules.ui.helpers', 'modules.ui.import' },
    },
    {
        name         = 'test_info',
        path         = 'tests.unit.test_info',
        useMock      = true,
        clearModules = { 'modules.control', 'modules.control.info', 'modules.ui.info', 'modules.core.config', 'modules.core.utils' },
    },
    {
        name         = 'test_ui_charm_posse',
        path         = 'tests.unit.test_ui_charm_posse',
        useMock      = true,
        clearModules = { 'modules.control', 'modules.ui.cc', 'modules.ui.settings', 'modules.ui.helpers', 'modules.ui.zonelists' },
    },
    {
        name         = 'test_ui_api',
        path         = 'tests.unit.test_ui_api',
        useMock      = true,
        clearModules = { 'modules.control', 'modules.core.config' },
    },
    {
        name         = 'test_load_settings',
        path         = 'tests.unit.test_load_settings',
        useMock      = true,
        clearModules = {},
    },
    {
        name         = 'test_reload',
        path         = 'tests.unit.test_reload',
        useMock      = true,
        clearModules = {},
    },
    {
        name         = 'test_module_paths',
        path         = 'tests.unit.test_module_paths',
        clearModules = {},
    },
}

printf('\n\aw[TEST]\ax Starting KissAssist unit test suite...\n')

for _, t in ipairs(unitTests) do
    -- Inject mock before any module re-requires happen.
    if t.useMock then
        package.loaded['mq'] = MockMQ
        MockMQ.reset()
    end

    -- Evict stale cached modules so they re-require fresh with the mock.
    clearCache(t.clearModules)

    -- Evict the test file itself so it re-evaluates each run (useful when
    -- run_tests is invoked multiple times in the same session).
    package.loaded[t.path] = nil

    TH.setSuite(t.name)
    local pBefore, fBefore = TH.passFail()

    local ok, err = pcall(function()
        require(t.path).run(TH, MockMQ)
    end)

    if not ok then
        TH.recordError(t.name, tostring(err))
    end

    -- Per-file summary line.
    local pAfter, fAfter = TH.passFail()
    local nPass = pAfter  - pBefore
    local nFail = fAfter  - fBefore
    local total = nPass + nFail
    if nFail == 0 then
        printf('\ag[PASS]\ax %-26s %d/%d', t.name, nPass, total)
    else
        printf('\ar[FAIL]\ax %-26s %d/%d', t.name, nPass, total)
    end

    -- Restore real mq after each mock test.
    if t.useMock then
        package.loaded['mq'] = mq
    end
end

TH.printSummary()

if standalone then
    local _, failures = TH.passFail()
    if failures > 0 then
        os.exit(1)
    end
end
