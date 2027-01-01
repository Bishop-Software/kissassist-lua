# KissAssist Lua — Test Suite

**Unit tests** (pure Lua, no active character needed) cover almost everything. A short **live suite**, run in-game next to kissassist, covers what the mock can't show.

The tests are not in the release zip. Run them from a git checkout.

---

## Unit Tests

Unit tests run entirely inside MQ without needing combat or group members. They cover pure logic, state defaults, and condition evaluation using a mock `mq` module — no real EverQuest state is accessed.

### Running the unit tests

Start any character in EverQuest, then:

```text
/lua run kissassist-lua/tests/run_tests
```

kissassist does **not** need to be running. The test runner is a standalone script.

#### Standalone with LuaJIT

The same suite can also run from the repository root without EverQuest or MacroQuest:

```sh
luajit tests/run_tests.lua
```

The runner loads `tests/mock_mq.lua` when the real `mq` module is unavailable and exits with status 1 if any assertion fails. It uses the same test list and mocks as the in-game run.

### What the unit tests cover

Suites run in the order listed in `tests/run_tests.lua`. **A new `unit/test_*.lua` file must be added to that list or it won't run.**

| File | What is tested |
| --- | --- |
| `unit/test_state.lua` | All `State.*` sub-tables exist with correct default values and array sizes |
| `unit/test_utils.lua` | `timerExpired()` / `setTimer()` math; `setFlag` / `setAll` helpers; zone list text (#347): `stripListPlaceholder` (the mac's help sentence dropped, names after it kept) and `cleanZoneListPlaceholders` (rewrites those keys to the names or `NULL` / `all`), `splitList`, `listRemove` (case, spaces, `:` mark, wildcards, last entry, `\|` separators), `listSetFirst` |
| `unit/test_helpers_module.lua` | `dist2D`, `applyDAMod` (all DAMod forms: `+N`, `-N`, absolute, empty), `ownName` (the name without "'s corpse" while hovering) |
| `unit/test_cond.lua` | `Cond.evalStr()` / `Cond.eval()`: truthy/falsy `mq.parse` results, TLO-expanded comparisons including `!=`, all `TARGETCHECK` sub-conditions |
| `unit/test_config_args.lua` | `Config.parseArgs()`: roles, MA name, `assistAt` clamping, startup keyword and debug flags; `paused` starts soft-paused and isn't taken as the MA name (#353) |
| `unit/test_config_cond.lua` | `Config.parseCondArray()` with case-insensitive `\|condN` detection (#172) |
| `unit/test_config_burn.lua` | `Config.parseBurnEntry()`: `.mac` Burn layout `Spell\|Target[\|abort][\|condN]`, old UI layout tolerated |
| `unit/test_charm.lua` | `Charm.init` (charm-class flag, INI defaults), `Charm.check` (level, body type, immune lists, CharmKeep, mana), `Charm.cast` results |
| `unit/test_buffs.lua` | `State.buffs` fields for the BUFFSTATE actor system (#113) |
| `unit/test_healing_rez.lua` | Rez spells extracted from `[Heals]` into the auto-rez list; `Heal.loadList('Heals')` run again (a GUI edit) rebuilds the lists rather than appending |
| `unit/test_healing_tap.lua` | `tap` heal entries: cast on the fight target when my own HP is at or below the entry's HP%, next tap when one isn't ready, none out of combat, while pulling, on a corpse or out of range, no recast while a duration runs; DPS casts are cancelled for a hurt MA only when I'm not the MA and have a heal that isn't a tap. |
| `unit/test_debuff_attack.lua` | Debuffing extra mobs: attack goes off only right before a debuff is cast on one, stays on when nothing is due or ready, and goes back on with the kill target targeted |
| `unit/test_comms_announce.lua` | `Comms.announce` prints locally and sends an actor `ANNOUNCE` (receivers in the group/raid print it); `/dgtell all` only with DanNetOn and peers, then flagged so Lua boxes don't print it twice |
| `unit/test_merc.lua` | Merc "never assists" regression: `Mercenary.State` handling |
| `unit/test_camp_toggle.lua` | Movement modes (#362): `Control.setMode` manual / camp (here, resume, no camp) / chase, `group` and `others` broadcasts (`CAMP`, `CAMPON`, `CAMPOFF`, `STAY`, `CHASE`); the `/kactl mode` parser and command; `/makecamphere`, `/stayhere` (others only), `/chaseme` (others only), `/trackmedown`, `/campon` / `/campoff` gone; received group messages (STAY stops, CHASE turns camp off, outside the group ignored); DanNet relay as `/waithere` / `/chase on`; `${KissAssist.Mode}` |
| `unit/test_bard_aa_ready.lua` | Bard `castWhat` with an AA on cooldown: direct-cast senders (Regenother, Buffs) return `CAST_RECOVER` without stopping the medley or sending `/alt act`; queued senders aren't queued until it's ready |
| `unit/test_dps_immune.lua` | `Cast.combatCast` stops recasting a DPS spell on a mob that was immune to it, still casts it on other mobs |
| `unit/test_pull_aggro.lua` | `Utils.pullAggroID()` (the `.mac`'s `PullAggroTargetID`): XTarget-based pull aggro for normal and chain pulls (#224) |
| `unit/test_pull_arc.lua` | `Pull.pullAngles()` (the `.mac`'s `SetPullAngles`, including wrap through 0/360) and `Pull.headingTo()` (#226) |
| `unit/test_pull_ready.lua` | `Pull.pullAbilityReady()`: Melee/Pet always, Ranged via `RangedReady`, named pulls via spell/AA/disc/item readiness (#227) |
| `unit/test_pull_wait.lua` | `Pull.startPullWait()` / `Pull.pullWaiting()`: non-blocking PullWait timer, ends on expiry or aggro, sits to med when `MedOn` (#145) |
| `unit/test_pull_range.lua` | `Pull.rangeSet()` (the `.mac`'s `PullRangeSet`): range from Melee/Pet/spell/disc/AA/clicky/`Bow\|Arrow`, scaled by `PullRadiusToUse` (#225) |
| `unit/test_pull_ignore.lua` | `Pull.ignoreAdd()` / `pullIgnoreTick()`: the pull ignore list (`PullIgnore1`, `\|id\|id\|`) stays separate from MobsToIgnoreByID, no duplicates or partial-ID matches, dead entries dropped, cleared every 5 minutes (#144) |
| `unit/test_pull_map.lua` | `Pull.paintMap()` (the `.mac`'s `PaintMap`): `/mapfilter` circles painted once in camp with MQ2Map loaded, repainted after `mapSet` clears (#259) |
| `unit/test_pull_ranking.lua` | `Pull.setRanking()` (the `.mac`'s `UpdatePullRanking`) and `Pull.nameAllowed()`: `:`-marked MobsToPull entries become the pull-first list while ranking is on; off strips the marks (#146) |
| `unit/test_pull_move.lua` | `Pull.pickMoveUse()` (the `.mac`'s startup pick): nav when MQ2Nav has a mesh, else los; advpath only with a loaded path; re-picked after zoning (#264) |
| `unit/test_pull_level.lua` | `Pull.setPullLevel()` / `levelGained()` (PullLevel fixed/linked/auto/off) and `Pull.chainPullBusy()` (ChainPullHP) (#61) |
| `unit/test_pull_hold.lua` | `Pull.holdReasons()`, the Pull tab's held line: each hold (Pull off, medding, Group Watch waits, PullPause, corpse drag, PullWait, no camp, non-puller role) and the PullWith method not ready (spell recast seconds left, not memorized, Ranged) |
| `unit/test_pull_pause.lua` | PullPause (`Pull.setPullPause` / `pullPauseCheck` / `heldByCond`): pull X minutes then rest Y, idle restart, manual hold, `\|condN` hold condition (#61) |
| `unit/test_pull_role.lua` | `Pull.roleToggle()` (PullRoleToggle): pullerpettank group leader with a merc takes the group Puller role for a pull outside camp and drops it back in camp (#61) |
| `unit/test_pull_chain.lua` | `Pull.chainPullNextMob()` (the `.mac`'s `ChainPullNextMob`): mid-fight hand-off to the next pull below ChainPullHP, and every case that keeps fighting instead; chain pull is puller-only (#257) |
| `unit/test_pull_search.lua` | #488: Sub PullValidate (mac:9443-9567) and FindMobToPull (mac:8945-9304): which mob is pulled, and when none is |
| `unit/test_pull_wait_for_mob.lua` | #488: Sub WaitForMob (mac:10469): how long each puller role waits in camp for the mob |
| `unit/test_pull_retry.lua` | A failed pull retries in place (`dispatchDone`); `pullWithCast` shrinks the pull distance out of sight, retries fizzles, and stops without casting while soft-paused (#351, #353) |
| `unit/test_afk_camp_on_death.lua` | CampOnDeath camp-out (#243); while soft-paused the stranger and GM holds are skipped but GM end/unload/quit still run (#353) |
| `unit/test_pause.lua` | Soft pause (#353): `Pause.set` is idempotent, stops attack/melee/stick/nav/moveto/advpath/pet/medley and resets combat when pausing, turns MQ2Melee back on when resuming (not while backed off); `loadSettings` (`*WhilePaused`); `warnAggro` throttle |
| `unit/test_tlo.lua` | `${KissAssist}` TLO (#353): member values, registration through a faked `mq.DataType` / `mq.AddTopLevelObject`, name already in use, unregister |
| `unit/test_recorder.lua` | Flight recorder (`modules/core/recorder.lua`): messages kept with their category off, repeats counted, full rings, bad formats, `mq.cmd`/`mq.cmdf` recorded with the sending line and still sent, dump file name and content |
| `unit/test_module_paths.lua` | #439: every module named in the code and tests points to a file that exists, including `require`s inside functions |
| `unit/test_control.lua` | `Control.set` (`modules/control.lua`, the one setter): every INI key the GUI sets resolves to its state field; value conversion (booleans, numbers, `on`/off, CastingInterruptOn 62); saving under a section; side effects (TargetSwitchingOn MA-only, MaxRadius leash, BuffsOn 2 group pets, DPSOn 2, ChaseAssist, ReturnToCamp new camp, waithere, GroupWatch routing); 3c (#363): text settings kept as typed, the compound settings (MezSpell/MezAESpell `spell\|count`, PullLevel, PullPause, UseMQ2Melee 0/1/2 incl. no plugin), StickHow re-resolve, XTarHealList applied, AutoHide drops the old [General] key, AFK MQ2Posse radius; `Control.defer` / `runDeferred` (the GUI's buttons run on the main loop); `Control.setEntries` (every list saves its entries and size key and is reloaded by its module; gems/GoM read when used; unknown list, bad entries); `/togglevariable` and `/changevarint` adapters |
| `unit/test_kactl.lua` | `/kactl` verbs (#363): the router and `${KissAssist.LastResult}`; `set` (values, `toggle`, `save` under the INI section found in the default config, no value rejected); `pause on\|off\|toggle`; `stop`; `target <id>\|clear` (bad ID changes nothing; sets the forced target, #364; a PC or a PC's pet refused, an NPC's pet accepted; `${KissAssist.Target}`); `hold on\|off\|toggle` (drops our stick, leaves nav/moveto alone, never saved; `${KissAssist.Hold}`); `pullhold on\|off\|toggle` (#350: shares `pull.hold` with `set PullHold`, never saved; `${KissAssist.PullHold}`); `charm on\|off\|toggle`, `keep`, `set`, `reset`; `medley quiet` (sent only on a change); `list burn\|charmimmune add`; `list <list> remove <name>` for the five zone lists (#347: INI key rewritten, `all` for an empty pull list, live list and pull ranking updated, mez alert list 4 rebuilt, immune lists also drop that name's session IDs) and `list pull first <name> on\|off`; an add's result reports "already on the list"; `test` (queued for the main loop); 3b replacements for the mac's commands (`backoff`, `burn`, `ignore <id>\|clear`, `switch` non-MA only, `ma` group only with `group`, `cast` name + trailing ID, `debug`, `buff now`, `ini write`, `set PullRanking` rebuilds the pull list, `list toobuff`, `info`, `parse`); `Control.run` leaves LastResult alone; the deprecation notice (once per session, names the variable for `/togglevariable`/`/changevarint`, off with `LegacyCmdNotice`); the Lua-only commands they replace (`/kapause`, `/kastop`, `/katest`, `/charmon`, ...) are no longer bound |
| `unit/test_commands.lua` | Commands typed through the registered binds against the real State, Pause, Roles and `${KissAssist}` members (#471): `/debug`, `/kactl check` / `info`, `/togglevariable`, `/changevarint`, `pause`, `backoff`, `hold`, `target`, `mode`, `/makecamphere`, `/switchma`, `charm`; `LastResult` ok / error; a refused command changes nothing |
| `unit/test_load_settings.lua` | Every module's `loadSettings()` (#470): a second load takes the new config's values and leaves startup snapshots, counters and one-time commands alone; the misc gem's spell is remembered with the default gem |
| `unit/test_reload.lua` | `modules/core/reload.lua` (#470): the real startup on one config and a reload of another give the same State as a fresh start on the second, for 8 class and role pairs and with every key of `Config.defaultCfg()` changed; every module with a `loadSettings()` is in the list; what the player set up live stays; an error half way is reported |
| `unit/test_mac_commands.lua` | `[General] MacCommands` (#455): off or missing registers only `/kactl` and writes no aliases; `1` registers the 30 mac commands and syncs the aliases once |
| `unit/test_assist_retarget.lua` | `assist` with the group main assist: `/target` is sent only when the group assist target isn't already our target; follows a switch; clears our target when the main assist has none. |
| `unit/test_forced_target.lua` | The forced target in target selection (#364): `Util.forcedTarget` clears a dead or despawned target; `getCombatTarget` (MA) and `assist` (non-MA) lock onto it 300 away, ahead of their own pick and a pulled mob; `combatTargetCheck` keeps it against the group assist target and TargetSwitchingOn; backoff still wins (re-locks with `setTarget` 2); once it dies normal picking resumes. Engaging it: `rangeCheck` counts it in range 300 away; `closeInOnForced` moves to melee range (MaxRangeTo - 2), not while holding, a caster only for line of sight, and stops when the forced target is cleared mid-move; `doWeMove` doesn't walk back to camp while it's alive. |
| `unit/test_hold.lua` | `/kactl hold` (#364): `doWeMove` / `doWeChase` don't move; `zAxisCheck` doesn't press down; `checkStick` attacks but doesn't close the gap or stick (MQ2Melee: `/attack on`, not `/killthis`); `castWhat` returns `CAST_NO_RESULT` for a spell with a cast time while moving, without `/nav stop`. Hold cases also in `test_pull_hold` ("holding position" reason) and `test_cantsee` (no move back into sight). |
| `unit/test_spawnmaster.lua` | UseSpawnMaster (#345): names read from `MQ2SpawnMaster.ini` as the plugin does, alert list 5 filled, a zone without names, the setting kept for the next zone, `/kactl set UseSpawnMaster` |
| `unit/test_avoid.lua` | Avoid list and `/kactl evade` (#420): which spot is run to, trigger and release distances, name matching, AvoidOn off, pause/hold/death, `/stopcast` (not for a bard), another direction when stuck, MQ2Melee off and on again, no melee on a listed mob, going back to the fight after a run and waiting while the listed mob is near it, evade ending |
| `unit/test_walk_to_gone_mob.lua` | The walk to a mob (`Movement.checkStick`) ends when the mob dies or vanishes, and goes on while it is alive |
| `unit/test_camp_off_walk.lua` | ReturnToCamp off stops a walk back already under way (#370): `Movement.campOffStopsWalk`; the non-puller and puller nav walk backs stop the nav with no final moveto; a forced return (forceFlag 1) and a walk back with camp on still reach the final approach |
| `unit/test_clear_dead.lua` | After a rez the character stops counting as dead, also in `manual` and with DPS and melee off |
| `unit/test_named_burn.lua` | Each named gets its own burn: combat reset clears the flag set by the last one |
| `unit/test_abilities.lua` | Which mobs start a named burn (`BurnAllNamed` 1 / 2, the burn list, UseSpawnMaster), the druid / wizard group escape, rogue auto-hide, and the AE list: its check for mobs that aren't on XTarget, and going on to the next entry when one can't be cast |
| `unit/test_aliases.lua` | Tests Aliases.parse and Aliases.sync (mac LoadAliases, mac:16565-16645) |
| `unit/test_bard_burn.lua` | A burn plays the burn set until the fight ends or the burn is turned off, and its AAs stay queued (#438) |
| `unit/test_bard_med.lua` | A bard meds: med songs, or no songs and sit |
| `unit/test_bard_mez.lua` | A bard's mez is cast directly, not queued through MQ2Medley |
| `unit/test_bard_pause_medley.lua` | Bard.pauseMedley sends /stopsong once and then waits for the cast to clear (mac:3048-3052 CastBardCheck) |
| `unit/test_comms_server.lua` | Messages carry the sender's server, and ones from another server are ignored (#458), even from the same name or a group member's; a message with no server (older version) is let through |
| `unit/test_beg_cures_actors.lua` | Beg requests and the cure target list go over actors (#399); a beg that arrives twice is queued once |
| `unit/test_buffs_parse.lua` | Buffs._parseEntry (mac:4233-4272 parse + Dual normalization) and the #298 Dual + Mana/End extension (Buffs._dualRegen) |
| `unit/test_campfire.lua` | Gap 4: Campfire.decidePlace (Sub Campfire, mac:12855) and Campfire.decideBack (Sub CampfireBack, mac:13392) |
| `unit/test_cantsee.lua` | Event_CantSee: what each role does when it loses sight of the target |
| `unit/test_cast_disc_fired.lua` | castDisc reports CAST_SUCCESS only when the disc went on cooldown |
| `unit/test_cast_rank.lua` | Utils.resolveCastRank (castWhat) and Utils.resolveSpellRank (buffs, pull) |
| `unit/test_comms_chat_relay.lua` | #243: guild/fellowship chat relay over actors (GuildChat / FellowshipChat; mac Event_GUEQBC / Event_FSEQBC, mac:11589-11607), gated by [General] ChatRelay 1 guild / 2 fellowship / 3 both |
| `unit/test_config_scan_ini.lua` | #243: /kisscheck runs the mac's INI spell-name check (ScanIni mac:12972-13088) |
| `unit/test_dps_gates.lua` | `Cast.combatCast`: what keeps a `[DPS]` entry from being cast (mob HP, DPSSkip, conditions, its timer) and how long it waits afterwards (duration, DAMod, `once` / `maonce`, DPSInterval); `Cast.doBurn` targets and conditions |
| `unit/test_gap14_small.lua` | Gap 14 small items: Cast.stopMoving (mac StopMoving, mac:10025) and BeforeAttack command |
| `unit/test_gothit.lua` | Event_GotHit's response: pet tanks, MoveWhenHit, a puller hit while waiting |
| `unit/test_group_pet_buffs.lua` | #333 item 4: BuffsOn=2 also buffs group members' pets, checked over DanNet (mac:4579-4610) |
| `unit/test_groupwatch.lua` | GroupWatch and CheckStats: who holds pulls, and until when |
| `unit/test_healing_med.lua` | DoWeMed (mac:3836): a puller below MedStart meds, and the medding flag that holds pulls clears when a mob gets on us (mac:4042-4053) or MedOn goes off |
| `unit/test_healing_ooc_rez.lua` | #335 part 2: the out-of-combat rez pass in Sub RezCheck (mac:6976-7018) |
| `unit/test_healing_cures.lua` | #488: Sub CheckCures (mac:12596-12785) and WriteDebuffs: who is cured, with which spell |
| `unit/test_healing_group_rez.lua` | #488: Sub RezCheck (mac:6834-6973), main assist, self and group: order, spell choice, retry timers |
| `unit/test_healing_corpses.lua` | #488: Sub RecoverCorpses and GrabCorpse (mac:15331): summoning and dragging corpses |
| `unit/test_healing_pet.lua` | #278 parts 2 and 3: DoPetHealStuff (mac:6777-6795) heals my own pet from the heal list's 'pet' entries, and HealAgain (mac:6383-6385) re-runs the heal pass straight after a heal lands or a cast is cancelled |
| `unit/test_healing_pet_med.lua` | #335 part 1: DoPetMedStuff (end of Sub DoWeMed, mac:4141-4163) |
| `unit/test_healing_xtar.lua` | #278 part 1: XTarHeal - heal the people in chosen XTarget slots |
| `unit/test_info.lua` | The lines of `/kactl check` and `/kactl info`, and the Config > Info tab that shows them (#378) |
| `unit/test_ui_charm_posse.lua` | The charmed pet line with Set Charmed / Reset, and Add Target to Posse (#381) |
| `unit/test_heals_mode_ui.lua` | Healing tab Heals dropdown, modes 0-4 (#358) |
| `unit/test_loot_lootly.lua` | #391: the Lootly bridge in modules/loot.lua |
| `unit/test_memmyspells_bard.lua` | #333 item 5: /memmyspells stops a bard's songs before memming (mac:14182 CastBardCheck 0) and restarts the medley afterwards (mac:14221-14224) |
| `unit/test_mez_announce.lua` | Mez results are announced to the group (#389) |
| `unit/test_mez_immune.lua` | The per-zone MezImmune list (#322); AE mez leaves out mobs that can't be mezzed |
| `unit/test_migrate_ini.lua` | `Config.migrateIni`: every setting and list of an old INI reaches the pickle, the INI is kept as `.bak`, older pickles are brought up to date |
| `unit/test_misc.lua` | Housekeeping (trades, invites, familiar, stuck cursor) and RezAcceptOn (#320) |
| `unit/test_mq2melee.lua` | #237: MQ2Melee gaps vs the mac |
| `unit/test_pull_hunter_role.lua` | #274: hunter / hunterpettank role setup from CheckRoles (mac:8735-8798) |
| `unit/test_pull_locs.lua` | #69: PullLocs no-pull areas - per zone 'Y,X\|Range' entries PullLocs1-5 in KissAssist_Info.ini (mac:14979); mobs inside one are not pulled (mac:9494) |
| `unit/test_pull_target_range.lua` | #457: before a pull, a mob more than 360 away isn't targeted, even in line of sight; it is still validated so the approach goes ahead |
| `unit/test_pull_on_return.lua` | #231: PullOnReturn - after a failed pull, look for another mob on the way back to camp (mac:10609 FindMobOnReturn) |
| `unit/test_pull_puller_role.lua` | #276: puller / pullertank / pullerpettank role setup from CheckRoles (mac:8688-8734, 8803-8826), and StickHow resolution by role (mac:8659-8743, 8840, 16362-16373) |
| `unit/test_pull_ranged_swap.lua` | Bow\|Arrow pulls swap the pull bow and ammo into the ranged/ammo slots and put the startup items back afterwards (mac PullWithRanged RSwitch 0 / 2) |
| `unit/test_rebuff_worn_off.lua` | A buff that wears off a group member early clears that member's rebuff timer, only for that buff, and only with RebuffOn |
| `unit/test_rebuff_after_death.lua` | Buffs lost to a death are cast again instead of waiting out their old timers |
| `unit/test_roles.lua` | Role setup and `/switchma` role switching (#322) |
| `unit/test_startup.lua` | `[StartupCommands]` and WinTitle (#318) |
| `unit/test_status_layout.lua` | The status button row fits every label, wrapping onto balanced rows |
| `unit/test_stuck_gems.lua` | `Cast.checkStuckGems`: detects a stuck gem and clears it with Origin |
| `unit/test_tank_combat.lua` | A tank between fights, and an offtank taking over (#333) |
| `unit/test_targeting.lua` | #488: Assist, GetCombatTarget, CombatTargetCheck, ValidateTarget and the XTarget radar: who the main assist fights, and who the others assist |
| `unit/test_fight.lua` | #488: the fight loop (when it starts and ends, the first engage, each round), CombatPet and AggroCheck |
| `unit/test_check_buffs.lua` | #488: `Buffs.checkBuffs`: when a pass runs, what each kind of `[Buffs]` entry casts and on whom, and the wait before it is cast again |
| `unit/test_pet.lua` | #488: `Pet.doPetStuff` (summoning, focus item, suspended pets, stance, hold and taunt) and `Pet.petToys` with bags, a cursor and a trade window |
| `unit/test_mez_check.lua` | #505: `Mez.check`: which mob is mezzed and when (limits, immune mobs, the main assist, failed casts), the AE mez, `Mez.aeCheck` and `Mez.breakMez` |
| `unit/test_adds_and_start.lua` | #505: `Combat.checkForCombat`: when a fight starts, the waits for the main assist and for the mob, an offtank taking over, getting into line of sight; `Combat.checkForAdds` |
| `unit/test_pull_approach.lua` | #505: carrying out a pull (`Execute.executePull`): when the puller stops, gives up or tries again on the way, pulling with a spell, melee, bow or pet, and waiting in camp for the mob |
| `unit/test_chase.lua` | #505: `Movement.doWeChase`: when to follow, with and without a mesh, the leash, mobs about, and when to stop |
| `unit/test_buff_requests.lua` | #505: buffs and pet toys other characters ask for, casting for mana, and telling the others which buffs are up (`Buffs.writeBuffs` and the pet and mercenary versions) |
| `unit/test_casting.lua` | #505: `Cast.castWhat` and what it calls: which kind of ability, readiness, target, invisible / sitting / moving, retries, cutting a cast short, pulls, AAs and items, memorizing into the misc gems and back, the buff stacking check, bards |
| `unit/test_window.lua` | #488: the KissAssist window. Draws every tab with a strict stand-in ImGui, then uses every control once with the real Control and config: no errors, commands accepted, settings kept after the config is loaded again |
| `unit/test_weave.lua` | `\|weave` DPS entries (#296) |
| `unit/test_configio.lua` | `/kactl import` (#198): sources, section choice, merge, the condition check, missing abilities, backup, waiting for the main loop's next pass, a fight or a changed setting in between, the old config back after an error, undo |
| `unit/test_spell_ranks.lua` | Spells written without their rank are found in the spellbook: `Utils.bookSlot`, pet buffs, the mez debuff spell |
| `unit/test_event_args.lua` | Chat events: "You have entered" lines that are not zoning are skipped, the take-hold check reads the line, a mob immune only to a mez's memory blur counts as mezzed, and no handler reads a capture its pattern does not have |
| `unit/test_saved_note.lua` | Combat tab Melee panel, drawn with a stand-in ImGui: the note beside a setting that is off now but saved as on, and Auto-Acquire Targets locked for a non-MA |
| `unit/test_ui_import.lua` | Import tab (#198), drawn with a stand-in ImGui: picking a character, section ticks, preview, when Import is allowed, undo's confirmation, the commands it queues |
| `unit/test_ui_api.lua` | The GUI uses the control API only (#363 phase 3c): scans every `modules/ui/*.lua` for `Config.set` / `Config.save` and for `mq.cmd`/`mq.cmdf` other than a plugin's own command (`/medley`); a new file in `modules/ui/` must be added to its `FILES` list. Every setting a tab saves can also be saved with `/kactl set ... save` |

Counts change as tests are added; the runner prints the current total.

### Expected output

```text
[TEST] Starting KissAssist unit test suite...
[PASS] test_state                 n/n
[PASS] test_utils                 n/n
...
[TEST] Suite complete: N passed, 0 failed (of N total)
```

### Coverage

The `coverage` job on each PR runs the unit tests with [LuaCov](https://github.com/lunarmodules/luacov) and shows the lines run per file in its summary, lowest first. The `coverage-report` download shows every file with the lines that never ran marked `***0`. It is for information only and has no minimum. A covered line ran; it doesn't mean that a test checked the result. The live suite isn't counted.

---

## Live Suite

`live.lua` is a script of its own that runs in-game **next to a running kissassist**. It sends `/kactl` commands and checks the results through `${KissAssist}`, the saved config and the INI files. It can't see kissassist's `State`, since each Lua script has its own. Run it before a release.

Start kissassist normally and, out of combat, run:

```text
/lua run kissassist-lua/tests/live
```

Run it on one character at a time: characters share `KissAssist_Info.ini`. It pauses kissassist while it runs and refuses to start in combat. A config chosen with the `ini` argument isn't found.

It covers:

- MacroQuest runs the `/kactl` commands, and its parser reads `${KissAssist}` and its `Paused`, `State`, `Hold`, `Target`, `Mode` and `LastResult` members
- `/kactl check` and `/kactl info` finish with live values
- The mac aliases are in `MacroQuest.ini`; the delete list is gone, `/ktdismount` is kept (skipped with `MacCommands` off, the default)
- The window title is the parsed `WinTitleText`
- The Origin AA, CastingWindow and Companion's Discipline lookups resolve
- With a pet and PetHoldOn, the pet is really on hold
- `/kactl list burn|ignore add` then `remove` of a made-up name updates `KissAssist_Info.ini`

Unit tests cover the rest: `test_stuck_gems`, `test_startup`, `test_kactl`, `test_named_burn` and `test_utils`.

Pause, hold and the forced target are put back, also after an error. The pet is left on hold if PetHoldOn. The count varies with class and surroundings.

---

## Infrastructure

| File | Purpose |
| --- | --- |
| `tests/run_tests.lua` | Unit test runner — runs the suites in its explicit list (register new `unit/test_*.lua` files there) |
| `tests/mock_mq.lua` | Programmable fake `mq` module: stubbed TLO, `cmd`, `parse`, `event`, `bind`, `delay`. No `DataType` / `AddTopLevelObject`; `test_tlo` adds fakes and removes them again |
| `tests/test_helpers.lua` | Assert utilities used by the unit tests and the live suite: `assert_eq`, `assert_true`, `assert_false`, `assert_near`, `assert_raises`, `printSummary` |

---

## What Cannot Be Automated

The following require live combat, group members, or specific game states and remain manual per the test plan:

- Combat behavior (rotations firing on real mobs, aggro, target switching)
- Heals and cures (characters taking damage)
- Buffs (group members present, buff bar inspection)
- Pulling and movement (mobs, pathing, stuck recovery)
- Pet and bard live behavior
- Cross-character `.mac` interop (Milestone 12)
- Feign death, group escape, corpse recovery
- Stranger/GM hold sequences (AFK Tools)
- Soft pause (`/kactl pause`, #353) in action: the main loop doing nothing while paused; a pause sent mid-fight, mid-pull, mid-return-to-camp, mid-chase or mid-buff-cycle stopping it at once; `HealWhilePaused` / `MoveWhilePaused` / `WarnAggroWhilePaused`; the Pause button and PAUSED status; MQ2Boxr reading `${KissAssist.Paused}`
