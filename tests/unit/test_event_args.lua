-- tests/unit/test_event_args.lua
-- Event handlers get the chat line first, then the pattern's #1#, #2#... captures. A handler
-- that reads the line from the second argument gets nil: onZoned then couldn't skip the
-- "You have entered" lines that aren't zoning (mac:11119).
local M = {}

function M.run(TH, MockMQ)
    TH.setSuite('test_event_args')
    MockMQ.reset()
    local eq, yes = TH.assert_eq, TH.assert_true

    local events, realEvent = {}, MockMQ.event
    MockMQ.event = function(name, pattern, fn) events[#events + 1] = { name = name, pattern = pattern, fn = fn } end
    package.loaded['modules.control.events'] = nil
    local Events  = require('modules.control.events')
    local Startup = require('modules.control.startup')
    local realTitle = Startup.setWinTitle
    ---@diagnostic disable-next-line: duplicate-set-field
    Startup.setWinTitle = function() end

    local state
    local function seed()
        state = {
            session  = { zoneName = 'old' },
            combat   = { forcedTargetID = 42 },
            timers   = {}, misc = {}, afk = {},
            movement = { campZone = 202 },
            buffs    = { memberBuffs = { kept = true } },
            cast     = { castCheck = '', castReturn = '' },
        }
        MockMQ.set('TLO.Zone.ID', 202)
        events = {}
        Events.register(state, { debug = function() end, zoneKey = function() return 'new' end })
    end

    -- Sends a line to the first event with this name, as MQ does for a pattern with no captures.
    local function send(name, line)
        for _, e in ipairs(events) do
            if e.name:match('^' .. name) then return e.fn(line) end
        end
        error('no event ' .. name)
    end

    local ok, err = pcall(function()
        -- ── zoning ──────────────────────────────────────────────────────────
        for _, line in ipairs({
            'You have entered an area where levitation effects do not function.',
            'You have entered the Drunken Monkey stance adequately.',
        }) do
            seed()
            send('Zoned', line)
            TH.assert_nil(state.session.zoneListsPending, 'not zoning, no combat reset: ' .. line)
            eq(state.combat.forcedTargetID, 42, 'not zoning, forced target kept: ' .. line)
            TH.assert_nil(state.timers.justZoned, 'not zoning, buffs not held: ' .. line)
            yes(state.buffs.memberBuffs.kept, 'not zoning, member buffs kept: ' .. line)
        end
        for _, line in ipairs({ 'LOADING, PLEASE WAIT...', 'You have entered The Plane of Knowledge.' }) do
            seed()
            send('Zoned', line)
            yes(state.session.zoneListsPending, 'zoning, lists and combat reset: ' .. line)
            eq(state.session.zoneName, 'new', 'zoning, zone name updated: ' .. line)
            eq(state.combat.forcedTargetID, 0, 'zoning, forced target ended: ' .. line)
        end

        -- ── take hold ───────────────────────────────────────────────────────
        local function takehold(check, line)
            seed()
            state.cast.castCheck = check
            send('CAST_TAKEHOLD', line)
            return state.cast.castReturn
        end
        local BLOCKED = 'Your Focus spell did not take hold. (Blocked by Bigger Focus.)'
        eq(takehold('', BLOCKED), 'CAST_TAKEHOLD', 'take hold: no check')
        eq(takehold('Bigger Focus', BLOCKED), 'CAST_TAKEHOLD', 'take hold: blocked by the checked spell')
        eq(takehold('Other Spell', BLOCKED), '', 'take hold: blocked by another spell')
        eq(takehold('Other Spell', 'Your spell did not take hold.'), 'CAST_TAKEHOLD', 'take hold: not blocked')

        -- ── immune ──────────────────────────────────────────────────────────
        local function immune(line)
            seed()
            state.cast.castReturn = 'CAST_SUCCESS'
            send('CAST_IMMUNE', line)
            return state.cast.castReturn
        end
        eq(immune('Your target is immune to the memory blur portion of this effect.'), 'CAST_SUCCESS',
            'immune: only to the memory blur, the mez landed')
        for _, line in ipairs({
            'Your target cannot be mesmerized.',
            'Your target is immune to the stun portion of this effect.',
            'Your target is immune to snare spells.',
        }) do
            eq(immune(line), 'CAST_IMMUNE', 'immune: ' .. line)
        end

        -- ── every event: no more named arguments than the pattern captures ──
        seed()
        yes(#events > 50, 'events registered: ' .. #events)
        local bad = {}
        for _, e in ipairs(events) do
            local captures = 0
            for n in e.pattern:gmatch('#(%d)#') do captures = math.max(captures, tonumber(n)) end
            local i, name = 2, debug.getlocal(e.fn, 2)
            while name do
                if name:sub(1, 1) ~= '_' and i - 1 > captures then bad[#bad + 1] = e.name .. ':' .. name end
                i = i + 1
                name = debug.getlocal(e.fn, i)
            end
        end
        eq(table.concat(bad, ' '), '', 'handlers only read what their pattern captures')
    end)

    Startup.setWinTitle = realTitle
    MockMQ.event = realEvent
    package.loaded['modules.control.events'] = nil
    if not ok then error(err, 0) end
end

return M
