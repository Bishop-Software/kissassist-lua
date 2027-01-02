# Changelog

Each release has a `## x.y.z` section here. It becomes the release notes on GitHub.

## 0.9.4

Fixes for buffs after a rez, mez, rezzing, the DPS list and pet toys, and YALM as a new looter choice.

To update, stop the script on every character, extract `kissassist-lua-0.9.4.zip` into MacroQuest's `lua` folder over the old version, and start it again. Your settings are kept.

**Check `UseTribute`:** it was saved but never loaded. If you have it on, burns will now turn tribute on. Turn it off if you don't want that.

### Death and rez

- After a rez, your own buffs and the group's buffs on you are cast again.
- A character that died with a mob on it buffs again after reviving in the Guild Lobby or another no-combat zone. Before, it could stay without buffs until you restarted the script.
- Rezzing works in instances of no-combat zones.

### Mez

- A mob that is only immune to the memory blur part of a mez counts as mezzed. Before, it was reported as immune and not mezzed again, and the group didn't hold its AEs near it.

### Buffs

- A buff that is blocked or won't stack is skipped or waits a minute, instead of being tried on every pass.
- A buff with missing components is turned off after the first try, not once for every group member.
- A `Summon` entry stops when nothing arrives, and tries again later.
- Buffs in the song window are shared with your other characters, so they aren't recast while they are up.

### DPS list

- `DPSOn` 2 waits for the global cooldown instead of skipping the entry.
- A spell that doesn't take hold waits before it is tried again.
- An entry for a group member, pet or main assist that isn't there is skipped. Before, it could be cast on your current target.
- Tribute you turned on by hand is no longer switched off after a burn.

### Pets

- Fixed an error when your pet already had a buff that was cast on it.
- A pet toy that wasn't made no longer stops the rest of the list, and is tried again after a minute, up to 3 times per pet.
- The pet focus item is always swapped back after summoning.

### Looting

- `LootWith` has a new choice, `yalm`, for YALM (Yet Another Loot Manager). It's in the Looter dropdown on the Loot tab too. Run YALM once by hand first: its first run may install two Lua packages and build its item database.
- Turning `LootOn` back on resumes a looter you paused with `/lua pause`.

### Window

- The status panel shows how much is left in your power source.
- Long camp locations and zone names fit, and the camp's zone is only shown when you're in another one.

### Under the hood

- The casting, buff, healing and pet code was split into smaller files. Apart from the fixes above it should work as before; please report anything that doesn't.

## 0.9.3

More fixes for the beta, in casting, mez, burns, buff requests, pulling and chasing. If you have a healer, please update: in 0.9.2 a cast that should go on, such as a rez or a mez, can be cancelled because someone needs a heal.

To update, stop the script on every character, extract `kissassist-lua-0.9.3.zip` into MacroQuest's `lua` folder over the old version, and start it again. Your settings are kept.

### Casting

- Rez, group escape, mez, charm, pull and corpse summon casts are no longer cancelled when someone needs a heal. A dead player who hasn't released doesn't count as needing one.
- New with Casting Interrupt (on by default): a heal stops when its target no longer needs it, and a buff stops when a mob attacks or its target dies or goes out of range. Healers will cancel more heals than before.
- A cancelled rez is no longer announced as done, and is tried again.
- A heal in your list that you don't have no longer keeps the next one from being tried.
- Waiting for a buff to memorize ends when a mob attacks you.

### Mez

- A new add in the place of a mezzed mob is mezzed right away.
- After a failed AE mez, the next try comes when the gem is ready, not half an hour later.
- Mobs that no longer fight you are not mezzed. `MezOn` 2 never casts the AE mez.
- The AE mez is held while NPCs that aren't fighting you stand within its range, so in crowded camps it is cast less often.

### Fights and burns

- Pausing while waiting for a target or for a mob to arrive no longer ends in an attack.
- With DPS and melee off, `/kactl burn` works and every named gets its own burn. Healers with a Burn list will now use it; turn `BurnOn` off if you don't want that.
- Adds are announced without a camp too.

