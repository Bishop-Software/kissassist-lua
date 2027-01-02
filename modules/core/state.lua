-- All runtime state, organized into domain sub-tables.
-- Defaults sourced directly from DeclareOuters pre/main/post/global in kissassist.mac.
-- No logic here — pure data. Every other module imports this and reads/writes State fields.
-- Cross-module communication happens through State exclusively (star topology, no circular deps).

local State = {
    terminate = false,  -- main loop exit flag

    session = {
        role            = 'assist',
        myOriginalRole  = 'assist', -- role at startup; /switchma returns to it (mac MyOriginalRole)
        assistAt        = 95,
        mainAssist      = '',
        mainAssistClass = '',
        mainAssistType  = '',
        originalRole    = '',
        iAmABard        = false,  -- set at startup from Me.Class
        iAmARogue       = false,  -- set at startup from Me.Class
        iAmAMezClass    = false,  -- set at startup: BRD/ENC/NEC
        iAmACharmClass  = false,  -- set at startup: DRU/ENC/NEC/BRD
        iAmMA           = false,
        iAmDead         = false,
        zoneName        = '',     -- KissAssist_Info.ini section for this zone (Utils.zoneKey)
        zoneListsPending = false, -- set on zone-in; main loop reloads zone lists + resets combat
        iniFileName     = '',
        iniSet          = false,
        buffFileName    = 'KissAssist_Buffs.ini',
        infoFileName    = 'KissAssist_Info.ini',
        kissRevision    = '040',
        macroVer        = '1.0.0',
        macroName       = 'KissAssist',
        kissAssistVer   = '',
        loadFromIni     = false,
        forceAlias      = true,
        broadcastSay    = 'bc',
        danNetOn        = false,
        chatRelay       = 0,      -- [General] ChatRelay: 1 guild, 2 fellowship, 3 both, relayed over actors (mac:11589-11607)
        spawnMasterWanted = false,  -- [General] UseSpawnMaster
        useSpawnMaster  = false,    -- the same, and this zone has MQ2SpawnMaster.ini names
        groupEscapeOn   = 0,
        bindActive      = false,
        mercInGroup     = false,
        mercAssisting   = false,
        chaseAssist     = false,
        pullPath        = 'null',
        heals           = false,  -- set by Heal.init; mirrors healsOn > 0; guards castMem
        macCommands     = false,  -- [General] MacCommands: the mac's commands and aliases, read at startup (#455)
        legacyCmdNotice = true,   -- [General] LegacyCmdNotice: notice when a deprecated mac command is used (#363)
        paused          = false,  -- soft pause, /kactl pause (#353); see modules/control/pause.lua
        healWhilePaused = false,  -- [General] HealWhilePaused: cures/heals keep running while paused
        moveWhilePaused = false,  -- [General] MoveWhilePaused: camp return / chase keep running while paused
        warnAggroWhilePaused = false, -- [General] WarnAggroWhilePaused: warn + beep on aggro while paused
        hold            = false,  -- /kactl hold (#364): none of our own movement, keep fighting; never saved
    },

    debug = {
        general   = false,
        all       = false,
        buffs     = false,
        cast      = false,
        chainpull = false,
        combat    = false,
        heals     = false,
        logging   = false,
        mez       = false,
        move      = false,
        pet       = false,
        pull      = false,
        rk        = false,
        time      = false,
        bard      = false,
        charm     = false,
        comms     = false,
        debuff    = false,
        merc      = false,
    },

    combat = {
        aggroTargetID      = '',
        aggroTargetID2     = '0',
        attacking          = false,
        burnActive         = false,
        burnCalled         = false,
        burnOn             = true,
        burnID             = 0,
        calledTargetID     = 0,
        combatStart        = false,
        eventByPass        = false,
        eventFlag          = false,
        forcedTargetID     = 0,      -- /kactl target <id> (#364): fight this until it dies or is cleared
        gotHitToggle       = false,  -- a GotHit event is waiting for GotHit.respond()
        gotHitBy           = '',     -- name from that GotHit event (mac AttackingMob)
        lastCalledTargetID = 0,
        lastTargetID       = 0,
        missingComponent   = false,
        mobCount           = 0,
        mobFlag            = true,
        myTargetID         = 0,
        myTargetName       = '0',
        assistAt           = 95,
        autoBurnTimer      = 0,
        burnArray          = {},
        burnAllNamed       = 0,
        dpsArray           = {},
        dpsOn              = false,
        meleeDistance      = 75,
        meleeOn            = false,
        namedCheck         = false,
        namedID            = 0,     -- the named that burn was for
        namedWatchList     = {},
        burnListRaw        = 'null',   -- this zone's MobsToBurn as written in KissAssist_Info.ini (UI)
        petTargetSwitch    = false,    -- set from INI [General] PetTargetSwitch
        targetSwitchingOn  = false,
        losBeforeCombat    = false,    -- [General] LOSBeforeCombat: move for line of sight first
        manualTargetMode   = false,
        useMQ2Melee        = false,
        mq2MeleeMode       = 1,      -- UseMQ2Melee 1 (MQ2Melee sticks itself) or 2 (its INI stickcmd)
        useTribute         = false,
        raidAssistEntry    = 1,
        raidTargetID       = '0',
        validTarget        = false,
        xSlotTotal         = 20,
        xTSlot             = 0,
        xTSlot2            = 0,
        xTarAutoSet        = true,
        -- Step 4.8
        aggroArray         = {},
        aggroOn            = false,
        aeOn               = false,
        aeRadius           = 50,
        aeSkipMezzed       = true,   -- hold AEs that would wake a mezzed mob (#444)
        aeArray            = {},
        slotTimers         = {},   -- per-DPS-slot os.clock() expiry (0=expired); mac ABTimer/DPSTimer
        dpsImmune          = {},   -- [mobID][spellName] = true: DPS spells the mob was immune to
        dpsSkip            = 20,  -- stop DPS rotation when mob HP% is at or below this (mac DPSSkip)
        dpsInterval        = 2,   -- fallback timer (seconds) for zero-duration spells (mac DPSInterval)
        dpsOnOoc           = false, -- DPSOn==2: any HP + wait out the spell cooldown
        autoFireOn         = 0,    -- 0=off, 1=ranged autofire, 2=paused-this-fight (mob too close)
        addSpamTimer       = 0,    -- os.clock() expiry for add-detection announce debounce
    },

    cast = {
        status           = 'IDLE',  -- IDLE/CASTING/SUCCESS/FIZZLE/INTERRUPT/RESIST/TIMEOUT
        discInUse        = false,  -- the game refused a disc: another one is running
        castReturn       = 'CAST_CANCELLED',
        castResult       = '',
        castCheck        = '',
        failCounter      = 0,
        failMax          = 3,
        gemSlots         = 8,
        miscGem          = 8,    -- INI [Spells] MiscGem (mac default 8)
        miscGemLW        = 0,
        miscGemRemem     = 1,   -- 0=off, 1=both, 2=short only, 3=LW only
        iamCastingID     = 0,
        lastResisted     = false,
        reMemCast        = false,
        reMemCastLW      = false,
        reMemWaitLong    = 'null',
        reMemWaitShort   = 'null',
        reMemMiscSpell   = '',  -- set post-ini: Me.Gem[miscGem].Name
        reMemMiscSpellLW = '',  -- set post-ini: Me.Gem[miscGemLW].Name
        spellReadyL      = false,
        checkStuckGem    = false,  -- [Spells] CheckStuckGem: verify gem slot before cast
        loadSpellSet         = 0,    -- 0=off 1=named set 2=from INI
        spellSetName         = '',
        pendingLoadSpellSet  = false,
        castingInterruptOn   = 62,   -- bitmask: 0=off 2=buffs 4=heals 8=dps 16=mez 32=cure; 62=all (mac default)
    },

    pull = {
        ammo            = 'NULL',
        beginMobID       = '',
        chainPullTemp    = '',
        chainPull        = 0,      -- 0=off 1=on 2=just-finished (mac int, not bool)
        chainPullHP      = 90,     -- [Pull] ChainPullHP: pull the next mob once the current one is below this HP%
        heading          = 0.0,
        hold             = false,
        roleToggle       = false,  -- [Pull] PullRoleToggle: pullerpettank takes the group Puller role while pulling
        pauseHold        = false,  -- PullPause rest in progress (mac PullHold==2)
        watchHold        = false,  -- GroupWatch is holding pulls (mac PullHold==1, set by GroupWatch/CheckStats)
        pauseRun         = 0,      -- [Pull] PullPause X: minutes to pull before resting (0 = off)
        pauseRest        = 0,      -- [Pull] PullPause Y: minutes to rest
        pauseCond        = 0,      -- [Pull] PullPause |condN: hold pulls while condition N is true
        pauseSetting     = '0',    -- [Pull] PullPause as written
        ignore1          = 'null',  -- pull ignore list |id|id| (mac PullIgnore1), see Pull.ignoreAdd
        ignore2          = 'NULL',
        ignore3          = 'NULL',
        item             = 'NULL',
        lastMobPullID    = 0,
        lSide            = 0.0,
        rSide            = 0.0,
        max              = 200,    -- top of the pull level range (from [Pull] PullLevel)
        maxCount         = 500,
        maxRadius        = 350,     -- set from INI [Pull] MaxRadius
        maxZRange        = 50,      -- set from INI [Pull] MaxZRange
        meleeStick       = false,  -- set from INI [Pull] PullMeleeStick (melee pull uses /stick)
        mapSet           = false,  -- pull/camp radii drawn on the MQ2Map map (mac MapSet)
        arcMarks         = {},     -- "y x" of the pull arc's /maploc markers (Pull.drawArc)
        radiusToUse      = 90,     -- [Pull] PullRadiusToUse: % of the pull method's range used (mac default 90)
        min              = 1,      -- bottom of the pull level range (from [Pull] PullLevel)
        levelMode        = 'off',  -- PullLevel mode: off/fixed/linked/auto
        levelSetting     = '0|0',  -- [Pull] PullLevel as written
        mob              = 0,
        mobsToIgnore     = 'null', -- set from INI [Pull] MobsToIgnore (names)
        mobsToIgnoreByID = 'null',
        mobsToPull       = 'all',  -- zone MobsToPull minus ranked (':') entries
        mobsToPullFirst  = 'all',  -- ranked (':') entries while pull ranking is on
        mobsToPullRaw    = 'all',  -- zone MobsToPull as written in KissAssist_Info.ini
        moveUse          = '',
        navDistance      = 0,
        pathWpCount      = 0,
        pullArcWidth     = 0,      -- set from INI [Pull] PullArcWidth
        pullLocsRaw      = {},     -- zone PullLocs1-5 as written (no-pull areas, 'Y,X|Range')
        pullLocAreas     = {},     -- parsed no-pull areas: {y, x, range}
        pullLocsOn       = false,  -- set from INI [PullAdvanced] PullLocsOn
        pullOnReturn     = false,  -- set from INI [Pull] PullOnReturn
        pullWait         = 5,      -- set from INI [Pull] PullWait (seconds)
        pulled           = false,
        waitingForMob    = false,  -- in waitForMob (the mac's WaitTimer running)
        gotHitEndWait    = false,  -- hit while waiting in camp: waitForMob stops (mac WaitTimer 0)
        pulling          = false,
        range            = 0,
        ranking          = false,  -- /setpullranking, per session
        searchIter       = 1,
        searchType       = '',     -- set from INI [Pull] SearchType
        tempMaxRadius    = 0,
        tooFar           = false,
        waitRemaining    = 0,
        waypointZRange   = 0,      -- set post-ini: mirrors MaxZRange
        withAlt          = 'Melee',
        xpCheck          = true,
    },

    -- Mobs to keep away from (modules/movement/avoid.lua, #420)
    avoid = {
        on        = false,   -- [General] AvoidOn
        distance  = 40,      -- [General] AvoidDistance: run when a listed mob is this close
        listRaw   = 'null',  -- this zone's AvoidMobs as written in KissAssist_Info.ini
        names     = {},      -- the same, [lowercase name] = true
        running   = false,   -- running from a mob right now
        evadeID   = 0,       -- /kactl evade: the mob to keep away from
        evadeDist = 0,
        restart   = false,   -- an evade just ended: fight() starts over to engage again
    },

    movement = {
        advpathPoint    = 0,
        advpathX        = 0.0,
        advpathY        = 0.0,
        advpathZ        = 0.0,
        campRadius       = 30,
        campRadiusExceed = 400, -- leash distance that disables ReturnToCamp; 0=disabled (mac default 400)
        campX           = 0,
        campY           = 0,
        campZ           = 0,
        campZone        = 0,
        campZoneName    = '',
        cantHit         = false,
        cantSee         = false,  -- CantSee while pulling: the ranged pull faces and retries (mac CantSee)
        cantSeePending  = false,  -- CantSee outside a pull, waiting for CantSee.respond()
        chaseOnValue    = 1,   -- ChaseAssist mode when on: 1=stop during fights, 2=always chase
        chaseDistance   = 25,  -- INI [General] ChaseDistance (mac default 25)
        checkOnReturn   = false,
        dontMoveMe      = false,
        dStickHow       = 'snaproll', -- INI [Melee] StickHow as written (mac default); the UI edits this
        stickHow        = 'snaproll', -- what /stick uses: dStickHow resolved by role (Movement.resolveStickHow)
        locDelayCheckUW = false,
        lookForward     = 0,
        navPathHelper   = true,
        rememberCamp    = false,
        returnToCamp    = false,
        walkingToCamp   = false, -- doWeMove is walking to camp right now (status line)
        stayPut         = false,
        stickDist       = 13,
        stickDistUW     = 10,
        faceMobOn       = 0,   -- 0=off 1=fast nolook 2=nolook (mac FaceMobOn)
        scatterOn       = false,
        scatterDistance = 20,
        toClose         = false,
        whoToChase      = '',
        zDist           = 0.0,
    },

    heal = {
        autoRezAll          = false,
        rezGuildFellowship  = true,  -- RezGuildFellowship (Lua-only): OOC rez of guild/fellowship corpses (mac:6976)
        autoRezArray        = {},
        autoRezOn           = 0,   -- 0=off 1=normal 2=OOC-only (mac AutoRezOn)
        battleRezTimers     = {0,0,0,0,0},  -- per group slot 1-5; os.clock() expiry
        corpseRezCheck      = 'null',
        oocRezTimers        = {},            -- [corpseID] = os.clock() expiry
        groupWatchPct       = 20,
        castHealPct         = 0,      -- HP% of the heal entry being cast, 0 = none
        healAgain           = false,
        healRemChk1         = 'Divine Barrier',
        healRemChk2         = 'Touch of the Divine',
        healRemChk3         = 'null',
        medding             = false,
        medHP               = false, -- the current med is the puller HP med (mac:4102), not mana/endurance
        medInterrupted      = false, -- a mob ended the last med: resume to MedStop after the fight (mac MeddingInterrupted 1)
        petMedding          = false, -- DoPetMedStuff: pullerpettank/hunterpettank holds pulls until the pet is healed up
        medStat             = '',
        medStat2            = 'Endurance',
        needCuring          = false,
        sHealPct            = 0,
        singleHealPoint     = 0,
        singleHealPointMA   = 0,
        singleHealPointRange = 0,
        -- Step 5.1 — INI-loaded fields (defaults mirror Bind_Settings mac defaults)
        healsOn         = 0,   -- integer: 0=off 1=self+group+MA 2=self+group 3=MA-OOG+self 4=self-only
        healsArray      = {},
        -- Step 5.3 — group heal dispatch (built from healsArray at init by FindGroupHeals logic)
        groupHealArray  = {},  -- group-target spells only (TargetType contains 'group' or 'Targeted AE')
        groupHealTimers = {},  -- per-slot os.clock() expiry; 0=expired (mirrors SpellGH${j} mac timers)
        curesOn         = 0,    -- 0=off 1=everyone 2=self-only 3=group-only
        curesArray      = {},
        healInterval    = 0,
        xTarHeal        = 0,    -- XTarHeal: 0 off, 1 group + XTarget slots, 2 XTarget slots only
        xTarHealList    = '',   -- XTarHealList as written: '5|6|7', 'all', 'auto' or 'autopc'
        xTarToHeal      = {},   -- XTarget slot numbers XTarHeal watches (Heal.setXTargetHealList)
        healGroupPetsOn = false,
        rezMeLast       = false,
        medOn           = true,   -- mac default: 1
        medStart        = 20,
        medStop         = 100,
        medCombat       = false,
        groupWatchOn    = 0,      -- [General] GroupWatchOn: 0 off, 1 whole group, 2 CLR/DRU/SHM only
        groupWatchCond  = 0,      -- [General] GroupWatchCheck condN: hold pulls while condition N is true
        gwWaitMA        = false,  -- GroupWatch: waiting for the main assist to show up
        gwWatchID       = 0,      -- GroupWatch: spawn ID of the member we wait on to med (0 = none)
        gwWatchName     = '',
        gwWatchStat     = '',     -- 'Mana' or 'Endurance'
        gwCondWait      = false,  -- GroupWatch: GroupWatchCheck condition is holding pulls
        corpsRecoveryOn = 0,
        groupDebuffs    = {},  -- [spawnID string] = {poison,disease,curse,corrupt,mezzed}; set by DEBUFFS actor broadcast
    },

    buffs = {
        blockedCount       = 0,
        durationMod        = 1.0,
        extendedList       = '',
        forceBuffs         = false,
        globalExtendedList = '',
        hasBuffDuration    = 0,     -- seconds left on a blocking buff after CAST_HASBUFF (mac HasBuffDuration)
        kaBegActive        = false,
        kaBegForList       = '',
        kaPetBegActive     = false,
        kaBegForPetList    = '',
        -- Step 6.1
        buffsOn            = false,
        buffGroupPets      = false,  -- BuffsOn=2: also buff group members' pets (mac:4579-4610)
        petBuffReplies     = {},     -- [reqID] = PETBUFFA actor reply (Buffs._groupPetTargetActor)
        buffsArray         = {},
        rebuffOn           = false,
        checkBuffsTimer    = 10,   -- seconds between buff check passes (INI CheckBuffsTimer)
        powerSource        = '',
        petBuffsOn         = false,
        petBuffsArray      = {},
        blockedBuffsCount  = 30,   -- 30 emu / 40 live
        slotTimers         = {},   -- [i][j]: per-slot per-member os.clock() expiry; replaces mac Buff${i}GM${j}
        remote             = {},   -- [charName] = BUFFS payload table; populated by Comms actors broadcast
        memberBuffs          = {},    -- [spawnID][spellName] = os.clock() expiry; populated by BUFFSTATE actors broadcast
        memberBuffsExpiry    = {},    -- [spawnID] = os.clock() staleness deadline (90s window)
        pendingZoneBroadcast = false, -- true after zone-in until BuffsPopulated + justZoned clears
    },

    pet = {
        activeState   = false,
        assistAt      = 95,    -- PetAssistAt: mob HP% threshold to send pet (set from INI)
        attackRange   = 115,  -- PetAttackDistance default (mac:14810); overwritten by combat.lua init
        combatOn      = true,  -- PetCombatOn: actively send pet to attack mobs (set from INI)
        focus         = '',    -- PetFocus: pipe-delimited focusItem|focusSlot|focusBuff (set from INI)
        focusOn       = false, -- PetFocusOn (set from INI)
        globalToysGave = '',
        holdOn        = 1,     -- PetHoldOn: send /pet hold before summoning (set from INI)
        on            = false, -- PetOn: pet features enabled (set from INI)
        shrinkOn      = false, -- PetShrinkOn (set from INI)
        shrinkSpell   = '',    -- PetShrinkSpell (set from INI)
        spell         = '',    -- PetSpell: spell name used to summon pet (set from INI)
        suspend       = false, -- PetSuspend: suspend pet when not in combat (set from INI)
        suspendState  = false, -- runtime: true when pet is currently suspended
        tanking       = false,
        targetSwitch  = false,
        totCount      = 0,
        toyList       = '',
        toysArray     = {},    -- PetToys array (set from INI)
        toysOn        = false, -- PetToysOn (set from INI)
        petRampageOn  = false, -- PetRampPullWait: wait for rampage pets before pulling (set from INI)
        forceHealOnMed = false, -- PetForceHealOnMed: heal the pet up to MedStop before every pull, not only at 50% (set from INI)
        moveWhenHit   = false, -- MoveWhenHit: a pet tank that gets hit steps away or goes back to camp (set from INI, mac:14826)
    },

    mez = {
        on             = 0,      -- 0=Off 1=Single&AE 2=Single 3=AE
        broke          = false,
        immuneIDs      = '',
        immuneList     = '',     -- MezImmune names for this zone, comma-separated (Info INI)
        aaImmune       = false,  -- AAMezImmune: add a mob that's immune to the list
        immuneNotified = {},     -- [mobID] = mq.gettime() before which "MEZ Immune Detected" is quiet
        mezCount       = {},     -- [slot] = { id = mobID, n = times mezzed }: MEZZING vs ReMEZZING (mac MezCount)
        mobCount       = 0,
        mobAECount     = 0,
        aeClosest      = 0,
        singleCount    = 1,
        aeCount        = 2,
        mobDone        = false,
        mobFlag        = false,
        spell          = '',
        aeSpell        = '',
        petBreakSpell  = '',
        mezDebuffSpell = '',
        mezDebuffOnResist = false,
        radius         = 50,
        minLevel       = 1,
        maxLevel       = 115,
        stopHPs        = 80,
    },

    bard = {
        burnMedley     = 'burn',     -- MQ2Medley set name for burn phase (INI BurnMedley)
        combatSet      = '',         -- set doBardStuff last started for combat (melee or burn)
        dpsTwisting    = false,
        gomActive      = false,
        gomByPass      = false,
        gomMedley      = 'gomSong',  -- MQ2Medley one-shot set for GoM proc (INI GoMMedley)
        medMedley      = 'med',      -- MQ2Medley set name while medding (INI MedMedley); no songs = stop and sit
        medPlaying     = false,      -- the med songs are ours to keep going / stop (Bard.singMed, endMed)
        meleeMedley    = 'melee',    -- MQ2Medley set name for combat (INI MeleeMedley)
        meleeTwistOn   = 0,          -- 0=off, 1=swap to melee set, 2=swap when aggro (INI MeleeTwistOn)
        oocMedley      = 'ooc',      -- MQ2Medley set name for OOC (INI OOCMedley)
        pullTwistOn    = false,      -- pause medley during pull (INI PullTwistOn)
        startTwist     = false,
        twistHold      = false,
        twistOn        = false,      -- OOC medley enabled (INI TwistOn)
        twisting       = false,
        manualStop     = false,      -- user clicked Stop in UI; suppress auto-restart until Start or combat
        medleyQuiet    = false,      -- MQ2Medley quiet mode (suppress "Scheduled:" spam); toggled by /medley quiet
        wasTwisting    = 'null',
        wasTwistingBool = false,
        -- Song lists read from [MQ2Medley-*] sections in the MQ2 char INI at init.
        mqIniPath      = nil,        -- full path to the MQ2 char INI file
        mqIniFile      = nil,        -- filename only (for Ini TLO)
        oocSongs       = {},
        meleeSongs     = {},
        burnSongs      = {},
        gomSongs       = {},
        medSongs       = {},
    },

    loot = {
        on             = 1,
        radius         = 100,
        spamInfo       = 1,
        bagNum         = 0,
        bagNumLast     = 0,
        cursorID       = 0,
        cursorIDCount  = 0,
        dragCorpse     = false,
        looterAssigned = false,
    },

    cond = {
        on          = false,  -- set from INI [KConditions] ConOn
        size        = 5,      -- set from INI [KConditions] CondSize
        expressions = {},     -- [n] = TLO expression string (1-indexed)
    },

    debuff = {
        on     = 0,   -- DebuffOn: 0=off 1=once engaged 2=also before engaging, waits for each debuff on adds
        size   = 0,   -- DebuffSize: total configured slots (from [Debuff] INI)
        count  = 0,   -- number of non-null slots after parsing
        slots  = {},  -- array of slot defs: { spell, condNo }
        timers = {},  -- slot index → expiry timestamp (os.clock())
        lists  = {},  -- slot index → string of "|id|id..." already-debuffed mobs
    },

    charm = {
        on         = false,  -- CharmOn
        radius     = 50,     -- CharmRadius
        minLevel   = 5,      -- CharmMinLevel
        maxLevel   = 0,      -- CharmMaxLevel (0 = no cap)
        spell      = '',     -- CharmSpell (spell or AA name)
        keep       = false,  -- CharmKeep: recharm same specific mob
        petId      = 0,      -- ID of the currently charmed mob (CharmPet)
        petZone    = '',     -- zone where charm pet was acquired (CharmPetZone)
        immuneList = '',     -- comma-sep mob names never to charm (CharmImmune)
        aaImmune   = false,  -- AACharmImmune: auto-write immune names to Info INI
        immuneIds  = '',     -- pipe-sep spawn IDs confirmed immune e.g. "|12345|67890"
        mobCount   = 0,      -- CharmMobCount: total haters in zone
        mobAECount = 0,      -- CharmMobAECount: haters within radius
        aeClosest  = 0,      -- CharmAEClosest: nearest hater ID within radius
        mobDone    = false,  -- CharmMobDone: charm attempt completed this pass
        slotTimers = {},     -- [i] = os.clock() expiry (90% of spell duration)
        cmTimers   = {},     -- [i] = os.clock() expiry for immune debounce
        count      = {},     -- [i] = cast count per slot (recharm counter)
    },

    dps = {
        lastCast   = '',
        parseTimer = 0,
        paused     = false,
        spam       = false,
        target     = 0,
        writeOn    = false,
    },

    -- All .mac timer variables stored as os.clock() expiry timestamps; 0 = expired/unset.
    timers = {
        addSpam        = 0,
        aggroOff       = 0,
        campOnDeath    = 0,
        campfire       = 0,  -- CampfireTimer: next auto-placement try (mac:12866)
        campfireClick  = 0,  -- CampfireClickTimer: next ClickBacktoCamp try (mac:13445)
        campfireWaitMsg = 0, -- throttles "Waiting for Insignia"
        campfireRespawn = 0, -- throttles the hovering respawn-at-bind click
        cleanBuffs     = 0,
        cursorID       = 0,
        debugTicker    = 0,
        engageWait     = 0,
        eventTimer     = 0,
        gomTimer       = 0,
        gomSpellTimers = {},   -- [i] = os.clock() expiry per GoM slot; persists across fights
        iniNext        = 0,
        joinedParty    = 0,
        justZoned      = 0,
        lastHealCheck  = 0,
        maSit          = 0,
        mezAE          = 0,
        petAttack      = 0,
        petBuffCheck   = 0,
        petFollow      = 60,  -- .mac default: 60s
        pullAlert      = 0,   -- pull ignore list is cleared at this os.clock() (mac PullAlertTimer, 5m)
        pullTimer      = 0,
        pullDelay      = 0,   -- PullWait respawn wait ends at this os.clock() (mac PullDelay)
        pullPause1     = 0,   -- PullPause: end of the pull window / rest (os.clock, mac PullWaitTimer1)
        pullPause2     = 0,   -- PullPause: window restarts if no pull by this time (mac PullWaitTimer2)
        pullWait1      = 0,
        pullWait2      = 0,
        readBuffs      = 0,
        sitToMed       = 0,   -- .mac default: 6s, set at runtime
        spam           = 0,
        spam1          = 0,
        spam2          = 0,
        spam3          = 0,
        tank           = 0,
        tribute        = 0,
        waitTimer      = 0,
        writeBuffs     = 0,
        writeBuffsMerc = 0,
        writeBuffsPet  = 0,
    },

    afk = {
        on        = 0,    -- 0=off 1=both 2=stranger-only 3=GM-only (mac AFKToolsOn)
        gmAction  = 1,    -- 1=hold 2=endmacro 3=unload 4=quit (mac AFKGMAction)
        pcRadius  = 500,  -- MQ2Posse camp radius in units (mac AFKPCRadius)
        campOnDeath = 0,  -- 0=off 1=camp after 10 min out of the camp zone 2=camp at once (mac CampOnDeath)
        waitingToCamp = false, -- CampOnDeath 1: the "waiting" message has been printed
        clickBacktoCamp = 0, -- 1 = dead out of the camp zone: click the Fellowship Insignia back (mac ClickBacktoCamp)
    },

    merc = {
        on        = 0,    -- 0=off 1=on (mac MercOn)
        assistAt  = 92,   -- HP% threshold to send merc on target (mac MercAssistAt)
        assisting = 0,    -- target ID merc is currently assisting (mac MercAssisting)
        inGroup   = false, -- merc was detected Active at least once this session (mac MercInGroup)
        myMerc    = '',   -- mercenary's name (mac MyMerc)
        reviveReadyAt = 0, -- mq.gettime() before which no revive click is sent
    },

    misc = {
        aeDisplayMobInfo     = false,
        ammoSwitch           = false,
        autoHide             = false, -- ROG auto-stealth after combat (mac AutoHide)
        dragCorpse           = false,
        banestrike           = '',
        colorIdx             = 0,
        colorList            = 'tWgtuwyr',
        conColor             = 't',
        dmz                  = false,  -- set at runtime: Zone.ID in {345,344,202,203,279,151,33506}
        dnOut                = 'null',
        globalIndex          = 0,
        itemsGiven           = 0,
        lastZone             = 0,
        macroReturn          = '',
        mountOn              = true,
        mq2castReload        = false,
        mq2spawnMasterReload = false,
        myAAExp              = 0.0,
        myExp                = 0.0,
        myMerc               = '0',
        origRanged           = '',
        rangedSwitch         = false,
        redguides            = true,
        searchType           = '',
        tempAmmo             = '',
        campfireOn           = 0,      -- [General] CampfireOn: 0 off, N = campsite kit to place (mac:12855)
        campfireKit          = 1,      -- the INI's kit (CampfireOn), kept when the UI toggle is turned off and on
        pendingCampfire      = false,  -- UI "Place Campfire Now": placed by the main loop (it waits)
        myCmd                = '',  -- custom command string from INI [General] MyCmd
        acceptInvitesOn      = 1,      -- [General] AcceptInvitesOn: accept group invites (mac:8488)
        rezAcceptOn          = '1|90', -- [General] RezAcceptOn: MQ2Rez accept on|pct at startup (mac:16405)
        cursorID             = 0,      -- item seen stuck on the cursor (mac CursorID, CheckCursor)
        cursorSince          = 0,      -- mq.gettime() when cursorID was first seen
        -- Window title, an MQ expression re-parsed on each set (mac:16250).
        -- A startup line can change it; 'null' leaves the title alone.
        winTitleText         = '${Me.Name} (Lvl:${Me.Level} ${Zone.ShortName})',
    },

    arrays = {
        beforeArray  = {'null','null','null','null','null'},
        mashArray    = {'null','null','null','null','null','null','null','null','null','null'},
        weaveArray   = {},  -- [50]  string, 'null'
        mezArray     = {},  -- [50][3] string, 'NULL'
        charmArray   = {},  -- [50]{id,level,name}
        xTarToHeal   = {},  -- [20]  int, 0
        pullPathX    = {},  -- [999] float, 0.0
        pullPathY    = {},
        pullPathZ    = {},
    },

    ui = {
        miniMode = false,
    },
}

-- Initialize variable-length arrays to their .mac defaults.
for i = 1, 50  do State.arrays.weaveArray[i] = 'null' end
for i = 1, 50  do State.arrays.mezArray[i]   = {'NULL','NULL','NULL'} end
for i = 1, 50  do State.arrays.charmArray[i] = {0, 0, 'NULL'} end  -- {id, level, name}
for i = 1, 20  do State.arrays.xTarToHeal[i] = 0 end
for i = 1, 999 do
    State.arrays.pullPathX[i] = 0.0
    State.arrays.pullPathY[i] = 0.0
    State.arrays.pullPathZ[i] = 0.0
end

-- slotTimers[i][j]: per-spell-slot (1..20) per-group-member (0..5) rebuff expiry.
-- Replaces .mac's dynamic Buff${i}GM${j} variable pattern.
for i = 1, 20 do
    State.buffs.slotTimers[i] = {}
    for j = 0, 5 do State.buffs.slotTimers[i][j] = 0 end
end

return State
