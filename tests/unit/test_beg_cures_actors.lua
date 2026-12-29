-- tests/unit/test_beg_cures_actors.lua
-- #399: beg requests go over actors (they were /bc, EQBC only), with the mac's
-- text over DanNet only with DanNetOn for .mac boxes; a beg that arrives twice
-- (actor message plus /dgtell chat line) is queued once; and the cure target
-- list includes the boxes that sent DEBUFFS over actors, not only the ones in
-- this MacroQuest folder's KissAssist_Buffs.ini.
---@diagnostic disable: need-check-nil
local M = {}

function M.run(TH, MockMQ)
    TH.setSuite('test_beg_cures_actors')

    -- ── Comms: sending ─────────────────────────────────────────────────────
    local sent, handler = {}, nil
    package.loaded['actors'] = {
        register = function(_, cb)
            handler = cb
            return { send = function(_, msg) sent[#sent + 1] = msg end }
        end,
    }
    local begs, toys = {}, {}
    package.loaded['modules.control.events'] = {
        kaBeg   = function(who, what) begs[#begs + 1] = tostring(who) .. ':' .. tostring(what) end,
        petToys = function(pet) toys[#toys + 1] = tostring(pet) end,
    }
    package.loaded['modules.control.comms'] = nil
    local Comms = require('modules.control.comms')
    local cstate = { session = { danNetOn = false } }
    MockMQ.reset()
    Comms.init(cstate, { debug = function() end })

    local function cseed(danNetOn)
        MockMQ.reset()
        MockMQ.set('TLO.Me.CleanName', 'Shaman')
        cstate.session.danNetOn = danNetOn
        sent = {}
    end

    cseed(false)
    Comms.broadcast('BEG', { what = 'BEGFORBUFFS' })
    TH.assert_eq(sent[1] and sent[1].msgType, 'BEG', 'beg: actor message BEG')
    TH.assert_eq(sent[1] and sent[1].what, 'BEGFORBUFFS', 'beg: carries what')
    TH.assert_eq(sent[1] and sent[1].from, 'Shaman', 'beg: carries the requester')
    TH.assert_eq(#MockMQ.calls(), 0, 'beg, DanNetOn=0: no slash command (no /bc, no /dgtell)')

    cseed(true)
    Comms.broadcast('BEG', { what = 'BEGFORITEMS' })
    TH.assert_true(MockMQ.cmdCalled('/dgtell all KABeg for Shaman BEGFORITEMS 0'),
        'beg, DanNetOn=1: the mac text over DanNet for .mac boxes')
    TH.assert_eq(#sent, 1, 'beg, DanNetOn=1: still sent over actors')

    cseed(false)
    Comms.broadcast('PETTOYS', { pet = 'Kabobab' })
    TH.assert_eq(sent[1] and sent[1].msgType, 'PETTOYS', 'pet toys: actor message PETTOYS')
    TH.assert_eq(sent[1] and sent[1].pet, 'Kabobab', 'pet toys: carries the pet')
    TH.assert_eq(#MockMQ.calls(), 0, 'pet toys, DanNetOn=0: no slash command')
    cseed(true)
    Comms.broadcast('PETTOYS', { pet = 'Kabobab' })
    TH.assert_true(MockMQ.cmdCalled('/dgtell all PetToysPlease Kabobab'), 'pet toys, DanNetOn=1: mac text over DanNet')

    -- ── Comms: receiving ───────────────────────────────────────────────────
    cseed(false)
    handler({ content = { msgType = 'BEG', from = 'Wizard', what = 'BEGFORBUFFS' } })
    TH.assert_eq(begs[1], 'Wizard:BEGFORBUFFS', 'BEG received: Events.kaBeg(sender, what)')
    handler({ content = { msgType = 'PETTOYS', from = 'Mage', pet = 'Gobaner' } })
    TH.assert_eq(toys[1], 'Gobaner', 'PETTOYS received: Events.petToys(pet)')
    handler({ content = { msgType = 'BEG', from = 'Shaman', what = 'BEGFORBUFFS' } })
    TH.assert_eq(#begs, 1, 'own BEG echo: ignored')

    package.loaded['actors']         = nil
    package.loaded['modules.control.comms']  = nil
    package.loaded['modules.control.events'] = nil

    -- ── Events: a repeat beg is queued once ────────────────────────────────
    local Events = require('modules.control.events')
    local estate = {
        combat = { eventFlag = false },
        buffs  = {
            buffsOn = true, kaBegForList = '', kaBegForPetList = '',
            buffsArray = { { name = 'Spirit of Wolf|alias|BEGFORBUFFS' } },
            memberBuffs = {}, memberBuffsExpiry = {},
        },
    }
    MockMQ.reset()
    Events.register(estate, { debug = function() end, bookSlot = require('modules.core.utils').bookSlot }, {}, {}, nil)
    MockMQ.set('TLO.Me.CleanName', 'Druid')
    MockMQ.set('TLO.Me.ID', 100)
    MockMQ.set('TLO.Spawn', function()
        return { ID = function() return 600 end, Type = function() return 'PC' end,
                 Guild = function() return nil end }
    end)
    MockMQ.set('TLO.Raid.Member', function() return function() return 'Wizard' end end)
    MockMQ.set('TLO.Me.Fellowship.Member', function() return { Level = function() return 0 end } end)
    MockMQ.set('TLO.Me.Book', function() return function() return 5 end end)

    Events.kaBeg('Wizard', 'BEGFORBUFFS')
    TH.assert_eq(estate.buffs.kaBegForList, 'BEGFORBUFFS:Wizard:1', 'kaBeg: queued')
    TH.assert_true(estate.buffs.kaBegActive, 'kaBeg: beg handling on')
    Events.kaBeg('Wizard', 'BEGFORBUFFS')
    TH.assert_eq(estate.buffs.kaBegForList, 'BEGFORBUFFS:Wizard:1', 'kaBeg again (DanNet line too): not queued twice')

    Events.petToys('Gobaner')
    TH.assert_eq(estate.buffs.kaBegForPetList, 'Gobaner', 'petToys: queued')
    Events.petToys('Gobaner')
    TH.assert_eq(estate.buffs.kaBegForPetList, 'Gobaner', 'petToys again: not queued twice')
    Events.petToys('Rabber')
    TH.assert_eq(estate.buffs.kaBegForPetList, 'Gobaner|Rabber', 'petToys: another pet is added')
    package.loaded['modules.control.events'] = nil

    -- ── Healing: cure targets include actor DEBUFFS senders ────────────────
    package.loaded['modules.healing'] = nil
    local Heal = require('modules.healing')
    MockMQ.reset()
    MockMQ.set('TLO.Me.Class.ShortName', 'CLR')
    local hstate = {
        session = { mainAssist = '' },
        combat  = { aggroTargetID = '', xTSlot = 1, xSlotTotal = 20 },
        cast    = { castReturn = '' },
        pet     = { on = false },
        pull    = { pauseHold = false },
        heal = {
            healsArray = {}, groupHealArray = {}, groupHealTimers = {},
            autoRezOn = 0, autoRezArray = {}, curesArray = {},
            singleHealPoint = 0, singleHealPointMA = 0, singleHealPointRange = 0,
        },
    }
    Heal.init(hstate, { debug = function() end }, {}, {}, {}, {})

    local ini = '101|102'
    MockMQ.set('TLO.Ini', function() return function() return ini end end)  -- mq.TLO.Ini(file)()
    hstate.heal.groupDebuffs = { ['102'] = { poison = 1 }, ['205'] = { disease = 2 } }
    local ids = Heal._cureTargetIDs(1, 'KissAssist_Buffs.ini', 100)
    local have = {}
    for _, id in ipairs(ids) do have[id] = (have[id] or 0) + 1 end
    TH.assert_eq(#ids, 3, 'cure targets: INI boxes plus actor-only box, no duplicates')
    TH.assert_true(have[101] == 1 and have[102] == 1, 'cure targets: INI sections kept (.mac boxes)')
    TH.assert_eq(have[205], 1, 'cure targets: box known only from actor DEBUFFS (another PC) included')

    ini = ''
    hstate.heal.groupDebuffs = {}
    ids = Heal._cureTargetIDs(1, 'KissAssist_Buffs.ini', 100)
    TH.assert_true(#ids == 1 and ids[1] == 100, 'cure targets: nobody known -> self')

    hstate.heal.groupDebuffs = { ['205'] = { disease = 2 } }
    ids = Heal._cureTargetIDs(2, 'KissAssist_Buffs.ini', 100)
    TH.assert_true(#ids == 1 and ids[1] == 100, 'cure targets: CuresOn=2 -> self only')

    package.loaded['modules.healing'] = nil
end

return M