### Buffs and pet toys for others

- A buff request ends when the other character already has the buff or has left the zone, and is no longer lost while the spell recovers.
- `|Mana|` entries follow their condition, and a health limit of 0 means no limit.
- Other characters' pets get all the pet toys in your list. Each pet gets them once, until you restart KissAssist.

### Pulling

- A mob pulled from the edge of `MaxRadius` is brought home like any other. One that's out of range from there is given up at once.
- Bow pulls move closer when the mob is too far away, and switch to melee when it's within 30.
- A mob that attacks on the way becomes the target.
- A pet pull that never gets aggro is given up after about 30 seconds.

### Chasing

- Chasing stays on when the leader is out of sight, and goes on when they can be reached again.
- A rooted or stuck character goes on healing and buffing after 5 seconds.
- Following a pet or mercenary no longer changes your target.

## 0.9.2

More fixes for the beta. If you have a bard, please update before you change songs in the window: 0.9.0 and 0.9.1 can erase song conditions you wrote yourself.

To update, stop the script on every character, extract `kissassist-lua-0.9.2.zip` into MacroQuest's `lua` folder over the old version, and start it again. Your settings are kept.

### Bards

- Editing a song set on the Bard tab keeps the conditions you wrote yourself in your MQ2 character INI. They show as "(own)", with the text in the tooltip. Conditions that an earlier version already erased can't be restored.

### Buffs

- A clicky item in the buff list works without a tag. If you have old entries like that, they will now be clicked: check your list.
- `|MA` also buffs a main assist outside your group.
- `|mgb` casts Tranquil Blessings, then the buff, out of combat. Without that AA the entry is turned off, with a message.
- A buff you cast on your pet to get its effect yourself, like Symbiosis, is cast on the pet.
- `PowerSource` puts on the next one when the worn one is empty. If it attunes, that is confirmed for you.

### Pets

- `PetSpell` can be an item or an AA, like the mage epic.
- A pet toy that failed is tried again, at most once a minute. So is one whose condition becomes true later.
- An item on your cursor no longer turns Pet Toys off. It goes in your bags first.
- With `PetSuspend`, a failed summon is tried again before the suspend AA is used.
- Your own pet no longer gets the first three heirlooms, as in the mac.

### Window

- Healing > Cures: Self can be turned off again, and clearing a cure's name empties the row.
- An `AutoFireOn` value other than 0, 1 or 2 no longer breaks the window.

## 0.9.1

Fixes for the first beta. If you use 0.9.0, please update: two of these bugs could leave a character standing still in a fight.

To update, stop the script on every character, extract `kissassist-lua-0.9.1.zip` into MacroQuest's `lua` folder over the old version, and start it again. Your settings are kept.

### Fighting

- A character that feigned or went invisible to drop aggro (an aggro entry like `Feign Death|80|>`) could get stuck until you stood them up by hand. They now stand up or become visible again after 2 seconds and fight on.
- In zones with a `MezImmune` list, the main assist could fail to pick a target when several mobs attacked.
- Mobs on `MobsToIgnore` are now left alone in fights too, not only when pulling, unless they're on your XTarget.
- `DebuffOn` now works with `DPSOn` off. If you turned DPS off to keep a character from casting on mobs, check their Debuff setting too.

### Pulling

- Chain pulling now finds the last mob in range. Before, it could skip it.
- With `MobsToPullFirst`, if the nearest mob of a name can't be pulled, the next one of that name is tried.
- A mob someone else is already fighting is put on the pull ignore list, so the puller moves on instead of targeting it again.
- With `UseSpawnMaster=1`, mobs on the MQ2SpawnMaster list are treated as named when pulling.

### Healing

- With `CuresOn=3` (group only) and no group, a character now cures itself.
- Summoning corpses stops when the coffins run out.

## 0.9.0

