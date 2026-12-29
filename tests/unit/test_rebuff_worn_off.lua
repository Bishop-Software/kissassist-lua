-- tests/unit/test_rebuff_worn_off.lua
-- "Your X spell has worn off of Y." clears Y's rebuff timer for X (mac:12241), so a buff
-- lost early is cast again on the next pass instead of when it would have run out.
---@diagnostic disable: need-check-nil
local M = {}

function M.run(TH, MockMQ)
    TH.setSuite('test_rebuff_worn_off')
    package.loaded['modules.core.config'] = {
        parseCondArray = require('modules.core.config').parseCondArray,
        get = function(_, _, default) return default end,
    }
    package.loaded['modules.buffs'] = nil
    local Buffs  = require('modules.buffs')
    local Events = require('modules.control.events')
    MockMQ.set('TLO.Plugin', function() return { IsLoaded = function() return false end } end)

    local st = {
        session = { iAmABard = false }, misc = {}, combat = {}, timers = {},
        pet = { toysArray = {} }, buffs = { buffsArray = {}, petBuffsArray = {} },
    }
    local utils = { debug = function() end }
    Buffs.init(st, utils, {}, {}, nil, {})
    TH.assert_true(st.buffs.rebuffOn, 'RebuffOn is on by default')

    -- Catch the handler Events registers.
    local mq = require('mq')
    local realEvent, onWornOff = mq.event, nil
    mq.event = function(_, pattern, cb)
        if pattern == 'Your #1# spell has worn off of #2#.' then onWornOff = cb end
    end
    Events.register(st, utils, {}, {}, nil)
    mq.event = realEvent

    local FAR = 9e9
    -- The timers after a buff wears off: 'entry:slot' for each cleared one.
    local function cleared(spell, target, o)
        o = o or {}
        MockMQ.set('TLO.Me.Name', 'Shaman')
        MockMQ.set('TLO.Group.Members', 2)
        MockMQ.set('TLO.Group.Member', function(j)
            return { ID = function() return ({ [0] = 100, 201, 202 })[j] end,
                     Name = function() return ({ [0] = 'Shaman', 'Tank', 'Cleric' })[j] end }
        end)
        MockMQ.set('TLO.Spell', function() return { TargetType = function() return o.tt or 'Single' end } end)
        st.session.iAmABard     = o.bard == true
        st.buffs.rebuffOn       = o.rebuff ~= false
        st.buffs.forceBuffs     = false
        st.combat.aggroTargetID = o.aggro or ''
        st.buffs.buffsArray     = { { name = 'Focus' }, { name = 'Horn|Dual|War Cry|cond3' }, { name = 'Focus of Others Rk. II' } }
        st.buffs.slotTimers     = {}
        for i = 1, 3 do st.buffs.slotTimers[i] = { [0] = FAR, FAR, FAR } end
        st.buffs.memberBuffs    = { [201] = { Focus = FAR, Haste = FAR }, [202] = { Focus = FAR } }
        st.timers.readBuffs     = FAR
        onWornOff(string.format('Your %s spell has worn off of %s.', spell, target), spell, target)
        local out = {}
        for i = 1, 3 do
            for j = 0, 2 do if st.buffs.slotTimers[i][j] == 0 then out[#out + 1] = i .. ':' .. j end end
        end
        return table.concat(out, ' ')
    end

    TH.assert_eq(cleared('Focus Rk. III', 'Tank'), '1:0 1:1', 'worn off the tank: only that buff, only the tank and me')
    TH.assert_eq(st.timers.readBuffs, 0, 'the next pass is not throttled')
    TH.assert_nil(st.buffs.memberBuffs[201].Focus, 'the old buff list no longer says the tank has it')
    TH.assert_eq(st.buffs.memberBuffs[201].Haste, FAR, 'the rest of the list is kept')
    TH.assert_eq(st.buffs.memberBuffs[202].Focus, FAR, 'another member\'s list is kept')
    TH.assert_false(st.buffs.forceBuffs, 'single-target buff: group buffs are not all recast')
    TH.assert_eq(cleared('War Cry', 'Cleric'), '2:0 2:2', '|Dual: matched by the buff it gives')
    TH.assert_eq(cleared('Focus of Others', 'Tank'), '3:0 3:1', 'the entry has the rank and the message does not')
    TH.assert_eq(cleared('Focus', 'Tank', { aggro = '55' }), '1:0 1:1', 'lost in a fight: cleared for afterwards')
    cleared('Focus', 'Tank', { tt = 'Group v2' })
    TH.assert_true(st.buffs.forceBuffs, 'group spell: forced, since I still have it')

    TH.assert_eq(cleared('Slow', 'Tank'), '', 'not in the buff list: nothing')
    TH.assert_eq(st.timers.readBuffs, FAR, 'not in the buff list: no extra pass')
    TH.assert_eq(cleared('Focus', 'a gnoll'), '', 'not in the group: nothing')
    TH.assert_eq(cleared('Focus', 'Shaman'), '', 'my own: nothing')
    TH.assert_eq(cleared('Focus', 'Tank', { rebuff = false }), '', 'RebuffOn off: nothing')

    TH.assert_eq(cleared('War Cry', 'Tank', { bard = true }), '2:0 2:1', 'a bard: a buff in the list counts')
    TH.assert_eq(cleared('War March', 'Tank', { bard = true }), '', 'a bard: a song from the medley does not')
    TH.assert_eq(st.timers.readBuffs, FAR, 'a bard: a song starts no extra pass')

    package.loaded['modules.core.config'] = nil
end

return M
