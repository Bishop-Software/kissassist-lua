-- Route to the test runner when invoked as: /lua run kissassist-lua test
local args = {...}
if args[1] == 'test' then
    local ok, err = pcall(require, 'tests.run_tests')
    if not ok then
        -- The release zip has no tests/ (#471); any other error is a real one
        if not tostring(err):find("module 'tests.run_tests' not found", 1, true) then error(err, 0) end
        printf('\ayThe tests are not in the release zip. Run them from a git checkout of kissassist-lua.')
    end
    return
end

local mq     = require('mq')
local Helpers = require('modules.core.helpers')
local Recorder = require('modules.core.recorder')
Recorder.install(mq)  -- before anything sends a command
local State  = require('modules.core.state')
local Utils  = require('modules.core.utils')
local Config = require('modules.core.config')
local Events = require('modules.control.events')
local Binds  = require('modules.control.binds')
local Cast   = require('modules.cast')
local Combat = require('modules.combat')
local Heal     = require('modules.healing')
local Buffs    = require('modules.buffs')
local Pet      = require('modules.pet')
local Bard     = require('modules.bard')
local Avoid    = require('modules.movement.avoid')
local Movement = require('modules.movement')
local Pull     = require('modules.pull')
local Loot     = require('modules.loot')
local Comms    = require('modules.control.comms')
local Cond     = require('modules.core.cond')
local Mez      = require('modules.cc.mez')
local MezList  = require('modules.cc.mezlist')
local Debuff   = require('modules.cc.debuff')
local Charm    = require('modules.cc.charm')
local Afk      = require('modules.afk')
local Merc     = require('modules.merc')
local GroupWatch = require('modules.pull.groupwatch')
local Startup  = require('modules.control.startup')
local Misc     = require('modules.misc')
local Roles    = require('modules.roles')
local Campfire = require('modules.movement.campfire')
local GotHit   = require('modules.movement.gothit')
local CantSee  = require('modules.movement.cantsee')
local UI       = require('modules.ui')
local Pause    = require('modules.control.pause')
local Tlo      = require('modules.control.tlo')
local Control  = require('modules.control')

local VERSION = Config.VERSION

-- Wire Utils debug flags to State.debug before any other output
Utils.init(State)

-- Parse CLI args first so debug flags are active for the rest of startup
Config.parseArgs(State, args)

printf('\agKissAssist \aw%s starting... Role: \at%s', VERSION, State.session.role)

-- Mirrors Sub AssignMainAssist (kissassist.mac): tank roles are their own MA.
-- Must run before Config.load so mainAssist is set when Combat.init reads it.
do
    local TANK_ROLES = {tank=true, pullertank=true, pettank=true, pullerpettank=true,
                        hunter=true, hunterpettank=true}  -- hunter is its own MA too (mac:8739)
    local myName = Helpers.ownName(mq.TLO.Me.CleanName()) or ''
    if TANK_ROLES[State.session.role] then
        State.session.iAmMA = true
        if State.session.mainAssist == '' then
            State.session.mainAssist = myName
        end
    else
        State.session.iAmMA = (State.session.mainAssist:lower() == myName:lower())
    end
end

-- Seed runtime identity from live TLO
State.session.iAmABard  = mq.TLO.Me.Class.ShortName() == 'BRD'
State.session.iAmARogue = mq.TLO.Me.Class.ShortName() == 'ROG'
local _cls = mq.TLO.Me.Class.ShortName()
local _MEZ_CLASSES   = {BRD=true, ENC=true, NEC=true}
local _CHARM_CLASSES = {DRU=true, ENC=true, NEC=true, BRD=true}
State.session.iAmAMezClass   = _MEZ_CLASSES[_cls]   ~= nil
State.session.iAmACharmClass = _CHARM_CLASSES[_cls] ~= nil
State.session.zoneName  = Utils.zoneKey()  -- KissAssist_Info.ini section, same rules as the mac
-- Replace the mac's help sentence in this zone's lists before they load (#347).
Utils.cleanZoneListPlaceholders(State.session.infoFileName, State.session.zoneName)
local DMZ_ZONES = {[345]=true,[344]=true,[202]=true,[203]=true,[279]=true,[151]=true,[33506]=true}
State.misc.dmz = DMZ_ZONES[mq.TLO.Zone.ID()] ~= nil

-- Seed campZone at startup so pet, pull, AFK, and burn systems aren't blocked
-- before a camp is set (mirrors .mac DeclareOuters behavior).
State.movement.campZone = mq.TLO.Zone.ID()

-- Load config (resolves INI filename; full migration in step 1.4b)
Config.load(State)

-- Load condition expressions from [KConditions] INI section
Cond.init(State, Utils)
Cond.load()
Startup.init(State, Cond)  -- early: the zone event sets the window title

-- Wire loot settings from INI into State
State.loot.on       = tonumber(Config.get('General', 'LootOn',       '1')) or 1
State.loot.radius   = tonumber(Config.get('General', 'CorpseRadius', '100')) or 100
State.loot.spamInfo = tonumber(Config.get('General', 'SpamLootInfo', '1')) or 1

-- Wire cast gem settings from INI into State
State.cast.miscGem      = tonumber(Config.get('Spells', 'MiscGem',      '0')) or 0
State.cast.miscGemLW    = tonumber(Config.get('Spells', 'MiscGemLW',    '0')) or 0
State.cast.miscGemRemem = tonumber(Config.get('Spells', 'MiscGemRemem', '0')) or 0
State.cast.gemSlots     = mq.TLO.Me.NumGems() or (8 + (mq.TLO.Me.AltAbility('Mnemonic Retention').Rank() or 0))
-- Snapshot the spell currently occupying each misc gem slot (restored by CastReMem)
if State.cast.miscGem > 0 then
    State.cast.reMemMiscSpell = mq.TLO.Me.Gem(State.cast.miscGem).Name() or ''
end
if State.cast.miscGemLW > 0 then
    State.cast.reMemMiscSpellLW = mq.TLO.Me.Gem(State.cast.miscGemLW).Name() or ''
end

if State.session.mainAssist ~= '' then
    printf('\awMain Assist: \at%s \awAssist At: \at%d%%', State.session.mainAssist, State.session.assistAt)
end

-- Validate required plugins; continue even if some are missing (warn only)
Config.checkPlugins()
-- AcceptInvitesOn / RezAcceptOn, then the MQ2Rez setup (mac:16403); after
-- checkPlugins, which loads MQ2Rez.
Misc.init(State)
Misc.setupRez()
-- Check the INI's spell/AA/disc/item names, as the mac does at startup (mac:285, 15009-15012)
printf('Checking your ini file for errors.')
Config.scanIni('all')

-- Register all game text events and in-game command binds
Events.register(State, Utils, Movement, Charm, Comms)
Cast.init(State, Utils)
Cast.setCond(Cond)
Heal.init(State, Utils, Cast, Cond, Movement, Comms)
Movement.init(State, Utils)
Avoid.init(State)  -- mobs to keep away from (#420)
Campfire.init(State, Movement)
GotHit.init(State)
CantSee.init(State)
Comms.init(State, Utils)
MezList.init(State, Utils, Comms)
Buffs.init(State, Utils, Cast, Heal, Comms, Cond)
Pet.init(State, Utils, Cast, Buffs, Movement)
Bard.init(State, Utils, Cast)
Cast.setBard(Bard)
Pull.init(State, Utils, Cast, Movement, Combat, Pet, Bard, Heal, Comms)
Loot.init(State, Config.get('General', 'LootWith', 'lootly'))
Mez.init(State, Utils, Cast, Bard, Comms)
Debuff.init(State, Utils, Cast, Heal, Cond, Combat)
Charm.init(State, Utils, Cast, Pet, Bard, Comms)
Merc.init(State, Utils)
Combat.init(State, Utils, Cast, Heal, Movement, Bard, Cond, Mez, Debuff, Buffs, Comms, Merc, Charm)
Pause.init(State, Combat, Bard)
Pause.loadSettings(Config)
Afk.init(State, Utils, Combat, Comms, Config)
GroupWatch.init(State, Utils, Cond, Comms, Combat)
Pull.setGroupWatch(GroupWatch)
-- Per-role setup (mac CheckRoles 1, mac:345). After every module's init, since it
-- overrides settings they load (AssistAt, MeleeOn, HealsOn, ...). saveBaseline
-- first keeps the INI values and the original role for /switchma.
Roles.init(State, Utils, Pull, Movement, Combat, Comms)
Roles.saveBaseline()
Roles.checkRoles(1)
-- Control (modules/control.lua) sets variables and the movement mode for the
-- binds, the GUI and group messages.
Control.init(State, Config, Comms)
Binds.register(State, Buffs, Cast, Combat, Config, Comms)
UI.init(State)
Tlo.init(State)
Tlo.register()  -- ${KissAssist} (#353)

-- mac:355-356 (WinTitle, StartupCommands). After Binds.register, since startup
-- lines often call KissAssist commands (/burn off, /togglevariable ...). The
-- commands run first so a '/varset WinTitleText null' line can stop the title
-- being set at all; the mac sets the default title before reading them.
Startup.runCommands()
Startup.setWinTitle()

printf('\agKissAssist ready. \awEntering main loop.')
if Pause.isPaused() then  -- started with the 'paused' argument (#353)
    printf('\ayKissAssist started paused.\aw Use \at/kactl pause off\aw to begin.')
end

-- Expose live State globally so integration tests can access it via mq_eval:
--   require('tests.integration.test_live').run(mq, KAState, TH)
_G.KAState = State

local isPullerRole = require('modules.pull.util').isPullerRole
if isPullerRole(State.session.role) then
    printf('\ayCamp not set - click \atCamp Here\ay or run \at/kactl mode camp here\ay before pulling.')
end

-- Main loop — phase order mirrors kissassist.mac Sub Main while(1) block (mac:360-456).
-- Verified against .mac source. Two intentional Lua additions: Comms.tick(), mq.delay(50).
-- Divergence from plan note: Buffs/Healing order was already correct; plan comment was stale.
-- xpcall wrapper ensures the shutdown block below runs on both /kactl stop (clean exit) and
-- /lua stop (which throws from mq.delay, bypassing the while condition).
-- The handler adds the stack trace, for the flight recorder's dump.
local _trace
local _ok, _err = xpcall(function()
while not State.terminate do
    -- Phase 1: events
    mq.doevents()
    if Pause.isPaused() then
        -- Drop hits and can't-see messages while paused, so they don't fire
        -- stale moves on resume.
        State.combat.gotHitToggle     = false
        State.movement.cantSeePending = false
    else
        GotHit.respond()  -- Event_GotHit's pet tank / puller wait response (mac:11054)
        CantSee.respond() -- Event_CantSee: face, get back in sight, re-stick (mac:10820)
    end
    Cast.checkTribute()
    Control.runDeferred()  -- the UI's buttons (Control.defer): run outside the ImGui frame
    if State.misc.pendingCampfire then  -- UI "Place Campfire Now" (the UI can't wait)
        State.misc.pendingCampfire = false
        Campfire.place()
    end
    if State.cast.pendingLoadSpellSet then
        State.cast.pendingLoadSpellSet = false
        Cast.loadSpellSet()
    end
    if (State.misc.pendingTest or '') ~= '' then  -- /kactl test: run outside the bind
        local name = State.misc.pendingTest
        State.misc.pendingTest = ''
        Binds.runTests(name)
    end
    -- After zoning: reload this zone's lists from KissAssist_Info.ini and reset
    -- combat, as the mac's Event_Zoned does (mac:11124-11130).
    if State.session.zoneListsPending then
        State.session.zoneListsPending = false
        Utils.cleanZoneListPlaceholders(State.session.infoFileName, State.session.zoneName)
        Pull.loadZoneLists()
        Pull.pickMoveUse(true)
        Combat.loadNamedList()
        Combat.loadSpawnMaster()
        Charm.loadZoneLists()
        Avoid.loadZoneList()
        Mez.loadZoneLists()   -- MezImmune + alert list 4 for the new zone
        Combat.combatReset(0, 'zoned')
    end
    -- #132: broadcast buff state once after zone-in, when buffs have fully populated
    if State.buffs.pendingZoneBroadcast
            and State.timers.justZoned <= os.clock()
            ---@diagnostic disable-next-line: undefined-field
            and mq.TLO.Me.BuffsPopulated() then
        State.buffs.pendingZoneBroadcast = false
        Comms.broadcastBuffState()
    end
    -- Soft pause (#353): events, the UI's queued actions, zone-in reloads and
    -- tribute above still run; then only the AFK safety monitor, the optional
    -- [General] *WhilePaused settings, and comms.
    if Pause.isPaused() then
        if State.afk.on > 0 then Afk.check() end
        if State.session.healWhilePaused then
            Heal.writeDebuffs()
            Heal.checkCures()
            Heal.checkHealth('Paused')
        end
        -- No mob-count gate here, unlike Phase 4: the radar doesn't run while
        -- paused, so the count is stale. The movement loops check
        -- MoveWhilePaused themselves.
        if State.session.moveWhilePaused then
            if State.movement.returnToCamp then Movement.doWeMove(0, 'paused') end
            if State.session.chaseAssist then Movement.doWeChase() end
        end
        Pause.warnAggro()
        goto pass_done
    end
    -- Running from a mob (#420): nothing else until clear of it
    if Avoid.tick() then goto pass_done end
    -- Phase 1.4: stuck gem (mac:367; skipped while ChainPull is 2, like the mac)
    if (State.pull.chainPull or 0) ~= 2 then
        Cast.checkStuckGems()
        -- ClickBacktoCamp: dead out of the camp zone, click back to the campfire (mac:368)
        if State.afk.clickBacktoCamp ~= 0 then Campfire.back() end
    end
    -- Dead and hovering: a puller far from camp respawns at bind to click back (mac:15979)
    if mq.TLO.Me.Hovering() then Campfire.hoverRespawn() end
    -- Phase 1.5: AFK safety monitor (mac:375 / mac:414)
    if State.afk.on > 0 then Afk.check() end
    -- Phase 2: combat (first pass — mac:MainLoop1)
    if State.combat.dpsOn or State.combat.meleeOn then
        Combat.checkForCombat(0, 'main', 0)
    end
    if Avoid.running() then goto pass_done end  -- started running during the fight
    -- A pause can arrive in any step that waits (a whole fight is one step), so it's
    -- checked again after each: otherwise the rest of the pass still runs.
    if Pause.isPaused() then goto pass_done end
    -- Phase 2.5: corpse recovery (mac:369)
    if State.heal.corpsRecoveryOn == 1 then Heal.recoverCorpses() end
    -- Phase 2.6: restore misc gem if displaced during last buff/heal pass (mac:370-374)
    if (State.cast.miscGemRemem or 0) ~= 0
            and (State.cast.reMemCast or State.cast.reMemCastLW) then
        State.movement.dontMoveMe = true
        Cast.castReMem(State.cast.reMemMiscSpell or '', true, 'mainloop')
        State.movement.dontMoveMe = false
    end
    -- Phase 3: heal / cure / rez
    Heal.writeDebuffs()
    Heal.checkCures()
    Heal.checkHealth('MainLoop')
    Buffs.castMount()  -- post-rez mount attempt (mac:6906/6968)
    if Pause.isPaused() then goto pass_done end
    -- GroupWatch (mac:411). While the main assist is missing, only events and
    -- combat run, as in the mac's wait loop (mac:10646-10659).
    if GroupWatch.check() then goto pass_held end
    -- Phase 3.5: charm
    if State.session.iAmACharmClass and State.charm.on then Charm.check('MainLoop') end
    -- Phase 4: movement
    if Movement.readyForCamp() then Movement.doWeMove(0, 'mainloop') end
    if State.session.chaseAssist then Movement.doWeChase() end
    if Pause.isPaused() then goto pass_done end
    -- Phase 4.5: CanIDoStuff (mac:392). In the combat state with no fight of our own,
    -- skip the rest of the pass while moving, feigned, stunned, invisible or with a
    -- merchant/bank/spellbook-type window open; the mac waits there instead. The
    -- campfire and DoMiscStuff phases it would skip do nothing in combat anyway.
    if not Misc.canIDoStuff() then goto pass_held end
    -- Phase 5: pet
    if State.pet.on and not State.combat.combatStart then Pet.doPetStuff() end
    if State.pet.on then Buffs.checkPetBuffs() end
    if State.pet.toysOn and State.buffs.kaPetBegActive then Buffs.checkBegforPetBuffs() end
    if Pause.isPaused() then goto pass_done end
    -- Phase 5.3: CampfireOn — place a fellowship campfire at camp (mac:389)
    if State.misc.campfireOn ~= 0 and (mq.TLO.Me.CombatState() or '') ~= 'COMBAT' then Campfire.check() end
    -- Phase 5.4: housekeeping — trades, invites, familiar, stuck cursor (mac:391
    -- DoMiscStuff; skips itself in combat unless chain pulling)
    Misc.doMiscStuff()
    -- Phase 5.5: merc (mac:393)
    if State.merc.on > 0 then Merc.check() end
    if Pause.isPaused() then goto pass_done end
    -- Phase 6: buffs
    -- writeBuffs always sends the actor buff broadcast and adds the INI write
    -- itself when DanNet is on; pet/merc writers skip themselves under DanNet.
    if not State.combat.combatStart then
        Buffs.writeBuffs()
        Buffs.writeBuffsPet()
        Buffs.writeBuffsMerc()
    end
    if State.buffs.buffsOn and not State.combat.combatStart then
        Buffs.castMana()  -- mana restore before full buff cycle (mac:394 MainLoop)
        -- Cleared first, so a request made during the pass gets its own.
        local force = State.buffs.forceBuffs
        State.buffs.forceBuffs = false
        Buffs.checkBuffs(force)
    end
    if State.buffs.kaBegActive then Buffs.checkBegforBuffs() end
    if Pause.isPaused() then goto pass_done end
    -- Phase 7: bard
    if State.session.iAmABard then Bard.doBardStuff() end
    -- Phase 8: med (only out of combat — mac:409-410)
    Heal.doWeMed()
    if Pause.isPaused() then goto pass_done end
    -- Phase 9: pull
    if isPullerRole(State.session.role) and (State.movement.campX ~= 0 or State.movement.campY ~= 0) then
        -- Draw the pull/camp radii on the map once we're in camp (mac:8494).
        Pull.paintMap()
        Pull.pullPauseCheck()  -- PullPause cycle (mac:8502)
        -- Only look for a mob once the pull method is ready, and not while
        -- dragging a corpse (mac:417-418), during the PullWait respawn wait,
        -- during a PullPause rest or while the PullPause hold condition is true.
        -- Not while medding either: the mac's DoWeMed holds the whole loop until
        -- MedStop (mac:3956), so a puller low on mana doesn't pull. Nor while a
        -- pet-tank puller heals its pet up (heal.petMedding, mac:4141).
        -- pullCheck runs even when no mob was found (mac:424): that is where the
        -- fail counter, hunter return-to-camp and PullWait live.
        if not State.pull.hold and not State.pull.pauseHold and not State.pull.watchHold
           and not State.heal.medding and not State.heal.petMedding and not State.misc.dragCorpse
           and State.avoid.evadeID == 0
           and not Pull.pullWaiting() and not Pull.heldByCond() and Pull.pullAbilityReady() then
            if State.pull.mob == 0 then Pull.findMobToPull(1, 1, 0) end
            local pullRet = Pull.pullCheck()
            State.pull.mob = 0
            -- PullOnReturn: the pull failed out of range, so look for another
            -- mob on the way back to camp (mac:426).
            if State.pull.pullOnReturn and pullRet == 'oor' then Pull.findMobOnReturn() end
        end
    end
    ::pass_held::  -- GroupWatch or CanIDoStuff holding: only combat and comms run
    -- Phase 10: combat (second pass — mac:MainLoop2, 200ms wait catches post-buff aggro)
    if State.combat.dpsOn or State.combat.meleeOn then
        Combat.checkForCombat(0, 'main2', 200)
    else
        Combat.checkForCombat(1, 'main3', 0)
    end
    -- Phase 11: loot — the looter bridge (#391). Runs every pass, with
    -- LootOn off too: it pauses the looter when LootOn turns off.
    Loot.tick()
    ::pass_done::  -- soft pause skips to here
    -- Phase 12: comms (Lua addition — no .mac equivalent)
    Comms.tick()
    mq.delay(50)
end
end, function(err)
    _trace = debug.traceback(tostring(err), 2)
    return err
end) -- end xpcall
if not _ok and _err then
    printf('\arKissAssist error: %s', tostring(_err))
    -- pcall: a failing dump must not skip the shutdown below
    local ok, path = pcall(Recorder.dumpState, mq, State, VERSION, _trace or tostring(_err))
    if ok and path then printf('\ayRecent activity saved to \aw%s', path) end
end

Events.unregister()
Binds.unregister()
Tlo.unregister()
Pull.clearArc()  -- remove the pull arc's map markers
if State.session.iAmABard then Bard.stopMedley() end
Loot.shutdown()  -- don't leave the looter paused
printf('\ayKissAssist \aw%s stopped.', VERSION)
if State.misc.restart then  -- /kactl import (#198)
    mq.cmd(require('modules.core.configio').runLine('kissassist-lua/restart', args))
end
