-- tests/unit/test_comms_announce.lua
-- Comms.announce (mac Sub BroadCast, mac:12821) goes over Lua actors (#395): the
-- line is printed locally and sent as an ANNOUNCE actor message, which the
-- kissassist-lua boxes in our group/raid print. With DanNetOn and DanNet peers it
-- also goes out as /dgtell all for .mac boxes, flagged so Lua boxes don't print
-- it twice. Never an EQBC /bc (the original parse-error bug).
--
-- \a in a Lua string is the bell byte (0x07): that IS the MQ colour escape, so
-- '\ao' is an orange colour code and the assertions below use it literally.
local M = {}

function M.run(TH, MockMQ)
    TH.setSuite('test_comms_announce')

    -- Comms requires 'actors' at load: stub it, keeping what is sent and the
    -- mailbox's receive handler.
    local sent, handler = {}, nil
    package.loaded['actors'] = {
        register = function(_, cb)
            handler = cb
            return { send = function(_, msg) sent[#sent + 1] = msg end }
        end,
    }
    package.loaded['modules.control.comms'] = nil
    local Comms = require('modules.control.comms')

    local state = { session = { danNetOn = false } }
    local printed = {}
    local realPrintf = printf
    printf = function(fmt, ...) printed[#printed + 1] = string.format(fmt, ...) end  -- luacheck: ignore 121

    -- Plugin is called as mq.TLO.Plugin(name)(), so the inner result must be callable.
    local function setEnv(opts)
        MockMQ.reset()
        MockMQ.set('TLO.Plugin', function(name)
            local loaded = (name == 'MQ2DanNet' and opts.danNetLoaded) or false
            return function() return loaded end
        end)
        MockMQ.set('TLO.DanNet.PeerCount', opts.peers or 0)
        MockMQ.set('TLO.Me.CleanName', 'Cleric')
        state.session.danNetOn = opts.danNetOn or false
        sent, printed = {}, {}
    end

    setEnv({})
    Comms.init(state, { debug = function() end })
    TH.assert_true(type(handler) == 'function', 'init: mailbox handler registered')

    -- ── Sending ────────────────────────────────────────────────────────────
    -- 1. No DanNet: printed locally and sent over actors, no DanNet command.
    setEnv({})
    Comms.announce('CURING: >> TestTank << with Pure Blood', 'o')
    TH.assert_eq(printed[1], '\aoCURING: >> TestTank << with Pure Blood', 'printed locally in colour')
    TH.assert_eq(#sent, 1, 'sent one actor message')
    TH.assert_eq(sent[1] and sent[1].msgType, 'ANNOUNCE', 'actor message type ANNOUNCE')
    TH.assert_eq(sent[1] and sent[1].msg, 'CURING: >> TestTank << with Pure Blood', 'actor message carries the line')
    TH.assert_eq(sent[1] and sent[1].color, 'o', 'actor message carries the colour')
    TH.assert_eq(sent[1] and sent[1].from, 'Cleric', 'actor message carries the sender')
    TH.assert_false(sent[1] and sent[1].viaDanNet, 'not flagged as sent over DanNet')
    TH.assert_eq(#MockMQ.calls(), 0, 'no DanNet: no slash command (no /dgtell, /echo or /bc)')

    -- Dead and hovering: signed with the real name, or group members drop the message.
    setEnv({})
    MockMQ.set('TLO.Me.CleanName', "Cleric's corpse")
    Comms.announce('x', 'o')
    TH.assert_eq(sent[1] and sent[1].from, 'Cleric', 'hovering: sender is the real name')

    -- 2. DanNetOn with peers: also /dgtell all for .mac boxes; the actor message is flagged.
    setEnv({ danNetOn = true, danNetLoaded = true, peers = 3 })
    Comms.announce('BATTLE REZZED =>> TestTank <<=', 'o')
    TH.assert_true(MockMQ.cmdCalled('/dgtell all \ao BATTLE REZZED =>> TestTank <<= \aw'),
        'DanNetOn with peers: /dgtell all with colour')
    TH.assert_true(sent[1] and sent[1].viaDanNet == true, 'DanNetOn with peers: actor message flagged viaDanNet')
    TH.assert_eq(#printed, 1, 'DanNetOn with peers: still printed locally')
    TH.assert_false(MockMQ.cmdMatched('/bc '), 'never an EQBC /bc command')

    -- 3. DanNetOn but no peers: no /dgtell, not flagged.
    setEnv({ danNetOn = true, danNetLoaded = true, peers = 0 })
    Comms.announce('REZZED =>> TestTank <<=', 'o')
    TH.assert_false(MockMQ.cmdMatched('/dgtell'), 'DanNet with 0 peers: no /dgtell')
    TH.assert_false(sent[1] and sent[1].viaDanNet, 'DanNet with 0 peers: not flagged')

    -- 4. DanNet peers but DanNetOn off: actors only.
    setEnv({ danNetLoaded = true, peers = 3 })
    Comms.announce('REZZED =>> TestBard <<=', 'o')
    TH.assert_false(MockMQ.cmdMatched('/dgtell'), 'DanNetOn=0: no /dgtell even with peers')
    TH.assert_eq(#sent, 1, 'DanNetOn=0: sent over actors')

    -- 5. Default colour is white.
    setEnv({})
    Comms.announce('plain message')
    TH.assert_eq(printed[1], '\awplain message', 'omitted colour defaults to w')
    TH.assert_eq(sent[1] and sent[1].color, 'w', 'actor message: default colour w')

    -- ── Receiving ──────────────────────────────────────────────────────────
    local function receive(content) if handler then handler({ content = content }) end end
    local function inGroup(names)
        MockMQ.set('TLO.Group.Member', function(name)
            return { Index = function() return names[name] and 1 or 0 end }
        end)
    end

    -- 6. From a box in our group: printed as [sender] msg.
    setEnv({})
    inGroup({ Healer = true })
    receive({ msgType = 'ANNOUNCE', from = 'Healer', msg = 'JUST MEZZED -> Slumber on an add:500', color = 'g' })
    TH.assert_eq(printed[1], '\aw[Healer] \agJUST MEZZED -> Slumber on an add:500', 'group member: printed with sender')

    -- 7. From a box in another group on this machine: ignored.
    setEnv({})
    inGroup({})
    receive({ msgType = 'ANNOUNCE', from = 'Stranger', msg = 'hello', color = 'w' })
    TH.assert_eq(#printed, 0, 'not in group/raid: not printed')

    -- 8. Flagged viaDanNet: /dgtell shows it already, not printed again.
    setEnv({})
    inGroup({ Healer = true })
    receive({ msgType = 'ANNOUNCE', from = 'Healer', msg = 'hello', color = 'w', viaDanNet = true })
    TH.assert_eq(#printed, 0, 'viaDanNet: not printed twice')

    -- 9. Our own echo: ignored.
    setEnv({})
    inGroup({ Cleric = true })
    receive({ msgType = 'ANNOUNCE', from = 'Cleric', msg = 'hello', color = 'w' })
    TH.assert_eq(#printed, 0, 'own message: not printed twice')

    printf = realPrintf  -- luacheck: ignore 121
    package.loaded['actors']        = nil
    package.loaded['modules.control.comms'] = nil
end

return M
