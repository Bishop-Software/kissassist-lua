-- tests/unit/test_comms_server.lua
-- Actor broadcasts reach characters on other servers too (#458): every message
-- carries the sender's server, and one from another server is ignored.
---@diagnostic disable: need-check-nil
local M = {}

function M.run(TH, MockMQ)
    TH.setSuite('test_comms_server')
    local saved = {
        actors = package.loaded['actors'],
        events = package.loaded['modules.control.events'],
    }
    local sent, addressed, handler = {}, {}, nil
    package.loaded['actors'] = {
        register = function(_, cb)
            handler = cb
            return { send = function(_, msg) sent[#sent + 1] = msg end }
        end,
        send = function(addr, msg) addressed[#addressed + 1] = { addr = addr, msg = msg } end,
    }
    local begs = {}
    package.loaded['modules.control.events'] = {
        kaBeg   = function(who) begs[#begs + 1] = who end,
        petToys = function() end,
    }
    package.loaded['modules.control.comms'] = nil
    local Comms = require('modules.control.comms')
    local state = {
        session = { danNetOn = false },
        buffs   = { memberBuffs = {}, memberBuffsExpiry = {} },
        heal    = { groupDebuffs = {} },
    }

    MockMQ.reset()
    MockMQ.set('TLO.Me.CleanName', 'Shaman')
    MockMQ.set('TLO.EverQuest.Server', 'alpha')
    Comms.init(state, { debug = function() end })

    -- Sending
    Comms.broadcast('BEG', { what = 'BEGFORBUFFS' })
    TH.assert_eq(sent[1] and sent[1].server, 'alpha', 'broadcast: carries our server')
    Comms.send('Wizard', 'PETBUFFA', { reqID = 1 })
    TH.assert_eq(addressed[1] and addressed[1].msg.server, 'alpha', 'send: carries our server')
    TH.assert_eq(addressed[1] and addressed[1].addr.server, 'alpha', 'send: addressed to our server')

    -- My buffs and songs, with the time left
    local function window(list)
        return function(i)
            local b = list[i] or {}
            return { Name = function() return b[1] end, Duration = { TotalSeconds = function() return b[2] end } }
        end
    end
    MockMQ.set('TLO.Me.MaxBuffSlots', 5)
    MockMQ.set('TLO.Me.Buff', window({ { 'Haste', 600 }, [5] = { 'Aura:Permanent' } }))
    MockMQ.set('TLO.Me.Song', window({ { 'Growth', 30 }, [30] = { 'Tempo', 12 } }))
    Comms.broadcastBuffState()
    local mine = sent[#sent].buffs
    TH.assert_eq(mine.Haste, 600, 'buff state: a buff with its time')
    TH.assert_eq(mine.Aura, 0, 'buff state: without ":Permanent"')
    TH.assert_eq(mine.Growth, 30, 'buff state: a buff in the song window')
    TH.assert_eq(mine.Tempo, 12, 'buff state: the last song slot')

    -- Receiving
    local function beg(server, from)
        begs = {}
        handler({ content = { msgType = 'BEG', from = from or 'Wizard', what = 'BEGFORBUFFS', server = server } })
        return #begs
    end
    TH.assert_eq(beg('alpha'), 1, 'same server: handled')
    TH.assert_eq(beg('ALPHA'), 1, 'same server in another case: handled')
    TH.assert_eq(beg('beta'), 0, 'another server: ignored')
    TH.assert_eq(beg(nil), 1, 'no server (older version): handled')
    TH.assert_eq(beg('alpha', 'Shaman'), 0, 'our own broadcast: still ignored')

    -- Spawn IDs are per server: another server's must not land on ours
    local function buffState(server)
        handler({ content = { msgType = 'BUFFSTATE', from = 'Cleric', spawnID = 77, server = server,
            buffs = { Aego = 600 } } })
        return state.buffs.memberBuffs[77]
    end
    TH.assert_nil(buffState('beta'), 'BUFFSTATE from another server: not stored')
    TH.assert_not_nil(buffState('alpha'), 'BUFFSTATE from our server: stored')

    -- A group member's name on another server doesn't count as our group
    MockMQ.set('TLO.Group.Member', function(name) return { Index = function() return name == 'Tank' and 1 or nil end } end)
    local function switch(server)
        state.session.pendingSwitchMA = nil
        handler({ content = { msgType = 'SWITCHMA', from = 'Tank', newMA = 'Tank', server = server } })
        return state.session.pendingSwitchMA
    end
    TH.assert_not_nil(switch('alpha'), 'SWITCHMA from a group member: queued')
    TH.assert_nil(switch('beta'), 'SWITCHMA from that name on another server: ignored')

    -- Our own server not known: nothing to compare with
    MockMQ.set('TLO.EverQuest.Server', nil)
    TH.assert_eq(beg('beta'), 1, 'own server unknown: handled')

    package.loaded['actors'] = saved.actors
    package.loaded['modules.control.events'] = saved.events
    package.loaded['modules.control.comms'] = nil
    MockMQ.reset()
end

return M
