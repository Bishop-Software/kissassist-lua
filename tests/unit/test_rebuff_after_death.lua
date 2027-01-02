-- tests/unit/test_rebuff_after_death.lua
-- Dying strips buffs, but the per-member rebuff timers kept the old durations, so
-- |Dual|<buff>|Me clickies weren't clicked again until they ran out. The ImDead
-- event clears my own timers and tells the group (DIED) to clear theirs for me.
---@diagnostic disable: need-check-nil
local M = {}

function M.run(TH, MockMQ)
    TH.setSuite('test_rebuff_after_death')

    local sent, handler = {}, nil
    package.loaded['actors'] = {
        register = function(_, cb)
            handler = cb
            return { send = function(_, msg) sent[#sent + 1] = msg end }
        end,
    }
    package.loaded['modules.core.config'] = {
        parseCondArray = require('modules.core.config').parseCondArray,
        get = function(_, _, default) return default end,
    }
    for _, name in ipairs({ 'modules.buffs', 'modules.control.comms', 'modules.control.events' }) do
        package.loaded[name] = nil
    end
    local Buffs  = require('modules.buffs')
    local Comms  = require('modules.control.comms')
    local Events = require('modules.control.events')
    MockMQ.set('TLO.Plugin', function() return { IsLoaded = function() return false end } end)

    local st = {
        session = { iAmDead = false }, misc = {}, combat = {}, timers = {},
        pet = { toysArray = {} }, buffs = { buffsArray = {}, petBuffsArray = {} },
    }
    local utils = { debug = function() end }
    Buffs.init(st, utils, {}, {}, nil, {})
    Comms.init(st, utils)

    -- Catch the handlers Events registers.
    local mq = require('mq')
    local realEvent, onDead, onRezzed = mq.event, nil, nil
    mq.event = function(_, pattern, cb)
        if pattern == 'You died.' then onDead = cb end
        if pattern == 'You are being resurrected...' then onRezzed = cb end
    end
    Events.register(st, utils, {}, {}, Comms)
    mq.event = realEvent

    local function seed()
        MockMQ.set('TLO.Me.CleanName', 'Tank')
        MockMQ.set('TLO.Me.ID', 100)
        MockMQ.set('TLO.Group.Members', 2)
        MockMQ.set('TLO.Group.Member', function(j)
            return { ID = function() return ({ [0] = 100, 201, 202 })[j] end }
        end)
        st.buffs.slotTimers = { { [0] = 9e9, 9e9, 9e9 }, { [0] = 9e9, 9e9, 9e9 } }
        st.buffs.memberBuffs       = { [201] = { Haste = 9e9 }, [202] = { Haste = 9e9 } }
        st.buffs.memberBuffsExpiry = { [201] = 9e9, [202] = 9e9 }
        st.timers.readBuffs = 9e9
        sent = {}
    end

    -- I die.
    seed()
    TH.assert_not_nil(onDead, 'ImDead handler registered')
    if onDead then onDead() end
    TH.assert_true(st.session.iAmDead, 'I died: iAmDead set')
    TH.assert_eq(st.buffs.slotTimers[1][0], 0, 'I died: my timer cleared, entry 1')
    TH.assert_eq(st.buffs.slotTimers[2][0], 0, 'I died: my timer cleared, entry 2')
    TH.assert_eq(st.buffs.slotTimers[1][1], 9e9, 'I died: a living member keeps their timer')
    TH.assert_eq(st.timers.readBuffs, 0, 'I died: next buff pass is not throttled')
    TH.assert_eq(sent[1] and sent[1].msgType, 'DIED', 'I died: the group is told')
    TH.assert_eq(sent[1] and sent[1].spawnID, 100, 'I died: with my spawn ID')

    -- I buffed after reviving, then get rezzed: those buffs are gone too.
    seed()
    st.session.iAmDead = false
    TH.assert_not_nil(onRezzed, 'Rezzed handler registered')
    if onRezzed then onRezzed() end
    TH.assert_false(st.session.iAmDead, 'I got rezzed: not dead')
    TH.assert_eq(st.buffs.slotTimers[1][0], 0, 'I got rezzed: my timer cleared, entry 1')
    TH.assert_eq(st.buffs.slotTimers[2][0], 0, 'I got rezzed: my timer cleared, entry 2')
    TH.assert_eq(st.buffs.slotTimers[1][1], 9e9, 'I got rezzed: the others keep their timers')
    TH.assert_eq(st.timers.readBuffs, 0, 'I got rezzed: next buff pass is not throttled')
    TH.assert_eq(sent[1] and sent[1].msgType, 'DIED', 'I got rezzed: the group drops its timers for me')
    TH.assert_eq(sent[1] and sent[1].spawnID, 100, 'I got rezzed: with my spawn ID')

    -- A group member dies.
    seed()
    handler({ content = { msgType = 'DIED', from = 'Cleric', spawnID = 202 } })
    TH.assert_eq(st.buffs.slotTimers[1][2], 0, 'member died: their timer cleared, entry 1')
    TH.assert_eq(st.buffs.slotTimers[2][2], 0, 'member died: their timer cleared, entry 2')
    TH.assert_eq(st.buffs.slotTimers[1][0], 9e9, 'member died: my timer kept')
    TH.assert_eq(st.buffs.slotTimers[1][1], 9e9, 'member died: the other member keeps theirs')
    TH.assert_eq(st.buffs.memberBuffs[202], nil, 'member died: their old buff list dropped')
    TH.assert_not_nil(st.buffs.memberBuffs[201], 'member died: the other list kept')

    -- Someone outside the group dies.
    seed()
    handler({ content = { msgType = 'DIED', from = 'Stranger', spawnID = 999 } })
    TH.assert_eq(st.buffs.slotTimers[1][1], 9e9, 'outsider died: timers kept')
    TH.assert_eq(st.timers.readBuffs, 9e9, 'outsider died: throttle kept')

    -- Buff Now: timers are dropped wherever the real buffs can be checked.
    seed()
    st.buffs.memberBuffsExpiry[201] = 0  -- old list
    Buffs.recheckTimers()
    TH.assert_eq(st.buffs.slotTimers[1][0], 0, 'buff now: my timer dropped, entry 1')
    TH.assert_eq(st.buffs.slotTimers[2][0], 0, 'buff now: my timer dropped, entry 2')
    TH.assert_eq(st.buffs.slotTimers[1][2], 0, 'buff now: dropped for a member with a fresh buff list')
    TH.assert_eq(st.buffs.slotTimers[1][1], 9e9, 'buff now: kept for a member with an old list')
    st.buffs.memberBuffs = {}
    st.buffs.slotTimers  = { { [0] = 9e9, 9e9, 9e9 } }
    Buffs.recheckTimers()
    TH.assert_eq(st.buffs.slotTimers[1][2], 9e9, 'buff now: kept for a member without a list (mercenary)')

    for _, name in ipairs({ 'actors', 'modules.buffs', 'modules.control.comms', 'modules.control.events', 'modules.core.config' }) do
        package.loaded[name] = nil
    end
end

return M
