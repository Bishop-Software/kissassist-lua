# Changelog

Each release has a `## x.y.z` section here. It becomes the release notes on GitHub.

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