The first public beta of KissAssist Lua, a rewrite of `kissassist.mac` in Lua. It keeps the mac's roles, settings and `KissAssist_<Character>.ini` format, and adds an in-game window for nearly every setting.

It's a beta: a tank, a bard and a beastlord have played with it regularly, but many classes and roles haven't yet. Please try it on one character first.

### Getting started

You need MacroQuest with **MQ2Lua**, **MQ2MoveUtils**, **MQ2Exchange**, **MQ2Rez** and **MQ2Posse**. Bards also need **MQ2Medley**.

1. Download `kissassist-lua-0.9.0.zip` below and extract it into MacroQuest's `lua` folder, so that `lua/kissassist-lua/init.lua` exists.
2. In game, start your tank with `/lua run kissassist-lua tank`, and the others with `/lua run kissassist-lua assist <tank's name>`.
3. Type `/kactl ui on` to open the settings window.

The [wiki](https://github.com/Bishop-Software/kissassist-lua/wiki) has a [Quick Start](https://github.com/Bishop-Software/kissassist-lua/wiki/Quick-Start) and covers every setting and command.

### If you use kissassist.mac

- **Your INI is converted the first time you start.** The settings are copied to a new file in `config/kissassist-lua`, and your INI is renamed to `KissAssist_<Character>.ini.bak`. To go back to the mac, rename it to `.ini` again.
- **The mac's commands are off by default.** Everything is under one command, `/kactl`, so `/burn`, `/backoff`, `/chaseon` and the rest won't work at first. To keep using them, for example in hotkeys, turn on **KissAssist.mac Commands** under **Config → Settings** and restart the script. The [Slash Commands](https://github.com/Bishop-Software/kissassist-lua/wiki/Slash-Commands) page lists the `/kactl` version of each one.
- **Bards use MQ2Medley instead of MQ2Twist.** Move your songs into MQ2Medley song sets; the [Bard](https://github.com/Bishop-Software/kissassist-lua/wiki/Bard) page explains how.
- **Looting works differently.** The mac's corpse looting isn't included. `LootOn` can run [Lootly](https://www.redguides.com/community/resources/lootly.2196/) (a separate Lua script) or MQ2LootManager instead.
- **Not included:** the DPS meter and pulling along MQ2AdvPath paths.

### New compared with the mac

- An in-game window for settings. Most changes apply right away and are saved.
- Your characters share buffs, debuffs, camp, chase and main assist changes directly, without EQBC or DanNet.
- `/kactl pause` stops a character without ending the script, and `/kactl evade` moves it away from a mob.
- Copy settings from one character to another with `/kactl import`. They apply right away, and you can undo the import.
- Config > Info checks your spell, item and AA names for mistakes, and shows aggro and zone details.
- Bards can play a separate song set during a burn.
- `/kactl debug dump` saves recent activity to a file for bug reports.

### Lightly tested

These work in our tests but have had little or no real play yet. Reports are especially welcome:

- Healers: heal thresholds, cures and rezzes
- Pulling: the puller and hunter roles, and each pull method
- Pet tanks, enchanter mez, and charm
- Off tanks taking over when the main assist dies
- Groups that mix this script with characters on `kissassist.mac`
- Looting with Lootly or MQ2LootManager
- AFK tools, fellowship campfires, chat relay, corpse summoning and group evac

### Reporting a problem

Type `/kactl debug dump` soon after it happens, then open an [issue](https://github.com/Bishop-Software/kissassist-lua/issues) saying what you expected and what happened. The file is saved in MacroQuest's `logs` folder and can contain character names, so check it before you attach it.

### Credits

KissAssist was created by Maskoi and is maintained for RedGuides by Ctaylor22. The pet tank roles were developed by TreeHuginDruid. Charm and the move to MQ2Medley for bards drew on [KissAssist_charm](https://github.com/grimmier378/KissAssist_charm) by grimmier378. Thanks to everyone who has contributed to the mac over the years.
