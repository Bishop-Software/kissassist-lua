-- tests/unit/test_bard_burn.lua
-- A burn plays the bard's burn set until the fight ends or the burn is turned off
-- (#438). The real Bard and Cast.doBurn run against a small stand-in for MQ2Medley,
-- which clears its queue when it loads a set, as the plugin does.
---@diagnostic disable: duplicate-set-field
local M = {}

function M.run(TH, MockMQ)
    TH.setSuite('test_bard_burn')
    local eq = TH.assert_eq

    local Bard = require('modules.bard')
    local Cast = require('modules.cast')
    local Config = require('modules.core.config')
    local utils = { debug = function() end }

    local set, active, queue, loads   -- the stand-in's state
    local s
    local realCmd, realCmdf = MockMQ.cmd, MockMQ.cmdf
    local realCastWhat, realFind = Cast.castWhat, Config.findMQCharIni
    local realComms = package.loaded['modules.control.comms']
    package.loaded['modules.control.comms'] = { announce = function() end }
    Config.findMQCharIni = function() return nil, nil end

    local function reset(burnSongs)
        MockMQ.reset()
        set, active, queue, loads = '', false, {}, {}
        MockMQ.set('TLO.Plugin', function() return function() return true end end)
        MockMQ.set('TLO.Medley.Active', function() return active end)
        MockMQ.set('TLO.Medley.Medley', function() return set end)
        MockMQ.set('TLO.Me.BardSongPlaying', false)
        MockMQ.set('TLO.Me.Casting.ID', 0)
        MockMQ.set('TLO.Me.Invis', false)
        MockMQ.set('TLO.Me.Hovering', false)
        s = {
            session  = { iAmABard = true, paused = false },
            combat   = { combatStart = false, burnOn = true, burnActive = false, burnArray = { 'Epic|Mob', 'Dance|Me' },
                         myTargetID = 50, aggroTargetID = '' },
            bard     = {}, heal = {}, cast = {}, movement = {}, timers = {}, debug = {},
        }
        Bard.init(s, utils)
        Cast.init(s, utils)
        Cast.setBard(Bard)
        local b = s.bard
        b.twistOn, b.meleeTwistOn, b.twistHold = true, 1, false
        b.oocMedley, b.meleeMedley, b.burnMedley = 'ooc', 'melee', 'burn'
        b.twisting, b.dpsTwisting = false, false
        b.burnSongs = burnSongs or { { name = 'Burn Song' } }
    end

    local function tick() Bard.doBardStuff() end
    local function engage() s.combat.combatStart = true; tick() end
    -- What combatReset does to the flags at the end of a fight.
    local function fightEnds()
        s.combat.combatStart, s.combat.burnActive, s.bard.dpsTwisting = false, false, false
    end
    local function loaded() return table.concat(loads, ',') end

    local ok, err = pcall(function()
        MockMQ.cmd = function(line)
            realCmd(line)
            local arg = line:match('^/medley (.+)$')
            if arg == 'stop' then active = false
            elseif arg == 'start' then active = true
            elseif arg and arg:find('^queue ') then queue[#queue + 1] = arg:match('"(.-)"')
            elseif arg then set, active, queue, loads[#loads + 1] = arg, true, {}, arg end
        end
        MockMQ.cmdf = function(fmt, ...) MockMQ.cmd(string.format(fmt, ...)) end
        Cast.castWhat = function(name) return Bard.queueCast(name) end

        -- ── A burn in a fight ─────────────────────────────────────────────────────
        reset()
        tick()
        engage()
        eq(loaded(), 'ooc,melee', 'fight: the melee set')
        Cast.doBurn()
        eq(set, 'burn', 'burn: the burn set')
        tick(); tick()
        eq(loaded(), 'ooc,melee,burn', 'burn: started once')
        eq(table.concat(queue, ','), 'Epic,Dance', 'burn: its AAs and items are still queued')
        Cast.doBurn()
        eq(loaded(), 'ooc,melee,burn', 'a second burn in the fight: the set keeps playing')

        fightEnds(); tick()
        eq(set, 'ooc', 'fight over: the OOC set')
        engage()
        eq(set, 'melee', 'next fight without a burn: the melee set')

        -- ── Straight into the next fight, and burn turned off ─────────────────────
        reset()
        engage(); Cast.doBurn(); fightEnds(); engage()
        eq(loaded(), 'melee,burn,melee', 'next mob straight away: back to the melee set')
        Cast.doBurn()
        s.combat.burnActive = false  -- /kactl burn off
        tick(); tick()
        eq(loaded(), 'melee,burn,melee,burn,melee', 'burn turned off in the fight: back to the melee set, once')

        -- ── When the set stays as it is ───────────────────────────────────────────
        reset({})
        engage(); Cast.doBurn(); tick()
        eq(loaded(), 'melee', 'no burn songs: the melee set stays on')
        eq(#queue, 2, 'no burn songs: the burn is still cast')

        reset()
        s.bard.meleeTwistOn = 0
        tick(); s.combat.combatStart = true; Cast.doBurn(); tick()
        eq(loaded(), 'ooc', 'melee medley off: no burn set')

        reset()
        tick(); Cast.doBurn(); tick()
        eq(loaded(), 'ooc', 'burn called before the fight: the OOC set stays on')
        engage()
        eq(set, 'burn', 'then the burn set once the fight starts')

        reset()
        engage()
        MockMQ.cmd('/medley other')  -- the Bard tab's button
        tick()
        eq(set, 'other', 'a set started by hand in a fight stays on')

        reset()
        engage(); s.combat.burnOn = false
        Cast.doBurn()
        eq(set, 'melee', 'Burn is off: no burn set')

        reset()
        engage()
        MockMQ.set('TLO.Me.Invis', true)
        Cast.doBurn()
        eq(active, false, 'invisible: no songs')

        -- ── Not a bard ────────────────────────────────────────────────────────────
        reset()
        s.session.iAmABard = false
        s.combat.combatStart = true
        Cast.doBurn()
        eq(loaded(), '', 'not a bard: no medley')
    end)
    MockMQ.cmd, MockMQ.cmdf = realCmd, realCmdf
    Cast.castWhat, Config.findMQCharIni = realCastWhat, realFind
    package.loaded['modules.control.comms'] = realComms
    Cast.setBard(nil)
    if not ok then error(err, 0) end
end

return M
