# KissAssist Lua

A Lua port of `kissassist.mac`, the multi-class EverQuest automation macro, for [MacroQuest](https://github.com/macroquest/macroquest)'s MQ2Lua plugin.

## Install

You need a working MacroQuest install with the MQ2Lua plugin loaded. Put this project in MacroQuest's `lua` folder as `kissassist-lua`, so that `lua/kissassist-lua/init.lua` exists. Then, in game:

```text
/lua run kissassist-lua
```

The [wiki](https://github.com/Bishop-Software/kissassist-lua/wiki) has the full [installation](https://github.com/Bishop-Software/kissassist-lua/wiki/Installation) and [quick start](https://github.com/Bishop-Software/kissassist-lua/wiki/Quick-Start) guides, settings and commands.

## Reporting a problem

Run `/kactl debug dump` soon after it happens, then open an [issue](https://github.com/Bishop-Software/kissassist-lua/issues) that says what you expected and what happened. The dump can contain character names, so check it before you attach it.

## Development

The unit tests run against a mocked `mq` module, so they don't need EverQuest. Run them from the repository root with LuaJIT, the Lua version MacroQuest uses:

```text
luajit tests/run_tests.lua
```

New code needs unit tests in the same pull request, and a bug fix needs a test that fails without it. Add a new suite to the list in `tests/run_tests.lua`, or it won't run. If something can't be tested with the mock, say so in the pull request and how you checked it in game.

See [tests/README.md](tests/README.md) for what each suite covers and what has to be checked in game.

## Branches and Releases

- **develop** — the default branch. Start `feature/*` and `fix/*` branches here and open pull requests back to it.
- **main** — released code only. Every merge into it publishes a release.

To release:

1. Create `release/x.y.z` from `develop`.
2. Set `Config.VERSION` in `modules/core/config.lua` and add a `## x.y.z` section to `CHANGELOG.md`. That section becomes the release notes.
3. Open a pull request to `main` and merge it with a merge commit. GitHub Actions tags `vx.y.z` and publishes the zip. Versions below 1.0.0 are published as pre-releases.
4. Open a pull request from `main` to `develop` and merge it with a merge commit.

For an urgent fix, do the same from a `hotfix/x.y.z` branch created from `main`.

## Credits

KissAssist was created by Maskoi and is maintained for RedGuides by Ctaylor22. The pet tank roles were developed by TreeHuginDruid. Charm and the move to MQ2Medley for bards drew on [KissAssist_charm](https://github.com/grimmier378/KissAssist_charm) by grimmier378. Thanks to everyone who has contributed to the mac over the years.

For the original macro, see its [documentation](https://kissassist.com/) and its [forum on RedGuides](https://www.redguides.com/community/forums/kissassist.121/).

## License

GNU General Public License v3 — see [LICENSE](LICENSE) for details.
